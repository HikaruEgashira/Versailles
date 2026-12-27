// WASAPI loopback of the default output, and the few facts of that output the microphone needs.
//
// The capture thread owns the IAudioClient. When Windows gives no packet, silence is written for that stretch, so the
// ring of the filter stays on the same clock as the microphone. The mix is the whole output, this process included.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <objbase.h>
#include <mmreg.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <endpointvolume.h>
#include <functiondiscoverykeys_devpkey.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {

const GUID kClsidMMDeviceEnumerator = {
    0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}
};
const PROPERTYKEY kFormFactor = {
    {0x1DA5D803, 0xD492, 0x4EDD, {0x8C, 0x23, 0xE0, 0xC0, 0xFF, 0xEE, 0x7F, 0x0E}}, 0
};

uint64_t hostTime() { return versailles_win_host_time(); }

bool enumerator(ComPtr<IMMDeviceEnumerator>& out) {
    return SUCCEEDED(CoCreateInstance(kClsidMMDeviceEnumerator, nullptr, CLSCTX_ALL,
                                      __uuidof(IMMDeviceEnumerator), ppv(out))) && out;
}

bool defaultEndpoint(EDataFlow flow, ComPtr<IMMDevice>& device) {
    ComPtr<IMMDeviceEnumerator> devices;
    return enumerator(devices) && SUCCEEDED(devices->GetDefaultAudioEndpoint(flow, eConsole, device.out())) && device;
}

uint32_t hashId(IMMDevice* device) {
    LPWSTR id = nullptr;
    if (!device || FAILED(device->GetId(&id)) || !id) return 0;
    uint32_t hash = 2'166'136'261u;
    for (const wchar_t* p = id; *p; ++p) hash = (hash ^ static_cast<uint32_t>(*p)) * 16'777'619u;
    CoTaskMemFree(id);
    return hash ? hash : 1;
}

bool isHeadphones(IMMDevice* device) {
    ComPtr<IPropertyStore> properties;
    if (FAILED(device->OpenPropertyStore(STGM_READ, properties.out())) || !properties) return false;
    PROPVARIANT form;
    PropVariantInit(&form);
    const bool worn = SUCCEEDED(properties->GetValue(kFormFactor, &form)) && form.vt == VT_UI4
        && (form.ulVal == Headphones || form.ulVal == Headset || form.ulVal == Handset);
    PropVariantClear(&form);
    return worn;
}

bool mayBeLate(IMMDevice* device) {
    ComPtr<IPropertyStore> properties;
    if (FAILED(device->OpenPropertyStore(STGM_READ, properties.out())) || !properties) return false;
    PROPVARIANT form;
    PropVariantInit(&form);
    // Headphones and headsets already left. Bluetooth speakers and HDMI may hold the sound back.
    const bool late = SUCCEEDED(properties->GetValue(kFormFactor, &form)) && form.vt == VT_UI4
        && (form.ulVal == SPDIF || form.ulVal == DigitalAudioDisplayDevice);
    PropVariantClear(&form);
    return late;
}

HRESULT openLoopback(IMMDevice* device, HANDLE heard, ComPtr<IAudioClient>& client) {
    WAVEFORMATEX format{};
    format.wFormatTag = WAVE_FORMAT_PCM;
    format.nChannels = 2;
    format.nSamplesPerSec = 16'000;
    format.wBitsPerSample = 16;
    format.nBlockAlign = 4;
    format.nAvgBytesPerSec = 16'000 * 4;
    const DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
        | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY | (heard ? AUDCLNT_STREAMFLAGS_EVENTCALLBACK : 0);
    HRESULT hr = E_FAIL;
    for (const REFERENCE_TIME length : {heard ? 5'000'000 : 2'000'000, 0}) {
        if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, ppv(client)))) return hr;
        hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, length, 0, &format, nullptr);
        if (SUCCEEDED(hr) || !heard) break;
    }
    if (FAILED(hr) && heard) {
        // Some drivers refuse the event with loopback: poll instead.
        return openLoopback(device, nullptr, client);
    }
    return SUCCEEDED(hr) && heard ? client->SetEventHandle(heard) : hr;
}

uint64_t firstOfPacket(UINT64 counter, DWORD flags, UINT32 frames) {
    const uint64_t now = hostTime();
    const uint64_t span = frames * 1'000'000'000ull / 16'000;
    const uint64_t began = counter * 100;
    const bool isTold = counter != 0 && !(flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR)
        && began <= now && now - began < 10'000'000'000ull;
    return isTold ? began : (now > span ? now - span : 0);
}

struct LoopbackState {
    const HANDLE stopped = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    const HANDLE heard = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    HANDLE thread = nullptr;
    versailles_win_loopback_callback onAudio = nullptr;
    versailles_win_loopback_error_callback onError = nullptr;
    void* context = nullptr;
    std::atomic<int> owners{2};

    void release() { if (--owners == 0) delete this; }
    ~LoopbackState() {
        if (stopped) CloseHandle(stopped);
        if (heard) CloseHandle(heard);
    }
    bool isStopped() const { return WaitForSingleObject(stopped, 0) == WAIT_OBJECT_0; }
};

