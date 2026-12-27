// What the Linux layer asks of C, by the names it has on Windows (`Sources/CWinNative/include`), so that the files that come from
// there say the same thing. Only what is done here is declared.
//
// Everything returned to the caller is malloc'd and is released with versailles_win_free.
//   versailles_win_audio_output_write: how many samples it took, or -1 when it was stopped or failed before the end.
//   versailles_win_has_microphone: 1 = there is one, 0 = there is none.

#ifndef VERSAILLES_WIN_NATIVE_H
#define VERSAILLES_WIN_NATIVE_H

#include <stddef.h>
#include <stdint.h>
#include <sqlite3.h>

#ifdef __cplusplus
extern "C" {
#endif

void versailles_win_free(void* ptr);

// --- Audio input ------------------------------------------------------------
// Why a microphone did not open or went away. The numbers are the ones of Windows; 10 is WindowsAudioInput.noSoundErrorCode.
enum {
    VERSAILLES_WIN_AUDIO_ERR_NONE = 0,
    VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE = 1,
    VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED = 2,
    VERSAILLES_WIN_AUDIO_ERR_IN_USE = 3,
    VERSAILLES_WIN_AUDIO_ERR_INIT = 5,
    VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE = 6, // no sound server, or it went away
    VERSAILLES_WIN_AUDIO_ERR_START = 7,
    VERSAILLES_WIN_AUDIO_ERR_DISCONNECTED = 8,
    VERSAILLES_WIN_AUDIO_ERR_WAIT = 9, // it never said whether it opened
    VERSAILLES_LINUX_AUDIO_ERR_NO_SOUND = 10, // it opened, and not even silence came
    VERSAILLES_LINUX_AUDIO_ERR_MUTED = 11
};

// CLOCK_MONOTONIC in nanoseconds, the clock of the keys that the desktop tells of. Every moment of a sound is on it.
uint64_t versailles_win_host_time(void);

// ended_at: when the last sample came out of the device, versailles_win_audio_input_latency after it was heard.
typedef void (*versailles_win_audio_chunk_callback)(
    const int16_t* samples,
    size_t sample_count,
    float rms_level,
    int sample_rate,
    int channels,
    uint64_t ended_at,
    void* context
);
typedef void (*versailles_win_audio_error_callback)(int32_t error_code, const char* message, void* context);

// What the shared code calls with no device of its own. The microphone of Linux is one for the whole app and opens in
// RoomMicrophone: none of these opens anything.
typedef void* (*versailles_win_microphone_finder)(void* context);
void* versailles_win_audio_input_start(int target_sample_rate, int target_channels, int piece_ms, versailles_win_microphone_finder find,
                                       void* find_context, versailles_win_audio_chunk_callback on_chunk,
                                       versailles_win_audio_error_callback on_error, void* context, int voice_processing);
int versailles_win_audio_input_wait_open(void* handle, int timeout_ms, int32_t* out_error, int32_t* out_hr);
void versailles_win_audio_input_device_changed(void* handle);

// These are for what versailles_linux_audio_input_start returned.
// How long after it was heard a sound comes out of the device, in nanoseconds. 0 until the first one.
int64_t versailles_win_audio_input_latency(void* handle);
// Tells what was heard until now, and nothing after it returns.
void versailles_win_audio_input_stop(void* handle);
int versailles_win_has_microphone(void);
// The one that opens now. kind: 0 = other, 1 = built-in, 2 = bluetooth, 3 = usb. 0 = there is none.
int versailles_win_default_microphone_info(char* id_utf8, int id_capacity, int* out_kind, int* out_sample_rate, int* out_channels,
                                           int* out_muted);

// --- Audio output -----------------------------------------------------------
void* versailles_win_audio_output_open(int sample_rate, int channels);
int versailles_win_audio_output_write(void* handle, const int16_t* samples, size_t sample_count);
void versailles_win_audio_output_drain(void* handle);
void versailles_win_audio_output_stop(void* handle);
void versailles_win_audio_output_close(void* handle);

// --- The voice of the system -------------------------------------------------
// text_utf8 in the voice nearest to locale_utf8 (BCP-47). 0 when it worked; release the samples with versailles_win_free.
int versailles_win_sapi_synthesize(const char* text_utf8, const char* locale_utf8, int16_t** out_samples, size_t* out_sample_count,
                                   int* out_sample_rate);

// --- The engine of the voices -------------------------------------------------
// The library `name` in `folder`, only when it is the file of `sha256`: nothing of another one runs, not even as it opens. NULL
// when it is not. It is never closed.
void* versailles_linux_library(const char* folder, const char* name, const char* sha256);

// --- Parakeet: speech to text on this computer ------------------------------
// `engine`: sherpa-onnx, from versailles_linux_library. folder_utf8 holds the model. NULL when it cannot be loaded. Takes 2-3 s.
void* versailles_win_parakeet_load(void* engine, const char* folder_utf8, int threads);
// The words in mono samples from -1 to 1 and, in a second line, the second where each word starts; NULL when it failed.
// One call at a time. Release with versailles_win_free.
char* versailles_win_parakeet_transcribe(void* handle, const float* samples, int count, int sample_rate);
void versailles_win_parakeet_unload(void* handle);

// --- The sound of the name ----------------------------------------------------
// The network of `Resources/NameSound`, from the bytes of its file. NULL when they are not of this network.
void* versailles_win_name_sound_load(const uint8_t* bytes, size_t size);
// 0 to 1 for 24,000 samples at 16 kHz; less than 0 without memory for it.
float versailles_win_name_sound_score(const void* handle, const float* samples);
void versailles_win_name_sound_unload(void* handle);

// --- The voice of the answers -----------------------------------------------
// How a text sounds in one of eSpeak's voices, in the letters of phonetics and one line for each pause. `data`: the folder with
// another espeak-ng-data, or NULL for its own. Release with versailles_win_free; NULL when it failed.
char* versailles_linux_sounds(const char* text, const char* voice, const char* data);
// A Piper model, run by `onnxruntime`, from versailles_linux_library. NULL when it cannot be loaded.
void* versailles_linux_voice_load(void* onnxruntime, const char* model);
// The sound of those numbers, each a sound of the model. 1 when it worked; release the samples with versailles_win_free. One
// call at a time for each voice.
int versailles_linux_voice_say(void* handle, const int64_t* sounds, size_t count, float noise, float length, float noise_width,
                               int16_t** out_samples, size_t* out_count);
void versailles_linux_voice_unload(void* handle);
// 256 samples of the microphone, in one channel of 16 kHz, and what the computer played some moments before their echo, before
// the volume of the loudspeaker: NULL when it did not come. `loudspeaker`: another number each time it is listened to again, 0
// while nothing plays through any. `comes_out`: what is sent to it is heard in the room: not for some seconds of silence more that
// it is still listened to, and with no sound of it to compare nobody knows what. `elsewhere`: something else comes out in the room through another output, and is not in them.
typedef void (*versailles_linux_audio_compared_callback)(const int16_t* heard, const float* left, const float* right, float volume,
                                                         int loudspeaker, int comes_out, int elsewhere, uint64_t ended_at, void* context);
// From one thread, in this order. All are given.
typedef struct {
    // It opened. The sound follows, and may take a while.
    void (*on_open)(void* context);
    versailles_linux_audio_compared_callback on_block;
    // The person chose another microphone, or unplugged this one, and what comes now is from the other. lost: what neither
    // heard, in nanoseconds.
    void (*on_moved)(int64_t lost, void* context);
    // Always the last. VERSAILLES_WIN_AUDIO_ERR_NONE after a stop.
    void (*on_end)(int32_t error, void* context);
} versailles_linux_audio_calls;
// Stopped with versailles_win_audio_input_stop, also when it ended by itself.
void* versailles_linux_audio_input_start(const versailles_linux_audio_calls* calls, void* context);
// When a microphone hears, in nanoseconds of versailles_win_host_time. next: when its next sample is heard. delay: how much later
// it comes out of the device.
typedef struct {
    int64_t next, delay;
    int has_begun, is_told;
} versailles_linux_audio_line;
// Samples of `length` came out at `now`, and the server says that the first one was heard at `told`: 0 when it does not say.
void versailles_linux_audio_line_goes_on(versailles_linux_audio_line* line, int64_t now, int64_t length, int64_t told);
// The person muted the open microphone in the system: it goes on, with silence.
int versailles_linux_audio_input_is_muted(void* handle);

// --- Downloads --------------------------------------------------------------
// Runs a program of /usr/bin in folder_utf8. It ends with this process. NULL when it did not start; release with
// versailles_win_tool_end, which stops it if it still runs.
void* versailles_win_tool_start(const char* program_utf8, const char* arguments_utf8, const char* folder_utf8);
// The exit code, or -1 when it still runs after wait_ms.
int versailles_win_tool_wait(void* handle, int wait_ms);
void versailles_win_tool_end(void* handle);
// SHA-256 of a file, in lowercase hex. 0 when it cannot be read.
int versailles_win_sha256(const char* path_utf8, char hex[65]);
int versailles_win_sha256_bytes(const uint8_t* bytes, size_t count, char hex[65]);

// --- System sound -----------------------------------------------------------
// A stream of another program: what it plays or, with is_capturing, what it records.
typedef struct {
    int is_capturing;
    // Open and not paused.
    int is_running;
    // It sends something that is not silence, or it is not known yet that it does not. is_measured: it is known, by listening to it.
    int is_sound, is_measured;
    // It comes out neither muted, nor at zero, nor in headphones.
    int is_in_the_room;
    // The sound of a click or of a notice, by its own word: nothing to pause.
    int is_warning;
    // 0: not known, or only the number it has inside its box.
    uint32_t pid;
    // Empty when not known. box: the id of a Flatpak.
    const char *box, *binary, *name;
} versailles_linux_program;
typedef void (*versailles_linux_program_callback)(const versailles_linux_program* program, void* context);
// Each stream but the ones of this process, the ones that record the computer itself and the clicks and warnings of the system. How many, or -1: the server does not say, and what
// came before that counts for nothing.
int versailles_linux_programs(versailles_linux_program_callback on_program, void* context);
int versailles_linux_has_sound_server(void);
// Whether an output is in somebody's ears. port: a pa_device_port_type.
int versailles_linux_is_worn(int port, const char* name, const char* shape);
// The default output and its port. for_listening: NULL for headphones and muted too, not only for none.
char* versailles_win_default_output(int for_listening);
// 0...1, or -1 when the device is not connected.
float versailles_win_output_volume(const char* device_id_utf8);
int versailles_win_set_output_volume(const char* device_id_utf8, float level);
int versailles_win_output_muted(const char* device_id_utf8);
int versailles_win_unmute_output(const char* device_id_utf8);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_NATIVE_H
