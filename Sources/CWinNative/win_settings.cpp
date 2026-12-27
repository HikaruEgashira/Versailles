// win_settings.cpp - The Settings window: native controls that we paint, laid out from a description.
//
// Swift says what each page has, one line per item (SettingsPage.swift). This file knows those kinds of line and no
// setting. The controls are the native ones, so Tab, the arrows and screen readers work as in any Windows dialog.
// Sizes are in points of 96 per inch.

#include "win_settings.h"

#include "dobra.h"
#include "win_setup.h"
#include "win_ui.h"
#include "include/versailles_win_settings.h"
#include "utf8.h"

#include <windowsx.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <initguid.h>
#include <oleacc.h>
#include <shobjidl.h>
#include <uiautomation.h>
#include <uxtheme.h>

#include <algorithm>
#include <atomic>
#include <cwctype>
#include <sstream>
#include <utility>
#include <vector>

#pragma comment(lib, "oleacc.lib")
#pragma comment(lib, "uxtheme.lib")

namespace settings {
namespace {

using Gdiplus::Color;
using Gdiplus::Graphics;
using Gdiplus::REAL;
using Gdiplus::RectF;
using Fields = std::vector<std::wstring>;

constexpr int kWidth = 864, kHeight = 554, kMinWidth = 760, kMinHeight = 520;
constexpr int kSide = 24;      // from the window's edge to the panels
constexpr int kPad = 12;       // inside a panel, and between two controls
constexpr int kRing = 4;       // around a control, for the mark of the keyboard focus
constexpr int kChipHigh = 28, kChipCross = 27; // a word of a list; the cross at its end, with the space after it
constexpr int kBar = 14;       // where the scroll bar is, inside the window's edge
constexpr int kTabsTop = 20, kTabsHeight = 38, kPageTop = 78;
constexpr int kSwitchWide = 38, kSwitchHigh = 23;
constexpr int kFooter = 68, kFooterSide = 42, kFooterBottom = 28;
constexpr UINT kLevel = WM_APP + 1; // posted from any thread
constexpr UINT kHeld = WM_APP + 2;

// ---------------------------------------------------------------------------
// The description
// ---------------------------------------------------------------------------

// From Switch to Status, but for Option, they are beside the words of their row; from Paragraph to Found, below them.
enum class Kind {
    Subtitle, Group, Title, Detail, Progress, Level, Switch, Option, List, Text, Secret, Button, Recorder, Tab, Handle, Status, Paragraph, Preview, Search, Found, Keys, Note,
    StoryTitle, StoryBody, StoryDetail, Scene, Ring, FooterHint
};

struct SetupInfo {
    bool active = false;
    int step = 0, total = 0;
    int storyWidth = 316;
    std::wstring progressLabel;
    bool asks = false; // the story ends with what to say, large
};

struct Item {
    Kind kind;
    std::wstring id;
    std::wstring text;   // what it says, or its name for who cannot see it
    std::wstring value;  // the last one both sides know
    std::wstring detail; // the line below, or the hint of an empty field
    std::wstring look;   // button: plain, main, link, icon; handle: up, down; status: plain, ok, bad, key, accent; option: its sample; scene: calendar/calculator/completion
    std::wstring badge, word; // beside a switch, its word; an icon is the badge of its button; of the list that is searched, the "of" in "3 of 40" and what says that there is none
    std::wstring help;   // what a screen reader says after the name
    std::vector<std::pair<std::wstring, std::wstring>> choices;
    std::vector<size_t> found; // the choices that are in sight, when there is a search
    int width = 0;             // of a field; how much, of a progress; how many lines, of what is tall
    bool on = false, enabled = true;
    bool story = false, footer = false, leftSide = false;
    std::wstring mark, surface; // of a row: the drawing in its circle; a card, only a line below, bare, or the card before it goes on: joined, parted by a line, or inline
    bool lead = false;  // a switch before the words of its row
    bool shared = false; // in a card of many rows: the words under a title, and what the row has
    bool needsText = false; // a button that is off while there is nothing in the field before it
    bool centered = false; // a field with what is typed in its middle
    bool dim = false;   // the words of a field that is off
    bool inRow = false; // the state of a provider, as heavy as its name
    bool wide = false;  // the recorder that is a field, below its words, and the words under it; of a bare row, its words in the other size
    bool aside = false; // of the setup: under the story

