// Proof only (#779), never merged: what is on the screen, and around it, while PrintWindow reads the pill black.
#include "versailles_win_native.h"

#include <windows.h>
#include <dwmapi.h>
#include <tlhelp32.h>

#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <set>
#include <string>
#include <vector>

#ifndef PW_RENDERFULLCONTENT
#define PW_RENDERFULLCONTENT 0x00000002
#endif
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

// Every line goes to stdout and, so that a killed run keeps it, to the file named by PILL779_FILE.
void say(const char* format, ...) {
    char line[2048];
    va_list args;
    va_start(args, format);
    std::vsnprintf(line, sizeof line, format, args);
    va_end(args);
    std::printf("PILL779 %s\n", line);
    std::fflush(stdout);
    if (const char* path = std::getenv("PILL779_FILE")) {
        if (FILE* file = std::fopen(path, "a")) {
            std::fprintf(file, "PILL779 %s\n", line);
            std::fclose(file);
        }
    }
}

std::string narrow(const wchar_t* text) {
    char out[512] = {};
    WideCharToMultiByte(CP_UTF8, 0, text, -1, out, sizeof out - 1, nullptr, nullptr);
    return out;
}

std::string classOf(HWND window) {
    wchar_t name[128] = {};
    GetClassNameW(window, name, 128);
    return narrow(name);
}

struct Process {
    DWORD id, parent;
    std::string name;
};

std::vector<Process> processes() {
    std::vector<Process> all;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return all;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    for (BOOL more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry))
        all.push_back({entry.th32ProcessID, entry.th32ParentProcessID, narrow(entry.szExeFile)});
    CloseHandle(snapshot);
    return all;
}

std::string nameOf(const std::vector<Process>& all, DWORD id) {
    for (const Process& one : all)
        if (one.id == id) return one.name;
    return "?";
}

int cloaked(HWND window) {
    DWORD value = 0;
    return SUCCEEDED(DwmGetWindowAttribute(window, 14 /* DWMWA_CLOAKED */, &value, sizeof value)) ? static_cast<int>(value) : -1;
}

bool hasColour(uint32_t pixel) { return (pixel & 0x00FFFFFF) != 0; }

// What the screen shows in this rectangle, as 0x??RRGGBB, top row first. Empty when Windows refuses.
std::vector<uint32_t> screenPixels(const RECT& area, DWORD* error) {
    const int width = area.right - area.left, height = area.bottom - area.top;
    std::vector<uint32_t> pixels;
    *error = 0;
    if (width <= 0 || height <= 0) return pixels;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    HDC screen = GetDC(nullptr), memory = CreateCompatibleDC(screen);
    HBITMAP bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (bitmap) {
        HGDIOBJ old = SelectObject(memory, bitmap);
        if (BitBlt(memory, 0, 0, width, height, screen, area.left, area.top, SRCCOPY | CAPTUREBLT)) {
            GdiFlush();
            const uint32_t* from = static_cast<const uint32_t*>(bits);
            pixels.assign(from, from + static_cast<size_t>(width) * height);
        } else {
            *error = GetLastError();
        }
        SelectObject(memory, old);
        DeleteObject(bitmap);
    } else {
        *error = GetLastError();
    }
    DeleteDC(memory);
    ReleaseDC(nullptr, screen);
    return pixels;
}

// The same reading the test does, with every answer Windows gives on the way.
void printWindow(const char* when, HWND window, const int32_t* xs, const int32_t* ys, int count) {
    RECT area{};
    GetWindowRect(window, &area);
    HDC screen = GetDC(nullptr), memory = CreateCompatibleDC(screen);
    HBITMAP bitmap = CreateCompatibleBitmap(screen, area.right - area.left, area.bottom - area.top);
    HGDIOBJ old = SelectObject(memory, bitmap);
    int colour = 0, invalid = 0;
    BOOL ok = FALSE;
    DWORD error = 0;
    for (int frame = 0; frame < 10; ++frame) {
        DwmFlush();
        ok = PrintWindow(window, memory, PW_RENDERFULLCONTENT);
        error = ok ? 0 : GetLastError();
        colour = invalid = 0;
        for (int i = 0; i < count; ++i) {
            const COLORREF pixel = GetPixel(memory, xs[i], ys[i]);
            if (pixel == CLR_INVALID) ++invalid;
            else if (pixel != 0) ++colour;
        }
        if (frame >= 2 && colour) break;
    }
    say("printwindow_%s ok=%d error=%lu bitmap=%d coloured=%d/%d unread=%d", when, ok ? 1 : 0, error, bitmap ? 1 : 0,
        colour, count, invalid);
    SelectObject(memory, old);
    DeleteObject(bitmap);
    DeleteDC(memory);
    ReleaseDC(nullptr, screen);
}

struct Own {
    DWORD process;
    int total = 0, visible = 0;
    std::string names;
};

