// Brightness, the light or dark theme and the Wi-Fi radio. None of them asks for an administrator.

#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <wbemidl.h>
#include <physicalmonitorenumerationapi.h>
#include <highlevelmonitorconfigurationapi.h>
#include <shellapi.h>
#include <wlanapi.h>

#include <algorithm>
#include <vector>

namespace {

// --- Brightness of a monitor that takes orders over its cable (DDC/CI) -------

// Runs `act` on the first physical monitor of the main screen that says its brightness.
template <typename Act>
bool onExternalScreen(Act act) {
    const HMONITOR screen = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    DWORD count = 0;
    if (!GetNumberOfPhysicalMonitorsFromHMONITOR(screen, &count) || count == 0) return false;
    std::vector<PHYSICAL_MONITOR> monitors(count);
    if (!GetPhysicalMonitorsFromHMONITOR(screen, count, monitors.data())) return false;
    bool done = false;
    for (const PHYSICAL_MONITOR& monitor : monitors) {
        DWORD least = 0, now = 0, most = 0;
        if (!done && GetMonitorBrightness(monitor.hPhysicalMonitor, &least, &now, &most) && most > least) {
            done = act(monitor.hPhysicalMonitor, least, now, most);
        }
    }
    DestroyPhysicalMonitors(count, monitors.data());
    return done;
}

// --- Brightness of the built-in screen (WMI) ---------------------------------

struct Bstr {
    BSTR text;
    explicit Bstr(const wchar_t* value) : text(SysAllocString(value)) {}
    Bstr(const Bstr&) = delete;
    ~Bstr() { SysFreeString(text); }
};

bool wmi(ComPtr<IWbemServices>& services) {
    useCOM();
    ComPtr<IWbemLocator> locator;
    if (FAILED(CoCreateInstance(CLSID_WbemLocator, nullptr, CLSCTX_INPROC_SERVER, IID_IWbemLocator, ppv(locator))) || !locator) return false;
    const Bstr space(L"ROOT\\WMI");
    if (FAILED(locator->ConnectServer(space.text, nullptr, nullptr, nullptr, 0, nullptr, nullptr, services.out())) || !services) return false;
    return SUCCEEDED(CoSetProxyBlanket(services.get(), RPC_C_AUTHN_WINNT, RPC_C_AUTHZ_NONE, nullptr, RPC_C_AUTHN_LEVEL_CALL,
                                       RPC_C_IMP_LEVEL_IMPERSONATE, nullptr, EOAC_NONE));
}

bool firstOf(IWbemServices* services, const wchar_t* kind, ComPtr<IWbemClassObject>& object) {
    ComPtr<IEnumWbemClassObject> all;
    const Bstr name(kind);
    if (FAILED(services->CreateInstanceEnum(name.text, WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY, nullptr, all.out())) || !all) {
        return false;
    }
    ULONG found = 0;
    return SUCCEEDED(all->Next(2000, 1, object.out(), &found)) && found == 1;
}

// From 0 to 100; -1 with no built-in screen.
int builtInBrightness() {
    ComPtr<IWbemServices> services;
    ComPtr<IWbemClassObject> screen;
    if (!wmi(services) || !firstOf(services.get(), L"WmiMonitorBrightness", screen)) return -1;
    VARIANT level;
    VariantInit(&level);
    const bool read = SUCCEEDED(screen->Get(L"CurrentBrightness", 0, &level, nullptr, nullptr)) && level.vt == VT_UI1;
    const int percent = read ? level.bVal : -1;
    VariantClear(&level);
    return percent;
}

int builtInLevels(float* into, int capacity) {
    ComPtr<IWbemServices> services;
    ComPtr<IWbemClassObject> screen;
    if (!wmi(services) || !firstOf(services.get(), L"WmiMonitorBrightness", screen)) return 0;
    VARIANT levels;
    VariantInit(&levels);
    int count = 0;
    BYTE* values = nullptr;
    LONG first = 0, last = -1;
    if (SUCCEEDED(screen->Get(L"Level", 0, &levels, nullptr, nullptr)) && levels.vt == (VT_ARRAY | VT_UI1)
        && SUCCEEDED(SafeArrayGetLBound(levels.parray, 1, &first)) && SUCCEEDED(SafeArrayGetUBound(levels.parray, 1, &last))
        && SUCCEEDED(SafeArrayAccessData(levels.parray, reinterpret_cast<void**>(&values)))) {
        while (count <= last - first && count < capacity) {
            into[count] = static_cast<float>(values[count]) / 100.0f;
            ++count;
        }
        SafeArrayUnaccessData(levels.parray);
    }
    VariantClear(&levels);
    std::sort(into, into + count);
    return count;
}

bool setBuiltInBrightness(int percent) {
    ComPtr<IWbemServices> services;
    ComPtr<IWbemClassObject> screen, kind, shape, asked;
    if (!wmi(services) || !firstOf(services.get(), L"WmiMonitorBrightnessMethods", screen)) return false;
    const Bstr name(L"WmiMonitorBrightnessMethods"), method(L"WmiSetBrightness");
    if (FAILED(services->GetObject(name.text, 0, nullptr, kind.out(), nullptr)) || !kind
        || FAILED(kind->GetMethod(method.text, 0, shape.out(), nullptr)) || !shape
        || FAILED(shape->SpawnInstance(0, asked.out())) || !asked) return false;
    VARIANT timeout, level, path;
    VariantInit(&timeout);
    VariantInit(&level);
    VariantInit(&path);
    timeout.vt = VT_I4;
    timeout.lVal = 0;
    level.vt = VT_UI1;
    level.bVal = static_cast<BYTE>(percent);
    const bool done = SUCCEEDED(asked->Put(L"Timeout", 0, &timeout, 0)) && SUCCEEDED(asked->Put(L"Brightness", 0, &level, 0))
        && SUCCEEDED(screen->Get(L"__PATH", 0, &path, nullptr, nullptr)) && path.vt == VT_BSTR
        && SUCCEEDED(services->ExecMethod(path.bstrVal, method.text, 0, nullptr, asked.get(), nullptr, nullptr));
    VariantClear(&path);
    return done;
}

// --- Theme -------------------------------------------------------------------

constexpr const wchar_t* kTheme = L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";

bool writeLight(const wchar_t* value, DWORD light) {
    return RegSetKeyValueW(HKEY_CURRENT_USER, kTheme, value, REG_DWORD, &light, sizeof(light)) == ERROR_SUCCESS;
}

DWORD readLight(const wchar_t* value) {
    DWORD light = 1, size = sizeof(light);
    // Never written: the light theme Windows starts with.
    RegGetValueW(HKEY_CURRENT_USER, kTheme, value, RRF_RT_REG_DWORD, nullptr, &light, &size);
    return light;
}

int isDarkTheme(const wchar_t* value) {
    return readLight(value) == 0 ? 1 : 0;
}

// --- Wi-Fi -------------------------------------------------------------------

struct Wlan {
    HANDLE client = nullptr;
    PWLAN_INTERFACE_INFO_LIST adapters = nullptr;
    Wlan() {
        DWORD version = 0;
        if (WlanOpenHandle(2, nullptr, &version, &client) != ERROR_SUCCESS) client = nullptr;
        if (client && WlanEnumInterfaces(client, nullptr, &adapters) != ERROR_SUCCESS) adapters = nullptr;
    }
    Wlan(const Wlan&) = delete;
    ~Wlan() {
        if (adapters) WlanFreeMemory(adapters);
        if (client) WlanCloseHandle(client, nullptr);
    }
    DWORD count() const { return adapters ? adapters->dwNumberOfItems : 0; }