    HWND window = nullptr;
    RECT at{}; // on the page, before it scrolls (or on main when footer)
    ULONGLONG since = 0; // when it came to where it is, with the page already in front of the person
    std::wstring opener; // the button that brought it to the page
    bool empty = true;
};

struct Page {
    std::wstring id, title;
    SetupInfo setup;
    std::vector<Item> items;
};

std::vector<Fields> linesOf(const std::string& description) {
    std::vector<Fields> lines(1, Fields(1));
    for (wchar_t c : wideFromUtf8(description)) {
        if (c == L'\n') lines.emplace_back(1);
        else if (c == L'\t') lines.back().emplace_back();
        else lines.back().back() += c;
    }
    return lines;
}

// The lines of a text, which come in one: an edit control wants them apart its own way.
std::wstring linesBack(const std::wstring& text) {
    std::wstring lines;
    for (wchar_t c : text) lines += c == L'\x1F' ? std::wstring(L"\r\n") : std::wstring(1, c);
    return lines;
}

std::wstring sentences(const std::wstring& one, const std::wstring& other) {
    return one + (one.empty() || other.empty() ? L"" : one.back() == L'.' ? L" " : L". ") + other;
}

std::vector<Page> pagesOf(const std::vector<Fields>& lines) {
    std::vector<Page> pages;
    std::wstring groupTitle, rowTitle, rowDetail;
    bool aside = false;
    for (const Fields& line : lines) {
        const auto field = [&](size_t i) { return i < line.size() ? line[i] : std::wstring(); };
        const std::wstring& kind = line[0];
        if (kind == L"setup") {
            Page page{L"setup", field(5), {true, _wtoi(field(1).c_str()), _wtoi(field(2).c_str()), (std::max)(180, _wtoi(field(4).c_str())), field(3)}, {}};
            groupTitle.clear();
            rowTitle.clear();
            rowDetail.clear();
            aside = false;
            if (!field(5).empty()) {
                Item title{Kind::StoryTitle, L"", field(5)};
                title.story = true;
                page.items.push_back(std::move(title));
            }
            if (!field(6).empty()) {
                Item body{Kind::StoryBody, L"", field(6)};
                body.story = true;
                page.items.push_back(std::move(body));
            }
            if (!field(7).empty()) {
                Item detail{Kind::StoryDetail, L"", field(7)};
                detail.story = true;
                page.items.push_back(std::move(detail));
            }
            pages.push_back(std::move(page));
            continue;
        }
        if (kind == L"page") {
            pages.push_back({field(1), field(2), {}, {}});
            aside = false;
            groupTitle.clear();
            rowTitle.clear();
            rowDetail.clear();
            if (!field(3).empty()) pages.back().items.push_back({Kind::Subtitle, L"", field(3)});
            continue;
        }
        if (pages.empty()) continue;
        std::vector<Item>& items = pages.back().items;
        if (kind == L"request") {
            pages.back().setup.asks = true;
            items.push_back({Kind::StoryDetail, L"", field(1)});
            items.back().story = true;
            continue;
        }
        const auto add = [&](Item item) { item.aside = aside && !item.footer; items.push_back(std::move(item)); };
        // The name of a field, for who cannot see the page: of its row, or else of its group.
        const std::wstring& name = !rowTitle.empty() ? rowTitle : !groupTitle.empty() ? groupTitle : rowDetail;
        if (kind == L"column") { aside = field(1) == L"left"; rowTitle.clear(); rowDetail.clear(); continue; }
        if (kind == L"row") {
            rowTitle = field(1);
            rowDetail = field(2);
            Item title{Kind::Title, L"", rowTitle};
            title.mark = field(3);
            title.surface = field(4);
            add(std::move(title));
            add({Kind::Detail, L"", rowDetail});
            continue;
        }
        if (kind == L"group") {
            groupTitle = field(1);
            rowTitle.clear();
            rowDetail.clear();
            Item title{Kind::Group, L"", groupTitle};
            title.mark = field(3);
            add(std::move(title));
            if (!field(2).empty()) { add({Kind::Note, L"", field(2)}); items.back().look = L"group"; }
            continue;
        }
        if (kind == L"tabs") {
            for (size_t i = 3; i < line.size(); i += 2) {
                Item tab{Kind::Tab, field(1), field(i + 1), field(i)};
                tab.on = tab.value == field(2);
                tab.help = rowTitle;
                add(std::move(tab));
            }
            continue;
        }
        if (kind == L"handle") { // two halves: to a screen reader, a button for each way
            for (const bool up : {true, false}) {
                Item half{Kind::Handle, field(1), field(up ? 2 : 3)};
                half.look = up ? L"up" : L"down";
                half.help = rowTitle;
                add(std::move(half));
            }
            continue;
        }
        if (kind == L"item") {
            if (!items.empty()) items.back().choices.emplace_back(field(1), field(2));
            continue;
        }
        Item item{Kind::Note, field(1)};
        if (kind == L"note") {
            item = {Kind::Note, L"", field(1)};
            const auto before = std::find_if(items.rbegin(), items.rend(), [](const Item& other) { return other.kind == Kind::Switch; });
            if (field(2) == L"switch" && before != items.rend()) {
                before->help = sentences(before->help, field(1));
                item.look = L"switch";
            } else if (items.size() > 1 && items.back().kind == Kind::Button && items[items.size() - 2].kind == Kind::Group) {
                item.look = L"group";
            }
        }
        else if (kind == L"switch") {
            item.kind = Kind::Switch;
            item.text = rowTitle.empty() ? rowDetail : rowTitle;
            item.help = rowTitle.empty() ? L"" : rowDetail;
            item.lead = field(5) == L"left";
            item.on = field(2) == L"1";
            item.enabled = field(3).empty();
            item.word = field(4);
        }
        else if (kind == L"option") {
            item.kind = Kind::Option;
            item.value = field(2);
            item.on = field(3) == L"1";
            item.text = field(4);
            item.detail = field(5);
            item.badge = field(6);
            item.help = sentences(item.badge, item.detail);
            item.look = field(7);
            item.word = field(8);
        } else if (kind == L"list" || kind == L"text") {
            item.kind = kind == L"list" ? Kind::List : Kind::Text;
            item.text = name;
            item.value = field(2);
            item.width = _wtoi(field(3).c_str());
            item.detail = field(4);
            item.help = sentences(rowDetail, item.detail);
            if (kind == L"text" && !field(5).empty()) item.text = field(5);
            item.enabled = kind != L"text" || field(6).empty();
            item.centered = kind == L"text" && !items.empty() && items.back().kind == Kind::Detail && items.size() > 1 && items[items.size() - 2].surface == L"inline";
        } else if (kind == L"secret") {
            item.kind = Kind::Secret;
            item.text = rowTitle;
            item.on = field(2) == L"1";
            item.width = 318;
            item.detail = field(3);
            item.help = sentences(rowDetail, item.detail);
        } else if (kind == L"button" || kind == L"recorder") {
            item.kind = kind == L"button" ? Kind::Button : Kind::Recorder;
            item.text = field(2);
            item.look = kind == L"button" ? field(3) : L"main";
            item.value = kind == L"button" ? L"" : field(3);
            item.enabled = kind != L"button" || field(4).empty();
            item.needsText = kind == L"button" && field(4) == L"typed";
            item.badge = field(5);
            item.on = kind == L"button" && field(6) == L"1";
            item.help = rowTitle.empty() ? rowDetail : rowTitle;
            item.wide = kind == L"recorder" && field(4) == L"wide";
        } else if (kind == L"status") {
            item = {Kind::Status, L"", field(2)};
            item.look = field(1);
        } else if (kind == L"progress") {
            item = {Kind::Progress, L""};
            item.width = _wtoi(field(1).c_str());
        } else if (kind == L"level") {
            item = {Kind::Level, L""};
        } else if (kind == L"paragraph") {
            item.kind = Kind::Paragraph;
            item.text = rowTitle;
            item.value = linesBack(field(2));
            item.width = _wtoi(field(3).c_str());
            item.detail = field(4);
            item.help = sentences(rowDetail, item.detail);
        } else if (kind == L"preview") {
            item = {Kind::Preview, L"", rowTitle, linesBack(field(1))};
            item.width = _wtoi(field(2).c_str());
            item.help = rowDetail;
        } else if (kind == L"search") { // how many there are, the field, and the list
            items.push_back({Kind::Status, L""});
            items.back().look = L"plain";
            items.push_back({Kind::Search, field(1), field(3)});
            items.back().detail = field(3);
            items.back().help = rowTitle;
            item = {Kind::Found, field(1), rowTitle, field(2)};
            item.badge = field(4);
            item.word = field(5);
            item.width = _wtoi(field(6).c_str());
        } else if (kind == L"keys") {
            item = {Kind::Keys, L""};
            for (size_t i = 1; i < line.size(); ++i) {
                item.choices.emplace_back(L"", line[i]);
                item.text += (i > 1 ? L" + " : L"") + line[i];
            }
        } else if (kind == L"ring") {
            item = {Kind::Ring, L"", field(3), field(2)};
            item.width = _wtoi(field(1).c_str());
        } else if (kind == L"scene") {
            item = {Kind::Scene, L"", field(2), field(3)};
            item.look = field(1);
        } else if (kind == L"footer_button") {
            item = {Kind::Button, field(1), field(2)};
            item.look = field(3);
            item.enabled = field(4).empty();
            item.footer = true;
            item.leftSide = field(5) == L"left";
        } else if (kind == L"footer_status") {
            item = {Kind::Status, L"", field(2)};
            item.look = field(1);
            item.footer = true;
        } else if (kind == L"footer_hint") {
            item = {Kind::FooterHint, L"", field(1)};
            item.footer = true;
            item.leftSide = true;
            for (size_t i = 2; i < line.size(); ++i) item.choices.emplace_back(L"", line[i]);
        } else continue;
        const bool explained = item.wide;
        add(std::move(item));
        if (!explained) continue;
        add({Kind::Detail, L"", field(5)});
        items.back().wide = true;
    }
    return pages;
}

// One control, in a description and in the next.
bool isSame(const Item& x, const Item& y) {
    return x.kind == y.kind && x.id == y.id && x.footer == y.footer && x.story == y.story
        && ((x.kind != Kind::Option && x.kind != Kind::Tab) || x.value == y.value) && (x.kind != Kind::Recorder || x.wide == y.wide)
        && ((x.kind != Kind::Scene && x.kind != Kind::Handle) || x.look == y.look);
}

// The same controls in the same order: only what they show can be different.
bool sameControls(const std::vector<Item>& a, const std::vector<Item>& b) { return std::equal(a.begin(), a.end(), b.begin(), b.end(), isSame); }

// ---------------------------------------------------------------------------
// The look
// ---------------------------------------------------------------------------

struct Theme {
    bool light;
    Color window, bar, tab, tabText, panel, line, hover, field, border, text, text2, accent, onAccent, chosen, key, ok, bad, off;
    Color solid, onSolid, face, soft; // the main button and a switch that is on; the other buttons; words a little softer than the title
    bool highContrast = false;
};

Theme themeNow(bool light) {
    HIGHCONTRASTW contrast{sizeof(contrast)};
    SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
    if (contrast.dwFlags & HCF_HIGHCONTRASTON) {
        const auto system = [](int index) { Color c; c.SetFromCOLORREF(GetSysColor(index)); return c; };
        const Color window = system(COLOR_WINDOW), text = system(COLOR_WINDOWTEXT);
        const Color mark = system(COLOR_HIGHLIGHT), onMark = system(COLOR_HIGHLIGHTTEXT);
        Theme t{window.GetR() + window.GetG() + window.GetB() > 382, window, window, mark, onMark, window, text, window, window, text,
                text, text, mark, onMark, window, window, text, text, system(COLOR_GRAYTEXT)};
        t.highContrast = true;
        t.solid = mark;
        t.onSolid = onMark;
        t.face = window;
        t.soft = text;
        return t;
    }
    const auto c = [](int rgb, double alpha = 1) { return dobra::rgb(rgb, alpha); };
    // What the Mac has as a share of its text color stays a share here: the same line or button is over the window and over a panel.
    if (light) {
        return {true, c(0xffffff), c(0xf4f4f4), c(0xe7e7e7), c(0x272727), c(0xf6f6f6), c(0x000000, 0.0765), c(0xefefef), c(0xf7f7f7), c(0xd6d6d6),
                c(0x272727), c(0x7c7c7c), c(0x14458c), c(0xffffff), c(0xefefef), c(0xf3f3f3), c(0x087542), c(0x91000f), c(0x9c9c9c),
                c(0x142449), c(0xffffff), c(0x000000, 0.047), c(0x4d4d4d)};
    }
    return {false, c(0x1e1e1e), c(0x2c2c2c), c(0x333333), c(0xdedede), c(0x262626), c(0xffffff, 0.0765), c(0x2c2c2c), c(0x4a4a4a), c(0x4a4a4a),
            c(0xdedede), c(0xa5a5a5), c(0xa8edff), c(0x1e1e1e), c(0x2c2c2c), c(0x292929), c(0x63e4a4), c(0xffd1cc), c(0x767676),
            c(0x142449), c(0xffffff), c(0xffffff, 0.047), c(0xd2d2d2)};
}

enum Face { Body, Strong, Small, Badge, Big, Icon, SmallIcon, Hero, StepTitle, NarrowTitle, WelcomeBody, StoryBody, Key, SmallKey, Action, Mini, Notice, Count, Heading, Faces };
constexpr struct { int size, weight; const wchar_t *name, *older; } kFaces[Faces] = {
    {14, FW_NORMAL, L"Segoe UI Variable Text", L"Segoe UI"},
    {14, FW_SEMIBOLD, L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold"},
    {12, FW_NORMAL, L"Segoe UI Variable Small", L"Segoe UI"},
    {11, FW_SEMIBOLD, L"Segoe UI Variable Small Semibold", L"Segoe UI Semibold"},
    {10, FW_NORMAL, L"Segoe UI Variable Small", L"Segoe UI"}, // Caption
    {14, FW_NORMAL, L"Segoe Fluent Icons", L"Segoe MDL2 Assets"},
    {10, FW_NORMAL, L"Segoe Fluent Icons", L"Segoe MDL2 Assets"},
    {50, FW_BOLD, L"Segoe UI Variable Display Bold", L"Segoe UI Bold"},
    {44, FW_BOLD, L"Segoe UI Variable Display Bold", L"Segoe UI Bold"},
    {37, FW_BOLD, L"Segoe UI Variable Display Bold", L"Segoe UI Bold"},
    {17, FW_NORMAL, L"Segoe UI Variable Text", L"Segoe UI"},
    {16, FW_NORMAL, L"Segoe UI Variable Text", L"Segoe UI"},
    {20, FW_SEMIBOLD, L"Segoe UI Variable Display Semibold", L"Segoe UI Semibold"},
    {16, FW_SEMIBOLD, L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold"},
    {15, FW_BOLD, L"Segoe UI Variable Text Bold", L"Segoe UI Bold"}, // light letters over dark look thinner here than on the Mac: so do the next ones
    {11, FW_BOLD, L"Segoe UI Variable Small Bold", L"Segoe UI Bold"},
    {12, FW_SEMIBOLD, L"Segoe UI Variable Small Semibold", L"Segoe UI Semibold"},
    {31, FW_SEMIBOLD, L"Segoe UI Variable Display Semibold", L"Segoe UI Semibold"},
    {14, FW_BOLD, L"Segoe UI Variable Text Bold", L"Segoe UI Bold"}, // the title of a section, a row or a card: Semibold puts a quarter less ink there than the Mac
};

// ---------------------------------------------------------------------------
// The window
// ---------------------------------------------------------------------------

// What the page draws behind a row: a card, or, where the Mac has none, only the line that ends the row.
// A capsule is behind choices side by side. In a card of many rows, each is a share of the text color over the card.
// `icon`: how far down it the drawing is, when that is not the middle.
struct Panel : RECT { bool open = false, line = false, capsule = false, shared = false; std::wstring mark; int icon = 0; };

// A row being dragged by its handle: until it ends, the page draws a picture of each row, and the controls are out of sight.
struct Drag {
    HWND grip = nullptr;  // where the mouse went down
    bool active = false, settling = false, placed = false; // let go; at its place
    int start = 0;        // where the mouse was, on the page
    size_t from = 0, to = 0;
    double at = 0;        // how far the row is from its place
    double larger = 1;    // in the hand
    std::vector<RECT> rows;
    std::vector<HBITMAP> looks;
    std::vector<double> shifts; // of the others, on the way to theirs
};

struct Window {
    HWND main = nullptr, page = nullptr, setupProgress = nullptr;
    bool setupMode = false;
    int footerHeight = 0;
    std::vector<HWND> tabs;
    std::vector<Page> pages; // as described; the one shown has the controls
    size_t shown = 0;
    std::vector<Panel> panels;
    RECT bar{}; // behind the tabs
    Drag drag;
    int scroll = 0, height = 0;
    UINT dpi = 96;
    Theme theme;
    HFONT fonts[Faces]{};
    HBRUSH fieldBrush = nullptr, keyBrush = nullptr;
    IAccPropServices* names = nullptr;
    Changed changed;
    std::string waiting; // an update that came in the middle of a click or of a choice
    HWND focused = nullptr, hovered = nullptr;
    bool ours = false;         // it is this file that changes the controls, not the person
    bool userKeyFocus = false;
    HWND tips = nullptr;       // the names of the buttons without words, for the mouse
    HWND recorder = nullptr;   // while it records
    UINT held = 0, pressed = 0; // the modifiers down now, and all since it began
    UINT physicalHeld = 0, physicalPressed = 0; // the same, with left and right apart
    bool ordinaryKeySeen = false; // a non-modifier went down: this is not a modifier-only chord

    std::vector<Item>& items() {
        static std::vector<Item> none; // before the first description
        return shown >= pages.size() ? none : pages[shown].items;
    }

    const SetupInfo& setup() const {
        static const SetupInfo none{};
        return shown >= pages.size() ? none : pages[shown].setup;
    }
};
Window* g = nullptr;
std::atomic<HWND> levels{nullptr}; // the window, for who tells the level from another thread

int s(int points) { return MulDiv(points, static_cast<int>(g->dpi), 96); }
REAL f(double points) { return static_cast<REAL>(points * g->dpi / 96); }
RECT inset(RECT r, int by) { InflateRect(&r, -by, -by); return r; }
RectF exact(const RECT& r) {
    return RectF(static_cast<REAL>(r.left), static_cast<REAL>(r.top), static_cast<REAL>(r.right - r.left), static_cast<REAL>(r.bottom - r.top));
}

void tell(const std::wstring& id, const std::wstring& value = L"") {
    if (g->changed) g->changed(utf8FromWide(id + L"\t" + value));
}

std::wstring textOf(HWND window) {
    std::wstring text(static_cast<size_t>(GetWindowTextLengthW(window)) + 1, L'\0');
    text.resize(static_cast<size_t>(GetWindowTextW(window, text.data(), static_cast<int>(text.size()))));
    return text;
}

Item* itemOf(HWND window) {
    for (Item& item : g->items()) if (window && item.window == window) return &item;
    return nullptr;
}

bool isTall(Kind kind) { return kind == Kind::Paragraph || kind == Kind::Preview; }
bool isBelow(Kind kind) { return kind >= Kind::Paragraph && kind <= Kind::Found; }
bool isField(const Item& item) { return item.kind == Kind::Text || item.kind == Kind::Secret || item.kind == Kind::Search || isTall(item.kind); }
bool isButton(const Item& item) { return item.kind == Kind::Button || item.kind == Kind::Recorder; }
bool isIcon(const Item& item) { return item.kind == Kind::Button && item.look == L"icon"; }
bool sameTabs(const Item& x, const Item& y) { return x.kind == Kind::Tab && y.kind == Kind::Tab && x.id == y.id && x.aside == y.aside; }
bool isAdd(const Item& item) { return isIcon(item) && item.badge == L"\uE710"; }
bool isMinus(const Item& item) { return isIcon(item) && item.badge == L"\uE738"; }
bool isChip(const Item& item) { return item.kind == Kind::Button && item.look == L"chip"; }
bool goesOn(const Item& row) { return row.kind == Kind::Title && (row.surface == L"joined" || row.surface == L"parted" || row.surface == L"inline"); }
// In the footer of the setup: what takes the person on, and what takes them back.
bool isPrimary(const Item& item) { return g->setupMode && item.footer && item.look == L"main" && item.id != L"welcome.close"; }
bool isBack(const Item& item) { return g->setupMode && item.footer && item.id == L"welcome.back"; }
bool onPage(const wchar_t* id) { return g->shown < g->pages.size() && g->pages[g->shown].id == id; }
// The two pages of small cards, close to each other.
bool isDense() { return onPage(L"actions") || onPage(L"confirmations"); }
bool isProviders() { return onPage(L"providers") || (g->setupMode && g->setup().step == 4); }
bool isPermissions() { return onPage(L"permissions") || (g->setupMode && g->setup().step == 2); }
bool isPrivacy() { return onPage(L"privacy"); }
// What the test by voice heard: a card that says each change (`said`), or keeps quiet while the person speaks (`heard`).
bool isSpoken(const Item& item) { return item.kind == Kind::Title && (item.surface == L"said" || item.surface == L"heard"); }
// ... and its title and the words under it, which a screen reader says when they change.
bool isSaid(const Item& item) {
    const Item& row = item.kind == Kind::Detail ? (&item)[-1] : item;
    return isSpoken(row) && row.surface == L"said";
}
// The shortcut in force has a mark too, and its words are as those of a key that is there.
bool isKept(const Item& status) { return status.look == L"key" || status.look == L"current"; }
bool isQuiet(const Item& item) { return item.kind == Kind::Button && item.look == L"quiet"; }
// The words outside the cards are the smallest of the page, but for the ones under the title of a section.
constexpr Face Caption = Big;
Face faceOfNote(const Item& note) { return note.look == L"group" ? Small : Caption; }
// Between the title of a row and the words under it.
int titleGap() { return isDense() || isPermissions() ? 0 : isProviders() ? s(1) : s(2); }
// A state with a mark before it. In Permissions the mark is at the start of the row.
bool hasMark(const Item& item) { return item.look != L"plain" && item.look != L"small" && item.look != L"accent" && !isPermissions(); }
Face faceOf(const Item& status) { return status.look == L"key" || status.inRow ? Strong : status.look == L"accent" ? Badge : status.look == L"small" ? Small : Body; }

// ---------------------------------------------------------------------------
// Drawing
// ---------------------------------------------------------------------------

SIZE measure(const std::wstring& text, Face face, int width = 0);

// The words of a state, and the room of the mark before them.
Face wordsOf(const Item& status) { return isKept(status) ? Strong : faceOf(status); }
int markRoom(const Item& status) { return status.look == L"key" ? s(24) : status.look == L"current" ? s(28) : hasMark(status) ? s(22) : 0; }
int stateHeight(const Item& status, int width) {
    const int least = status.look == L"key" ? s(19) : status.look == L"current" ? s(22) : 0;
    return (std::max)(least, static_cast<int>(measure(status.text, wordsOf(status), (std::max)(1, width - markRoom(status))).cy));
}

// The big titles of the setup have their letters closer, as on the Mac.
int trackingOf(Face face) { return face == Hero ? -s(2) : face == StepTitle || face == NarrowTitle ? -(std::max)(1, MulDiv(3, static_cast<int>(g->dpi), 192)) : 0; }

SIZE measure(const std::wstring& text, Face face, int width) {
    if (text.empty()) return {0, 0};
    HDC dc = GetDC(g->main);
    HGDIOBJ old = SelectObject(dc, g->fonts[face]);
    SetTextCharacterExtra(dc, trackingOf(face));
    RECT r{0, 0, width, 0};
    DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r,
              DT_CALCRECT | DT_NOPREFIX | (width ? DT_WORDBREAK | DT_EDITCONTROL : DT_SINGLELINE));
    SetTextCharacterExtra(dc, 0);
    SelectObject(dc, old);
    ReleaseDC(g->main, dc);
    return {r.right, r.bottom};
}

void write(HDC dc, const std::wstring& text, RECT r, Face face, const Color& color, UINT how = DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS) {
    HGDIOBJ old = SelectObject(dc, g->fonts[face]);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color.ToCOLORREF());
    SetTextCharacterExtra(dc, trackingOf(face));
    DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r, how | DT_NOPREFIX);
    SetTextCharacterExtra(dc, 0);
    SelectObject(dc, old);
}
constexpr UINT kWrapped = DT_WORDBREAK | DT_EDITCONTROL, kCentered = DT_SINGLELINE | DT_VCENTER | DT_CENTER | DT_END_ELLIPSIS;

void box(Graphics& canvas, const RECT& r, double radius, const Color& fill, const Color& border = Color(0, 0, 0, 0), double thick = 1) {
    const REAL pen = border.GetA() ? std::max<REAL>(1, f(thick)) : 0;
    RectF area = exact(r);
    area.Inflate(-pen / 2, -pen / 2);
    Gdiplus::GraphicsPath path;
    dobra::roundRect(path, area, f(radius));
    Gdiplus::SolidBrush brush(fill);
    canvas.FillPath(&brush, &path);
    if (!pen) return;
    Gdiplus::Pen edge(border, pen);
    canvas.DrawPath(&edge, &path);
}

// The glass of the buttons, as the Mac lights it: a share of white or black, with a little more light at the ends of its edge in the dark.
void glass(Graphics& canvas, const RECT& r, double radius, double strength = 1) {
    const bool light = g->theme.light;
    const auto share = [&](double part) { return dobra::rgb(light ? 0x000000 : 0xffffff, part * strength); };
    RectF area = exact(r), around = area;
    around.Inflate(0, 1);
    Gdiplus::GraphicsPath path;
    dobra::roundRect(path, area, f(radius));
    Gdiplus::LinearGradientBrush fill(around, Color(), Color(), Gdiplus::LinearGradientModeVertical);
    dobra::setStops(fill, light ? std::vector<dobra::Stop>{{0, share(0.03)}, {0.45f, share(0.045)}, {1, share(0.036)}}
                                : std::vector<dobra::Stop>{{0, share(0.225)}, {0.15f, share(0.2)}, {0.85f, share(0.2)}, {1, share(0.22)}});
    canvas.FillPath(&fill, &path);
    const REAL thick = std::max<REAL>(1, f(1));
    area.Inflate(-thick / 2, -thick / 2);
    dobra::roundRect(path, area, f(radius));
    Gdiplus::LinearGradientBrush rim(around, Color(), Color(), Gdiplus::LinearGradientModeVertical);
    dobra::setStops(rim, light ? dobra::evenly({share(0.045), share(0.075), share(0.045)}) : dobra::evenly({share(0.18), share(0.08), share(0.18)}));
    Gdiplus::Pen edge(&rim, thick);
    canvas.DrawPath(&edge, &path);
}

void smooth(Graphics& canvas) {
    canvas.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    canvas.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
}

// The system draws its scroll bar in colors that are not ours, so the page has it just past the window's edge, where it
// still answers to the mouse, to touch and to programs. This is its thumb, as we draw it inside the window.
RECT thumbOf(HWND page) {
    SCROLLBARINFO bar{sizeof(bar)};
    RECT c;
    GetClientRect(page, &c);
    if (g->height <= c.bottom || !GetScrollBarInfo(page, OBJID_VSCROLL, &bar)) return {};
    return {c.right - s(8), bar.xyThumbTop, c.right - s(4), bar.xyThumbBottom};
}

// The four folds of light of the Mac's setup, from one side of the window to the other. `left`, `top`: of what is drawn, in the window.
void drawBackdrop(Graphics& canvas, int left, int top) {
    const Theme& t = g->theme;
    if (!g->setupMode || t.highContrast) { canvas.Clear(t.window); return; }
    RECT c;
    GetClientRect(g->main, &c);
    const REAL x = static_cast<REAL>(-left), wide = static_cast<REAL>((std::max)(1L, c.right)), high = static_cast<REAL>((std::max)(1L, c.bottom));
    canvas.Clear(dobra::rgb(t.light ? 0xf7fcff : 0x192226));
    Gdiplus::LinearGradientBrush light(Gdiplus::PointF(x, 0), Gdiplus::PointF(x + wide, 0), Color(), Color());
    dobra::setStops(light, {{0, dobra::rgb(0x599298, 0.09)}, {0.4999f, dobra::rgb(0x599298, 0)}, {0.5001f, dobra::rgb(0xffffff, 0)}, {1, dobra::rgb(0xffffff, 0.065)}});
    for (int i = 0; i < 4; ++i) {
        const REAL y = high * (0.24f + 0.25f * i) - top, bottom = high - top;
        Gdiplus::GraphicsPath fold;
        fold.AddBezier(x, y, x + wide * 0.48f, y + high * 0.45f, x + wide * 0.62f, y - high * 0.56f, x + wide, y - high * 0.3f);
        fold.AddLine(x + wide, bottom, x, bottom);
        fold.CloseFigure();
        canvas.FillPath(&light, &fold);
    }
}

// The shadow of the button that goes on, in the color of what is chosen. It goes past the control, so what is behind it draws it.
void drawFoot(Graphics& canvas, int left, int top) {
    if (g->theme.highContrast) return;
    for (const Item& item : g->items()) {
        if (!isPrimary(item) || !item.enabled) continue;
        RectF face = exact(inset(item.at, s(kRing)));
        face.Offset(static_cast<REAL>(-left), static_cast<REAL>(-top));
        dobra::shadow(canvas, face, face.Height / 2, f(7), f(4), g->theme.light ? 0x14458c : 0xa8edff, 0.28);
    }
}

// The voice as the Mac draws it (MareWave), still, and wider with the level.
void drawWave(Graphics& canvas, const RECT& r, double level) {
    const Theme& t = g->theme;
    const RectF area = exact(r);
    if (area.Width < 1 || area.Height < 1) return;
    Gdiplus::LinearGradientBrush ink(area, t.accent, t.accent, Gdiplus::LinearGradientModeHorizontal);
    if (!t.highContrast) dobra::setStops(ink, dobra::evenly({dobra::rgb(0x65f3ff, 0.35), t.accent, dobra::rgb(0xebc993), dobra::rgb(0x747882), dobra::rgb(0xa9edff)}));
    Gdiplus::Pen pen(&ink, f(0.78));
    for (int j = 0; j < 38; ++j) {
        const double k = j / 38.0;
        Gdiplus::PointF line[63];
        for (int i = 0; i < 63; ++i) {
            const double u = i / 62.0, envelope = std::pow((std::max)(0.0, std::sin(u * 3.14159265)), 1.6);
            const double waves = 0.74 * std::sin(16 * u + k * 2.6) + 0.5 * std::cos(25 * u + k * 2);
            line[i] = {area.X + area.Width * static_cast<REAL>(u),
                       area.Y + area.Height * static_cast<REAL>(0.5 + envelope * ((0.11 + 0.22 * level) * waves + (k - 0.5) * 0.33))};
        }
        canvas.DrawLines(&pen, line, 63);
    }
}

// Our own drawings in the dark disc of the Mac, as wide and as thick as the ones it has there.
enum class Glyph { Left, Right, Check, Alert, Add, Key, Keyboard, Paste, Front, Back, Cloud, Words, Voice, Tick };
// `heads`: beside the title of a section, where the Mac has no ring and draws in its bright color, thicker. Its key has none either.
// `larger`: the keyboard of the field that takes a new shortcut goes past its disc, which cuts it.
void drawDisc(Graphics& canvas, const RECT& r, Glyph glyph, double strength = 1, bool heads = false, double larger = 1) {
    const Theme& t = g->theme;
    const RectF whole = exact(r);
    const REAL u = whole.Width / 28;
    const bool ringed = !heads || t.highContrast;
    const REAL thick = f(1);
    RectF ring = whole;
    if (ringed) ring.Inflate(-thick / 2, -thick / 2);
    Gdiplus::SolidBrush fill(t.highContrast ? t.window : dobra::rgb(0x060b1c, strength));
    canvas.FillEllipse(&fill, ring);
    Gdiplus::LinearGradientBrush prism(whole, Color(), Color(), Gdiplus::LinearGradientModeForwardDiagonal);
    dobra::setStops(prism, dobra::prism(strength));
    Gdiplus::SolidBrush plain(t.text);
    Gdiplus::Pen edge(t.highContrast ? static_cast<Gdiplus::Brush*>(&plain) : &prism, thick);
    if (ringed) canvas.DrawEllipse(&edge, ring);

    const Color ink = t.highContrast ? t.text : dobra::rgb(heads ? 0x65f3ff : 0xc9ecf8, strength), wash = t.highContrast ? t.window : dobra::rgb(0xc9ecf8, 0.28 * strength);
    Gdiplus::Pen pen(ink, u * (heads ? 2.1f : 1.4f));
    pen.SetStartCap(Gdiplus::LineCapRound);
    pen.SetEndCap(Gdiplus::LineCapRound);
    pen.SetLineJoin(Gdiplus::LineJoinRound);
    Gdiplus::SolidBrush full(ink), soft(wash);
    const auto x = [&](double v) { return whole.X + u * static_cast<REAL>(v); };
    const auto y = [&](double v) { return whole.Y + u * static_cast<REAL>(v); };
    const auto line = [&](double ax, double ay, double bx, double by) { canvas.DrawLine(&pen, x(ax), y(ay), x(bx), y(by)); };
    // The ones that say what each choice does go from white to the color of what acts, from top to bottom.
    const bool paints = glyph == Glyph::Keyboard || glyph == Glyph::Paste || glyph == Glyph::Front || glyph == Glyph::Back;
    const auto tone = [&](double top, double bottom, double much) {
        return Gdiplus::LinearGradientBrush(Gdiplus::PointF(0, y(top) - 1), Gdiplus::PointF(0, y(bottom) + 1),
                                            t.highContrast ? ink : dobra::rgb(0xffffff, much * strength), t.highContrast ? ink : dobra::rgb(0xa9edff, much * strength));
    };
    if (paints) pen.SetWidth(u * 1.3f);
    switch (glyph) {
    case Glyph::Left: case Glyph::Right: {
        pen.SetWidth(u * 2.2f);
        const double tip = glyph == Glyph::Left ? 4.5 : 23.5, back = glyph == Glyph::Left ? 7 : -7;
        line(28 - tip, 14, tip, 14); line(tip, 14, tip + back, 7); line(tip, 14, tip + back, 21);
        return;
    }
    case Glyph::Check: case Glyph::Alert:
        canvas.FillEllipse(&soft, x(5), y(5), u * 18, u * 18);
        if (glyph == Glyph::Check) { line(10.4, 14.4, 12.8, 17); line(12.8, 17, 17.6, 10.8); }
        else { line(14, 9.4, 14, 15); canvas.FillEllipse(&full, x(13), y(17), u * 2, u * 2); }
        return;
    case Glyph::Tick: { // full, with the disc through it
        canvas.FillEllipse(&full, x(5), y(5), u * 18, u * 18);
        Gdiplus::Pen hole(t.highContrast ? t.window : dobra::rgb(0x060b1c, strength), u * 2.3f);
        hole.SetStartCap(Gdiplus::LineCapRound);
        hole.SetEndCap(Gdiplus::LineCapRound);
        hole.SetLineJoin(Gdiplus::LineJoinRound);
        const Gdiplus::PointF tick[] = {{x(10.2), y(14.4)}, {x(12.8), y(17.1)}, {x(17.8), y(10.8)}};
        canvas.DrawLines(&hole, tick, 3);
        return;
    }
    case Glyph::Add:
        pen.SetWidth(u * 2.5f);
        line(14, 6.8, 14, 21.2); line(6.8, 14, 21.2, 14);
        return;
    case Glyph::Key: { // solid: at this size an outline is a thread
        const Gdiplus::SolidBrush hole(t.highContrast ? t.window : dobra::rgb(0x060b1c, strength));
        canvas.FillEllipse(&full, x(8), y(2.6), u * 12, u * 12);
        canvas.FillEllipse(&hole, x(12.4), y(5.2), u * 3.2f, u * 3.2f);
        pen.SetWidth(u * 4);
        line(14, 13, 14, 23.2);
        pen.SetWidth(u * 2.6f);
        line(14, 18.2, 17.6, 18.2); line(14, 22.6, 16.8, 22.6);
        return;
    }
    case Glyph::Keyboard: {
        const Gdiplus::GraphicsState saved = canvas.Save();
        if (larger > 1) {
            Gdiplus::GraphicsPath disc;
            disc.AddEllipse(ring);
            canvas.SetClip(&disc, Gdiplus::CombineModeIntersect);
            canvas.TranslateTransform(x(14), y(14.2));
            canvas.ScaleTransform(static_cast<REAL>(larger), static_cast<REAL>(larger));
            canvas.TranslateTransform(-x(14), -y(14.2));
        }
        const auto paint = tone(9, 19.4, 1);
        pen.SetBrush(&paint);
        Gdiplus::GraphicsPath frame;
        dobra::roundRect(frame, RectF(x(6.65), y(9.7), u * 14.7f, u * 9.1f), u * 1.5f);
        canvas.DrawPath(&pen, &frame);
        const auto key = [&](double at, double row, double wide) { canvas.FillRectangle(&paint, x(at), y(row), u * static_cast<REAL>(wide), u * 1.25f); };
        for (int i = 0; i < 6; ++i) { key(8.45 + i * 1.97, 11.75, 1.25); key(8.45 + i * 1.97, 13.65, 1.25); }
        key(8.45, 15.7, 1.25); key(10.4, 15.7, 7.2); key(18.3, 15.7, 1.25);
        canvas.Restore(saved);
        if (larger > 1 && ringed) canvas.DrawEllipse(&edge, ring);
        return;
    }
    case Glyph::Cloud: {
        Gdiplus::GraphicsPath path;
        path.AddArc(x(7), y(12.4), u * 6.6f, u * 6.6f, 90, 150);
        path.AddArc(x(10), y(8), u * 7.6f, u * 7.6f, 190, 130);
        path.AddArc(x(14.8), y(11.6), u * 7.4f, u * 7.4f, 280, 170);
        path.CloseFigure();
        canvas.FillPath(&soft, &path);
        canvas.DrawPath(&pen, &path);
        return;
    }
    case Glyph::Words: // a letter and the cursor after it
        line(6.8, 19, 10.6, 9.2); line(10.6, 9.2, 14.4, 19); line(8.4, 15.9, 12.8, 15.9);
        pen.SetWidth(u * 1.4f);
        line(19.4, 7.4, 19.4, 21); line(17.6, 6.9, 21.2, 6.9); line(17.6, 21.5, 21.2, 21.5);
        return;
    case Glyph::Voice: {
        const double tall[] = {3, 7, 11, 5.5, 9, 3.6}, more = heads ? 1.25 : 1;
        if (heads) pen.SetWidth(u * 1.8f);
        for (int i = 0; i < 6; ++i) line(7.2 + i * 2.7, 14 - tall[i] * more / 2, 7.2 + i * 2.7, 14 + tall[i] * more / 2);
        return;
    }
    case Glyph::Paste: { // a page with a folded corner, over the one it comes from
        Gdiplus::GraphicsPath page, behind;
        page.AddArc(x(7.6), y(9.7), u * 3, u * 3, 180, 90);
        page.AddLine(x(12.8), y(9.7), x(17.4), y(14.3));
        page.AddArc(x(14.4), y(19.2), u * 3, u * 3, 0, 90);
        page.AddArc(x(7.6), y(19.2), u * 3, u * 3, 90, 90);
        page.CloseFigure();
        const Gdiplus::GraphicsState saved = canvas.Save();
        canvas.SetClip(&page, Gdiplus::CombineModeExclude);
        dobra::roundRect(behind, RectF(x(10.6), y(6.4), u * 10, u * 12.7f), u * 1.8f);
        const auto pale = tone(6.4, 19.1, 0.5), paint = tone(9.6, 22.2, 1);
        canvas.FillPath(&pale, &behind);
        canvas.Restore(saved);
        Gdiplus::Pen slot(t.highContrast ? t.window : dobra::rgb(0x060b1c, strength), u * 1.1f);
        slot.SetStartCap(Gdiplus::LineCapRound);
        slot.SetEndCap(Gdiplus::LineCapRound);
        canvas.DrawLine(&slot, x(14.3), y(8.3), x(17), y(8.3));
        pen.SetBrush(&paint);
        canvas.DrawPath(&pen, &page);
        const Gdiplus::PointF fold[] = {{x(12.7), y(9.8)}, {x(12.7), y(14.4)}, {x(17.3), y(14.4)}};
        canvas.DrawLines(&pen, fold, 3);
        return;
    }
    case Glyph::Front: { // the frame is paler than the marks in it
        const auto pale = tone(8.1, 20, 0.5), paint = tone(8.1, 20, 1);
        pen.SetBrush(&pale);
        Gdiplus::GraphicsPath frame;
        dobra::roundRect(frame, RectF(x(7.2), y(8.8), u * 13.7f, u * 10.6f), u * 1.7f);
        canvas.DrawPath(&pen, &frame);
        for (const double at : {9.5, 11.4, 13.3}) canvas.FillEllipse(&paint, x(at - 0.65), y(10.4), u * 1.3f, u * 1.3f);
        return;
    }
    case Glyph::Back: {
        const auto paint = tone(6.5, 20.9, 1);
        pen.SetBrush(&paint);
        const Gdiplus::PointF far_[] = {{x(11.1), y(6.5)}, {x(17.5), y(6.5)}, {x(18.4), y(7.5)}, {x(10.2), y(7.5)}};
        const Gdiplus::PointF near_[] = {{x(9.9), y(8.3)}, {x(18.7), y(8.3)}, {x(19.7), y(9.4)}, {x(8.9), y(9.4)}};
        canvas.FillPolygon(&paint, far_, 4);
        canvas.FillPolygon(&paint, near_, 4);
        Gdiplus::GraphicsPath frame;
        dobra::roundRect(frame, RectF(x(8.1), y(10.9), u * 12.1f, u * 9.3f), u * 1.7f);
        canvas.DrawPath(&pen, &frame);
        return;
    }
    }
}

Glyph glyphOf(const std::wstring& mark) {
    return mark == L"check" ? Glyph::Check : mark == L"cloud" ? Glyph::Cloud : mark == L"words" ? Glyph::Words : mark == L"voice" ? Glyph::Voice : Glyph::Alert;
}

// The card of an option that is chosen, or of a kind of action that is asked about.
bool isChosen(const RECT& panel) {
    for (const Item& item : g->items()) {
        if (!item.on || item.at.top < panel.top || item.at.bottom > panel.bottom || item.at.left < panel.left || item.at.right > panel.right) continue;
        if (item.kind == Kind::Option || (item.kind == Kind::Switch && !item.word.empty())) return true;
    }
    return false;
}

void drawDrag(HDC dc, int left, int top);
// The setup has two columns, side by side: the height alone does not say it. A control at the end of a row goes out of it with its focus mark.
bool isWithin(const RECT& r, const RECT& first, const RECT& last) {
    return r.top >= first.top && r.bottom <= last.bottom && r.left >= first.left - s(kRing) && r.right <= first.right + s(kRing);
}
// Where the rows are that a handle puts in order, while one of them is dragged.
bool isDragged(const RECT& r) { return g->drag.active && isWithin(r, g->drag.rows.front(), g->drag.rows.back()); }

// What is behind the controls of the page, from the point `left`, `top` of it.
void drawPage(HDC dc, int left, int top) {
    const Theme& t = g->theme;
    Graphics canvas(dc);
    smooth(canvas);
    drawBackdrop(canvas, left, top - g->scroll + s(settings_setup::kSetupHeader));
    canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
    RECT seen; // each control draws what is behind it: only the panel it is in
    GetClipBox(dc, &seen);
    OffsetRect(&seen, left, top);
    for (const Panel& panel : g->panels) {
        if (RECT both; !IntersectRect(&both, &panel, &seen) || isDragged(panel)) continue;
        if (panel.capsule) {
            box(canvas, panel, kTabsHeight / 2.0, (g->setupMode || panel.shared) && !t.highContrast ? dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.05) : t.bar,
                t.highContrast ? t.border : Color(0, 0, 0, 0));
            continue;
        }
        const auto drawMark = [&] {
            if (panel.mark.empty()) return;
            const int wide = s(panel.icon ? 26 : 29), x = panel.left + (panel.open ? 0 : s(kPad)), y = panel.icon ? panel.top + panel.icon : (panel.top + panel.bottom - wide) / 2;
            if (panel.mark != L"microphone") return drawDisc(canvas, {x, y, x + wide, y + wide}, glyphOf(panel.mark));
            Gdiplus::SolidBrush dark(t.highContrast ? t.window : dobra::rgb(0x060b1c));
            canvas.FillEllipse(&dark, x, y, wide, wide);
            dobra::microphoneMark(canvas, x + f(3), y + f(3), wide - 2 * f(3));
        };
        if (panel.open) {
            Gdiplus::SolidBrush rule(panel.shared && !t.highContrast ? dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.1) : t.line);
            if (panel.line) canvas.FillRectangle(&rule, exact({panel.left, panel.bottom - (std::max)(1, s(1)), panel.right, panel.bottom}));
            drawMark();
            continue;
        }
        const bool chosen = isChosen(panel);
        Color fill = chosen ? t.chosen : t.panel;
        if (g->setupMode && !t.highContrast) fill = dobra::rgb(t.light ? 0x000000 : 0xffffff, chosen ? 0.063 : 0.04); // the light of the window goes through it
        box(canvas, panel, isDense() || isPrivacy() ? 12 : 14, fill, chosen ? t.accent : isPrivacy() && !t.highContrast ? Color(0, 0, 0, 0) : t.line, chosen ? 2 : 1);
        drawMark();
    }
    const HWND focus = GetFocus();
    for (const Item& item : g->items()) {
        RECT around = item.at, both;
        InflateRect(&around, 0, s(6));
        if (!IntersectRect(&both, &around, &seen)) continue;
        if (isField(item) || item.kind == Kind::Found) {
            const bool typing = focus && item.window == focus;
            box(canvas, item.at, 12, item.kind == Kind::Preview ? t.key : t.field,
                typing ? t.accent : t.highContrast ? t.border : dobra::rgb(t.light ? 0x000000 : 0xffffff, t.light ? 0.08 : 0.2), typing ? 2 : t.light ? 1.5 : 1);
        } else if (item.kind == Kind::Level && g->setupMode) {
            drawWave(canvas, item.at, item.width / 100.0);
        } else if (item.kind == Kind::Progress || item.kind == Kind::Level) {
            box(canvas, item.at, 2, t.highContrast ? t.off : t.border);
            RECT done = item.at;
            done.right = done.left + MulDiv(done.right - done.left, (std::min)(100, (std::max)(0, item.width)), 100);
            if (done.right - done.left >= s(4)) box(canvas, done, 2, t.accent);
        }
    }
    const RECT thumb = thumbOf(g->page);
    canvas.ResetTransform();
    if (!left && thumb.bottom > thumb.top) box(canvas, thumb, 2, t.border);
    if (!g->drag.active) return;
    canvas.Flush(Gdiplus::FlushIntentionSync);
    drawDrag(dc, left, top);
}