void giveSilence(LoopbackState* state, uint64_t from, uint64_t to) {
    if (to <= from || !state->onAudio) return;
    const size_t frames = static_cast<size_t>((to - from) * 16'000 / 1'000'000'000ull);
    if (frames == 0) return;
    std::vector<float> zeros(frames, 0);
    state->onAudio(zeros.data(), zeros.data(), frames, from, state->context);
}

DWORD WINAPI loopbackThreadProc(LPVOID param) {
    auto* state = static_cast<LoopbackState*>(param);
    struct ReleaseOnExit {
        LoopbackState* state;
        ~ReleaseOnExit() { state->release(); }
    } release{state};
    const auto fail = [state](int32_t code, const char* message) -> DWORD {
        if (state->onError && !state->isStopped()) state->onError(code, message, state->context);
        return 0;
    };
    useCOM();
    ComPtr<IMMDevice> device;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> capture;
    if (!defaultEndpoint(eRender, device)) return fail(1, "loopback: no output");
    const uint32_t opened = hashId(device.get());
    HRESULT hr = openLoopback(device.get(), state->heard, client);
    const bool waits = SUCCEEDED(hr) && WaitForSingleObject(state->heard, 0) != WAIT_FAILED;
    if (FAILED(hr)) return fail(5, "loopback: IAudioClient::Initialize failed");
    if (FAILED(client->GetService(__uuidof(IAudioCaptureClient), ppv(capture))) || !capture)
        return fail(6, "loopback: IAudioCaptureClient unavailable");
    if (FAILED(client->Start())) return fail(7, "loopback: IAudioClient::Start failed");

    uint64_t next = 0;
    const HANDLE wakes[] = {state->stopped, state->heard};
    for (bool goesOn = true; goesOn;) {
        const DWORD woke = waits ? WaitForMultipleObjects(2, wakes, FALSE, 50)
                                 : WaitForSingleObject(state->stopped, 10);
        if (woke == WAIT_FAILED) return fail(9, "loopback: wait failed");
        goesOn = waits ? woke != WAIT_OBJECT_0 : woke == WAIT_TIMEOUT;
        if (!goesOn) break;
        ComPtr<IMMDevice> now;
        if (defaultEndpoint(eRender, now) && hashId(now.get()) != opened) return fail(8, "loopback: the output changed");
        for (;;) {
            BYTE* data = nullptr;
            UINT32 frames = 0;
            DWORD flags = 0;
            UINT64 counter = 0;
            if (FAILED(capture->GetBuffer(&data, &frames, &flags, nullptr, &counter))) {
                return fail(8, "loopback: GetBuffer failed");
            }
            if (frames == 0) break;
            const uint64_t first = firstOfPacket(counter, flags, frames);
            if (next && first > next + 20'000'000ull) giveSilence(state, next, first);
            std::vector<float> left(frames), right(frames);
            if (data && !(flags & AUDCLNT_BUFFERFLAGS_SILENT)) {
                const auto* pcm = reinterpret_cast<const int16_t*>(data);
                for (UINT32 i = 0; i < frames; ++i) {
                    left[i] = pcm[i * 2] / 32768.0f;
                    right[i] = pcm[i * 2 + 1] / 32768.0f;
                }
            }
            capture->ReleaseBuffer(frames);
            if (state->onAudio) state->onAudio(left.data(), right.data(), frames, first, state->context);
            next = first + frames * 1'000'000'000ull / 16'000;
        }
        const uint64_t nowNs = hostTime();
        if (next && nowNs > next + 20'000'000ull) {
            giveSilence(state, next, nowNs);
            next = nowNs;
        } else if (!next) {
            next = nowNs;
        }
    }
    client->Stop();
    return 0;
}

// What runs on one output, one entry each. -1 when it does not say, or there is no room.
int streamsOf(IMMDevice* device, const versailles_win_played_stream& output, versailles_win_played_stream* streams, int capacity) {
    ComPtr<IAudioSessionManager2> manager;
    ComPtr<IAudioSessionEnumerator> sessions;
    int total = 0;
    int found = 0;
    if (FAILED(device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, ppv(manager))) || !manager
        || FAILED(manager->GetSessionEnumerator(sessions.out())) || !sessions
        || FAILED(sessions->GetCount(&total))) return -1;
    for (int s = 0; s < total; ++s) {
        ComPtr<IAudioSessionControl> control;
        ComPtr<IAudioSessionControl2> details;
        AudioSessionState state = AudioSessionStateInactive;
        DWORD pid = 0;
        if (FAILED(sessions->GetSession(s, control.out())) || !control || FAILED(control->GetState(&state))) return -1;
        if (state != AudioSessionStateActive) continue;
        if (SUCCEEDED(control->QueryInterface(__uuidof(IAudioSessionControl2), ppv(details))) && details) {
            if (details->IsSystemSoundsSession() == S_OK) continue;
            // One that is nobody's in particular plays all the same.
            if (FAILED(details->GetProcessId(&pid))) pid = 0;
        }
        if (found == capacity) return -1;
        // As in versailles_win_audio_processes: under -60 dB nobody hears it, and one whose level cannot be read counts as heard.
        ComPtr<IAudioMeterInformation> meter;
        float peak = 0;
        versailles_win_played_stream stream = output;
        stream.pid = pid;
        stream.quiet = SUCCEEDED(control->QueryInterface(__uuidof(IAudioMeterInformation), ppv(meter))) && meter
            && SUCCEEDED(meter->GetPeakValue(&peak)) && peak < 0.001f ? 1 : 0;
        streams[found++] = stream;
    }
    return found;
}

} // namespace

