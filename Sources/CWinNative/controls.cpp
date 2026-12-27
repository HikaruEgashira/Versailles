// The light or dark theme. It asks for no administrator.

#include "versailles_win_native.h"

#include <windows.h>

namespace {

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

} // namespace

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