// The window behind the tabs, or the setup header and footer.
void drawBar(HDC dc, int left, int top) {
    Graphics canvas(dc);
    smooth(canvas);
    RECT c;
    GetClientRect(g->main, &c);
    if (g->setupMode) {
        drawBackdrop(canvas, left, top);
        drawFoot(canvas, left, top);
        canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
        settings_setup::drawHeader(canvas, g->theme.text, g->dpi, (c.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff);
        return;
    }
    canvas.Clear(g->theme.window);
    canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
    box(canvas, g->bar, kTabsHeight / 2.0, g->theme.bar, g->theme.highContrast ? g->theme.border : Color(0, 0, 0, 0));
}

// The mark of the keyboard focus, which Windows only asks for when the person uses the keyboard.
void drawFocus(HWND window, Graphics& canvas, const RECT& r, double radius) {
    if (GetFocus() != window || SendMessageW(window, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS) return;
    box(canvas, r, radius, Color(0, 0, 0, 0), g->theme.accent, 2);
}

// One of the choices of a capsule.
void drawChoice(HWND window, HDC dc, const RECT& r, bool here) {
    const Theme& t = g->theme;
    {
        Graphics canvas(dc);
        smooth(canvas);
        if (here && !t.highContrast) glass(canvas, r, r.bottom / 2.0 * 96 / g->dpi);
        else if (here) box(canvas, r, r.bottom / 2.0 * 96 / g->dpi, t.tab, t.line);
        else if (g->hovered == window) box(canvas, r, r.bottom / 2.0 * 96 / g->dpi, t.face);
        drawFocus(window, canvas, r, r.bottom / 2.0 * 96 / g->dpi);
    }
    write(dc, textOf(window), r, Strong, here ? t.tabText : t.text, kCentered);
}

void drawTab(HWND window, HDC dc, const RECT& r) {
    RECT place;
    GetWindowRect(window, &place);
    MapWindowPoints(nullptr, g->main, reinterpret_cast<POINT*>(&place), 2);
    drawBar(dc, place.left, place.top);
    drawChoice(window, dc, r, g->shown < g->tabs.size() && g->tabs[g->shown] == window);
}

// The bar with each theme over a small wallpaper, beside its option (PillThemePreview): 146 by 48, and the bar 126 by 32.
void drawSample(HDC dc, const Item& item, const RECT& r) {
    const auto c = [](int rgb, double alpha = 1) { return dobra::rgb(rgb, alpha); };
    const bool day = g->theme.light, glass = item.look == L"both", light = glass ? day : item.look == L"light";
    const int ink = light ? 0x101b30 : 0xffffff;
    RECT word;
    {
        Graphics canvas(dc);
        smooth(canvas);
        const RectF wall = exact(r);
        Gdiplus::GraphicsPath shape;
        dobra::roundRect(shape, wall, f(10));
        Gdiplus::LinearGradientBrush paper(Gdiplus::PointF(wall.X, wall.Y), Gdiplus::PointF(wall.GetRight(), wall.GetBottom()), c(0), c(0));
        dobra::setStops(paper, day ? dobra::evenly({c(0x8ec5ff), c(0xc2d8ff), c(0xb7a8ff)}) : dobra::evenly({c(0x162954), c(0x2c4b85), c(0x452c6b)}));
        canvas.FillPath(&paper, &shape);
        const REAL x = wall.X + wall.Width / 2, y = wall.Y + wall.Height / 2;
        const auto disc = [&](double ax, double ay, double wide, const Color& color) { // out of focus by 6 points, as on the Mac
            const double radius = wide / 2, end = radius + 15;
            const RectF box(x + f(ax - end), y + f(ay - end), f(2 * end), f(2 * end));
            Gdiplus::GraphicsPath round;
            round.AddEllipse(box);
            Gdiplus::PathGradientBrush brush(&round);
            constexpr int kStops = 16;
            Color colors[kStops + 1];
            REAL places[kStops + 1];
            for (int i = 0; i <= kStops; ++i) {
                places[i] = static_cast<REAL>(i) / kStops;
                const double part = i ? std::erfc((end * (1 - places[i]) - radius) / (6 * std::sqrt(2.0))) / 2 : 0;
                colors[i] = Color(static_cast<BYTE>(std::lround(color.GetA() * part)), color.GetR(), color.GetG(), color.GetB());
            }
            brush.SetInterpolationColors(colors, places, kStops + 1);
            canvas.FillEllipse(&brush, box);
        };
        disc(-36, -6, 48, c(day ? 0x38bdf8 : 0x3b82f6, 0.45)); // they go a little over the edge of the wallpaper
        disc(34, 10, 44, c(day ? 0x6366f1 : 0xa855f7, 0.38));

        const RectF pill(x - f(63), y - f(16), f(126), f(32));
        dobra::shadow(canvas, pill, f(16), f(4), f(2), light ? 0x0c1a36 : 0x03153d, 0.22);
        dobra::roundRect(shape, pill, f(16));
        Gdiplus::LinearGradientBrush face(pill, light ? c(glass ? 0xffffff : day ? 0xe5eaf2 : 0xd9dee7, glass ? 0.62 : 1) : c(glass ? 0x3c414b : 0x2b4a80, glass ? 0.72 : 1),
                                          light ? c(glass ? 0xffffff : day ? 0xdbe2ec : 0xced4e1, glass ? 0.38 : 1) : c(glass ? 0x242a4a : 0x0c1226, glass ? 0.72 : 1),
                                          light ? Gdiplus::LinearGradientModeVertical : Gdiplus::LinearGradientModeHorizontal);
        canvas.FillPath(&face, &shape);
        RectF rim = pill;
        rim.Inflate(-0.5f, -0.5f);
        dobra::roundRect(shape, rim, f(16));
        Gdiplus::LinearGradientBrush shine(pill, c(0), c(0), Gdiplus::LinearGradientModeVertical); // more of it at the top than at the bottom
        dobra::setStops(shine, glass ? dobra::evenly({c(0xffffff, light ? 0.8 : 0.6), c(0xffffff, light ? 0.8 : 0.45)})
                                     : light ? dobra::evenly({c(0xfcfcfd), c(0xb0b9ca)}) : dobra::evenly({c(0xaeb6c8), c(0x5b78a0), c(0x78a5c0)}));
        Gdiplus::Pen edge(&shine, std::max<REAL>(1, f(1)));
        canvas.DrawPath(&edge, &shape);
        dobra::ribbon(canvas, pill.X + f(8), y - f(10), f(20));
        const REAL stop = pill.GetRight() - f(28);
        Gdiplus::SolidBrush round(light ? c(0x101b30, 0.10) : c(0xffffff, 0.17)), square(c(ink));
        canvas.FillEllipse(&round, stop, y - f(10), f(20), f(20));
        Gdiplus::GraphicsPath mark;
        dobra::roundRect(mark, RectF(stop + f(7), y - f(3), f(6), f(6)), f(1.5));
        canvas.FillPath(&square, &mark);
        word = {static_cast<LONG>(pill.X + f(34)), r.top, static_cast<LONG>(stop), r.bottom};
    }
    write(dc, item.word, word, Mini, c(ink));
}

Face storyTitleFace() {
    RECT c;
    GetClientRect(g->main, &c);
    const bool wide = (c.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff;
    return !wide || g->setup().storyWidth < 260 ? NarrowTitle : g->setup().step == 1 ? Hero : StepTitle;
}

Face storyFace(const Item& item) {
    return item.kind == Kind::StoryTitle ? storyTitleFace() : item.kind == Kind::StoryDetail ? Small
        : g->setup().asks ? Key : g->setup().step == 1 ? WelcomeBody : StoryBody;
}

// The lines of a big title. The system would have them farther from each other than the Mac does, and would break them too early: it
// measures letters set closer together as if they were not. A hard space keeps its two words together.
std::vector<std::wstring> titleLines(const std::wstring& text, Face face, int width) {
    HDC dc = GetDC(g->main);
    HGDIOBJ old = SelectObject(dc, g->fonts[face]);
    const auto fits = [&](const std::wstring& line) {
        SIZE size{};
        GetTextExtentPoint32W(dc, line.c_str(), static_cast<int>(line.size()), &size);
        return size.cx + trackingOf(face) * static_cast<int>(line.size()) <= width;
    };
    std::vector<std::wstring> lines{L""};
    std::wistringstream words(text);
    for (std::wstring word; std::getline(words, word, L' ');) {
        const std::wstring longer = lines.back().empty() ? word : lines.back() + L" " + word;
        if (lines.back().empty() || fits(longer)) lines.back() = longer;
        else lines.push_back(word);
    }
    SelectObject(dc, old);
    ReleaseDC(g->main, dc);
    return lines;
}
int titlePitch(Face face) { return MulDiv(measure(L"A", face).cy, 88, 100); }
// From one line of the story to the next: Segoe UI has its own farther apart than the letters of the Mac.
int storyPitch(Face face) { return face == WelcomeBody ? s(24) : face == StoryBody ? s(23) : face == Small ? s(15) : titlePitch(face); }

// What to say, in the story of the test by voice.
constexpr int kRequestHigh = 32;
void drawRequest(HDC dc, const std::wstring& text, RECT r) {
    const Gdiplus::FontFamily there(kFaces[Key].name);
    const HFONT font = CreateFontW(-s(28), 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                   DEFAULT_PITCH, there.IsAvailable() ? kFaces[Key].name : kFaces[Key].older);
    const HGDIOBJ old = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, g->theme.accent.ToCOLORREF());
    SetTextCharacterExtra(dc, -s(1));
    DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r, DT_SINGLELINE | DT_VCENTER | DT_NOCLIP | DT_NOPREFIX);
    SetTextCharacterExtra(dc, 0);
    SelectObject(dc, old);
    DeleteObject(font);
}

// The button that goes on, at the end of the setup's footer: a dark capsule with an arrow.
void drawPrimary(Graphics& canvas, const RECT& r, double strength, double lit) {
    const Theme& t = g->theme;
    const double radius = (r.bottom - r.top) / 2.0 * 96 / g->dpi;
    if (t.highContrast) {
        box(canvas, r, radius, strength < 1 ? t.window : t.solid, strength < 1 ? t.off : t.solid);
    } else {
        const RectF area = exact(r);
        Gdiplus::GraphicsPath shape;
        dobra::roundRect(shape, area, area.Height / 2);
        Gdiplus::LinearGradientBrush fill(Gdiplus::PointF(area.X, area.Y), Gdiplus::PointF(area.GetRight(), area.GetBottom()), t.solid, t.solid);
        if (strength < 1) {
            dobra::setStops(fill, t.light ? dobra::evenly({dobra::rgb(0x565d6d), dobra::rgb(0x424a5b)}) : dobra::evenly({dobra::rgb(0x363d4e), dobra::rgb(0x212a3d)}));
        } else {
            Gdiplus::SolidBrush under(t.solid);
            canvas.FillPath(&under, &shape);
            dobra::setStops(fill, dobra::evenly({dobra::rgb(0x585756, 0.85), dobra::rgb(0x292a2d, 0.85), dobra::rgb(0x101114, 0.85)}));
        }
        canvas.FillPath(&fill, &shape);
        box(canvas, r, radius, dobra::rgb(0xffffff, lit), dobra::rgb(0xffffff, 0.3 * strength));
    }
    const int x = r.right - s(26 + 21), y = (r.top + r.bottom - s(21)) / 2;
    drawDisc(canvas, {x, y, x + s(21), y + s(21)}, Glyph::Right, strength);
}

// The keys of the shortcut, as the Mac has them (ShortcutKeycap): thick, and a little turned.
int keyWidth(const Item& item, size_t at, bool compact) {
    const std::wstring& legend = item.choices[at].second;
    const bool space = at + 1 == item.choices.size() && legend.size() > 3;
    return (std::max)(space ? s(compact ? 100 : 210) : s(compact ? 51 : 88), static_cast<int>(measure(legend, compact ? SmallKey : Key).cx) + s(compact ? 26 : 44));
}

bool isCompact(const Item& item, int room) {
    int total = s(12) * (static_cast<int>(item.choices.size()) - 1);
    for (size_t i = 0; i < item.choices.size(); ++i) total += keyWidth(item, i, false);
    return total > room - s(8);
}

void drawKeys(HDC dc, const Item& item, const RECT& r) {
    const Theme& t = g->theme;
    const bool compact = isCompact(item, r.right - r.left);
    const int gap = s(compact ? 8 : 12);
    int total = gap * (static_cast<int>(item.choices.size()) - 1);
    for (size_t i = 0; i < item.choices.size(); ++i) total += keyWidth(item, i, compact);
    const REAL high = f(compact ? 68 : 92), radius = f(compact ? 14 : 20);
    Graphics canvas(dc);
    smooth(canvas);
    canvas.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAlias);
    const Gdiplus::Font font(dc, g->fonts[compact ? SmallKey : Key]);
    Gdiplus::StringFormat middle;
    middle.SetAlignment(Gdiplus::StringAlignmentCenter);
    middle.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    middle.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    REAL x = (r.right - r.left - total) / 2.0f;
    for (size_t i = 0; i < item.choices.size(); ++i) {
        const std::wstring& legend = item.choices[i].second;
        const REAL wide = static_cast<REAL>(keyWidth(item, i, compact));
        const RectF top(-wide / 2, -high / 2, wide, high);
        RectF side = top;
        side.Offset(0, f(compact ? 7 : 10));
        canvas.ResetTransform();
        canvas.TranslateTransform(x + wide / 2, (r.bottom - r.top) / 2.0f - f(4));
        canvas.RotateTransform(compact ? -3.0f : -5.0f);
        Gdiplus::GraphicsPath shape;
        if (!t.highContrast) dobra::shadow(canvas, side, radius, f(6), f(4), 0, 0.16);
        dobra::roundRect(shape, side, radius);
        Gdiplus::SolidBrush base(t.highContrast ? t.border : dobra::rgb(t.light ? 0xa9b5c8 : 0x1a1f2a));
        canvas.FillPath(&base, &shape);
        dobra::roundRect(shape, top, radius);
        RectF whole = top;
        whole.Inflate(1, 1);
        Gdiplus::LinearGradientBrush face(whole, t.highContrast ? t.key : dobra::rgb(t.light ? 0xfcfdff : 0x5f6675),
                                          t.highContrast ? t.key : dobra::rgb(t.light ? 0xe1e3e6 : 0x373d50), Gdiplus::LinearGradientModeVertical);
        canvas.FillPath(&face, &shape);
        RectF rim = top;
        rim.Inflate(-f(0.5), -f(0.5));
        dobra::roundRect(shape, rim, radius);
        Gdiplus::Pen edge(t.highContrast ? t.border : dobra::rgb(0xffffff, t.light ? 0.7 : 0.38), f(1));
        canvas.DrawPath(&edge, &shape);
        Gdiplus::SolidBrush ink(t.highContrast ? t.text : dobra::rgb(t.light ? 0x142037 : 0xffffff));
        canvas.DrawString(legend.c_str(), static_cast<INT>(legend.size()), &font, top, &middle, &ink);
        x += wide + gap;
    }
}

constexpr int kSampleWide = 146;

// In a row without a card, where the Mac has the smaller words darker.
bool isOpen(const Item& item) {
    for (const Panel& panel : g->panels) if (panel.open && item.at.top >= panel.top && item.at.bottom <= panel.bottom) return true;
    return false;
}

// A word of a list, with the cross that takes it away. As on the Mac, a still light goes through it.
void drawChip(HDC dc, const Item& item, const RECT& r, bool hover) {
    const Theme& t = g->theme;
    const bool here = GetFocus() == item.window, marked = here || item.on;
    const auto share = [&](double strength) { return Color(static_cast<BYTE>(255 * strength), t.accent.GetR(), t.accent.GetG(), t.accent.GetB()); };
    {
        Graphics canvas(dc);
        smooth(canvas);
        const double round = kChipHigh / 2.0;
        if (!t.highContrast) {
            const RectF whole = exact(r);
            Gdiplus::GraphicsPath shape;
            dobra::roundRect(shape, whole, whole.Height / 2);
            RectF around = whole;
            around.Inflate(0, 1);
            Gdiplus::LinearGradientBrush light(around, dobra::rgb(0xffffff, t.light ? 0.95 : 0.15), dobra::rgb(0xffffff, t.light ? 0.55 : 0.06),
                                               Gdiplus::LinearGradientModeVertical);
            canvas.FillPath(&light, &shape);
        }
        const Color inside = t.highContrast ? t.window : marked ? share(0.16) : hover ? share(0.06) : Color(0, 0, 0, 0);
        box(canvas, r, round, inside, marked ? t.accent : t.highContrast ? t.border : dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.13), here ? 2 : 1);
        const REAL x = r.right - f(15), y = (r.top + r.bottom) / 2.0f;
        Gdiplus::Pen cross(t.highContrast ? t.text : Color(hover ? 230 : 153, t.text.GetR(), t.text.GetG(), t.text.GetB()), f(1.5));
        cross.SetStartCap(Gdiplus::LineCapRound);
        cross.SetEndCap(Gdiplus::LineCapRound);
        canvas.DrawLine(&cross, x - f(2.9), y - f(2.9), x + f(2.9), y + f(2.9));
        canvas.DrawLine(&cross, x - f(2.9), y + f(2.9), x + f(2.9), y - f(2.9));
    }
    write(dc, item.badge, {r.left + s(12), r.top, r.right - s(2 + kChipCross) + 1, r.bottom}, Notice, t.text);
}

// The field that is clicked to press another shortcut.
void drawRecorder(HDC dc, const Item& item, const RECT& r, const RECT& face, bool hover) {
    const Theme& t = g->theme;
    const bool live = g->recorder == item.window;
    const int middle = (face.top + face.bottom) / 2;
    const std::wstring esc = L"Esc";
    const SIZE key = measure(esc, Badge);
    const RECT cap{face.right - s(13) - key.cx - s(12), middle - s(10), face.right - s(13), middle + s(10)};
    {
        Graphics canvas(dc);
        smooth(canvas);
        const RectF area = exact(face);
        Gdiplus::GraphicsPath shape;
        dobra::roundRect(shape, area, f(12));
        if (t.highContrast || live) {
            Gdiplus::SolidBrush flat(live ? (t.highContrast ? t.accent : dobra::rgb(0x2559b1)) : t.field);
            canvas.FillPath(&flat, &shape);
        } else {
            Gdiplus::LinearGradientBrush fill(area, dobra::rgb(t.light ? 0xfafbfd : 0x4c4e4e), dobra::rgb(t.light ? 0xe5e6e8 : 0x212323), Gdiplus::LinearGradientModeVertical);
            canvas.FillPath(&fill, &shape);
            if (hover) box(canvas, face, 12, dobra::rgb(t.light ? 0x15468c : 0xa9edff, 0.10));
        }
        box(canvas, face, 12, Color(0, 0, 0, 0), t.highContrast ? t.border : dobra::rgb(t.light ? 0x000000 : 0xffffff, live ? 0.3 : 0.18));
        drawDisc(canvas, {face.left + s(17), middle - s(11), face.left + s(39), middle + s(11)}, Glyph::Keyboard, 1, false, 1.7);
        if (live) box(canvas, cap, 5, Color(0, 0, 0, 0), t.highContrast ? t.onAccent : dobra::rgb(0xffffff, 0.7));
        drawFocus(item.window, canvas, r, 14);
    }
    const Color ink = live ? (t.highContrast ? t.onAccent : dobra::rgb(0xffffff)) : t.text;
    write(dc, textOf(item.window), {face.left + s(53), face.top, live ? cap.left - s(8) : face.right - s(12), face.bottom}, Strong, ink);
    if (live) write(dc, esc, cap, Badge, ink, kCentered);
}

// Words that can be pressed, as small as a note and underlined: the way that is not asked for.
void drawQuiet(HDC dc, const Item& item, const RECT& r, const RECT& face, bool hover) {
    const Theme& t = g->theme;
    const Color& ink = !item.enabled ? t.off : hover ? t.text : t.soft;
    const std::wstring text = textOf(item.window);
    const SIZE size = measure(text, Small);
    const RECT words{face.left, (face.top + face.bottom - size.cy) / 2, face.right, (face.top + face.bottom - size.cy) / 2 + size.cy};
    write(dc, text, words, Small, ink);
    Graphics canvas(dc);
    smooth(canvas);
    Gdiplus::SolidBrush line(ink);
    const int under = words.bottom - s(2);
    canvas.FillRectangle(&line, exact({words.left, under, words.left + size.cx, under + (std::max)(1, s(1))}));
    drawFocus(item.window, canvas, r, 9);
}