BOOL CALLBACK countOwn(HWND window, LPARAM parameter) {
    Own* own = reinterpret_cast<Own*>(parameter);
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    if (process != own->process) return TRUE;
    ++own->total;
    const std::string name = classOf(window);
    const bool visible = IsWindowVisible(window) != 0;
    if (visible) ++own->visible;
    if (visible || name == "VersaillesPill") {
        char one[200];
        std::snprintf(one, sizeof one, " %s:%p:%s", name.c_str(), static_cast<void*>(window), visible ? "shown" : "hidden");
        if (own->names.size() < 1200) own->names += one;
    }
    return TRUE;
}

}  // namespace

void versailles_win_ui_pill_probe(uintptr_t handle, const int32_t* xs, const int32_t* ys, int32_t count) {
    HWND window = reinterpret_cast<HWND>(handle);
    FILETIME now{};
    GetSystemTimeAsFileTime(&now);
    const uint64_t ticks = (static_cast<uint64_t>(now.dwHighDateTime) << 32) | now.dwLowDateTime;
    say("black since1970=%.3f pid=%lu", static_cast<double>(ticks - 116444736000000000ULL) / 1e7, GetCurrentProcessId());

    RECT area{};
    GetWindowRect(window, &area);
    DWORD before = 0;
    GetWindowDisplayAffinity(window, &before);
    POINT cursor{};
    GetCursorPos(&cursor);
    say("window=%p visible=%d cloaked=%d rect=%ld,%ld %ldx%ld exstyle=0x%llx affinity=%lu dpi=%u cursor=%ld,%ld",
        static_cast<void*>(window), IsWindowVisible(window) ? 1 : 0, cloaked(window), area.left, area.top,
        area.right - area.left, area.bottom - area.top,
        static_cast<unsigned long long>(GetWindowLongPtrW(window, GWL_EXSTYLE)), before, GetDpiForWindow(window),
        cursor.x, cursor.y);

    uintptr_t drawnTo = 0;
    uint64_t presents = 0, refused = 0, age = 0;
    uint32_t firstError = 0;
    if (versailles_win_ui_pill_state(&drawnTo, &presents, &refused, &firstError, &age))
        say("app window=%p same_as_read=%d presents=%llu refused=%llu first_error=%u last_present_ms_ago=%llu",
            reinterpret_cast<void*>(drawnTo), drawnTo == handle ? 1 : 0, static_cast<unsigned long long>(presents),
            static_cast<unsigned long long>(refused), firstError, static_cast<unsigned long long>(age));
    else
        say("app engine=none");

    // The drawing handed to UpdateLayeredWindow, whole and at the points that were read.
    uint32_t* drawn = nullptr;
    int32_t width = 0, height = 0, x = 0, y = 0, ok = 0;
    uint32_t error = 0;
    std::vector<uint32_t> at(count, 0);
    if (versailles_win_ui_pill_last_present(&drawn, &width, &height, &x, &y, &ok, &error)) {
        size_t alpha = 0, colour = 0, all = static_cast<size_t>(width) * height;
        for (size_t i = 0; i < all; ++i) {
            if (drawn[i] >> 24) ++alpha;
            if (hasColour(drawn[i])) ++colour;
        }
        int coloured = 0;
        uint32_t lowest = 255, highest = 0;
        for (int i = 0; i < count; ++i) {
            const int px = xs[i] + static_cast<int>(area.left) - x, py = ys[i] + static_cast<int>(area.top) - y;
            if (px >= 0 && py >= 0 && px < width && py < height) at[i] = drawn[static_cast<size_t>(py) * width + px];
            if (hasColour(at[i])) ++coloured;
            const uint32_t a = at[i] >> 24;
            if (a < lowest) lowest = a;
            if (a > highest) highest = a;
        }
        say("drawn ok=%d error=%u %dx%d at=%d,%d frame_alpha=%zu frame_colour=%zu points_coloured=%d/%d points_alpha=%u..%u middle=0x%08x",
            ok, error, width, height, x, y, alpha, colour, coloured, count, lowest, highest, count ? at[count / 2] : 0);
        versailles_win_free(drawn);
    } else {
        say("drawn none");
    }

    // What the person sees: the screen with the pill in it, and what is behind it with the pill left out.
    const BOOL opened = SetWindowDisplayAffinity(window, WDA_NONE);
    DwmFlush();
    DwmFlush();
    printWindow("before", window, xs, ys, count);
    DWORD shownError = 0, behindError = 0;
    const std::vector<uint32_t> shown = screenPixels(area, &shownError);
    const BOOL closed = SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE);
    DwmFlush();
    DwmFlush();
    const std::vector<uint32_t> behind = screenPixels(area, &behindError);
    SetWindowDisplayAffinity(window, WDA_NONE);
    DwmFlush();
    printWindow("after", window, xs, ys, count);
    SetWindowDisplayAffinity(window, before);

    const int stride = area.right - area.left, rows = area.bottom - area.top;
    int shownColoured = 0, behindColoured = 0, asDrawn = 0, differs = 0;
    uint32_t middleShown = 0, middleBehind = 0;
    for (int i = 0; i < count; ++i) {
        if (xs[i] < 0 || ys[i] < 0 || xs[i] >= stride || ys[i] >= rows || shown.empty() || behind.empty()) continue;
        const size_t index = static_cast<size_t>(ys[i]) * stride + xs[i];
        const uint32_t with = shown[index], without = behind[index];
        if (i == count / 2) { middleShown = with; middleBehind = without; }
        if (hasColour(with)) ++shownColoured;
        if (hasColour(without)) ++behindColoured;
        if ((with & 0x00FFFFFF) != (without & 0x00FFFFFF)) ++differs;
        // Premultiplied drawing over what is behind: what the screen must show if Windows composed it.
        const uint32_t alpha = at[i] >> 24;
        bool matches = true;
        for (int shift = 0; shift < 24; shift += 8) {
            const int expected = static_cast<int>(((at[i] >> shift) & 0xFF) + ((without >> shift) & 0xFF) * (255 - alpha) / 255);
            if (std::abs(static_cast<int>((with >> shift) & 0xFF) - expected) > 12) matches = false;
        }
        if (matches) ++asDrawn;
    }
    size_t shownAll = 0, behindAll = 0;
    for (uint32_t pixel : shown) shownAll += hasColour(pixel) ? 1 : 0;
    for (uint32_t pixel : behind) behindAll += hasColour(pixel) ? 1 : 0;
    say("bitblt affinity_changed=%d,%d error=%lu,%lu read=%d,%d points_coloured=%d/%d points_as_drawn=%d/%d points_differ_from_behind=%d/%d behind_coloured=%d/%d",
        opened ? 1 : 0, closed ? 1 : 0, shownError, behindError, shown.empty() ? 0 : 1, behind.empty() ? 0 : 1,
        shownColoured, count, asDrawn, count, differs, count, behindColoured, count);
    say("bitblt whole_window_coloured=%zu/%zu behind=%zu/%zu middle=0x%06x behind_middle=0x%06x", shownAll, shown.size(),
        behindAll, behind.size(), middleShown & 0x00FFFFFF, middleBehind & 0x00FFFFFF);

    const std::vector<Process> all = processes();
    int above = 0;
    for (HWND other = GetWindow(window, GW_HWNDPREV); other && above < 10; other = GetWindow(other, GW_HWNDPREV)) {
        RECT theirs{}, common{};
        if (!IsWindowVisible(other) || !GetWindowRect(other, &theirs) || !IntersectRect(&common, &theirs, &area)) continue;
        DWORD process = 0;
        GetWindowThreadProcessId(other, &process);
        ++above;
        say("above class=%s process=%s own=%d cloaked=%d rect=%ld,%ld %ldx%ld", classOf(other).c_str(),
            nameOf(all, process).c_str(), process == GetCurrentProcessId() ? 1 : 0, cloaked(other), theirs.left,
            theirs.top, theirs.right - theirs.left, theirs.bottom - theirs.top);
    }
    say("above_overlapping=%d", above);

    Own own{GetCurrentProcessId()};
    EnumWindows(countOwn, reinterpret_cast<LPARAM>(&own));
    say("own_windows total=%d visible=%d:%s", own.total, own.visible, own.names.c_str());

    std::set<DWORD> family{GetCurrentProcessId()};
    for (bool grew = true; grew;) {
        grew = false;
        for (const Process& one : all)
            if (family.count(one.parent) && !family.count(one.id)) grew = family.insert(one.id).second;
    }
    const std::string self = nameOf(all, GetCurrentProcessId());
    std::string children;
    int same = 0;
    for (const Process& one : all) {
        if (one.name == self) ++same;
        if (one.id != GetCurrentProcessId() && family.count(one.id) && children.size() < 600) children += " " + one.name;
    }
    say("processes total=%zu test=%s same_name=%d started_by_test=%zu:%s", all.size(), self.c_str(), same,
        family.size() - 1, children.c_str());

    MEMORYSTATUSEX memory{};
    memory.dwLength = sizeof memory;
    GlobalMemoryStatusEx(&memory);
    say("resources gdi=%lu user=%lu free_memory_mb=%llu", GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS),
        GetGuiResources(GetCurrentProcess(), GR_USEROBJECTS),
        static_cast<unsigned long long>(memory.ullAvailPhys / (1024 * 1024)));

    HWND front = GetForegroundWindow();
    DWORD frontProcess = 0;
    GetWindowThreadProcessId(front, &frontProcess);
    say("foreground class=%s process=%s", front ? classOf(front).c_str() : "none", nameOf(all, frontProcess).c_str());
}