extern "C" {

int versailles_win_has_output(void) {
    useCOM();
    ComPtr<IMMDevice> device;
    return defaultEndpoint(eRender, device) ? 1 : 0;
}

void* versailles_win_loopback_start(
    versailles_win_loopback_callback on_audio,
    versailles_win_loopback_error_callback on_error,
    void* context) {
    try {
        if (!on_audio) return nullptr;
        auto state = std::make_unique<LoopbackState>();
        if (!state->stopped || !state->heard) return nullptr;
        state->onAudio = on_audio;
        state->onError = on_error;
        state->context = context;
        state->thread = CreateThread(nullptr, 0, loopbackThreadProc, state.get(), 0, nullptr);
        return state->thread ? state.release() : nullptr;
    } catch (...) {
        return nullptr;
    }
}

void versailles_win_loopback_stop(void* handle) {
    auto* state = static_cast<LoopbackState*>(handle);
    if (!state) return;
    SetEvent(state->stopped);
    WaitForSingleObject(state->thread, 10000);
    CloseHandle(state->thread);
    state->release();
}

int versailles_win_output_current(versailles_win_output* out) {
    if (!out) return 0;
    *out = {};
    out->gain = -1;
    useCOM();
    ComPtr<IMMDevice> device, input;
    if (!defaultEndpoint(eRender, device)) return 0;
    out->device = hashId(device.get());
    if (defaultEndpoint(eCapture, input)) out->input = hashId(input.get());
    out->headphones = isHeadphones(device.get()) ? 1 : 0;
    out->may_be_late = mayBeLate(device.get()) ? 1 : 0;
    ComPtr<IAudioEndpointVolume> volume;
    BOOL muted = FALSE;
    float level = -1;
    if (SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, ppv(volume))) && volume) {
        if (SUCCEEDED(volume->GetMute(&muted))) out->muted = muted ? 1 : 0;
        if (SUCCEEDED(volume->GetMasterVolumeLevelScalar(&level))) out->gain = muted ? 0 : level;
        else if (muted) out->gain = 0;
    }
    out->running = 1;
    return 1;
}

int versailles_win_played_streams(versailles_win_played_stream* streams, int capacity) {
    useCOM();
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDeviceCollection> endpoints;
    ComPtr<IMMDevice> usual;
    UINT count = 0;
    if (!streams || !enumerator(devices)
        || FAILED(devices->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, endpoints.out())) || !endpoints
        || FAILED(endpoints->GetCount(&count))) return -1;
    const uint32_t usualId = defaultEndpoint(eRender, usual) ? hashId(usual.get()) : 0;
    int found = 0;
    for (UINT i = 0; i < count; ++i) {
        ComPtr<IMMDevice> device;
        if (FAILED(endpoints->Item(i, device.out())) || !device) return -1;
        versailles_win_played_stream stream = {};
        stream.headphones = isHeadphones(device.get()) ? 1 : 0;
        stream.usual = usualId != 0 && hashId(device.get()) == usualId ? 1 : 0;
        ComPtr<IAudioEndpointVolume> volume;
        BOOL muted = FALSE;
        float level = -1;
        if (SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, ppv(volume))) && volume) {
            const bool isMuted = SUCCEEDED(volume->GetMute(&muted)) && muted;
            stream.muted = isMuted || (SUCCEEDED(volume->GetMasterVolumeLevelScalar(&level)) && level == 0) ? 1 : 0;
        }
        const int own = streamsOf(device.get(), stream, streams + found, capacity - found);
        if (own >= 0) {
            found += own;
            continue;
        }
        // One output that does not say what plays on it says nothing of the others. Unplugged meanwhile, it plays nothing; or else the
        // level of the whole output tells whether anything is heard there, and without that nobody knows.
        DWORD state = DEVICE_STATE_ACTIVE;
        if (SUCCEEDED(device->GetState(&state)) && state != DEVICE_STATE_ACTIVE) continue;
        if (found == capacity) return -1;
        ComPtr<IAudioMeterInformation> meter;
        float peak = 0;
        stream.unreadable = SUCCEEDED(device->Activate(__uuidof(IAudioMeterInformation), CLSCTX_ALL, nullptr, ppv(meter))) && meter
            && SUCCEEDED(meter->GetPeakValue(&peak)) ? 0 : 1;
        stream.quiet = !stream.unreadable && peak < 0.001f ? 1 : 0;
        streams[found++] = stream;
    }
    return found;
}

}