void drawItem(const Item& item, HDC dc, const RECT& r) {
    const Theme& t = g->theme;
    if (item.footer) {
        Graphics canvas(dc);
        smooth(canvas);
        drawBackdrop(canvas, item.at.left, item.at.top);
        drawFoot(canvas, item.at.left, item.at.top);
    } else {
        drawPage(dc, item.at.left, item.at.top);
    }
    const bool hover = g->hovered == item.window;
    switch (item.kind) {
    case Kind::Subtitle: write(dc, item.text, r, Body, t.text2, kWrapped); return;
    case Kind::StoryTitle: {
        RECT line = r;
        for (const std::wstring& words : titleLines(item.text, storyTitleFace(), r.right - r.left)) {
            write(dc, words, line, storyTitleFace(), t.text, DT_SINGLELINE | DT_NOCLIP);
            line.top += titlePitch(storyTitleFace());
        }
        return;
    }
    case Kind::StoryBody: case Kind::StoryDetail: {
        if (g->setup().asks && item.kind == Kind::StoryDetail) return drawRequest(dc, item.text, r);
        const Face face = storyFace(item);
        RECT line = r;
        for (const std::wstring& words : titleLines(item.text, face, r.right - r.left)) {
            write(dc, words, line, face, t.soft, DT_SINGLELINE | DT_NOCLIP);
            line.top += storyPitch(face);
        }
        return;
    }
    case Kind::Scene: {
        Graphics canvas(dc);
        smooth(canvas);
        if (item.look == L"calendar") settings_setup::drawCalendarScene(canvas, r, item.value);
        else if (item.look == L"calculator") settings_setup::drawCalculatorScene(canvas, r, item.value == L"1", t.light, g->dpi);
        else if (item.look == L"completion") settings_setup::drawCompletionScene(canvas, r, g->dpi);
        return;
    }
    case Kind::FooterHint: {
        int x = r.left;
        const int mid = (r.top + r.bottom) / 2;
        for (const auto& key : item.choices) {
            const SIZE ks = measure(key.second, Small);
            const int w = ks.cx + s(12), h = ks.cy + s(6);
            const RECT cap{x, mid - h / 2, x + w, mid - h / 2 + h};
            {
                Graphics canvas(dc);
                smooth(canvas);
                if (t.highContrast) box(canvas, cap, 5, t.key, t.line);
                else box(canvas, cap, 5, dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.06));
            }
            write(dc, key.second, cap, Small, t.soft, kCentered);
            x += w + s(5);
        }
        write(dc, item.text, {x + s(4), r.top, r.right, r.bottom}, Small, t.soft);
        return;
    }
    case Kind::Group: {
        RECT words = r;
        if (item.mark == L"lock") { // in the ink of the words, without the disc
            Graphics canvas(dc);
            smooth(canvas);
            const REAL middle = (r.top + r.bottom) / 2.0f;
            Gdiplus::GraphicsPath body;
            dobra::roundRect(body, RectF(r.left + f(1.5), middle - f(1), f(10), f(7.5)), f(2));
            Gdiplus::SolidBrush ink(t.text);
            canvas.FillPath(&ink, &body);
            Gdiplus::Pen shackle(t.text, f(1.7));
            canvas.DrawArc(&shackle, r.left + f(3.6), middle - f(6), f(5.8), f(6.4), 180, 180);
            canvas.DrawLine(&shackle, r.left + f(3.6), middle - f(2.9), r.left + f(3.6), middle);
            canvas.DrawLine(&shackle, r.left + f(9.4), middle - f(2.9), r.left + f(9.4), middle);
            words.left += s(22);
        } else if (!item.mark.empty()) {
            Graphics canvas(dc);
            smooth(canvas);
            drawDisc(canvas, {r.left, (r.top + r.bottom - s(24)) / 2, r.left + s(24), (r.top + r.bottom - s(24)) / 2 + s(24)}, glyphOf(item.mark), 1, true);
            words.left += s(31);
        }
        write(dc, item.text, words, Heading, t.text);
        return;
    }
    case Kind::Title: write(dc, item.text, r, isSpoken(item) ? Action : item.surface == L"inline" ? Body : item.wide ? Notice : Heading, item.dim ? t.off : t.text, kWrapped); return;
    case Kind::Detail: write(dc, item.text, r, item.wide && isOpen(item) ? Body : Small,
                             item.dim ? t.off : isOpen(item) && (item.wide || onPage(L"confirmations")) ? t.text : item.wide || item.shared || isOpen(item) || !(&item)[-1].mark.empty() || isSpoken((&item)[-1]) ? t.soft : t.text2, kWrapped); return;
    case Kind::Note: write(dc, item.text, r, faceOfNote(item), isProviders() || g->setupMode ? t.soft : t.text2, kWrapped); return;
    case Kind::Tab: drawChoice(item.window, dc, r, item.on); return;
    case Kind::Handle: { // each half draws its part of the six dots
        const HWND other = item.look == L"up" ? (&item)[1].window : (&item)[-1].window;
        const RECT whole = item.look == L"up" ? RECT{0, 0, r.right, 2 * r.bottom} : RECT{0, -r.bottom, r.right, r.bottom};
        Graphics canvas(dc);
        smooth(canvas);
        const bool lit = hover || g->hovered == other || g->drag.grip == item.window || g->drag.grip == other;
        Gdiplus::SolidBrush dot(t.highContrast ? t.text : dobra::rgb(t.light ? 0x000000 : 0xffffff, lit ? 0.5 : 0.33));
        for (int i = 0; i < 6; ++i)
            canvas.FillEllipse(&dot, whole.right / 2.0f + f(i % 2 ? 1.5 : -4.5), (whole.top + whole.bottom) / 2.0f + f(i / 2 * 6 - 7.5), f(3), f(3));
        if (GetFocus() == other) drawFocus(other, canvas, inset(whole, s(1)), 9);
        else drawFocus(item.window, canvas, inset(whole, s(1)), 9);
        return;
    }
    case Kind::Ring: {
        const int all = (std::max)(1, _wtoi(item.value.c_str()));
        const double part = 360.0 / all;
        {
            Graphics canvas(dc);
            smooth(canvas);
            for (int i = 0; i < all; ++i) {
                Gdiplus::Pen arc(i < item.width ? t.accent : t.highContrast ? t.off : dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.09), f(8));
                arc.SetStartCap(Gdiplus::LineCapRound);
                arc.SetEndCap(Gdiplus::LineCapRound);
                canvas.DrawArc(&arc, f(6), f(6), f(110), f(110), static_cast<REAL>(i * part - 90), static_cast<REAL>(part - 14.4));
            }
        }
        const std::wstring done = std::to_wstring(item.width), of = L"/ " + item.value;
        const SIZE big = measure(done, Count), total = measure(of, Strong);
        const int x = (r.right - big.cx - s(4) - total.cx) / 2, y = (r.bottom - big.cy) / 2, line = y + MulDiv(big.cy - total.cy, 81, 100); // the same baseline
        write(dc, done, {x, y, x + big.cx + 1, y + big.cy}, Count, t.text);
        write(dc, of, {x + big.cx + s(4), line, r.right, line + total.cy}, Strong, t.soft);
        return;
    }
    case Kind::Status: {
        RECT words = r;
        if (isKept(item)) {
            const bool key = item.look == L"key";
            const int wide = s(key ? 18 : 22), top = (r.top + r.bottom - wide) / 2;
            {
                Graphics canvas(dc);
                smooth(canvas);
                drawDisc(canvas, {r.left, top, r.left + wide, top + wide}, key ? Glyph::Key : Glyph::Tick, 1, true);
            }
            words.left += markRoom(item);
            if (!key) words.top += (r.bottom - r.top - measure(item.text, Strong, words.right - words.left).cy) / 2;
            write(dc, item.text, words, Strong, key ? t.accent : t.text, kWrapped);
            return;
        }
        if (item.look == L"accent") { write(dc, item.text, r, Badge, t.accent, kWrapped); return; }
        const bool marked = hasMark(item);
        const Color& color = item.look == L"small" ? t.soft : item.look == L"bad" ? t.bad : !marked ? (item.inRow ? t.text : isOpen(item) ? t.soft : t.text2) : t.ok;
        if (marked) {
            Graphics canvas(dc);
            smooth(canvas);
            drawDisc(canvas, {r.left, r.top, r.left + s(18), r.top + s(18)}, item.look == L"ok" ? Glyph::Tick : Glyph::Alert, 1, true);
            words.left += s(22);
        }
        write(dc, item.text, words, faceOf(item), color, kWrapped);
        return;
    }
    case Kind::Switch: {
        {
            Graphics canvas(dc);
            smooth(canvas);
            const RECT inside = inset(r, s(kRing));
            const RECT track{inside.left, inside.top, inside.left + s(kSwitchWide), inside.bottom};
            const double strength = item.enabled || t.highContrast ? 1 : 0.46;
            const auto faded = [&](const Color& c) { return Color(static_cast<BYTE>(c.GetA() * strength), c.GetR(), c.GetG(), c.GetB()); };
            const Color edge = t.highContrast ? (item.enabled ? t.border : t.off) : t.line;
            if (!item.on && !t.highContrast) glass(canvas, track, kSwitchHigh / 2.0, strength);
            else box(canvas, track, kSwitchHigh / 2.0, faded(!item.on ? t.window : item.enabled || !t.highContrast ? t.solid : t.off), faded(edge));
            if (hover && item.enabled && !t.highContrast) box(canvas, track, kSwitchHigh / 2.0, t.face);
            const REAL middle = (track.top + track.bottom) / 2.0f, knob = f(8.5);
            const REAL x = item.on ? track.right - f(11.5) : track.left + f(11.5);
            Gdiplus::SolidBrush white(t.highContrast ? (item.on ? t.onSolid : item.enabled ? t.text : t.off) : dobra::rgb(0xffffff, item.enabled ? 1 : 0.6));
            canvas.FillEllipse(&white, x - knob, middle - knob, knob * 2, knob * 2);
            drawFocus(item.window, canvas, inset(track, -s(kRing)), kSwitchHigh / 2.0 + kRing);
        }
        if (!item.word.empty()) write(dc, item.word, {r.left + s(kRing + kSwitchWide + 9), r.top, r.right, r.bottom}, Strong, item.enabled ? t.text : t.off);
        return;
    }
    case Kind::Option: {
        const int mark = s(18), left = r.left + s(kPad), middle = (r.top + r.bottom) / 2;
        const RECT circle{left, middle - mark / 2, left + mark, middle - mark / 2 + mark};
        {
            Graphics canvas(dc);
            smooth(canvas);
            for (const Panel& panel : g->panels) { // under the mouse, the color ends where the panel does, round corners included
                if (item.on || !hover) break;
                if (item.at.top < panel.top || item.at.bottom > panel.bottom) continue;
                RECT inside = inset(panel, 1);
                OffsetRect(&inside, -item.at.left, -item.at.top);
                box(canvas, inside, isDense() ? 11 : 13, t.hover);
            }
            if (item.on) {
                Gdiplus::SolidBrush full(t.accent);
                canvas.FillEllipse(&full, exact(circle));
                Gdiplus::Pen check(t.onAccent, f(1.6));
                check.SetStartCap(Gdiplus::LineCapRound);
                check.SetEndCap(Gdiplus::LineCapRound);
                check.SetLineJoin(Gdiplus::LineJoinRound);
                const REAL x = static_cast<REAL>(circle.left), y = static_cast<REAL>(circle.top);
                const Gdiplus::PointF tick[] = {{x + f(5.1), y + f(9.4)}, {x + f(7.8), y + f(12.2)}, {x + f(12.7), y + f(5.9)}};
                canvas.DrawLines(&check, tick, 3);
            } else {
                box(canvas, circle, 9, Color(0, 0, 0, 0), t.highContrast ? t.border : t.text2, 1.5);
            }
            drawFocus(item.window, canvas, inset(r, s(4)), 9);
        }
        RECT words{circle.right + s(item.look.empty() ? kPad : kPad + 4), r.top, r.right - s(kPad), r.bottom};
        if (!item.look.empty()) {
            drawSample(dc, item, {words.right - s(kSampleWide), middle - s(24), words.right, middle + s(24)});
            words.right -= s(kSampleWide + kPad);
        } else if (onPage(L"actions")) {
            const Glyph glyph = item.value == L"paste" ? Glyph::Paste : item.value == L"foreground" ? Glyph::Front
                : item.value == L"background" ? Glyph::Back : Glyph::Keyboard;
            {
                Graphics canvas(dc);
                smooth(canvas);
                drawDisc(canvas, {words.right - s(28), middle - s(14), words.right, middle + s(14)}, glyph, item.on ? 1 : 0.72);
            }
            words.right -= s(28 + kPad);
        }
        const SIZE title = measure(item.text, Heading);
        const SIZE detail = measure(item.detail, Small, words.right - words.left);
        const int gap = detail.cy ? titleGap() : 0;
        words.top = middle - (title.cy + gap + detail.cy) / 2;
        write(dc, item.text, {words.left, words.top, words.right, words.top + title.cy}, Heading, t.text);
        if (!item.badge.empty()) {
            const SIZE badge = measure(item.badge, Badge);
            const int x = words.left + title.cx + s(8), y = words.top + (title.cy - s(16)) / 2 + 1;
            const RECT around{x, y, x + badge.cx + s(14), y + s(16)};
            {
                Graphics canvas(dc);
                smooth(canvas);
                box(canvas, around, 8, t.highContrast ? t.window : Color(36, t.accent.GetR(), t.accent.GetG(), t.accent.GetB()));
            }
            write(dc, item.badge, around, Badge, t.accent, kCentered);
        }
        write(dc, item.detail, {words.left, words.top + title.cy + gap, words.right, r.bottom}, Small, t.text2, kWrapped);
        return;
    }
    case Kind::Button: case Kind::Recorder: {
        const RECT face = inset(r, s(kRing));
        if (isChip(item)) { drawChip(dc, item, r, hover); return; }
        if (item.wide) { drawRecorder(dc, item, r, face, hover); return; }
        if (isQuiet(item)) { drawQuiet(dc, item, r, face, hover); return; }
        const bool main = item.look == L"main" && item.enabled, link = item.look == L"link";
        const bool down = SendMessageW(item.window, BM_GETSTATE, 0, 0) & BST_PUSHED;
        {
            Graphics canvas(dc);
            smooth(canvas);
            const double capsule = (face.bottom - face.top) / 2.0 * 96 / g->dpi;
            if (isPrimary(item)) {
                drawPrimary(canvas, face, item.enabled ? 1 : 0.48, item.enabled && (hover || down) ? (down ? 0.16 : 0.07) : 0);
            } else if (isBack(item)) {
                if (t.highContrast) box(canvas, face, capsule, t.face, t.line);
                else glass(canvas, face, capsule);
                if (!t.highContrast && (hover || down)) box(canvas, face, capsule, t.face);
                const int x = (face.left + face.right - s(22)) / 2, y = (face.top + face.bottom - s(22)) / 2;
                drawDisc(canvas, {x, y, x + s(22), y + s(22)}, Glyph::Left);
            } else if (main) {
                box(canvas, face, capsule, t.solid, t.highContrast ? t.solid : dobra::rgb(0xffffff, 0.077));
                if (hover || down) box(canvas, face, capsule, dobra::rgb(0xffffff, down ? 0.18 : 0.09));
            } else if (isMinus(item)) {
                const double x = (face.left + face.right) / 2.0, y = (face.top + face.bottom) / 2.0;
                if (hover || down) box(canvas, face, capsule, t.face);
                Gdiplus::Pen pen(!item.enabled ? t.off : t.highContrast ? t.text : t.text2, f(1.3));
                canvas.DrawEllipse(&pen, static_cast<REAL>(x) - f(7.3), static_cast<REAL>(y) - f(7.3), f(14.6), f(14.6));
                canvas.DrawLine(&pen, static_cast<REAL>(x) - f(3.6), static_cast<REAL>(y), static_cast<REAL>(x) + f(3.6), static_cast<REAL>(y));
            } else if (!link) {
                if (t.highContrast) box(canvas, face, capsule, hover ? t.hover : t.face, item.enabled ? t.line : t.off);
                else glass(canvas, face, capsule, item.enabled ? 1 : 0.46);
                if (!t.highContrast && item.enabled && (hover || down)) box(canvas, face, capsule, t.face);
            }
            if (item.look == L"add") {
                const REAL x = face.left + f(21), y = (face.top + face.bottom) / 2.0f;
                Gdiplus::Pen pen(item.enabled ? t.text : t.off, f(1.4));
                canvas.DrawLine(&pen, x - f(5.5), y, x + f(5.5), y);
                canvas.DrawLine(&pen, x, y - f(5.5), x, y + f(5.5));
            }
            if (isAdd(item)) {
                const int x = (face.left + face.right - s(22)) / 2, y = (face.top + face.bottom - s(22)) / 2;
                drawDisc(canvas, {x, y, x + s(22), y + s(22)}, Glyph::Add, item.enabled ? 1 : 0.46);
            }
            drawFocus(item.window, canvas, r, link ? 9 : (r.bottom - r.top) / 2.0 * 96 / g->dpi);
        }
        const Color& ink = !item.enabled ? t.off : main ? t.onSolid : link ? t.accent : t.text;
        if (isAdd(item) || isBack(item) || isMinus(item)) return;
        if (isPrimary(item)) {
            const Color words = t.highContrast ? (item.enabled ? t.onSolid : t.off) : dobra::rgb(item.enabled ? 0xffffff : t.light ? 0xaaadb5 : 0x9c9fa6);
            write(dc, textOf(item.window), {face.left + s(24), face.top, face.right - s(24 + 20 + 10), face.bottom}, Action, words);
            return;
        }
        if (isIcon(item)) write(dc, item.badge, face, Icon, ink, kCentered);
        else write(dc, textOf(item.window), {face.left + (item.look == L"add" ? s(22) : 0), face.top, face.right, face.bottom}, Strong, ink, kCentered);
        return;
    }
    case Kind::Keys: drawKeys(dc, item, r); return;
    case Kind::List: {
        const bool open = SendMessageW(item.window, CB_GETDROPPEDSTATE, 0, 0), here = GetFocus() == item.window;
        {
            Graphics canvas(dc);
            smooth(canvas);
            box(canvas, r, 6, t.field, here || open ? t.accent : t.highContrast ? t.border : dobra::rgb(t.light ? 0x000000 : 0xffffff, t.light ? 0.16 : 0.2), here || open ? 2 : 1);
        }
        RECT words{r.left + s(11), r.top, r.right - s(30), r.bottom};
        for (const auto& choice : item.choices) if (choice.first == item.value) write(dc, choice.second, words, Body, t.text);
        write(dc, L"\uE70D", {r.right - s(22), r.top + s(1), r.right - s(10), r.bottom}, SmallIcon, t.text2);
        return;
    }
    default: return;
    }
}

template <class Draw> void paint(HWND window, HDC given, Draw draw) {
    PAINTSTRUCT ps;
    HDC dc = given ? given : BeginPaint(window, &ps);
    RECT r;
    GetClientRect(window, &r);
    if (r.right > 0 && r.bottom > 0) {
        HDC copy = CreateCompatibleDC(dc);
        HBITMAP bitmap = CreateCompatibleBitmap(dc, r.right, r.bottom);
        HGDIOBJ old = SelectObject(copy, bitmap);
        const RECT& part = given ? r : ps.rcPaint; // the level changes many times a second, and is a small part of the page
        IntersectClipRect(copy, part.left, part.top, part.right, part.bottom);
        draw(copy, r);
        BitBlt(dc, part.left, part.top, part.right - part.left, part.bottom - part.top, copy, part.left, part.top, SRCCOPY);
        SelectObject(copy, old);
        DeleteObject(bitmap);
        DeleteDC(copy);
    }
    if (!given) EndPaint(window, &ps);
}

// ---------------------------------------------------------------------------
// Places
// ---------------------------------------------------------------------------

void place();

void scrollTo(int wanted) {
    RECT c;
    GetClientRect(g->page, &c);
    const int next = (std::max)(0, (std::min)(wanted, g->height - static_cast<int>(c.bottom)));
    const int by = g->scroll - next;
    g->scroll = next;
    SCROLLINFO info{sizeof(info), SIF_RANGE | SIF_PAGE | SIF_POS | SIF_DISABLENOSCROLL, 0, (std::max)(0, g->height - 1), static_cast<UINT>(c.bottom), next};
    SetScrollInfo(g->page, SB_VERT, &info, TRUE);
    const RECT content{0, 0, c.right - s(kBar), c.bottom}, bar{content.right, 0, c.right, c.bottom};
    if (by) ScrollWindowEx(g->page, 0, by, nullptr, &content, nullptr, nullptr, SW_SCROLLCHILDREN | SW_INVALIDATE | SW_ERASE);
    if (by && g->setupMode) RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN); // the light behind the page stays where it is
    else if (by) InvalidateRect(g->page, &bar, FALSE);
}

// ---------------------------------------------------------------------------
// A row dragged by its handle
// ---------------------------------------------------------------------------

constexpr UINT_PTR kDragTimer = 1;

// How far down the page the mouse is, from where the message has it over the handle.
int mouseOnPage(HWND handle, LPARAM l) {
    POINT at{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
    MapWindowPoints(handle, g->page, &at, 1);
    return at.y + g->scroll;
}

bool isAnimated() {
    BOOL animated = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animated, 0);
    return animated;
}

void makeFonts() {
    for (int i = 0; i < Faces; ++i) {
        const Gdiplus::FontFamily there(kFaces[i].name);
        g->fonts[i] = CreateFontW(-(i == Caption ? (std::max)(11, s(kFaces[i].size)) : s(kFaces[i].size)), 0, 0, 0, kFaces[i].weight, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                  CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, there.IsAvailable() ? kFaces[i].name : kFaces[i].older);
    }
}

// A picture of one row, `by` times as large. It is drawn at that size, not stretched: the letters stay sharp.
HBITMAP lookOf(RECT row, double by) {
    std::vector<Item>& items = g->items();
    const std::vector<Panel> panels = g->panels;
    std::vector<RECT> places;
    for (const Item& item : items) places.push_back(item.at);
    const UINT dpi = g->dpi;
    HFONT fonts[Faces];
    std::copy(std::begin(g->fonts), std::end(g->fonts), fonts);
    if (by != 1) {
        const auto grow = [by](RECT& r) { for (LONG* edge : {&r.left, &r.top, &r.right, &r.bottom}) *edge = std::lround(*edge * by); };
        g->dpi = static_cast<UINT>(std::lround(dpi * by));
        makeFonts();
        for (Item& item : items) grow(item.at);
        for (Panel& panel : g->panels) grow(panel);
        grow(row);
    }
    HDC screen = GetDC(g->page), dc = CreateCompatibleDC(screen), part = CreateCompatibleDC(screen);
    HBITMAP look = CreateCompatibleBitmap(screen, row.right - row.left, row.bottom - row.top);
    HGDIOBJ old = SelectObject(dc, look);
    drawPage(dc, row.left, row.top);
    for (const Item& item : items) {
        if (!item.window || !isWithin(item.at, row, row) || !(GetWindowLongPtrW(item.window, GWL_STYLE) & WS_VISIBLE)) continue;
        const RECT whole{0, 0, item.at.right - item.at.left, item.at.bottom - item.at.top};
        if (whole.right <= 0 || whole.bottom <= 0) continue;
        HBITMAP one = CreateCompatibleBitmap(screen, whole.right, whole.bottom);
        HGDIOBJ none = SelectObject(part, one);
        drawItem(item, part, whole);
        BitBlt(dc, item.at.left - row.left, item.at.top - row.top, whole.right, whole.bottom, part, 0, 0, SRCCOPY);
        SelectObject(part, none);
        DeleteObject(one);
    }
    SelectObject(dc, old);
    DeleteDC(part);
    DeleteDC(dc);
    ReleaseDC(g->page, screen);
    if (by != 1) {
        for (HFONT font : g->fonts) if (font) DeleteObject(font);
        std::copy(std::begin(fonts), std::end(fonts), g->fonts);
        g->dpi = dpi;
        g->panels = panels;
        for (size_t i = 0; i < items.size(); ++i) items[i].at = places[i];
    }
    return look;
}

// Takes the rows as they are drawn now, and puts their controls out of sight. Not hidden: the one that has the keyboard and the mouse keeps them.
void liftRows() {
    Drag& drag = g->drag;
    size_t from = 0;
    for (const Item& item : g->items()) {
        if (item.kind != Kind::Handle || item.look != L"up") continue;
        for (const Panel& panel : g->panels) {
            if (!panel.line || !isWithin(item.at, panel, panel)) continue;
            if (item.window == drag.grip || (&item)[1].window == drag.grip) from = drag.rows.size();
            drag.rows.push_back(panel);
        }
    }
    if (drag.rows.size() < 2) { drag = {}; return; }
    if (isAnimated()) drag.larger = 1.015;
    for (size_t i = 0; i < drag.rows.size(); ++i) drag.looks.push_back(lookOf(drag.rows[i], i == from ? drag.larger : 1));
    drag.from = drag.to = from;
    drag.shifts.assign(drag.rows.size(), 0);
    drag.active = true;
    for (const Item& item : g->items()) {
        if (item.window && !item.footer && isDragged(item.at))
            SetWindowPos(item.window, nullptr, item.at.left - 20000, item.at.top - g->scroll, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    SetTimer(g->page, kDragTimer, 15, nullptr);
}

void redrawRows() {
    RECT all{0, g->drag.rows.front().top - g->scroll - s(40), g->drag.rows.front().right + s(kSide), g->drag.rows.back().bottom - g->scroll + s(40)};
    InvalidateRect(g->page, &all, FALSE);
}

// The row goes with the mouse, and a little less than it beyond the first and the last place.
void dragTo(int by) {
    Drag& drag = g->drag;
    const RECT& row = drag.rows[drag.from];
    const double least = drag.rows.front().top - row.top, most = drag.rows.back().bottom - row.bottom;
    const auto beyond = [](double over) { const double some = over * 0.45, limit = s(14); return some * limit / (some + limit); };
    drag.at = by < least ? least - beyond(least - by) : by > most ? most + beyond(by - most) : by;
    const double middle = (row.top + row.bottom) / 2.0 + drag.at;
    drag.to = drag.from;
    for (size_t i = drag.from + 1; i < drag.rows.size() && middle > drag.rows[i].top; ++i) drag.to = i;
    for (size_t i = drag.from; i-- > 0 && middle < drag.rows[i].bottom;) drag.to = i;
    redrawRows();
}

// The order goes to who saves it once, as soon as the row is let go: closing the window while it goes to its place does not lose it. Then the rows
// wait, as they were left, for the description that has it.
void tellOrder() {
    Drag& drag = g->drag;
    if (drag.to == drag.from) return;
    if (const Item* grip = itemOf(drag.grip)) tell(grip->id, std::to_wstring(static_cast<int>(drag.to) - static_cast<int>(drag.from)));
}

// What an update waits for has ended. Posted, because the control is still in the middle of it.
void resume() {
    if (!g->waiting.empty()) PostMessageW(g->main, WM_APP, 0, 0);
}

// The controls come back. `place` puts them where they go.
void dropRows() {
    if (!g->drag.active) { g->drag = {}; return; }
    KillTimer(g->page, kDragTimer);
    for (HBITMAP look : g->drag.looks) DeleteObject(look);
    g->drag = {};
    resume();
}

// Every 15 ms, until all is in its place.
void moveRows() {
    Drag& drag = g->drag;
    if (!drag.active) { KillTimer(g->page, kDragTimer); return; }
    if (drag.placed) { dropRows(); place(); return; } // nobody answered
    const double part = isAnimated() ? 0.3 : 1;
    bool moved = false;
    const auto near0 = [&](double& now, double wanted) {
        const double next = std::abs(wanted - now) < 0.5 ? wanted : now + (wanted - now) * part;
        moved |= next != now;
        now = next;
    };
    const int high = drag.rows[drag.from].bottom - drag.rows[drag.from].top;
    for (size_t i = 0; i < drag.rows.size(); ++i)
        near0(drag.shifts[i], i > drag.from && i <= drag.to ? -high : i < drag.from && i >= drag.to ? high : 0);
    if (drag.settling) near0(drag.at, drag.to >= drag.from ? drag.rows[drag.to].bottom - drag.rows[drag.from].bottom : drag.rows[drag.to].top - drag.rows[drag.from].top);
    if (moved) { redrawRows(); return; }
    if (!drag.settling) return;
    if (drag.to == drag.from) { dropRows(); place(); return; }
    drag.placed = true;
    SetTimer(g->page, kDragTimer, 1500, nullptr);
    resume();
}

void letGo(bool there) {
    Drag& drag = g->drag;
    if (!drag.active) { drag = {}; return; }
    if (drag.settling) return;
    if (!there) drag.to = drag.from;
    drag.settling = true;
    tellOrder();
}

void drawDrag(HDC dc, int left, int top) {
    const Drag& drag = g->drag;
    const auto picture = [&](size_t i, double shift, int edge) { // without the first and the last `edge` lines: there the card has its border
        const RECT& row = drag.rows[i];
        HDC from = CreateCompatibleDC(dc);
        HGDIOBJ old = SelectObject(from, drag.looks[i]);
        BITMAP look;
        GetObjectW(drag.looks[i], sizeof(look), &look);
        BitBlt(dc, (row.left + row.right - look.bmWidth) / 2 - left, (row.top + row.bottom - look.bmHeight) / 2 - top + static_cast<int>(std::lround(shift)) + edge,
               look.bmWidth, look.bmHeight - 2 * edge, from, 0, edge, SRCCOPY);
        SelectObject(from, old);
        DeleteDC(from);
    };
    for (size_t i = 0; i < drag.rows.size(); ++i) if (i != drag.from) picture(i, drag.shifts[i], 0);
    {
        Graphics canvas(dc);
        smooth(canvas);
        RECT card = drag.rows[drag.from];
        OffsetRect(&card, -left, static_cast<int>(std::lround(drag.at)) - top);
        InflateRect(&card, s(8), 0);
        const double more = (drag.larger - 1) / 2;
        InflateRect(&card, static_cast<int>(std::lround((card.right - card.left) * more)), static_cast<int>(std::lround((card.bottom - card.top) * more)));
        if (!g->theme.highContrast) {
            dobra::shadow(canvas, exact(card), f(14), f(16), f(8), 0x000000, g->theme.light ? 0.16 : 0.42);
            dobra::shadow(canvas, exact(card), f(14), f(3), f(1), 0x000000, g->theme.light ? 0.08 : 0.22);
        }
        box(canvas, card, 14, g->theme.window, g->theme.border);
    }
    picture(drag.from, drag.at, s(2));
}

// The handle is moved by the mouse, and moves its row with the arrows.
bool gripped(HWND window, const Item& item, UINT message, WPARAM w, LPARAM l, LRESULT& answer) {
    answer = 0;
    Drag& drag = g->drag;
    const HWND other = item.look == L"up" ? (&item)[1].window : (&item)[-1].window;
    switch (message) {
    case WM_GETDLGCODE: answer = DLGC_BUTTON | DLGC_WANTARROWS; return true;
    case WM_KEYDOWN:
        if (w != VK_UP && w != VK_DOWN) return false;
        if (!drag.active) tell(item.id, w == VK_UP ? L"-1" : L"1");
        return true;
    case WM_SETCURSOR: SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_SIZENS))); answer = TRUE; return true;
    case BM_CLICK: // a screen reader presses it
        if (!drag.active) tell(item.id, item.look == L"up" ? L"-1" : L"1");
        return true;
    case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK:
        if (drag.active) return true;
        SetFocus(window);
        drag.grip = window;
        drag.start = mouseOnPage(window, l);
        SetCapture(window);
        return true;
    case WM_MOUSEMOVE:
        if (GetCapture() != window || drag.grip != window || drag.settling) return false;
        if (!drag.active && std::abs(mouseOnPage(window, l) - drag.start) >= s(3)) liftRows();
        if (drag.active) dragTo(mouseOnPage(window, l) - drag.start);
        return true;
    case WM_LBUTTONUP: letGo(true); if (GetCapture() == window) ReleaseCapture(); return true;
    case WM_CAPTURECHANGED: letGo(false); return false;
    case WM_SETFOCUS: case WM_KILLFOCUS: case WM_MOUSELEAVE: InvalidateRect(other, nullptr, FALSE); return false;
    default: return false;
    }
}

// The width a control asks for in its row.
int widthOf(const Item& item, int room) {
    switch (item.kind) {
    case Kind::Switch: return s(kSwitchWide) + (item.word.empty() ? 0 : s(9) + measure(item.word, Strong).cx + 1);
    case Kind::Button: case Kind::Recorder: {
        if (isChip(item)) return measure(item.badge, Notice).cx + s(12 + 2 + kChipCross) + 1;
        if (isQuiet(item)) return measure(item.text, Small).cx + 1;
        if (isIcon(item)) return s(isAdd(item) ? 52 : isMinus(item) ? 28 : 32);
        if (isBack(item)) return s(46);
        if (isPrimary(item)) return (std::max)(s(144), static_cast<int>(measure(item.text, Action).cx) + s(24 + 13 + 26 + 24)); // the arrow has air around its disc
        const int wider = item.kind == Kind::Recorder ? static_cast<int>(measure(item.value, Strong).cx) : 0; // it does not move while it records
        return (std::max)(wider, static_cast<int>(measure(item.text, Strong).cx)) + s(item.look == L"add" ? 52 : 30);
    }
    case Kind::Status: return measure(item.text, wordsOf(item)).cx + markRoom(item) + 1;
    default: return (std::max)(s(120), (std::min)(s(item.width), room - s(176))); // the words beside a field keep some room
    }
}