    // The radios of one adapter; false when it does not say.
    bool radios(const GUID& adapter, WLAN_RADIO_STATE& state) const {
        DWORD size = 0;
        PVOID data = nullptr;
        if (WlanQueryInterface(client, &adapter, wlan_intf_opcode_radio_state, nullptr, &size, &data, nullptr) != ERROR_SUCCESS || !data) {
            return false;
        }
        const bool whole = size >= sizeof(WLAN_RADIO_STATE);
        if (whole) state = *static_cast<WLAN_RADIO_STATE*>(data);
        WlanFreeMemory(data);
        return whole;
    }
};

} // namespace

float versailles_win_brightness(void) {
    float level = -1;
    onExternalScreen([&](HANDLE, DWORD least, DWORD now, DWORD most) {
        level = static_cast<float>(now - least) / static_cast<float>(most - least);
        return true;
    });
    if (level >= 0) return level;
    const int percent = builtInBrightness();
    return percent >= 0 ? static_cast<float>(percent) / 100.0f : -1.0f;
}

int versailles_win_brightness_levels(float* levels, int capacity) {
    int count = 0;
    const bool isExternal = onExternalScreen([&](HANDLE, DWORD least, DWORD, DWORD most) {
        const DWORD steps = most - least;
        for (DWORD step = 0; step <= steps && steps < static_cast<DWORD>(capacity); ++step) {
            levels[count++] = static_cast<float>(step) / static_cast<float>(steps);
        }
        return true;
    });
    return isExternal ? count : builtInLevels(levels, capacity);
}