// How wide a capsule is with the tabs from `first` to `last`, and how much there is around the words of each: less, when there is no room.
int capsuleWidth(const std::vector<Item>& items, size_t first, size_t last, int room, int& around) {
    int words = 0;
    for (size_t i = first; i <= last; ++i) words += measure(items[i].text, Strong).cx;
    const int count = static_cast<int>(last - first) + 1, edges = s(8) + s(1) * (count - 1);
    around = (std::max)(s(8), (std::min)(s(30), (room - edges - words) / count));
    return words + around * count + edges;
}

// Lays out the regular page items (neither story nor footer) between `left` and `right`, starting at `startY`. `aside`: the ones under the story,
// or else the others.
int placeFlow(std::vector<Item>& items, int left, int right, int startY, bool twoColumn = true, bool aside = false) {
    const int wide = (std::max)(s(180), right - left);
    int y = startY, panel = -1;
    bool openRow = false, lineRow = false, follows = false; // a row without a card; with a line below it; a row came just before
    bool hasAny = false;
    std::wstring mark;
    int icon = 0;
    std::vector<Panel> capsules; // and thin lines, of the rows of a card: they go over it
    const auto endRow = [&] {
        if (panel < 0) return;
        y += 1;
        Panel row;
        static_cast<RECT&>(row) = {left, panel, right, y};
        row.open = openRow;
        row.line = lineRow;
        row.mark = mark;
        row.icon = icon;
        g->panels.push_back(row);
        g->panels.insert(g->panels.end(), capsules.begin(), capsules.end());
        capsules.clear();
        panel = -1;
        follows = true;
    };
    const auto endPanel = [&] { endRow(); follows = false; };
    const auto beginRow = [&](const std::wstring& surface = L"", const std::wstring& with = L"") {
        const bool line = surface == L"line", afterLine = lineRow;
        endRow();
        if (follows && !(line && afterLine)) y += s(isDense() ? 8 : 10);
        if (!hasAny && !g->setupMode) y += s(8);
        openRow = !surface.empty();
        lineRow = line;
        mark = with;
        icon = 0;
        panel = y;
        y += 1;
    };
    const auto words = [&](Item& item, Face face, int x, int width) {
        const SIZE size = measure(item.text, face, width);
        item.at = {x, y, x + width, y + size.cy};
        y += size.cy;
    };
    const auto isHere = [&](size_t i) { return i < items.size() && !items[i].story && !items[i].footer && items[i].aside == aside; };
    const auto capsule = [&](size_t first, size_t last, int x, int top, int wideOne, int around) { // the place of each, from the top of the capsule
        Panel behind;
        static_cast<RECT&>(behind) = {x, top, x + wideOne, top + s(kTabsHeight)};
        behind.capsule = true;
        for (int at = x + s(4); first <= last; ++first) {
            const int each = static_cast<int>(measure(items[first].text, Strong).cx) + around;
            items[first].at = {at, top + s(4), at + each, top + s(kTabsHeight - 4)};
            at += each + s(1);
        }
        return behind;
    };
    for (size_t i = 0; i < items.size(); ++i) {
        Item& item = items[i];
        if (!isHere(i)) continue;
        switch (item.kind) {
        case Kind::Subtitle: y += s(8); words(item, Body, left, wide); follows = true; break;
        case Kind::Note: {
            endPanel();
            const bool underGroupOnly = i > 0 && items[i - 1].kind == Kind::Group;
            const bool underGroupButton = i > 1 && items[i - 1].kind == Kind::Button && items[i - 2].kind == Kind::Group;
            y += underGroupOnly ? -s(4) : underGroupButton ? -s(4)
                : s(!hasAny ? 12 : g->setupMode && item.look == L"switch" ? kRing + 1 : onPage(L"appearance") && item.look != L"group" ? 13 : onPage(L"confirmations") && i > 0 && isOpen(items[i - 1]) ? 6 : 8);
            words(item, faceOfNote(item), left, wide);
            if (isHere(i + 1) && (items[i + 1].kind == Kind::Title || items[i + 1].kind == Kind::Option || items[i + 1].kind == Kind::Keys))
                y += s(aside ? 15 : isPrivacy() ? 16 : item.look == L"group" && onPage(L"appearance") ? 13 : 10);
            break;
        }
        case Kind::Tab: { // the page has a part for each, and at the other end what is of all of them
            endPanel();
            y += s(hasAny ? 10 : g->setupMode ? 0 : 8);
            size_t last = i;
            while (last + 1 < items.size() && sameTabs(items[last + 1], item)) ++last;
            int edge = right, around = 0;
            if (isHere(last + 1) && items[last + 1].kind == Kind::Button) {
                Item& button = items[last + 1];
                const int high = s(isAdd(button) ? 36 : 32), top = y + (s(kTabsHeight) - high) / 2;
                button.at = {right - widthOf(button, wide), top, right, top + high};
                edge = button.at.left - s(kPad);
                InflateRect(&button.at, s(kRing), s(kRing));
            }
            const int whole = capsuleWidth(items, i, last, edge - left, around);
            g->panels.push_back(capsule(i, last, left, y, whole, around));
            y += s(kTabsHeight);
            i = edge == right ? last : last + 1;
            follows = true;
            lineRow = false;
            break;
        }
        case Kind::Ring:
            endPanel();
            y += s(hasAny ? 10 : 0);
            item.at = {left, y, left + s(122), y + s(122)};
            y += s(122 + 7);
            follows = true;
            break;
        case Kind::Scene: {
            endPanel();
            int h = item.look == L"completion"
                ? (twoColumn ? s(220) : s(180))
                : item.look == L"calculator"
                    ? (twoColumn ? s(354) : s(188))
                    : (twoColumn ? s(348) : s(224));
            if (item.look == L"calendar") { // the first step has nothing to scroll to
                RECT page;
                GetClientRect(g->page, &page);
                h = (std::max)(s(160), (std::min)(h, static_cast<int>(page.bottom) - y - s(20)));
            }
            if (item.look == L"calculator" && twoColumn) { // room for its shadow, when that brings no scroll
                RECT page;
                GetClientRect(g->page, &page);
                h = (std::max)(h, (std::min)(h + s(20), static_cast<int>(page.bottom) - y - s(20)));
            }
            item.at = {left, y, right, y + h};
            y += h;
            break;
        }
        case Kind::Group: {
            endPanel();
            y += s(hasAny ? (i > 0 && items[i - 1].kind == Kind::Subtitle ? 12 : 18) : g->setupMode ? 4 : 8);
            const bool disc = !item.mark.empty() && item.mark != L"lock";
            item.at = {left, y - s(2), right, y + s(disc ? 22 : 18)};
            int after = disc ? 31 : 24;
            if (isHere(i + 1) && items[i + 1].kind == Kind::Button) {
                Item& button = items[++i];
                const int width = widthOf(button, wide), high = s(isAdd(button) ? 36 : 32);
                item.at = {left, y + (high - s(20)) / 2, right - width - s(kPad), y + (high + s(20)) / 2};
                button.at = {right - width, y, right, y + high};
                InflateRect(&button.at, s(kRing), s(kRing));
                y += high - s(20);
                after = 28;
            }
            y += s(after);
            break;
        }
        case Kind::Button: { // by itself, below the rows
            endPanel();
            y += s(12);
            item.at = {left, y, left + widthOf(item, wide), y + s(32)};
            InflateRect(&item.at, s(kRing), s(kRing));
            y += s(32);
            break;
        }
        case Kind::Option: {
            beginRow();
            const int room = wide - 2 - s(kPad * 3 + 18) - (!item.look.empty() ? s(kSampleWide + kPad + 4) : onPage(L"actions") ? s(28 + kPad) : 0);
            const int text = measure(item.text, Heading).cy + measure(item.detail, Small, room).cy + (item.detail.empty() ? 0 : titleGap());
            const int height = (std::max)(item.look.empty() ? s(50) : s(71), text + s(isDense() ? 15 : 22));
            item.at = {left + 1, y, right - 1, y + height};
            y += height;
            break;
        }
        case Kind::Keys: {
            endPanel();
            if (!hasAny && !g->setupMode) y += s(8);
            const bool roomy = twoColumn && isHere(i + 1) && isSpoken(items[i + 1]); // small keys have the room of the large ones there
            const int high = s(isCompact(item, wide) && !roomy ? 112 : 156);
            item.at = {left, y, right, y + high};
            y += high;
            follows = true;
            lineRow = false;
            break;
        }
        case Kind::Title: {
            Item& detail = items[i + 1];
            size_t first = i + 2, end = first;
            if (isSpoken(item)) { // as tall for all that it says, so that the keys above it stay where they are
                y += s(4);
                beginRow(L"", item.mark);
                Item* button = isHere(first) && items[first].kind == Kind::Button ? &items[first] : nullptr;
                const int x = left + s(kPad + 26 + 12), room = (std::max)(1, right - s(kPad) - x);
                const SIZE title = measure(item.text, Action, room), below = measure(detail.text, Small, room);
                const int text = title.cy + (below.cy ? s(4) + below.cy : 0) + (button ? s(9 + 32) : 0), height = (std::max)(s(108) - 2, text + s(2 * kPad));
                const int top = y + (height - text) / 2;
                icon = top - s(3) - panel;
                item.at = {x, top, x + room, top + title.cy};
                detail.at = {x, item.at.bottom + s(4), x + room, item.at.bottom + s(4) + below.cy};
                if (button) {
                    const int from = (below.cy ? detail.at.bottom : item.at.bottom) + s(9);
                    button->at = {x, from, x + (std::min)(widthOf(*button, room), room), from + s(32)};
                    InflateRect(&button->at, s(kRing), s(kRing));
                    ++i;
                }
                y += height;
                ++i;
                break;
            }
            const auto isBar = [](const Item& item) { return item.kind == Kind::Progress || item.kind == Kind::Level; };
            Item* progress = first < items.size() && isBar(items[first]) ? &items[first] : nullptr;
            if (progress) end = ++first;
            Item *before = nullptr, *grip = nullptr; // what is before the words: a switch, or the handle of the row
            const bool open = !item.surface.empty() && !goesOn(item), bare = item.surface == L"bare";
            for (; isHere(end) && items[end].kind >= Kind::Switch && items[end].kind <= Kind::Status && items[end].kind != Kind::Option && !items[end].wide; ++end) {
                if (items[end].kind == Kind::Switch && items[end].lead) before = &items[end];
                if (items[end].kind == Kind::Handle && !grip) grip = &items[end];
            }
            // A card of many rows: there is as much of it over the first as under the last.
            const bool isNext = goesOn(item) && panel >= 0, hasNext = isHere(end) && goesOn(items[end]), shared = isNext || hasNext;
            if (!isNext) {
                beginRow(open ? item.surface : L"", item.mark);
                if (bare && isHere(first) && items[first].kind == Kind::Tab) y += s(8); // it begins another part of the page
                if (shared) y += s(kPad) - 1;
            } else if (item.surface == L"parted") {
                Panel rule;
                static_cast<RECT&>(rule) = {left + s(kPad), y + s(kPad), right - s(kPad), y + s(kPad) + (std::max)(1, s(1))};
                rule.open = rule.line = rule.shared = true;
                capsules.push_back(rule);
                y = rule.bottom + s(kPad);
            } else {
                y += s(item.surface == L"inline" ? 6 : std::any_of(items.begin() + first, items.begin() + end, [](const Item& control) { return control.kind == Kind::Tab; }) ? kPad : 9);
            }
            const size_t drawn = capsules.size();
            for (size_t k = first; k < end; ++k) items[k].shared = shared;
            const bool chips = shared && first < end && isChip(items[first]);
            item.dim = detail.dim = false;
            detail.shared = shared;
            if (chips || item.surface == L"inline") { // from the left, one after the other
                const int from = left + s(kPad), to = right - s(kPad);
                int x = from;
                item.at = detail.at = {x, y, x, y};
                if (chips) {
                    for (size_t k = first; k < end; ++k) {
                        const int width = (std::min)(widthOf(items[k], wide), to - from);
                        if (x > from && x + width > to) { x = from; y += s(kChipHigh + 6); }
                        items[k].at = {x, y, x + width, y + s(kChipHigh)};
                        x += width + s(6);
                    }
                    y += s(kChipHigh);
                } else {
                    const auto inLine = [&](Item& one, const SIZE& size) {
                        one.at = {x, y + (s(32) - size.cy) / 2, x + size.cx, y + (s(32) - size.cy) / 2 + size.cy};
                        x += size.cx + s(8);
                    };
                    const SIZE title = measure(item.text, Body), after = measure(detail.text, Small);
                    inLine(item, {title.cx + s(2), title.cy});
                    for (size_t k = first; k < end; ++k) {
                        inLine(items[k], {s(items[k].width), s(32)});
                        if (!items[k].enabled) item.dim = detail.dim = true;
                    }
                    inLine(detail, {after.cx + s(2), after.cy});
                    y += s(32);
                }
                if (!hasNext) y += s(kPad) - 1;
                i = end - 1;
                break;
            }
            for (size_t k = first; k < end; ++k) items[k].inRow = items[k].kind == Kind::Status && item.surface == L"line" && isProviders();
            detail.wide = bare && before && item.text.empty(); // the words of the switch
            if (bare && item.text.empty() && !progress && !before && !grip) { // everything from the left, one after the other
                int x = left, high = 0;
                const auto nextLine = [&] { if (x > left) { y += high + s(6); x = left; } };
                const bool hasButton = std::any_of(items.begin() + first, items.begin() + end, [](const Item& control) { return control.kind != Kind::Status; });
                high = s(!hasButton ? 0 : isQuiet(items[first]) ? 26 : 32);
                item.at = {left, y, left, y};
                detail.at = item.at;
                if (!detail.text.empty()) {
                    const bool alone = first == end;
                    const SIZE words = measure(detail.text, Small, alone || measure(detail.text, Small).cx > wide ? wide : 0);
                    const int tall = (std::max)(high, static_cast<int>(words.cy));
                    detail.at = {left, y + (tall - words.cy) / 2, (std::min)(left + words.cx + 1, static_cast<LONG>(right)), y + (tall - words.cy) / 2 + words.cy};
                    high = tall;
                    x = detail.at.right + s(8);
                }
                for (size_t k = first; k < end; ++k) {
                    Item& control = items[k];
                    const bool link = control.kind == Kind::Button && control.look == L"link";
                    const int asks = link ? static_cast<int>(measure(control.text, Strong).cx) + s(16 - 2 * kRing) : widthOf(control, wide);
                    if (x + (std::min)(asks, s(160)) > right) nextLine();
                    const int width = (std::min)(asks, right - x);
                    const int tall = control.kind == Kind::Status ? stateHeight(control, width) : s(isQuiet(control) ? 26 : 32);
                    high = (std::max)(high, tall);
                    control.at = {x, y + (high - tall) / 2, x + width, y + (high - tall) / 2 + tall};
                    if (isButton(control)) InflateRect(&control.at, s(kRing), s(kRing));
                    x += width + s(link ? 2 * kRing : kPad);
                }
                y += high;
                i = end - 1;
                break;
            }
            const int inner = open ? 0 : s(kPad);
            const int x = left + inner + (before ? s(kSwitchWide + 9) : grip ? s(30 + 12) : !item.mark.empty() ? s(39) : 0);
            const bool notice = bare && !before && !grip && item.mark.empty() && first == end && detail.text.empty();
            item.wide = notice;
            Item* under = nullptr; // the capsule, when it does not fit beside the words
            int edge = right - inner, tallest = 0;
            const auto isBeside = [&](const Item& control) { return control.kind != Kind::Tab && control.kind != Kind::Handle && &control != before; };
            // In such a card, words that would have a switch before them or two buttons beside them have a line of their own.
            const bool apart = shared && !detail.text.empty() && !item.text.empty()
                && (before || std::count_if(items.begin() + first, items.begin() + end, isBeside) > 1);
            for (size_t k = end; k-- > first;) {
                Item& control = items[k];
                if (&control == before) { tallest = (std::max)(tallest, s(kSwitchHigh)); continue; }
                if (control.kind == Kind::Handle) { tallest = (std::max)(tallest, s(44)); continue; }
                if (control.kind == Kind::Tab) {
                    size_t begins = k;
                    while (begins > first && sameTabs(items[begins - 1], control)) --begins;
                    int around = 0;
                    const int asks = capsuleWidth(items, begins, k, wide, around);
                    if (edge - asks - s(kPad) < x + (std::min)(static_cast<int>(measure(item.text, Heading).cx), wide / 2)) {
                        under = &items[begins];
                    } else {
                        capsules.push_back(capsule(begins, k, edge - asks, 0, asks, around));
                        capsules.back().shared = shared;
                        edge -= asks + s(12);
                        tallest = (std::max)(tallest, s(kTabsHeight - (bare || shared ? 0 : 16)));
                    }
                    k = begins;
                    continue;
                }
                const bool fills = item.text.empty() && (control.kind == Kind::Status || (shared && control.kind == Kind::Text && detail.text.empty()));
                const int width = fills ? edge - x : (std::max)(0, (std::min)(widthOf(control, wide - s(2 * kPad)), edge - x));
                const int height = control.kind == Kind::Switch ? s(kSwitchHigh) : control.kind == Kind::Status ? stateHeight(control, width) : s(32);
                control.at = {edge - width, 0, edge, height};
                edge -= width + s(k > first && isIcon(control) && isIcon(items[k - 1]) ? 2 * kRing : shared ? 8 : 12); // of the same family
                tallest = (std::max)(tallest, height);
            }
            // A state and the buttons that leave the words no room go below them.
            const int asked = (std::max)(measure(item.text, Heading).cx, apart ? 0 : measure(detail.text, Small).cx);
            const bool lower = !item.text.empty() && edge - x < (std::min)(s(170), asked) && std::count_if(items.begin() + first, items.begin() + end, isBeside) > 1;
            if (lower) {
                edge = right - inner;
                tallest = before ? s(kSwitchHigh) : grip ? s(44) : 0;
            }
            const int room = (std::max)(1, edge - x); // the words keep the same margin on the right as on the left
            const SIZE title = measure(item.text, notice ? Notice : Heading, room), below = measure(detail.text, detail.wide ? Body : Small, apart ? right - left - 2 * inner : room);
            Item* field = isHere(end) && items[end].wide && items[end].kind == Kind::Recorder ? &items[end] : nullptr;
            const bool wave = progress && progress->kind == Kind::Level && g->setupMode;
            const int gap = title.cy && below.cy && !apart ? titleGap() : 0;
            const int text = title.cy + gap + (apart ? 0 : below.cy) + (wave ? s(66) : progress ? s(11) : 0);
            const int height = shared ? (std::max)(text, tallest) : bare ? (std::max)(text + s(item.mark.empty() ? 0 : 8), tallest)
                : field ? (std::max)(text, tallest) + s(12 + 10)
                : isPrivacy() ? (std::max)(text, tallest) + s(detail.text.empty() ? 18 : 22)
                : (std::max)(open ? s(isPermissions() ? 69 : 65) : s(48), (std::max)(text + s(isDense() ? 15 : 22), tallest + s(16)));
            const int down = field ? s(1) : 0; // the space over the words is a little more than what is under them
            const int top = y + (height - text) / 2 + down;
            item.at = {x, top, x + room, top + title.cy};
            detail.at = {x, top + title.cy + gap, x + room, top + title.cy + gap + below.cy};
            if (apart) detail.at = {left + inner, y + height + s(6), right - inner, y + height + s(6) + below.cy};
            if (progress) progress->at = {x, detail.at.bottom + s(wave ? 4 : 7), x + room, detail.at.bottom + s(wave ? 66 : 11)};
            for (size_t k = first; k < end; ++k) {
                Item& control = items[k];
                if (lower && isBeside(control)) continue;
                if (control.kind == Kind::Tab) { if (!under) OffsetRect(&control.at, 0, y + (height - s(kTabsHeight)) / 2); continue; }
                if (control.kind == Kind::Handle) {
                    const int middle = y + height / 2, half = s(22);
                    const bool up = control.look == L"up";
                    control.at = {left + inner, up ? middle - half : middle, left + inner + s(30), up ? middle : middle + half};
                    continue;
                }
                if (&control == before) control.at = {left + inner, 0, left + inner + widthOf(control, wide), s(kSwitchHigh)};
                OffsetRect(&control.at, 0, y + (height - control.at.bottom) / 2 + down);
                if (control.kind == Kind::Switch || isButton(control)) InflateRect(&control.at, s(kRing), s(kRing));
            }
            for (size_t k = drawn; k < capsules.size(); ++k) OffsetRect(&capsules[k], 0, y + (height - s(kTabsHeight)) / 2);
            y += height - (wave ? s(8) : 0); // it has air of its own around it
            if (aside && bare && item.text.empty() && !g->setup().asks) y += s(7); // the button of the test is farther from the switches than they are from one another
            if (lower) {
                const bool hasButton = std::any_of(items.begin() + first, items.begin() + end, [](const Item& control) { return isButton(control); });
                int at = x, high = 0, all = -s(12);
                for (size_t k = first; k < end; ++k) if (isBeside(items[k])) all += widthOf(items[k], wide - s(2 * kPad)) + s(12);
                y += s(shared ? 6 : bare ? 0 : -4);
                for (size_t k = first; k < end; ++k) {
                    Item& control = items[k];
                    if (!isBeside(control)) continue;
                    const int width = (std::min)(widthOf(control, wide - s(2 * kPad)), right - inner - x);
                    if (at > x && at + width > right - inner) { y += high + s(6); at = x; high = 0; }
                    const int tall = control.kind == Kind::Switch ? s(kSwitchHigh) : control.kind != Kind::Status ? s(32)
                        : (std::max)(s(19), stateHeight(control, width));
                    const bool alone = control.look == L"accent" && all > right - inner - x; // the recommendation: the state stays by its buttons
                    high = (std::max)({high, tall, s(hasButton && !alone ? 32 : 0)});
                    control.at = {at, y + (high - tall) / 2, at + width, y + (high - tall) / 2 + tall};
                    if (control.kind == Kind::Switch || isButton(control)) InflateRect(&control.at, s(kRing), s(kRing));
                    at += alone ? right : width + s(12);
                }
                y += high + s(bare || shared ? 0 : kPad);
            }
            if (under) {
                size_t begins = static_cast<size_t>(under - items.data()), last = begins;
                while (last + 1 < end && sameTabs(items[last + 1], *under)) ++last;
                int around = 0;
                const int whole = capsuleWidth(items, begins, last, right - inner - x, around);
                y += s(bare || shared ? 6 : 0);
                capsules.push_back(capsule(begins, last, x, y, whole, around));
                capsules.back().shared = shared;
                y += s(kTabsHeight + (bare || shared ? 0 : kPad));
            }
            if (apart) {
                OffsetRect(&detail.at, 0, y + s(6) - detail.at.top);
                y = detail.at.bottom;
            }
            if (field) {
                Item& hint = items[end + 1];
                field->at = {x, y, right - inner, y + s(44)};
                InflateRect(&field->at, s(kRing), s(kRing));
                y += s(44 + 10);
                const SIZE size = measure(hint.text, Small, right - inner - x);
                hint.at = {x, y, right - inner, y + size.cy};
                y += size.cy + s(kPad);
                end += 2;
            }
            for (; isHere(end) && isBelow(items[end].kind); ++end) {
                Item& wideItem = items[end];
                const int high = wideItem.kind == Kind::Search ? s(32) : wideItem.kind == Kind::Found ? s(32) * (std::max)(1, wideItem.width) + s(8)
                    : (std::max)(1, wideItem.width) * static_cast<int>(measure(L"Ág", Body).cy) + s(16);
                wideItem.at = {x, y, right - s(kPad), y + high};
                y += high + s(wideItem.kind == Kind::Search ? 8 : kPad);
            }
            if (shared && !hasNext) y += s(kPad) - 1;
            i = end - 1;
            break;
        }
        default: break;
        }
        hasAny = true;
    }
    endPanel();
    return y;
}

void place() {
    if (g->drag.active) return; // the window changed under the mouse: the rows go back to a page that is laid out then
    std::vector<Item>& items = g->items();
    g->panels.clear();
    if (g->setupMode) {
        RECT mainRect;
        GetClientRect(g->main, &mainRect);
        const bool wide = (mainRect.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff;
        const int footMargin = s(wide ? settings_setup::kSetupFooterMarginWide : settings_setup::kSetupFooterMarginNarrow);
        const int footWide = (std::max)(s(200), static_cast<int>(mainRect.right) - 2 * footMargin);

        // Compute footer height and lay out footer items on g->main.
        int noticeH = 0;
        for (const Item& item : items) {
            if (item.footer && item.kind == Kind::Status && !item.text.empty()) {
                const int textW = footWide - (item.look == L"plain" ? 0 : s(22));
                noticeH = measure(item.text, Body, textW).cy + s(10);
            }
        }
        const bool goesOn = std::any_of(items.begin(), items.end(), [](const Item& item) { return isPrimary(item); });
        const int btnRowH = s(goesOn ? 48 : 32);
        g->footerHeight = s(8) + noticeH + btnRowH + s(kFooterBottom);
        int fy = mainRect.bottom - g->footerHeight + s(8);
        for (Item& item : items) {
            if (!item.footer || item.kind != Kind::Status) continue;
            if (item.text.empty()) { item.at = {footMargin, fy, footMargin, fy}; continue; }
            const int h = measure(item.text, Body, footWide - (item.look == L"plain" ? 0 : s(22))).cy;
            item.at = {footMargin, fy, mainRect.right - footMargin, fy + h};
            fy += h + s(10);
        }
        const int rowTop = mainRect.bottom - s(kFooterBottom) - btnRowH;
        const int rowMid = rowTop + btnRowH / 2;
        int leftX = footMargin;
        std::vector<Item*> rightButtons;
        for (Item& item : items) {
            if (!item.footer || item.kind == Kind::Status) continue;
            if (item.leftSide) {
                if (item.kind == Kind::FooterHint) {
                    int w = 0;
                    for (const auto& k : item.choices) w += measure(k.second, Small).cx + s(17);
                    w += s(6) + measure(item.text, Small).cx + s(4);
                    const int h = s(28);
                    item.at = {leftX, rowMid - h / 2, leftX + w, rowMid - h / 2 + h};
                    leftX += w + s(12);
                } else {
                    const int w = widthOf(item, footWide), h = s(isBack(item) ? 46 : 32);
                    item.at = {leftX, rowMid - h / 2, leftX + w, rowMid - h / 2 + h};
                    InflateRect(&item.at, s(kRing), s(kRing));
                    leftX = item.at.right + s(12);
                }
            } else {
                rightButtons.push_back(&item);
            }
        }
        int rightTotal = 0;
        std::vector<int> rightWidths;
        for (const Item* btn : rightButtons) {
            const int w = widthOf(*btn, footWide);
            rightWidths.push_back(w);
            rightTotal += w + s(2 * kRing);
        }
        if (rightButtons.size() > 1) rightTotal += s(14 - 2 * kRing) * static_cast<int>(rightButtons.size() - 1);
        int rx = mainRect.right - footMargin + s(kRing) - rightTotal; // the room for the focus mark is past the margin
        for (size_t idx = 0; idx < rightButtons.size(); ++idx) {
            Item& btn = *rightButtons[idx];
            const int w = rightWidths[idx], h = s(isPrimary(btn) ? 48 : 32);
            btn.at = {rx + s(kRing), rowMid - h / 2, rx + s(kRing) + w, rowMid - h / 2 + h};
            InflateRect(&btn.at, s(kRing), s(kRing));
            rx = btn.at.right + s(14 - 2 * kRing);
        }

        // Position header progress control and page container.
        const int headerH = s(settings_setup::kSetupHeader);
        if (g->setupProgress) {
            const int count = (std::max)(1, g->setup().total);
            const int progW = s(29 + (count - 1) * 13 + 8);
            SetWindowPos(g->setupProgress, nullptr, mainRect.right - s(34) - progW, (headerH - s(20)) / 2, progW, s(20),
                         SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        }
        const int pageH = (std::max)(0, static_cast<int>(mainRect.bottom) - headerH - g->footerHeight);
        SetWindowPos(g->page, nullptr, 0, headerH, mainRect.right + GetSystemMetricsForDpi(SM_CXVSCROLL, GetDpiForWindow(g->page)),
                     pageH, SWP_NOZORDER | SWP_NOACTIVATE);

        // Lay out story + controls inside g->page.
        const int side = s(wide ? settings_setup::kSetupSideWide : settings_setup::kSetupSideNarrow);
        const int pageW = static_cast<int>(mainRect.right);
        const auto layoutStory = [&](int sx, int sw, int sy) -> int {
            int y = sy, after = 0;
            const bool asks = g->setup().asks;
            for (Item& item : items) {
                if (!item.story) continue;
                const Face face = storyFace(item);
                int high = measure(item.text, face).cy;
                if (asks && item.kind == Kind::StoryDetail) high = s(kRequestHigh);
                else high += (item.kind == Kind::StoryTitle ? titlePitch(face) : storyPitch(face)) * static_cast<int>(titleLines(item.text, face, sw).size() - 1);
                item.at = {sx, y, sx + sw, y + high};
                after = s(item.kind == Kind::StoryTitle ? (asks ? 11 : 13) : item.kind == Kind::StoryBody ? (asks ? 2 : 16) : 10);
                y += high + after;
            }
            return y - after;
        };

        const bool hasAside = std::any_of(items.begin(), items.end(), [](const Item& item) { return item.aside; });
        if (wide) {
            const int storyW = s(g->setup().storyWidth);
            int storyEnd = layoutStory(side, storyW, s(8));
            if (hasAside) storyEnd = placeFlow(items, side, side + storyW, storyEnd + s(g->setup().asks ? 3 : 17), true, true);
            const size_t asidePanels = g->panels.size();
            const int ctrlLeft = side + storyW + s(settings_setup::kSetupColumnGap);
            const int ctrlRight = pageW - side;
            const int ctrlEnd = placeFlow(items, ctrlLeft, ctrlRight, s(8), true);
            const int storyH = storyEnd - s(8), ctrlH = ctrlEnd - s(8);
            const int visibleH = pageH - s(goesOn ? 28 : 28 + 16); // the middle of the Mac's: 368 points of the window as it opens, in every step
            // Center the story inside the visible viewport so long scrollable stages (like Providers) never push the story off screen.
            const int storyShift = (std::max)(0, (visibleH - storyH) / 2);
            const int ctrlShift = ctrlH < visibleH ? (visibleH - ctrlH) / 2 : 0;
            if (storyShift > 0) {
                for (Item& item : items) if (item.story || item.aside) OffsetRect(&item.at, 0, storyShift);
                for (size_t i = 0; i < asidePanels; ++i) OffsetRect(&g->panels[i], 0, storyShift);
            }
            if (ctrlShift > 0) {
                for (Item& item : items) if (!item.story && !item.aside && !item.footer) OffsetRect(&item.at, 0, ctrlShift);
                for (size_t i = asidePanels; i < g->panels.size(); ++i) OffsetRect(&g->panels[i], 0, ctrlShift);
            }
            // What fits has no scroll bar: only the room left under it gets smaller.
            const int shown = (std::max)(storyEnd + storyShift, ctrlEnd + ctrlShift);
            g->height = shown + s(4) <= pageH ? (std::min)(shown + s(16), pageH) : shown + s(16);
        } else {
            int storyEnd = layoutStory(side, pageW - 2 * side, s(8));
            if (hasAside) storyEnd = placeFlow(items, side, pageW - side, storyEnd + s(g->setup().asks ? 3 : 17), false, true);
            const int ctrlEnd = placeFlow(items, side, pageW - side, storyEnd + s(18), false);
            g->height = ctrlEnd + s(20);
        }
    } else {
        g->footerHeight = std::any_of(items.begin(), items.end(), [](const Item& item) { return item.footer; }) ? s(kFooter) : 0;
        RECT mainRect;
        GetClientRect(g->main, &mainRect);
        SetWindowPos(g->page, nullptr, 0, s(kPageTop), mainRect.right + GetSystemMetricsForDpi(SM_CXVSCROLL, GetDpiForWindow(g->page)),
                     (std::max)(0, static_cast<int>(mainRect.bottom) - s(kPageTop) - g->footerHeight), SWP_NOZORDER | SWP_NOACTIVATE);
        int edge = mainRect.right - s(kFooterSide);
        for (Item& item : items) {
            if (!item.footer) continue;
            const int width = widthOf(item, mainRect.right - 2 * s(kFooterSide)), top = mainRect.bottom - s(kFooterBottom + 32);
            item.at = {edge - width, top, edge, top + s(32)};
            InflateRect(&item.at, s(kRing), s(kRing));
            edge -= width + s(9);
        }
        RECT c;
        GetClientRect(g->page, &c);
        g->height = placeFlow(items, s(kSide), c.right - s(kSide), 0) + s(kSide);
    }

    RECT c;
    GetClientRect(g->page, &c);
    // Before the controls move, so that they move once.
    g->scroll = (std::max)(0, (std::min)(g->scroll, g->height - static_cast<int>(c.bottom)));
    HDWP pageMoves = BeginDeferWindowPos(static_cast<int>(items.size()));
    HDWP mainMoves = BeginDeferWindowPos(static_cast<int>(items.size()));
    for (const Item& item : items) {
        if (!item.window) continue;
        RECT r = item.at;
        if (item.kind == Kind::Found) r = inset(r, s(4)); // the box is the page's, round corners included
        else if (isTall(item.kind)) r = {r.left + s(11), r.top + s(8), r.right - s(5), r.bottom - s(8)};
        else if (isField(item)) { // and here only the line of text is the control
            const int line = measure(L"Ág", Body).cy;
            r = {r.left + s(11), (r.top + r.bottom - line) / 2, r.right - s(11), (r.top + r.bottom - line) / 2 + line};
        }
        const bool says = item.kind == Kind::Scene
            || !(item.text.empty() && (item.kind == Kind::Title || item.kind == Kind::Detail || item.kind == Kind::Status));
        const int height = item.kind == Kind::List ? s(34) * (static_cast<int>(item.choices.size()) + 1) : r.bottom - r.top;
        const int top = item.footer ? r.top : r.top - g->scroll;
        HDWP& batch = item.footer ? mainMoves : pageMoves;
        batch = DeferWindowPos(batch, item.window, nullptr, r.left, top, r.right - r.left, height,
                               SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS | (says ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
    }
    EndDeferWindowPos(pageMoves);
    EndDeferWindowPos(mainMoves);
    scrollTo(g->scroll);
    if (g->setupMode) RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN); // each control has a part of the light of the window
    else InvalidateRect(g->page, nullptr, FALSE);
}

void placeTabs() {
    if (g->setupMode) {
        if (!g->pages.empty()) place();
        return;
    }
    RECT c;
    GetClientRect(g->main, &c);
    std::vector<int> widths;
    int words = 0;
    for (HWND tab : g->tabs) { widths.push_back(measure(textOf(tab), Strong).cx); words += widths.back(); }
    const int count = static_cast<int>(g->tabs.size()), room = c.right - 2 * s(kSide) - s(8) - s(1) * (count - 1);
    const int around = count ? (std::max)(0, (std::min)(s(30), (room - words) / count)) : 0; // the Mac's, while it fits
    const int whole = words + around * count + s(8) + s(1) * (count - 1);
    g->bar = {(c.right - whole) / 2, s(kTabsTop), (c.right - whole) / 2 + whole, s(kTabsTop + kTabsHeight)};
    int x = g->bar.left + s(4);
    for (int i = 0; i < count; ++i) {
        SetWindowPos(g->tabs[i], nullptr, x, s(kTabsTop + 4), widths[i] + around, s(kTabsHeight - 8), SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS);
        x += widths[i] + around + s(1);
    }
    SetWindowPos(g->page, nullptr, 0, s(kPageTop), c.right + GetSystemMetricsForDpi(SM_CXVSCROLL, GetDpiForWindow(g->page)),
                 (std::max)(0, static_cast<int>(c.bottom) - s(kPageTop) - g->footerHeight), SWP_NOZORDER | SWP_NOACTIVATE);
    InvalidateRect(g->main, nullptr, FALSE);
}

void bringIntoView(HWND window) {
    const Item* item = itemOf(window);
    if (!item || item->footer) return;
    if (g->setupMode && !g->userKeyFocus && !g->ours) return; // a step that opens gives the keyboard to its first control, and shows its title
    RECT c;
    GetClientRect(g->page, &c);
    const int margin = s(kPad);
    if (item->at.top - margin < g->scroll) scrollTo(item->at.top - margin);
    else if (item->at.bottom + margin > g->scroll + c.bottom) scrollTo(item->at.bottom + margin - c.bottom);
}

// ---------------------------------------------------------------------------
// The controls
// ---------------------------------------------------------------------------

void setText(HWND window, const std::wstring& text) {
    if (textOf(window) != text) SetWindowTextW(window, text.c_str());
}

// The bar only while there is something to scroll to.
void fitBar(HWND window) {
    RECT r;
    GetClientRect(window, &r);
    const bool has = GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL;
    const bool needs = SendMessageW(window, EM_GETLINECOUNT, 0, 0) * measure(L"Ág", Body).cy > r.bottom;
    if (has != needs) ShowScrollBar(window, SB_VERT, needs);
}

// Of a field with many lines, Windows does not say that the text changed when it is the program that changes it.
void setField(Item& item, const std::wstring& text) {
    setText(item.window, text);
    if (!isTall(item.kind)) return;
    item.empty = text.empty();
    fitBar(item.window);
    InvalidateRect(item.window, nullptr, TRUE);
}

void setCheck(HWND window, bool on) {
    SendMessageW(window, BM_SETCHECK, on ? BST_CHECKED : BST_UNCHECKED, 0);
}

// What a screen reader says, when the control does not say it by itself.
void setName(HWND window, const GUID& what, const std::wstring& text) {
    if (!g->names) return;
    if (text.empty()) g->names->ClearHwndProps(window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, &what, 1);
    else g->names->SetHwndPropStr(window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, what, text.c_str());
}

// What the person typed is a change once they leave the field, press Enter, or close the window.
void commit(Item& item) {
    if (!isField(item) || item.kind == Kind::Search || item.kind == Kind::Preview) return;
    std::wstring typed = textOf(item.window);
    if (typed == item.value) return;
    item.value = typed;
    typed.erase(std::remove(typed.begin(), typed.end(), L'\r'), typed.end());
    tell(item.id, typed);
}

void commitAll() {
    for (Item& item : g->items()) if (item.window) commit(item);
}

// Small letters without accents: who looks for "voz rapida" finds "Voz Rápida".
std::wstring folded(const std::wstring& text) {
    const int size = static_cast<int>(text.size());
    std::wstring apart(static_cast<size_t>((std::max)(0, FoldStringW(MAP_COMPOSITE, text.c_str(), size, nullptr, 0))), L'\0'), plain;
    FoldStringW(MAP_COMPOSITE, text.c_str(), size, apart.data(), static_cast<int>(apart.size()));
    std::vector<WORD> kinds(apart.size());
    if (!apart.empty()) GetStringTypeW(CT_CTYPE3, apart.c_str(), static_cast<int>(apart.size()), kinds.data());
    for (size_t i = 0; i < apart.size(); ++i) if (!(kinds[i] & C3_NONSPACING)) plain += apart[i];
    CharLowerBuffW(plain.data(), static_cast<DWORD>(plain.size()));
    return plain;
}

// The choices of the list at `at` that have what was typed in the field before it, and before that how many they are.
void sift(std::vector<Item>& items, size_t at, const std::wstring& typed) {
    Item &list = items[at], &count = items[at - 2];
    std::wstring wanted = folded(typed);
    wanted.erase(0, (std::min)(wanted.find_first_not_of(L" \t"), wanted.size()));
    while (!wanted.empty() && std::iswspace(wanted.back())) wanted.pop_back();
    list.found.clear();
    for (size_t i = 0; i < list.choices.size(); ++i) if (folded(list.choices[i].second).find(wanted) != std::wstring::npos) list.found.push_back(i);
    const std::wstring all = std::to_wstring(list.choices.size()), now = std::to_wstring(list.found.size());
    count.text = list.found.empty() ? list.word : now == all ? all : now + L" " + list.badge + L" " + all;
}

// The list as it is now, from its first line: at the one that is chosen, if it is there.
void fillFound(const Item& list) {
    SendMessageW(list.window, WM_SETREDRAW, FALSE, 0);
    SendMessageW(list.window, LB_RESETCONTENT, 0, 0);
    int chosen = -1;
    for (const size_t i : list.found) {
        const auto at = static_cast<int>(SendMessageW(list.window, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(list.choices[i].second.c_str())));
        if (list.choices[i].first == list.value) chosen = at;
    }
    SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>(chosen), 0);
    SendMessageW(list.window, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(list.window, nullptr, TRUE);
}

// Other words were typed in the field at `field`. The mark goes to the first of what was found, which is what Enter chooses.
void searchAgain(size_t field) {
    std::vector<Item>& items = g->items();
    const std::wstring before = items[field - 1].text;
    const std::vector<size_t> found = items[field + 1].found;
    sift(items, field + 1, textOf(items[field].window));
    if (items[field + 1].found != found) {
        fillFound(items[field + 1]);
        if (GetWindowTextLengthW(items[field].window)) SendMessageW(items[field + 1].window, LB_SETCURSEL, 0, 0);
    }
    if (items[field - 1].text == before) return;
    setText(items[field - 1].window, items[field - 1].text);
    place();
    if (!g->ours) NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, items[field - 1].window, OBJID_CLIENT, CHILDID_SELF);
}

// The line under the mark, or the first: what Enter and a click choose.
void chooseFound(const Item& list) {
    const auto at = static_cast<size_t>((std::max)(static_cast<LRESULT>(0), SendMessageW(list.window, LB_GETCURSEL, 0, 0)));
    if (at < list.found.size()) tell(list.id, list.choices[list.found[at]].first);
}

void stopRecording() {
    if (!g->recorder) return;
    if (const Item* item = itemOf(g->recorder)) setText(item->window, item->text);
    g->recorder = nullptr;
    g->held = g->pressed = g->physicalHeld = g->physicalPressed = 0;
    g->ordinaryKeySeen = false;
}

bool ordinaryKeyCurrentlyDown();

void recorded(UINT modifiers, UINT key) {
    const Item* item = itemOf(g->recorder);
    const std::wstring id = item ? item->id : L"";
    const UINT physical = g->physicalPressed;
    const bool isChord = key == 0 && physical && !g->ordinaryKeySeen
        && (physical & (physical - 1)) != 0 // at least two physical modifiers
        && !ordinaryKeyCurrentlyDown();
    stopRecording();
    auto value = std::to_wstring(modifiers) + L"," + std::to_wstring(key);
    if (isChord) value += L"," + std::to_wstring(physical);
    tell(id, value);
}

UINT physicalModifierVk(UINT vk) {
    switch (vk) {
    case VK_LCONTROL: return 1 << 0;
    case VK_RCONTROL: return 1 << 1;
    case VK_LMENU: return 1 << 2;
    case VK_RMENU: return 1 << 3;
    case VK_LSHIFT: return 1 << 4;
    case VK_RSHIFT: return 1 << 5;
    case VK_LWIN: return 1 << 6;
    case VK_RWIN: return 1 << 7;
    default: return 0;
    }
}

UINT physicalModifierOf(WPARAM key, LPARAM how) {
    UINT scan = ((how >> 16) & 0xFF) | ((how & (1 << 24)) ? 0xE000 : 0);
    UINT vk = static_cast<UINT>(key);
    if (vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU) {
        const UINT distinct = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
        if (distinct) vk = distinct;
    }
    return physicalModifierVk(vk);
}

UINT modifierOf(WPARAM key) {
    switch (key) {
    case VK_MENU: return MOD_ALT;
    case VK_CONTROL: return MOD_CONTROL;
    case VK_SHIFT: return MOD_SHIFT;
    case VK_LWIN: case VK_RWIN: return MOD_WIN;
    default: return 0;
    }
}

bool ordinaryKeyCurrentlyDown() {
    for (int vk = 0x08; vk <= 0xFE; ++vk) {
        if (modifierOf(static_cast<WPARAM>(vk)) || physicalModifierVk(static_cast<UINT>(vk))) continue;
        if (GetAsyncKeyState(vk) < 0) return true;
    }
    return false;
}

// The keys pressed while a shortcut is recorded. They reach nothing else.
bool recording(HWND window, UINT message, WPARAM key, LPARAM how, LRESULT& answer) {
    answer = 0;
    if (message == WM_SYSCHAR) { // comes after the key that ended it: Alt+Space would open the window's menu
        const Item* item = itemOf(window);
        return item && item->kind == Kind::Recorder;
    }
    if (g->recorder != window) return false;
    switch (message) {
    case WM_GETDLGCODE: answer = DLGC_WANTALLKEYS; return true;
    case WM_KEYDOWN: case WM_SYSKEYDOWN: {
        if (how & (1 << 30)) return true; // still held from before
        const UINT physical = physicalModifierOf(key, how);
        if (physical) {
            g->physicalHeld |= physical;
            g->physicalPressed |= physical;
        }
        if (const UINT modifier = modifierOf(key)) { g->held |= modifier; g->pressed |= modifier; }
        else if (key == VK_ESCAPE && !g->held) stopRecording();
        else {
            g->ordinaryKeySeen = true;
            recorded(g->held, static_cast<UINT>(key));
        }
        return true;
    }
    case WM_KEYUP: case WM_SYSKEYUP: {
        const UINT physical = physicalModifierOf(key, how);
        if (physical) g->physicalHeld &= ~physical;
        else if (!modifierOf(key) && g->pressed) g->ordinaryKeySeen = true; // a common key came up after modifiers without its down: another program has the combination
        g->held &= ~modifierOf(key);
        // A combination another program has never gets here: only its modifiers do.
        if (modifierOf(key) && !g->held && g->pressed) recorded(g->pressed, 0);
        return true;
    }
    case WM_CHAR: case WM_DEADCHAR: case WM_SYSDEADCHAR: return true;
    case WM_KILLFOCUS: stopRecording(); return false;
    default: return false;
    }
}

// The words of a list are one stop for Tab: the one that had the keyboard last. A click on the word only chooses it: the cross takes it away, and so do
// the keys that erase, and Enter and Space, which are also what a screen reader does.
bool chipHeard(const Item& chip, UINT message, WPARAM w, LPARAM l) {
    switch (message) {
    case WM_SETFOCUS:
        for (const Item& other : g->items()) {
            if (!isChip(other) || !other.window) continue;
            const LONG_PTR style = GetWindowLongPtrW(other.window, GWL_STYLE);
            SetWindowLongPtrW(other.window, GWL_STYLE, &other == &chip ? style | WS_TABSTOP : style & ~static_cast<LONG_PTR>(WS_TABSTOP));
        }
        return false;
    case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: {
        RECT r;
        GetClientRect(chip.window, &r);
        if (GET_X_LPARAM(l) >= r.right - s(kChipCross)) return false;
        SetFocus(chip.window);
        return true;
    }
    case BM_CLICK: {
        const std::wstring id = chip.id;
        SetFocus(chip.window);
        tell(id);
        return true;
    }
    case WM_KEYDOWN:
        if (w != VK_DELETE && w != VK_BACK) return false;
        tell(chip.id);
        return true;
    default: return false;
    }
}

LRESULT CALLBACK controlProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR isTab) {
    if (!g) return DefSubclassProc(window, message, w, l);
    if (message == WM_CAPTURECHANGED) resume();
    LRESULT answer;
    if (recording(window, message, w, l, answer)) return answer;
    if (const Item* item = itemOf(window); item && item->kind == Kind::Handle && gripped(window, *item, message, w, l, answer)) return answer;
    if (const Item* item = itemOf(window); item && isChip(*item) && chipHeard(*item, message, w, l)) return 0;
    const auto isList = [&] { const Item* item = itemOf(window); return item && item->kind == Kind::List; };
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [&](HDC dc, const RECT& r) {
            if (isTab) drawTab(window, dc, r);
            else if (window == g->setupProgress) {
                Graphics canvas(dc);
                smooth(canvas);
                RECT there;
                GetWindowRect(window, &there);
                MapWindowPoints(nullptr, g->main, reinterpret_cast<POINT*>(&there), 2);
                drawBackdrop(canvas, there.left, there.top);
                settings_setup::drawProgressPills(canvas, r, g->setup().step, g->setup().total, g->theme.accent,
                                                  g->theme.highContrast ? g->theme.line : dobra::rgb(g->theme.light ? 0x000000 : 0xffffff, 0.12), g->dpi);
            }
            else if (const Item* item = itemOf(window)) drawItem(*item, dc, r);
        });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_MOUSEMOVE:
        if (g->hovered != window) {
            g->hovered = window;
            TRACKMOUSEEVENT leave{sizeof(leave), TME_LEAVE, window, 0};
            TrackMouseEvent(&leave);
            InvalidateRect(window, nullptr, FALSE);
        }
        break;
    case WM_MOUSELEAVE:
        if (g->hovered == window) g->hovered = nullptr;
        InvalidateRect(window, nullptr, FALSE);
        break;
    case WM_MOUSEWHEEL: // over a closed list, the wheel moves the page, not the choice
        if (isList() && !SendMessageW(window, CB_GETDROPPEDSTATE, 0, 0)) return SendMessageW(g->page, message, w, l);
        break;
    case WM_CTLCOLORLISTBOX:
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.field.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->fieldBrush);
    case WM_SETFOCUS: bringIntoView(window); [[fallthrough]];
    case WM_KILLFOCUS: case WM_ENABLE: case WM_SETTEXT: case WM_UPDATEUISTATE: case BM_SETCHECK: case BM_SETSTATE: case BM_SETSTYLE: case CB_SETCURSEL: {
        // The system draws these at once, its own way: it does it out of sight, and then we draw. Not so with the clicks:
        // an option looks for the others of its group among the controls in sight, and would never get back to itself.
        const LONG_PTR style = GetWindowLongPtrW(window, GWL_STYLE);
        if (!(style & WS_VISIBLE)) break;
        SetWindowLongPtrW(window, GWL_STYLE, style & ~WS_VISIBLE);
        answer = DefSubclassProc(window, message, w, l);
        if (!IsWindow(window)) return answer;
        SetWindowLongPtrW(window, GWL_STYLE, GetWindowLongPtrW(window, GWL_STYLE) | WS_VISIBLE);
        InvalidateRect(window, nullptr, FALSE);
        return answer;
    }
    default: break;
    }
    answer = DefSubclassProc(window, message, w, l);
    if (g && isList() && (message == WM_LBUTTONDOWN || message == WM_LBUTTONUP)) InvalidateRect(window, nullptr, FALSE);
    return answer;
}

// The keyboard came to what is in a box of the page, or left it.
void boxChanged(const Item& item, bool here) {
    if (here) bringIntoView(item.window);
    RECT edge = item.at;
    OffsetRect(&edge, 0, -g->scroll);
    InvalidateRect(g->page, &edge, FALSE);
}

const Item* adderOf(const Item& field);