int versailles_win_set_brightness(float level) {
    const float wanted = level < 0 ? 0 : level > 1 ? 1 : level;
    bool isExternal = false;
    const bool done = onExternalScreen([&](HANDLE monitor, DWORD least, DWORD, DWORD most) {
        isExternal = true;
        return SetMonitorBrightness(monitor, least + static_cast<DWORD>(wanted * static_cast<float>(most - least) + 0.5f)) != 0;
    });
    if (isExternal) return done ? 1 : 0;
    return setBuiltInBrightness(static_cast<int>(wanted * 100.0f + 0.5f)) ? 1 : 0;
}


int versailles_win_dark_mode(void) {
    const int apps = isDarkTheme(L"AppsUseLightTheme");
    // The apps one way and the taskbar the other is neither.
    return apps == isDarkTheme(L"SystemUsesLightTheme") ? apps : 2;
}

int versailles_win_set_dark_mode(int dark) {
    const DWORD light = dark ? 0 : 1;
    const DWORD appsBefore = readLight(L"AppsUseLightTheme");
    const DWORD systemBefore = readLight(L"SystemUsesLightTheme");
    const bool apps = writeLight(L"AppsUseLightTheme", light);
    const bool system = writeLight(L"SystemUsesLightTheme", light);
    // Only one of the two written: nothing changes, rather than half of it.
    if (apps && !system) writeLight(L"AppsUseLightTheme", appsBefore);
    if (system && !apps) writeLight(L"SystemUsesLightTheme", systemBefore);
    // What is open reads the theme again.
    DWORD_PTR ignored = 0;
    SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0, reinterpret_cast<LPARAM>(L"ImmersiveColorSet"),
                        SMTO_ABORTIFHUNG, 200, &ignored);
    return apps && system ? 1 : 0;
}

int versailles_win_wifi_on(void) {
    const Wlan wlan;
    int found = -1;
    for (DWORD i = 0; i < wlan.count(); ++i) {
        WLAN_RADIO_STATE state{};
        if (!wlan.radios(wlan.adapters->InterfaceInfo[i].InterfaceGuid, state)) continue;
        if (found < 0) found = 0;
        for (DWORD radio = 0; radio < state.dwNumberOfPhys; ++radio) {
            if (state.PhyRadioState[radio].dot11SoftwareRadioState == dot11_radio_state_on
                && state.PhyRadioState[radio].dot11HardwareRadioState == dot11_radio_state_on) {
                return 1;
            }
        }
    }
    return found;
}

int versailles_win_set_wifi(int on) {
    const Wlan wlan;
    bool changed = false;
    for (DWORD i = 0; i < wlan.count(); ++i) {
        const GUID& adapter = wlan.adapters->InterfaceInfo[i].InterfaceGuid;
        WLAN_RADIO_STATE state{};
        if (!wlan.radios(adapter, state)) continue;
        for (DWORD radio = 0; radio < state.dwNumberOfPhys; ++radio) {
            WLAN_PHY_RADIO_STATE wanted = state.PhyRadioState[radio];
            wanted.dot11SoftwareRadioState = on ? dot11_radio_state_on : dot11_radio_state_off;
            if (WlanSetInterface(wlan.client, &adapter, wlan_intf_opcode_radio_state, sizeof(wanted), &wanted, nullptr)
                == ERROR_SUCCESS) {
                changed = true;
            }
        }
    }
    return changed ? 1 : 0;
}

int versailles_win_show_wifi_settings(void) {
    return reinterpret_cast<INT_PTR>(ShellExecuteW(nullptr, L"open", L"ms-settings:network-wifi", nullptr, nullptr, SW_SHOWNORMAL)) > 32 ? 1 : 0;
}