LRESULT CALLBACK fieldProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR) {
    const Item* item = g ? itemOf(window) : nullptr;
    if (!item) return DefSubclassProc(window, message, w, l);
    const bool isTallOne = isTall(item->kind);
    switch (message) {
    // Windows also asks when only a strip, or nothing, changed. The hint goes over the whole field, so all of it has to be clean.
    case WM_PAINT: if (item->empty) InvalidateRect(window, nullptr, TRUE); break;
    // By itself, one with many lines keeps Tab, and with Esc closes the window it is in.
    case WM_GETDLGCODE:
        if (!isTallOne) break;
        return DLGC_WANTCHARS | DLGC_WANTARROWS | (w == VK_RETURN && item->kind == Kind::Paragraph ? DLGC_WANTMESSAGE : 0);
    case WM_MOUSEWHEEL: // what has nothing to scroll moves the page
        if (!isTallOne || !(GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL)) return SendMessageW(g->page, message, w, l);
        break;
    case WM_KEYDOWN: // from the field to its list
        // Only a new press: holding Backspace to erase the text must not go on into the list.
        if (const Item* adder = w == VK_BACK && !(l & (1 << 30)) && !GetWindowTextLengthW(window) ? adderOf(*item) : nullptr) {
            commit(const_cast<Item&>(*item));
            tell(adder->id, L"newest");
            return 0;
        }
        if (item->kind != Kind::Search || (w != VK_DOWN && w != VK_UP)) break;
        if (const Item& list = item[1]; !list.found.empty()) {
            const LRESULT at = SendMessageW(list.window, LB_GETCURSEL, 0, 0), last = static_cast<LRESULT>(list.found.size()) - 1;
            const LRESULT next = w == VK_DOWN ? at + 1 : at < 0 ? last : at - 1;
            SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>((std::max)(static_cast<LRESULT>(0), (std::min)(next, last))), 0);
            SetFocus(list.window);
        }
        return 0;
    default: break;
    }
    const LRESULT answer = DefSubclassProc(window, message, w, l);
    if (!g || !(item = itemOf(window))) return answer;
    if (message == WM_CAPTURECHANGED) resume();
    if (message == WM_SETFOCUS || message == WM_KILLFOCUS) boxChanged(*item, message == WM_SETFOCUS);
    if (message == WM_SIZE && isTallOne) fitBar(window);
    if ((message == WM_PAINT || message == WM_PRINTCLIENT) && item->empty) {
        HDC dc = message == WM_PAINT ? GetDC(window) : reinterpret_cast<HDC>(w);
        RECT r;
        GetClientRect(window, &r);
        const Color ink = g->theme.light || g->theme.highContrast ? g->theme.text2 : dobra::rgb(0xb2b2b2); // over the lighter field of the dark
        write(dc, item->detail, r, Body, ink, isTallOne ? kWrapped : DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS);
        if (message == WM_PAINT) ReleaseDC(window, dc);
    }
    return answer;
}

// The list of a search. Letters go on being typed in the field, so the person never has to go back to it.
LRESULT CALLBACK foundProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR) {
    const Item* item = g ? itemOf(window) : nullptr;
    if (!item) return DefSubclassProc(window, message, w, l);
    const HWND field = item[-1].window;
    switch (message) {
    case WM_CHAR:
        if (w < L' ' && w != VK_BACK) break;
        SetFocus(field);
        return SendMessageW(field, message, w, l);
    case WM_KEYDOWN:
        if (w != VK_UP || SendMessageW(window, LB_GETCURSEL, 0, 0) > 0) break;
        SetFocus(field);
        return 0;
    case WM_MOUSEWHEEL:
        if (!(GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL)) return SendMessageW(g->page, message, w, l);
        break;
    default: break;
    }
    const LRESULT answer = DefSubclassProc(window, message, w, l);
    if (!g || !(item = itemOf(window))) return answer;
    if (message == WM_CAPTURECHANGED) resume();
    if (message == WM_SETFOCUS || message == WM_KILLFOCUS) boxChanged(*item, message == WM_SETFOCUS);
    if (message == WM_LBUTTONUP) { // on a line, and not on what is left below the last one
        RECT line;
        const POINT mouse{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
        const LRESULT at = SendMessageW(window, LB_GETCURSEL, 0, 0);
        if (at >= 0 && SendMessageW(window, LB_GETITEMRECT, static_cast<WPARAM>(at), reinterpret_cast<LPARAM>(&line)) != LB_ERR && PtInRect(&line, mouse)) chooseFound(*item);
    }
    return answer;
}

// The font of now, and what each kind of control works out again when the font changes.
void dress(HWND window, Kind kind = Kind::Note, const std::wstring& look = L"") {
    SendMessageW(window, WM_SETFONT, reinterpret_cast<WPARAM>(g->fonts[kind == Kind::Status && look == L"accent" ? Badge : kind == Kind::Detail || (kind == Kind::Status && look == L"small") ? Small : Body]), FALSE);
    if (kind == Kind::Text || kind == Kind::Secret || kind == Kind::Search || isTall(kind)) SendMessageW(window, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
    if (kind == Kind::Found) SendMessageW(window, LB_SETITEMHEIGHT, 0, s(32));
    if (kind == Kind::Found || isTall(kind)) SetWindowTheme(window, g->theme.light ? L"Explorer" : L"DarkMode_Explorer", nullptr); // its scroll bar
    if (kind != Kind::List) return;
    SendMessageW(window, CB_SETITEMHEIGHT, 0, s(32));
    SendMessageW(window, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(26));
    RECT r;
    GetWindowRect(window, &r); // closed, it is that high plus its own borders
    SendMessageW(window, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(26) + s(32) - (r.bottom - r.top));
}

HWND make(const wchar_t* kind, const std::wstring& text, DWORD style, HWND parent, SUBCLASSPROC proc, bool isTab = false) {
    HWND window = CreateWindowExW(0, kind, text.c_str(), WS_CHILD | style, 0, 0, 8, 8, parent, nullptr, GetModuleHandleW(nullptr), nullptr);
    SetWindowSubclass(window, proc, 1, isTab);
    return window;
}

void choose(const Item& item) {
    const auto at = std::find_if(item.choices.begin(), item.choices.end(), [&](const auto& choice) { return choice.first == item.value; });
    SendMessageW(item.window, CB_SETCURSEL, at == item.choices.end() ? static_cast<WPARAM>(-1) : static_cast<WPARAM>(at - item.choices.begin()), 0);
}

void fill(const Item& item) {
    SendMessageW(item.window, CB_RESETCONTENT, 0, 0);
    for (const auto& choice : item.choices) SendMessageW(item.window, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(choice.second.c_str()));
    choose(item);
}

// What the mouse is told over a button without words.
void tip(const Item& item) {
    if (!g->tips) {
        g->tips = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TRANSPARENT, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX, 0, 0, 0, 0,
                                  g->main, nullptr, GetModuleHandleW(nullptr), nullptr);
        SetWindowTheme(g->tips, g->theme.light ? L"Explorer" : L"DarkMode_Explorer", nullptr);
    }
    TTTOOLINFOW tool{static_cast<UINT>(TTTOOLINFOW_V2_SIZE), TTF_IDISHWND | TTF_SUBCLASS, item.footer ? g->main : g->page, reinterpret_cast<UINT_PTR>(item.window)};
    std::wstring words = item.text;
    tool.lpszText = words.data();
    SendMessageW(g->tips, TTM_DELTOOLW, 0, reinterpret_cast<LPARAM>(&tool)); // of its words before these
    SendMessageW(g->tips, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&tool));
}

void create(Item& item, bool startsOptions) {
    constexpr DWORD stop = WS_TABSTOP | WS_GROUP;
    HWND parent = item.footer ? g->main : g->page;
    switch (item.kind) {
    case Kind::Progress: case Kind::Level: return; // the words beside it say how much
    case Kind::Switch: item.window = make(L"BUTTON", item.text, BS_AUTOCHECKBOX | stop, parent, controlProc); setCheck(item.window, item.on); break;
    case Kind::Option:
        item.window = make(L"BUTTON", item.text, BS_AUTORADIOBUTTON | (startsOptions ? stop : 0), parent, controlProc);
        setCheck(item.window, item.on);
        break;
    case Kind::Tab:
        item.window = make(L"BUTTON", item.text, BS_AUTORADIOBUTTON | (startsOptions ? stop : 0), parent, controlProc);
        setCheck(item.window, item.on);
        break;
    case Kind::Handle:
        item.window = make(L"BUTTON", item.text, BS_PUSHBUTTON | (item.look == L"up" ? stop : 0), parent, controlProc);
        break;
    case Kind::Button: case Kind::Recorder:
        item.window = make(L"BUTTON", item.text, BS_PUSHBUTTON | (isChip(item) && !startsOptions ? 0 : stop), parent, controlProc);
        if (isIcon(item) || isBack(item) || isChip(item)) tip(item);
        break;
    case Kind::List:
        item.window = make(L"COMBOBOX", L"", CBS_DROPDOWNLIST | CBS_OWNERDRAWFIXED | CBS_HASSTRINGS | WS_VSCROLL | stop, parent, controlProc);
        fill(item);
        break;
    case Kind::Text: case Kind::Secret:
        item.window = make(L"EDIT", item.value, ES_AUTOHSCROLL | (item.kind == Kind::Secret ? ES_PASSWORD : 0) | (item.centered ? ES_CENTER : 0) | stop, parent, fieldProc);
        item.empty = item.value.empty();
        break;
    case Kind::Search: item.window = make(L"EDIT", L"", ES_AUTOHSCROLL | stop, parent, fieldProc); break;
    case Kind::Found:
        item.window = make(L"LISTBOX", L"", LBS_NOTIFY | LBS_OWNERDRAWFIXED | LBS_HASSTRINGS | LBS_NOINTEGRALHEIGHT | WS_VSCROLL | stop, parent, foundProc);
        break;
    case Kind::Paragraph: case Kind::Preview:
        item.window = make(L"EDIT", item.value, ES_MULTILINE | ES_AUTOVSCROLL | (item.kind == Kind::Preview ? ES_READONLY : 0) | stop, parent, fieldProc);
        SendMessageW(item.window, EM_SETLIMITTEXT, 0, 0); // what is shown may be longer than what somebody types
        item.empty = item.value.empty();
        break;
    case Kind::FooterHint: {
        std::wstring spoken;
        for (const auto& k : item.choices) spoken += k.second + L" ";
        spoken += item.text;
        item.window = make(L"STATIC", spoken, SS_LEFT | SS_NOPREFIX | WS_GROUP, parent, controlProc);
        break;
    }
    default: item.window = make(L"STATIC", item.text, SS_LEFT | SS_NOPREFIX | WS_GROUP, parent, controlProc); break;
    }
    if (!item.enabled) EnableWindow(item.window, FALSE);
    dress(item.window, item.kind, item.look);
    if (item.kind == Kind::Found) fillFound(item);
    if (item.kind == Kind::List || item.kind == Kind::Found || isField(item)) setName(item.window, Name_Property_GUID, item.text);
    setName(item.window, HelpText_Property_GUID, item.help);
    if (item.kind == Kind::Status && g->names) {
        VARIANT polite;
        polite.vt = VT_I4;
        polite.lVal = Polite;
        g->names->SetHwndProp(item.window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, LiveSetting_Property_GUID, polite);
    }
    if (g->names && isSpoken(item.kind == Kind::Detail ? (&item)[-1] : item)) {
        VARIANT polite;
        polite.vt = VT_I4;
        polite.lVal = Polite;
        g->names->SetHwndProp(item.window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, LiveSetting_Property_GUID, polite);
    }
}

void removeControls() {
    static const GUID said[] = {Name_Property_GUID, HelpText_Property_GUID, LiveSetting_Property_GUID};
    stopRecording();
    dropRows();
    if (g->tips) DestroyWindow(std::exchange(g->tips, nullptr));
    for (Item& item : g->items()) {
        if (!item.window) continue;
        if (g->names) g->names->ClearHwndProps(item.window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 3);
        DestroyWindow(item.window);
        item.window = nullptr;
    }
}

// The field a button takes its text from: the one before it.
const Item* fieldOf(const Item& adder) {
    const std::vector<Item>& items = g->items();
    const Item* field = nullptr;
    for (const Item& item : items) {
        if (&item == &adder) return field;
        if (item.kind == Kind::Text) field = &item;
    }
    return nullptr;
}

// The button that adds what is typed in this field.
const Item* adderOf(const Item& field) {
    for (const Item& item : g->items()) if (item.needsText && fieldOf(item) == &field) return &item;
    return nullptr;
}

// On while there is something to take.
void turnAdders() {
    for (Item& item : g->items()) {
        if (!item.needsText || !item.window) continue;
        const Item* field = fieldOf(item);
        const std::wstring typed = field && field->window ? textOf(field->window) : L"";
        const bool on = field && field->enabled && std::any_of(typed.begin(), typed.end(), [](wchar_t c) { return !std::iswspace(c); });
        if (on == item.enabled) continue;
        item.enabled = on;
        EnableWindow(item.window, on);
    }
}

void createControls() {
    std::vector<Item>& items = g->items();
    for (size_t i = 0; i < items.size(); ++i) if (items[i].kind == Kind::Found) sift(items, i, L"");
    for (size_t i = 0; i < items.size(); ++i) create(items[i], !i || items[i - 1].kind != items[i].kind || (items[i].kind == Kind::Tab && !sameTabs(items[i - 1], items[i])));
    turnAdders();
    place();
}

// Tells a screen reader the states that were not on the page before.
void announce(const std::vector<Item>& before) {
    for (const Item& item : g->items()) {
        if ((item.kind != Kind::Status && !isSaid(item)) || item.text.empty()) continue;
        const auto same = [&](const Item& old) { return old.kind == item.kind && old.text == item.text; };
        if (std::none_of(before.begin(), before.end(), same)) NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, item.window, OBJID_CLIENT, CHILDID_SELF);
    }
}

HWND fallbackFocus() {
    if (g->setupMode) return GetNextDlgTabItem(g->main, nullptr, FALSE);
    return g->shown < g->tabs.size() ? g->tabs[g->shown] : nullptr;
}

// A control that was turned off has no keys to give: the keyboard goes on from a button of its row, or from what comes next.
void keepFocus(const Item* item) {
    if (!item || !item->window || IsWindowEnabled(item->window)) return;
    for (const Item& other : g->items()) {
        if (isButton(other) && isButton(*item) && other.enabled && !other.help.empty() && other.help == item->help) { SetFocus(other.window); return; }
    }
    const HWND next = GetNextDlgTabItem(g->main, item->window, FALSE);
    SetFocus(next ? next : fallbackFocus());
}

// After the page changed in front of the person: what is where it was, and what came to its place only now (`isLate`), by which button.
void markArrivals(const std::vector<Item>& before, int scrolled, const std::wstring& opener = L"") {
    for (Item& item : g->items()) {
        item.since = GetTickCount64();
        item.opener = opener;
        if (!item.window) continue;
        for (const Item& old : before) {
            if (!isSame(old, item)) continue;
            RECT there = old.at;
            OffsetRect(&there, 0, g->scroll - scrolled);
            if (EqualRect(&there, &item.at)) item.since = old.since;
            item.opener = old.opener;
        }
    }
}

// Where the keyboard goes on from when the control it was at is gone, or off. A button may have become another, at the same end of its row. When
// the whole row left, the button that had brought it, or else what comes before.
HWND successor(const Item& gone, const std::vector<Item>& before) {
    const auto usable = [](const Item& old) -> HWND {
        for (const Item& item : g->items()) if (item.window && item.enabled && isSame(old, item)) return item.window;
        return nullptr;
    };
    if (const HWND same = usable(gone)) return same;
    if (isChip(gone)) { // the next one takes its place, so Delete can be pressed again
        size_t at = 0;
        for (const Item& old : before) if (isChip(old)) { if (isSame(old, gone)) break; ++at; }
        HWND chip = nullptr;
        for (const Item& item : g->items()) if (isChip(item) && (!chip || at-- > 0)) chip = item.window;
        if (chip) return chip;
    }
    if (gone.needsText) { // it took what was typed: Tab was on its way from the field to what comes after
        for (const Item& item : g->items()) if (isSame(gone, item)) if (const HWND after = GetNextDlgTabItem(g->main, item.window, FALSE)) return after;
    }
    HWND next = nullptr;
    if (isButton(gone) && !gone.help.empty()) {
        const auto last = std::find_if(before.rbegin(), before.rend(), [&](const Item& old) { return isButton(old) && old.help == gone.help; });
        const bool wasLast = last != before.rend() && isSame(*last, gone);
        for (const Item& item : g->items()) if (isButton(item) && item.enabled && item.help == gone.help && (wasLast || !next)) next = item.window;
        if (next) return next;
    }
    for (const Item& item : g->items()) if (!gone.opener.empty() && isButton(item) && item.enabled && item.id == gone.opener) return item.window;
    for (const Item& old : before) {
        if (isSame(old, gone)) break;
        if (const HWND window = usable(old); window && GetWindowLongPtrW(window, GWL_STYLE) & WS_TABSTOP) next = window;
    }
    return next ? next : fallbackFocus();
}

// The new description of the page that is shown, over the controls that already are there.
void refresh(std::vector<Item>& items, std::vector<Item>& next) {
    const HWND focus = GetFocus(); // Windows takes it from a control that is turned off
    for (size_t i = 0; i < items.size(); ++i) {
        if (next[i].kind == Kind::Found) sift(next, i, textOf(items[i - 1].window));
        if (next[i].kind == Kind::Level) next[i].width = items[i].width; // nobody says it here
    }
    for (size_t i = 0; i < items.size(); ++i) {
        Item &item = items[i], &now = next[i];
        now.window = item.window;
        now.at = item.at;
        if (!item.window) continue;
        const bool sameText = now.text == item.text;
        switch (item.kind) {
        case Kind::Text: case Kind::Paragraph: case Kind::Preview:
            if (textOf(item.window) == item.value) setField(item, now.value); // else: still being typed
            break;
        case Kind::Search: break; // what is looked for is of the window alone
        case Kind::Found:
            if (now.choices != item.choices || now.found != item.found || now.value != item.value) fillFound(now);
            break;
        case Kind::Secret: // it never comes back, so what is there stays until it is saved or given up
            now.value = item.value;
            if (!now.on && textOf(item.window) == item.value) { now.value.clear(); setText(item.window, L""); }
            break;
        case Kind::Switch: case Kind::Option: case Kind::Tab:
            if (now.on != item.on) setCheck(item.window, now.on);
            if (!sameText) setText(item.window, now.text);
            break;
        case Kind::List:
            if (now.choices != item.choices || now.value != item.value) fill(now);
            break;
        case Kind::Recorder: if (g->recorder == item.window) break; [[fallthrough]];
        case Kind::Scene:
            if (!sameText) setText(item.window, now.text);
            if (now.value != item.value) InvalidateRect(item.window, nullptr, FALSE);
            break;
        default:
            if (!sameText) setText(item.window, now.text);
            if (!sameText && isIcon(now)) { now.window = item.window; tip(now); }
            if ((item.kind == Kind::Status && now.look != item.look) || (item.kind == Kind::Ring && now.width != item.width)) InvalidateRect(item.window, nullptr, FALSE);
            break;
        }
        now.empty = item.empty; // of the text it has by now
        if (now.needsText) now.enabled = item.enabled; // what is typed says it
        if (now.enabled != item.enabled) EnableWindow(item.window, now.enabled);
        if (now.help != item.help) setName(item.window, HelpText_Property_GUID, now.help);
        if (now.detail != item.detail && isField(item)) InvalidateRect(item.window, nullptr, TRUE);
    }
    const int scrolled = g->scroll;
    const bool turned = !std::equal(items.begin(), items.end(), next.begin(), next.end(), [](const Item& x, const Item& y) { return x.on == y.on; });
    items.swap(next);
    place();
    if (turned) RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    markArrivals(next, scrolled);
    keepFocus(itemOf(focus));
    announce(next);
}

void show(size_t page) {
    if (page != g->shown) { commitAll(); }
    g->ours = true;
    if (IsChild(g->page, GetFocus())) SetFocus(g->tabs[page]);
    SendMessageW(g->page, WM_SETREDRAW, FALSE, 0);
    removeControls();
    g->shown = page;
    g->scroll = 0;
    SetWindowTextW(g->page, g->pages[page].title.c_str()); // how a screen reader calls it
    createControls();
    for (size_t i = 0; i < g->tabs.size(); ++i) setCheck(g->tabs[i], i == page);
    SendMessageW(g->page, WM_SETREDRAW, TRUE, 0);
    RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    g->ours = false;
}

// Other controls on the page that is shown: what was being typed, the focus and the scroll go on.
void rebuild(std::vector<Page>& pages) {
    struct Typed { Kind kind; std::wstring id, text, told; };
    struct Seen { std::wstring id; LRESULT top, at; };
    std::vector<Seen> seen; // of the lists that are searched
    std::vector<Typed> typed;
    Item focus{Kind::Note};
    DWORD from = 0, to = 0; // what is selected there
    const HWND focused = GetFocus();
    for (const Item& item : g->items()) {
        if (item.window && item.window == focused) focus = item;
        if (item.kind == Kind::Found) seen.push_back({item.id, SendMessageW(item.window, LB_GETTOPINDEX, 0, 0), SendMessageW(item.window, LB_GETCURSEL, 0, 0)});
        if (isField(item) && (item.kind == Kind::Secret || textOf(item.window) != item.value)) typed.push_back({item.kind, item.id, textOf(item.window), item.value});
    }
    if (isField(focus)) SendMessageW(focused, EM_GETSEL, reinterpret_cast<WPARAM>(&from), reinterpret_cast<LPARAM>(&to));
    g->ours = true;
    g->userKeyFocus = false;
    SendMessageW(g->page, WM_SETREDRAW, FALSE, 0);
    removeControls();
    const int scroll = g->scroll;
    g->pages.swap(pages);
    createControls();
    for (Item& item : g->items()) {
        for (const Typed& old : typed) {
            if (old.kind != item.kind || old.id != item.id || (item.kind == Kind::Secret && !item.on && old.text == old.told)) continue;
            if (item.kind == Kind::Secret) item.value = old.told;
            setField(item, old.text);
        }
    }
    for (size_t i = 0; i < g->items().size(); ++i) {
        const Item& list = g->items()[i];
        if (list.kind != Kind::Found) continue;
        searchAgain(i - 1);
        for (const Seen& old : seen) {
            if (old.id != list.id) continue;
            SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>(old.at), 0);
            SendMessageW(list.window, LB_SETTOPINDEX, static_cast<WPARAM>(old.top), 0);
        }
    }
    scrollTo(scroll);
    const std::vector<Item>& before = pages[g->shown].items;
    markArrivals(before, scroll, isButton(focus) ? focus.id : L"");
    if (focus.window) {
        const HWND next = successor(focus, before);
        SetFocus(next);
        if (const Item* item = itemOf(next); item && isField(*item) && isSame(*item, focus)) SendMessageW(next, EM_SETSEL, from, to);
    }
    SendMessageW(g->page, WM_SETREDRAW, TRUE, 0);
    RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    g->ours = false;
    announce(pages[g->shown].items);
}

// To one control of the page that is shown, near the top of the window: what it is about comes with it.
void goTo(const std::wstring& id) {
    for (const Item& item : g->items()) {
        if (!item.window || item.id != id) continue;
        scrollTo(item.at.top - s(3 * kSide));
        g->focused = item.window; // for when the window comes to the front
        SetFocus(item.window);
        return;
    }
}

void updateSetupProgress(bool announceChange) {
    if (!g->setupMode) return;
    if (!g->setupProgress) {
        g->setupProgress = make(L"STATIC", g->setup().progressLabel, SS_LEFT | SS_NOPREFIX | WS_VISIBLE, g->main, controlProc);
        if (g->names) {
            VARIANT polite;
            polite.vt = VT_I4;
            polite.lVal = Polite;
            g->names->SetHwndProp(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, LiveSetting_Property_GUID, polite);
        }
    }
    const std::wstring before = textOf(g->setupProgress);
    setText(g->setupProgress, g->setup().progressLabel);
    InvalidateRect(g->setupProgress, nullptr, FALSE);
    if (announceChange && before != g->setup().progressLabel) {
        NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, g->setupProgress, OBJID_CLIENT, CHILDID_SELF);
    }
}

void syncMode(bool nextSetup, std::vector<Page>& pages) {
    const bool modeChanged = nextSetup != g->setupMode;
    const bool firstLoad = g->pages.empty();
    if (!modeChanged && !firstLoad) return;

    g->ours = true;
    g->userKeyFocus = false;
    removeControls();
    g->setupMode = nextSetup;
    g->shown = 0;
    g->scroll = 0;

    if (nextSetup) {
        for (HWND tab : g->tabs) {
            ShowWindow(tab, SW_HIDE);
            SetWindowLongPtrW(tab, GWL_STYLE, GetWindowLongPtrW(tab, GWL_STYLE) & ~WS_TABSTOP);
        }
        g->pages.swap(pages);
        updateSetupProgress(false);
        SetWindowPos(g->page, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); // Tab visits page controls before footer buttons
        SetWindowTextW(g->page, g->pages[0].title.c_str());
        createControls();
        if (firstLoad) {
            // Size new setup window to the Mac's 864x554 proportions, keeping its center on the monitor.
            RECT current{};
            GetWindowRect(g->main, &current);
            const DWORD style = static_cast<DWORD>(GetWindowLongPtrW(g->main, GWL_STYLE));
            const DWORD extra = static_cast<DWORD>(GetWindowLongPtrW(g->main, GWL_EXSTYLE));
            RECT wanted{0, 0, s(settings_setup::kSetupWidth), s(settings_setup::kSetupHeight)};
            AdjustWindowRectExForDpi(&wanted, style, FALSE, extra, g->dpi);
            const int w = wanted.right - wanted.left, h = wanted.bottom - wanted.top;
            const int cx = (current.left + current.right) / 2, cy = (current.top + current.bottom) / 2;
            const bool hidden = current.left <= -8000;
            SetWindowPos(g->main, nullptr, hidden ? -9000 : cx - w / 2, hidden ? -9000 : cy - h / 2, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
            place();
        }
    } else {
        if (g->setupProgress) {
            static const GUID said[] = {LiveSetting_Property_GUID};
            if (g->names) g->names->ClearHwndProps(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 1);
            DestroyWindow(std::exchange(g->setupProgress, nullptr));
        }
        for (HWND tab : g->tabs) DestroyWindow(tab);
        g->tabs.clear();
        g->pages.swap(pages);
        for (const Page& page : g->pages) {
            g->tabs.push_back(make(L"BUTTON", page.title, WS_VISIBLE | BS_AUTORADIOBUTTON | (g->tabs.empty() ? WS_TABSTOP | WS_GROUP : 0), g->main, controlProc, true));
            dress(g->tabs.back());
        }
        SetWindowPos(g->page, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        placeTabs();
        show(0);
    }
    g->ours = false;
    RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

void receive(const std::string& description, const std::wstring& section) {
    g->waiting.clear(); // this one is newer
    dropRows();
    const std::vector<Fields> lines = linesOf(description);
    std::vector<Page> pages = pagesOf(lines);
    if (pages.empty()) return;
    const Fields window = lines[0][0] == L"window" ? lines[0] : Fields(); // its title, and where to go
    if (window.size() > 1) setText(g->main, window[1]);
    const bool nextSetup = pages[0].setup.active;
    if (g->pages.empty() || nextSetup != g->setupMode) {
        syncMode(nextSetup, pages);
    } else if (nextSetup) {
        const bool sameStep = g->pages[0].setup.step == pages[0].setup.step && g->pages[0].setup.storyWidth == pages[0].setup.storyWidth;
        if (sameStep && sameControls(g->items(), pages[0].items)) {
            g->ours = true;
            g->pages[0].setup = pages[0].setup;
            refresh(g->items(), pages[0].items);
            pages[0].items = std::move(g->items());
            g->pages.swap(pages);
            updateSetupProgress(true);
            g->ours = false;
        } else {
            if (!sameStep) g->scroll = 0;
            rebuild(pages);
            SetWindowTextW(g->page, g->pages[0].title.c_str());
            updateSetupProgress(true);
            if (!sameStep) {
                if (HWND first = fallbackFocus()) SetFocus(first);
                scrollTo(0);
            }
        }
    } else if (pages.size() != g->pages.size()) {
        // The settings as a whole, or the one page of "Report a problem" over them: another bar, and the page of the same name.
        const std::wstring before = g->shown < g->pages.size() ? g->pages[g->shown].id : std::wstring();
        const HWND focused = GetFocus();
        const bool hadFocus = focused && (focused == g->main || IsChild(g->main, focused));
        size_t wanted = 0;
        for (size_t i = 0; i < pages.size(); ++i)
            if (pages[i].id == section || (section.empty() && pages[i].id == before)) { wanted = i; break; }
        commitAll();
        g->ours = true;
        removeControls();
        g->pages.swap(pages);
        g->shown = wanted;
        for (HWND tab : g->tabs) DestroyWindow(tab);
        g->tabs.clear();
        for (const Page& page : g->pages) {
            g->tabs.push_back(make(L"BUTTON", page.title, WS_VISIBLE | BS_AUTORADIOBUTTON | (g->tabs.empty() ? WS_TABSTOP | WS_GROUP : 0), g->main, controlProc, true));
            dress(g->tabs.back());
        }
        SetWindowPos(g->page, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        placeTabs();
        show(wanted);
        if (hadFocus && wanted < g->tabs.size()) SetFocus(g->tabs[wanted]);
        RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    } else if (sameControls(g->items(), pages[g->shown].items)) {
        g->ours = true;
        refresh(g->items(), pages[g->shown].items);
        pages[g->shown].items = std::move(g->items());
        g->pages.swap(pages);
        g->ours = false;
    } else {
        rebuild(pages);
    }
    if (!g->setupMode) {
        for (size_t i = 0; i < g->pages.size(); ++i) if (g->pages[i].id == section && i != g->shown) { show(i); break; }
    }
    if (window.size() > 2 && !window[2].empty()) goTo(window[2]);
}

// ---------------------------------------------------------------------------
// What the person does
// ---------------------------------------------------------------------------

void pick(Item& item) {
    const auto at = static_cast<size_t>(SendMessageW(item.window, CB_GETCURSEL, 0, 0));
    if (at >= item.choices.size() || item.choices[at].first == item.value) return;
    item.value = item.choices[at].first;
    InvalidateRect(item.window, nullptr, FALSE);
    tell(item.id, item.value);
}

// The card of what was chosen, and of what no longer is: they are behind all the controls of their rows.
void cardsChanged() { RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN); }

void heard(HWND control, UINT code) {
    Item* item = itemOf(control);
    if (!item) return;
    if (code == EN_CHANGE && isField(*item) && item->empty != !GetWindowTextLengthW(control)) { // also when it is us who change it
        item->empty = !item->empty;
        InvalidateRect(control, nullptr, TRUE);
    }
    if (code == EN_CHANGE && isTall(item->kind)) fitBar(control);
    if (code == EN_CHANGE && item->kind == Kind::Text) turnAdders();
    if (g->ours) return;
    // In a field that adds to a list, a comma ends the word, as on the Mac. The field is emptied here: the next word may be on its way.
    if (code == EN_CHANGE && item->kind == Kind::Text && adderOf(*item) && textOf(control).find(L',') != std::wstring::npos) {
        commit(*item);
        item->value.clear();
        SetWindowTextW(control, L"");
        return;
    }
    switch (item->kind) {
    case Kind::Switch:
        if (code != BN_CLICKED) return;
        item->on = SendMessageW(control, BM_GETCHECK, 0, 0) == BST_CHECKED;
        cardsChanged();
        tell(item->id, item->on ? L"1" : L"0");
        return;
    case Kind::Handle: if (code == BN_CLICKED) tell(item->id, item->look == L"up" ? L"-1" : L"1"); return;
    case Kind::Option: case Kind::Tab:
        if (code != BN_CLICKED || item->on) return;
        for (Item& other : g->items()) {
            if (other.kind != item->kind || other.id != item->id) continue;
            other.on = &other == item;
        }
        cardsChanged();
        tell(item->id, item->value);
        return;
    case Kind::Button:
        if (code != BN_CLICKED) return;
        if (item->needsText) { // the keyboard goes back to the field, for the next one
            if (const Item* field = fieldOf(*item)) { commit(const_cast<Item&>(*field)); SetFocus(field->window); }
        }
        tell(item->id);
        return;
    case Kind::Recorder:
        if (code != BN_CLICKED) return;
        if (g->recorder) return stopRecording();
        SetFocus(control);
        g->recorder = control;
        g->held = (GetKeyState(VK_MENU) < 0 ? MOD_ALT : 0) | (GetKeyState(VK_CONTROL) < 0 ? MOD_CONTROL : 0) | (GetKeyState(VK_SHIFT) < 0 ? MOD_SHIFT : 0);
        g->physicalHeld = g->physicalPressed = 0;
        g->ordinaryKeySeen = false;
        for (const UINT vk : {VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LSHIFT, VK_RSHIFT, VK_LWIN, VK_RWIN}) {
            if (GetAsyncKeyState(static_cast<int>(vk)) < 0) {
                const UINT bit = physicalModifierVk(vk);
                g->physicalHeld |= bit;
                g->physicalPressed |= bit;
            }
        }
        setText(control, item->value);
        tell(item->id);
        return;
    case Kind::List:
        if (code == CBN_SELENDCANCEL) choose(*item); // Esc, or a click elsewhere
        if (code == CBN_CLOSEUP || (code == CBN_SELCHANGE && !SendMessageW(control, CB_GETDROPPEDSTATE, 0, 0))) pick(*item);
        if (code == CBN_CLOSEUP) resume();
        return;
    case Kind::Text: case Kind::Secret: case Kind::Paragraph: if (code == EN_KILLFOCUS) commit(*item); return;
    case Kind::Search: if (code == EN_CHANGE) searchAgain(static_cast<size_t>(item - g->items().data())); return;
    case Kind::Found: if (code == LBN_DBLCLK) chooseFound(*item); return; // from a screen reader: a click of the mouse chose already
    default: return;
    }
}

// Enter: the button that has the focus. In a field, after what was typed, the main button of its row, or else of the page.
void enter() {
    const HWND focus = GetFocus();
    Item* item = itemOf(focus);
    if (!item) return;
    if (isButton(*item)) { SendMessageW(focus, BM_CLICK, 0, 0); return; }
    if (item->kind == Kind::Search || item->kind == Kind::Found) return chooseFound(item->kind == Kind::Found ? *item : item[1]);
    if (!isField(*item)) return;
    commit(*item);
    const Item* main = nullptr;
    for (const Item& button : g->items()) {
        if (button.kind != Kind::Button || button.look != L"main" || (button.footer && !g->setupMode)) continue; // Enter does not close Settings
        if (!main || (button.help == item->text && main->help != item->text)) main = &button;
    }
    if (main && main->enabled) tell(main->id);
}

// The second click of two, or one that was already on its way, is for what was at that place: "Remover" once came where "Cancelar" had been.
// And Enter, still held down, was for the button before. A screen reader says which control it wants, and is always heard.
bool isLate(const MSG& message) {
    const Item* item = itemOf(message.hwnd);
    if (!item || item->kind == Kind::Paragraph) return false;
    if (message.message == WM_KEYDOWN) return message.wParam == VK_RETURN && message.lParam & (1 << 30);
    if (message.message != WM_LBUTTONDOWN && message.message != WM_LBUTTONDBLCLK) return false;
    return !isField(*item) && item->since && GetTickCount64() - item->since < GetDoubleClickTime();
}

// Esc: gives up a search, and nothing else. The window would close with what was typed.
void escape() {
    if (g->drag.active) { letGo(false); if (GetCapture() == g->drag.grip) ReleaseCapture(); return; }
    const Item* item = itemOf(GetFocus());
    if (item && (item->kind == Kind::Search || item->kind == Kind::Found)) tell(item->id + L".close");
}

void wheel(WPARAM w) {
    UINT lines = 3;
    SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
    RECT c;
    GetClientRect(g->page, &c);
    const int step = lines == WHEEL_PAGESCROLL ? static_cast<int>(c.bottom) : static_cast<int>(lines) * s(20);
    scrollTo(g->scroll - MulDiv(GET_WHEEL_DELTA_WPARAM(w), step, WHEEL_DELTA));
}

// One line of a list that is searched: the chosen one has a mark, and where Enter chooses, another color.
void drawFound(const Item& list, const DRAWITEMSTRUCT& draw) {
    const Theme& t = g->theme;
    FillRect(draw.hDC, &draw.rcItem, g->fieldBrush);
    if (draw.itemID >= list.found.size()) return;
    const auto& choice = list.choices[list.found[draw.itemID]];
    const bool chosen = choice.first == list.value;
    if (draw.itemState & ODS_SELECTED) {
        Graphics canvas(draw.hDC);
        smooth(canvas);
        const bool here = draw.itemState & ODS_FOCUS && !(draw.itemState & ODS_NOFOCUSRECT);
        box(canvas, inset(draw.rcItem, s(1)), 4, t.chosen, here ? t.accent : Color(0, 0, 0, 0), 2);
    }
    RECT words = draw.rcItem;
    words.left += s(9);
    words.right -= s(34);
    write(draw.hDC, choice.second, words, chosen ? Strong : Body, t.text, DT_SINGLELINE | DT_VCENTER | DT_PATH_ELLIPSIS);
    if (chosen) write(draw.hDC, L"\uE73E", {words.right, draw.rcItem.top, draw.rcItem.right - s(6), draw.rcItem.bottom}, Icon, t.accent, kCentered);
}

void drawLine(const DRAWITEMSTRUCT& draw) {
    const Item* item = itemOf(draw.hwndItem);
    if (item && item->kind == Kind::Found) return drawFound(*item, draw);
    if (!item || draw.itemState & ODS_COMBOBOXEDIT || draw.itemID >= item->choices.size()) {
        InvalidateRect(draw.hwndItem, nullptr, FALSE); // the closed list is ours to draw
        return;
    }
    const Theme& t = g->theme;
    FillRect(draw.hDC, &draw.rcItem, g->fieldBrush);
    if (draw.itemState & ODS_SELECTED) {
        Graphics canvas(draw.hDC);
        smooth(canvas);
        box(canvas, inset(draw.rcItem, s(2)), 4, t.chosen);
    }
    RECT words = draw.rcItem;
    words.left += s(11);
    write(draw.hDC, item->choices[draw.itemID].second, words, Body, t.text);
}

LRESULT CALLBACK pageProc(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (!g) return DefWindowProcW(window, message, w, l);
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [](HDC dc, const RECT&) { drawPage(dc, 0, g->scroll); });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_TIMER: if (w == kDragTimer) moveRows(); return 0;
    case WM_SIZE: if (!g->ours && !g->pages.empty()) { g->ours = true; place(); g->ours = false; } return 0;
    case WM_COMMAND: heard(reinterpret_cast<HWND>(l), HIWORD(w)); return 0;
    case WM_CTLCOLOREDIT: case WM_CTLCOLORLISTBOX:
        SetTextColor(reinterpret_cast<HDC>(w), g->theme.text.ToCOLORREF());
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.field.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->fieldBrush);
    case WM_CTLCOLORSTATIC: // text that is only to read, or a field that is off: the words of the page are drawn by us and do not ask
        if (const Item* item = itemOf(reinterpret_cast<HWND>(l)); item && item->shared) {
            SetTextColor(reinterpret_cast<HDC>(w), g->theme.off.ToCOLORREF());
            SetBkColor(reinterpret_cast<HDC>(w), g->theme.field.ToCOLORREF());
            return reinterpret_cast<LRESULT>(g->fieldBrush);
        }
        SetTextColor(reinterpret_cast<HDC>(w), g->theme.text.ToCOLORREF());
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.key.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->keyBrush);
    case WM_MEASUREITEM: reinterpret_cast<MEASUREITEMSTRUCT*>(l)->itemHeight = static_cast<UINT>(s(32)); return TRUE;
    case WM_DRAWITEM: drawLine(*reinterpret_cast<DRAWITEMSTRUCT*>(l)); return TRUE;
    case WM_MOUSEWHEEL: wheel(w); return 0;
    case WM_NCHITTEST: { // over the bar we draw, the mouse is over the system's
        RECT r;
        POINT at{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
        ScreenToClient(window, &at);
        GetClientRect(window, &r);
        if (at.x >= r.right - s(kBar) && at.x < r.right && g->height > r.bottom) return HTVSCROLL;
        return DefWindowProcW(window, message, w, l);
    }
    case WM_VSCROLL: {
        SCROLLINFO info{sizeof(info), SIF_ALL};
        GetScrollInfo(window, SB_VERT, &info);
        const int page = static_cast<int>(info.nPage);
        switch (LOWORD(w)) {
        case SB_LINEUP: scrollTo(g->scroll - s(40)); break;
        case SB_LINEDOWN: scrollTo(g->scroll + s(40)); break;
        case SB_PAGEUP: scrollTo(g->scroll - page); break;
        case SB_PAGEDOWN: scrollTo(g->scroll + page); break;
        case SB_THUMBTRACK: case SB_THUMBPOSITION: scrollTo(info.nTrackPos); break;
        default: break;
        }
        return 0;
    }
    default: return DefWindowProcW(window, message, w, l);
    }
}

// ---------------------------------------------------------------------------
// The window's life
// ---------------------------------------------------------------------------

void freeLook() {
    for (HFONT& font : g->fonts) { if (font) DeleteObject(font); font = nullptr; }
    for (HBRUSH* brush : {&g->fieldBrush, &g->keyBrush}) { if (*brush) DeleteObject(*brush); *brush = nullptr; }
}

// Fonts, colors and the window's frame, for the scale and the theme of now.
void look() {
    HFONT before[Faces];
    std::copy(std::begin(g->fonts), std::end(g->fonts), before);
    makeFonts();
    g->theme = themeNow(liquid::windowsIsLight());
    for (HBRUSH brush : {g->fieldBrush, g->keyBrush}) if (brush) DeleteObject(brush);
    g->fieldBrush = CreateSolidBrush(g->theme.field.ToCOLORREF());
    g->keyBrush = CreateSolidBrush(g->theme.key.ToCOLORREF());

    const BOOL dark = !g->theme.light;
    const COLORREF caption = g->theme.window.ToCOLORREF(), text = g->theme.text2.ToCOLORREF();
    DwmSetWindowAttribute(g->main, 20 /*DWMWA_USE_IMMERSIVE_DARK_MODE*/, &dark, sizeof(dark));
    DwmSetWindowAttribute(g->main, 35 /*DWMWA_CAPTION_COLOR*/, &caption, sizeof(caption));
    DwmSetWindowAttribute(g->main, 36 /*DWMWA_TEXT_COLOR*/, &text, sizeof(text));

    for (HWND tab : g->tabs) dress(tab);
    if (!g->pages.empty()) {
        g->ours = true;
        for (const Item& item : g->items()) if (item.window) dress(item.window, item.kind, item.look);
        placeTabs();
        place();
        g->ours = false;
        RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN);
    }
    for (HFONT font : before) if (font) DeleteObject(font);
}

LRESULT CALLBACK mainProc(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (!g || g->main != window) return DefWindowProcW(window, message, w, l);
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [](HDC dc, const RECT&) { drawBar(dc, 0, 0); });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_SIZE: if (w != SIZE_MINIMIZED && (!g->tabs.empty() || g->setupMode)) placeTabs(); return 0;
    case WM_GETMINMAXINFO: {
        RECT least{0, 0, s(kMinWidth), s(kMinHeight)};
        AdjustWindowRectExForDpi(&least, WS_OVERLAPPEDWINDOW, FALSE, 0, g->dpi);
        reinterpret_cast<MINMAXINFO*>(l)->ptMinTrackSize = {least.right - least.left, least.bottom - least.top};
        return 0;
    }
    case WM_COMMAND: {
        if (LOWORD(w) == IDOK && !l) { enter(); return 0; }
        if (LOWORD(w) == IDCANCEL && !l) { escape(); return 0; }
        if (l) {
            if (Item* item = itemOf(reinterpret_cast<HWND>(l)); item && item->footer) {
                heard(reinterpret_cast<HWND>(l), HIWORD(w));
                return 0;
            }
        }
        const auto tab = std::find(g->tabs.begin(), g->tabs.end(), reinterpret_cast<HWND>(l));
        const auto at = static_cast<size_t>(tab - g->tabs.begin());
        if (l && tab != g->tabs.end() && HIWORD(w) == BN_CLICKED && at != g->shown && !g->ours) {
            bool hadLevel = false;
            for (const Item& item : g->items()) if (item.kind == Kind::Level) { hadLevel = true; break; }
            show(at);
            for (HWND each : g->tabs) InvalidateRect(each, nullptr, FALSE);
            if (hadLevel) tell(L"window.section", g->pages[at].id);
        }
        return 0;
    }
    case WM_MOUSEWHEEL: wheel(w); return 0;
    case WM_ACTIVATE:
        if (LOWORD(w) == WA_INACTIVE) { if (GetFocus()) g->focused = GetFocus(); }
        else tell(L"window.activated");
        break;
    case WM_SETFOCUS:
        SetFocus(IsChild(window, g->focused) && IsWindowEnabled(g->focused) ? g->focused : fallbackFocus());
        return 0;
    case WM_SETTINGCHANGE: case WM_SYSCOLORCHANGE: case WM_THEMECHANGED:
        look();
        return 0;
    case WM_DPICHANGED: {
        g->dpi = HIWORD(w);
        const RECT& there = *reinterpret_cast<RECT*>(l);
        SetWindowPos(window, nullptr, there.left, there.top, there.right - there.left, there.bottom - there.top, SWP_NOZORDER | SWP_NOACTIVATE);
        look();
        return 0;
    }
    case WM_APP: update(std::exchange(g->waiting, {})); return 0;
    case kLevel:
        for (Item& item : g->items()) {
            if (item.kind != Kind::Level || item.width == static_cast<int>(w)) continue;
            item.width = static_cast<int>(w);
            RECT bar = item.at;
            OffsetRect(&bar, 0, -g->scroll);
            InflateRect(&bar, 0, s(6)); // a loud voice goes a little out of it
            InvalidateRect(g->page, &bar, FALSE);
        }
        return 0;
    case kHeld: {
        POINT pt;
        const HWND under = GetCursorPos(&pt) ? WindowFromPoint(pt) : nullptr;
        if (under && (under == window || IsChild(window, under))) return 1;
        const Item* item = g->userKeyFocus ? itemOf(GetFocus()) : nullptr;
        return item && isButton(*item) ? 1 : 0;
    }
    case WM_CLOSE: close(); return 0;
    case WM_DESTROY:
        levels = nullptr;
        g->ours = true;
        if (g->setupProgress) {
            static const GUID said[] = {LiveSetting_Property_GUID};
            if (g->names) g->names->ClearHwndProps(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 1);
            g->setupProgress = nullptr;
        }
        removeControls();
        tell(L"window.closed");
        return 0;
    case WM_NCDESTROY:
        freeLook();
        if (g->names) g->names->Release();
        delete g;
        g = nullptr;
        CoUninitialize();
        return 0;
    default: break;
    }
    return DefWindowProcW(window, message, w, l);
}

void createWindow(bool hidden, HICON icon) {
    static const bool registered = [] {
        WNDCLASSW kind{};
        kind.hInstance = GetModuleHandleW(nullptr);
        kind.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
        kind.lpfnWndProc = mainProc;
        kind.lpszClassName = L"VersaillesSettingsWindow";
        RegisterClassW(&kind);
        kind.lpfnWndProc = pageProc;
        kind.lpszClassName = L"VersaillesSettingsPage";
        return RegisterClassW(&kind) != 0;
    }();
    if (!registered) return;
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    g = new Window();
    CoCreateInstance(CLSID_AccPropServices, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&g->names));

    POINT cursor;
    GetCursorPos(&cursor);
    MONITORINFO monitor{sizeof(monitor)};
    GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &monitor);
    const RECT& work = monitor.rcWork;
    const DWORD style = (hidden ? WS_POPUP : WS_OVERLAPPEDWINDOW) | WS_CLIPCHILDREN;
    const DWORD extra = hidden ? WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW : WS_EX_APPWINDOW;
    g->main = CreateWindowExW(extra, L"VersaillesSettingsWindow", L"", style, hidden ? -9000 : work.left, hidden ? -9000 : work.top, 8, 8,
                              nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    for (const WPARAM size : {ICON_SMALL, ICON_BIG}) SendMessageW(g->main, WM_SETICON, size, reinterpret_cast<LPARAM>(icon));
    g->page = CreateWindowExW(WS_EX_CONTROLPARENT, L"VersaillesSettingsPage", L"", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_VSCROLL,
                              0, 0, 8, 8, g->main, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (const UINT dpi = GetDpiForWindow(g->main)) g->dpi = dpi;
    levels = g->main;
    look();
    RECT size{0, 0, s(kWidth), s(kHeight - 34)};
    AdjustWindowRectExForDpi(&size, style, FALSE, extra, g->dpi);
    const int wide = (std::min)(size.right - size.left, work.right - work.left), high = (std::min)(size.bottom - size.top, work.bottom - work.top);
    SetWindowPos(g->main, nullptr, hidden ? -9000 : work.left + (work.right - work.left - wide) / 2,
                 hidden ? -9000 : work.top + (work.bottom - work.top - high) / 2, wide, high, SWP_NOZORDER | SWP_NOACTIVATE);
    SendMessageW(g->main, WM_CHANGEUISTATE, MAKEWPARAM(UIS_INITIALIZE, 0), 0);
}

} // namespace

void open(const std::string& description, const std::string& section, bool hidden, HICON icon, Changed changed) {
    if (!g) createWindow(hidden, icon);
    if (!g) return;
    g->changed = std::move(changed);
    receive(description, wideFromUtf8(section));
    if (hidden) ShowWindow(g->main, SW_SHOWNOACTIVATE);
    else {
        // For the first window of a program, Windows does what its shortcut or launcher asked, minimized or hidden, instead of
        // what the call says. That was for the start; whoever asks for Settings wants to see it.
        ShowWindow(g->main, SW_SHOW);
        ui::activate(g->main);
    }
}

void update(const std::string& description) {
    if (!g || description.empty()) return;
    // Until a click ends, or a list closes, the control has to be the same one, or what is being done with it is lost.
    const HWND held = GetCapture();
    const auto isOpen = [](const Item& item) { return item.kind == Kind::List && SendMessageW(item.window, CB_GETDROPPEDSTATE, 0, 0); };
    // And a row that was let go gets to its place first.
    const bool goes = g->drag.settling && !g->drag.placed;
    if (goes || (held && (IsChild(g->page, held) || itemOf(held))) || std::any_of(g->items().begin(), g->items().end(), isOpen)) g->waiting = description;
    else receive(description, L"");
}

void close() {
    if (!g) return;
    commitAll();
    DestroyWindow(g->main);
}

bool dialogMessage(MSG* message) {
    if (!g) return false;
    if (message->message == WM_KEYDOWN && (message->hwnd == g->main || IsChild(g->main, message->hwnd))
        && (message->wParam == VK_TAB || message->wParam == VK_LEFT || message->wParam == VK_RIGHT || message->wParam == VK_UP || message->wParam == VK_DOWN)) {
        g->userKeyFocus = true;
    }
    return isLate(*message) || IsDialogMessageW(g->main, message);
}

bool tookHotkey(UINT modifiers, UINT key) {
    if (!g || !g->recorder) return false;
    recorded(modifiers, key);
    return true;
}

} // namespace settings

extern "C" void versailles_win_settings_level(int32_t percent) {
    if (const HWND window = settings::levels) PostMessageW(window, settings::kLevel, static_cast<WPARAM>((std::min)(100, (std::max)(0, static_cast<int>(percent)))), 0);
}

extern "C" int32_t versailles_win_screen_reader_active(void) {
    BOOL active = FALSE;
    return SystemParametersInfoW(SPI_GETSCREENREADER, 0, &active, 0) && active ? 1 : 0;
}

extern "C" int32_t versailles_win_settings_held_by_person(void) {
    const HWND window = settings::levels;
    DWORD_PTR held = 0;
    return window && SendMessageTimeoutW(window, settings::kHeld, 0, 0, SMTO_ABORTIFHUNG | SMTO_NORMAL, 250, &held) && held ? 1 : 0;
}

extern "C" char* versailles_win_save_file(const char* default_name, const char* filter_name, const char* filter_spec, const char* default_ext) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    const bool ownsCom = SUCCEEDED(com);
    char* result = nullptr;
    IFileSaveDialog* dialog = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog))) && dialog) {
        const std::wstring wName = wideFromUtf8(default_name ? default_name : "");
        const std::wstring wFilterName = wideFromUtf8(filter_name ? filter_name : "All files");
        const std::wstring wFilterSpec = wideFromUtf8(filter_spec ? filter_spec : "*.*");
        const std::wstring wExt = wideFromUtf8(default_ext ? default_ext : "");
        COMDLG_FILTERSPEC spec[] = {{wFilterName.c_str(), wFilterSpec.c_str()}};
        dialog->SetFileTypes(1, spec);
        if (!wExt.empty()) dialog->SetDefaultExtension(wExt.c_str());
        if (!wName.empty()) dialog->SetFileName(wName.c_str());
        if (SUCCEEDED(dialog->Show(nullptr))) {
            IShellItem* item = nullptr;
            if (SUCCEEDED(dialog->GetResult(&item)) && item) {
                PWSTR path = nullptr;
                if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
                    const std::string utf8 = utf8FromWide(path);
                    result = static_cast<char*>(malloc(utf8.size() + 1));
                    if (result) memcpy(result, utf8.c_str(), utf8.size() + 1);
                    CoTaskMemFree(path);
                }
                item->Release();
            }
        }
        dialog->Release();
    }
    if (ownsCom) CoUninitialize();
    return result;
}
