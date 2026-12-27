// win_setup.h - Visuals and layout helpers for the seven-step setup mode of win_settings.cpp.
//
// Draws the static illustrations (last frame of the Mac scenes, matching reduced motion) and the setup header/progress
// capsules. Included only by win_settings.cpp inside namespace settings.
#pragma once

#include "dobra.h"

#include <algorithm>
#include <cmath>
#include <string>
#include <utility>
#include <vector>

namespace settings_setup {

using Gdiplus::Color;
using Gdiplus::Font;
using Gdiplus::FontFamily;
using Gdiplus::FontStyleBold;
using Gdiplus::FontStyleRegular;
using Gdiplus::Graphics;
using Gdiplus::GraphicsPath;
using Gdiplus::GraphicsState;
using Gdiplus::LinearGradientBrush;
using Gdiplus::LinearGradientModeVertical;
using Gdiplus::Pen;
using Gdiplus::PointF;
using Gdiplus::REAL;
using Gdiplus::RectF;
using Gdiplus::SolidBrush;
using Gdiplus::StringAlignmentCenter;
using Gdiplus::StringAlignmentFar;
using Gdiplus::StringAlignmentNear;
using Gdiplus::StringFormat;
using Gdiplus::UnitPixel;

constexpr int kSetupWidth = 864, kSetupHeight = 554;
constexpr int kSetupWideCutoff = 805;
constexpr int kSetupHeader = 74;
constexpr int kSetupSideWide = 48, kSetupSideNarrow = 24;
constexpr int kSetupColumnGap = 28;
constexpr int kSetupFooterMarginWide = 42, kSetupFooterMarginNarrow = 24;

inline REAL px(double pt, UINT dpi) { return static_cast<REAL>(pt * dpi / 96.0); }

inline void drawRoundBox(Graphics& g, const RectF& r, REAL radius, const Color& fill,
                         const Color& border = Color(0, 0, 0, 0), REAL thick = 1) {
    RectF area = r;
    if (border.GetA()) area.Inflate(-thick / 2, -thick / 2);
    GraphicsPath path;
    dobra::roundRect(path, area, radius);
    if (fill.GetA()) {
        SolidBrush brush(fill);
        g.FillPath(&brush, &path);
    }
    if (border.GetA()) {
        Pen pen(border, thick);
        g.DrawPath(&pen, &path);
    }
}

inline void drawString(Graphics& g, const std::wstring& text, const RectF& r, REAL sizePx, bool bold,
                       const Color& color, Gdiplus::StringAlignment align = StringAlignmentCenter,
                       Gdiplus::StringAlignment lineAlign = StringAlignmentCenter) {
    FontFamily family(L"Segoe UI Variable Display");
    FontFamily fallback(L"Segoe UI");
    const FontFamily& used = family.IsAvailable() ? family : fallback;
    Font font(&used, sizePx, bold ? FontStyleBold : FontStyleRegular, UnitPixel);
    StringFormat format;
    format.SetAlignment(align);
    format.SetLineAlignment(lineAlign);
    format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    SolidBrush brush(color);
    g.DrawString(text.c_str(), static_cast<INT>(text.size()), &font, r, &format, &brush);
}

// The seven progress pills on the right of the setup header.
inline void drawProgressPills(Graphics& g, const RECT& r, int step, int total, const Color& accent,
                              const Color& inactive, UINT dpi) {
    const int count = (std::max)(1, total);
    const int active = (std::max)(0, (std::min)(count - 1, step - 1));
    const REAL dot = px(7, dpi), wide = px(29, dpi), gap = px(6, dpi);
    const REAL totalW = wide + dot * (count - 1) + gap * (count - 1);
    REAL x = r.right - totalW;
    const REAL y = r.top + (r.bottom - r.top - dot) / 2.0f;
    for (int i = 0; i < count; ++i) {
        const REAL w = i == active ? wide : dot;
        drawRoundBox(g, RectF(x, y, w, dot), dot / 2.0f, i <= active ? accent : inactive);
        x += w + gap;
    }
}

// Letters as a shape, with the middle of the capitals and digits in the middle of `area`, so that they can be turned with what is under them.
// `align`: where the word is in it, from 0 at the left to 1.
inline void addLetters(GraphicsPath& path, const std::wstring& text, const RectF& area, REAL size, REAL tracking, REAL align = 0.5f) {
    const FontFamily semibold(L"Segoe UI Semibold"), plain(L"Segoe UI");
    const FontFamily& family = semibold.IsAvailable() ? semibold : plain;
    const REAL ascent = size * family.GetCellAscent(FontStyleRegular) / family.GetEmHeight(FontStyleRegular);
    std::vector<REAL> wide;
    REAL total = -tracking;
    for (const wchar_t letter : text) {
        GraphicsPath one;
        one.AddString(&letter, 1, &family, FontStyleRegular, size, PointF(0, 0), StringFormat::GenericTypographic());
        RectF bounds;
        one.GetBounds(&bounds);
        wide.push_back(bounds.GetRight() + bounds.X); // as much room after the letter as before it
        total += wide.back() + tracking;
    }
    PointF at(area.X + (area.Width - total) * align, area.Y + area.Height / 2 + size * 0.35f - ascent);
    for (size_t i = 0; i < text.size(); ++i) {
        path.AddString(&text[i], 1, &family, FontStyleRegular, size, at, StringFormat::GenericTypographic());
        at.X += wide[i] + tracking;
    }
}

// The setup header: Versailles ribbon + wordmark on the left. Progress pills live in their own accessible control.
inline void drawHeader(Graphics& g, const Color& textColor, UINT dpi, bool wide) {
    const REAL x = px(wide ? kSetupSideWide - 4 : kSetupSideNarrow, dpi);
    const REAL ribbonSize = px(32, dpi);
    const REAL headerH = px(kSetupHeader, dpi);
    dobra::ribbon(g, x, (headerH - ribbonSize) / 2.0f, ribbonSize);
    GraphicsPath words;
    addLetters(words, L"Versailles", RectF(x + ribbonSize + px(8.5, dpi), 0, px(160, dpi), headerH), px(17, dpi), px(-0.6, dpi), 0);
    SolidBrush ink(textColor);
    g.FillPath(&ink, &words);
}

// The calendar, the clock and the request of the Mac (CalendarDemo), still, in their last frame: Friday 19 at ten.
inline void drawCalendarScene(Graphics& g, const RECT& r, const std::wstring& extra) {
    std::wstring day = L"SEX", prompt = L"Mude para sexta, \x00E0s 10h";
    if (const size_t sep = extra.find(L'\x1F'); sep != std::wstring::npos) {
        day = extra.substr(0, sep);
        prompt = extra.substr(sep + 1);
    } else if (!extra.empty()) {
        prompt = extra;
    }
    const REAL rw = static_cast<REAL>(r.right - r.left), rh = static_cast<REAL>(r.bottom - r.top);
    const REAL scale = (std::min)(rw / 424.0f, rh / 348.0f);
    const GraphicsState saved = g.Save();
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAlias);
    g.TranslateTransform(r.left + rw / 2.0f, r.top + rh / 2.0f);
    g.ScaleTransform(scale, scale);

    {
        const GraphicsState turned = g.Save();
        g.TranslateTransform(-4.0f, -18.0f);
        const RectF sheet(-109.0f, -118.5f, 218.0f, 237.0f);
        // The turn makes straight lines of the curves, as if each unit were a pixel: it is done on a larger sheet, so that they stay round.
        constexpr REAL kFine = 16;
        // Where the Mac's three turns take the corners of the sheet: 7 degrees in the page, 10 back and 14 to the side.
        const PointF corners[4] = {{-85.7f * kFine, -121.5f * kFine}, {120.9f * kFine, -104.4f * kFine},
                                   {-117.2f * kFine, 101.2f * kFine}, {96.9f * kFine, 137.3f * kFine}};
        const RectF large(sheet.X * kFine, sheet.Y * kFine, sheet.Width * kFine, sheet.Height * kFine);
        const Gdiplus::Matrix grow(kFine, 0, 0, kFine, 0, 0), shrink(1 / kFine, 0, 0, 1 / kFine, 0, 0);
        const auto turn = [&](GraphicsPath& path) {
            path.Transform(&grow);
            path.Warp(corners, 4, large, nullptr, Gdiplus::WarpModePerspective);
            path.Transform(&shrink);
        };
        {
            const GraphicsState below = g.Save();
            g.RotateTransform(7.5f);
            dobra::shadow(g, RectF(-97.0f, -113.0f, 210.0f, 226.0f), 31.0f, 15.0f, 18.0f, 0x000000, 0.19);
            g.Restore(below);
        }
        for (int i = 3; i >= 1; --i) {
            GraphicsPath page;
            dobra::roundRect(page, RectF(sheet.X + i, sheet.Y + i * 3.5f, sheet.Width, sheet.Height), 31.0f);
            turn(page);
            SolidBrush white(dobra::rgb(0xffffff));
            Pen edge(dobra::rgb(0x8e8e93, 0.35), 1.0f);
            g.FillPath(&white, &page);
            g.DrawPath(&edge, &page);
        }
        GraphicsPath whole, head, words, number;
        dobra::roundRect(whole, sheet, 31.0f);
        turn(whole);
        SolidBrush paper(dobra::rgb(0xf7fafc)), ink(dobra::rgb(0x141b23)), white(dobra::rgb(0xffffff));
        g.FillPath(&paper, &whole);
        head.AddArc(sheet.X, sheet.Y, 62.0f, 62.0f, 180, 90);
        head.AddArc(sheet.GetRight() - 62.0f, sheet.Y, 62.0f, 62.0f, 270, 90);
        head.AddLine(sheet.GetRight(), sheet.Y + 62.0f, sheet.X, sheet.Y + 62.0f);
        head.CloseFigure();
        turn(head);
        LinearGradientBrush navy(PointF(18.0f, -114.0f), PointF(10.0f, -50.0f), dobra::rgb(0x3f4d6d), dobra::rgb(0x142449));
        navy.SetWrapMode(Gdiplus::WrapModeTileFlipXY);
        g.FillPath(&navy, &head);
        addLetters(words, day, RectF(sheet.X, sheet.Y, sheet.Width, 62.0f), 21.0f, 1.6f);
        turn(words);
        g.FillPath(&white, &words);
        Pen fuller(&white, 0.5f); // as heavy as the Mac's
        g.DrawPath(&fuller, &words);
        addLetters(number, L"19", RectF(sheet.X, sheet.Y + 62.0f, sheet.Width, 175.0f), 144.0f, -9.0f);
        turn(number);
        g.FillPath(&ink, &number);

        for (const REAL x : {-61.0f, 47.0f}) {
            const RectF ring(x, -131.0f, 14.0f, 36.0f);
            GraphicsPath shape, dark;
            dobra::roundRect(dark, RectF(ring.X, ring.Y + 3.0f, ring.Width, ring.Height), 7.0f);
            turn(dark);
            SolidBrush under(dobra::rgb(0x000000, 0.3));
            g.FillPath(&under, &dark);
            dobra::roundRect(shape, ring, 7.0f);
            turn(shape);
            RectF bounds;
            shape.GetBounds(&bounds);
            LinearGradientBrush metal(bounds, dobra::rgb(0x8e8e93), dobra::rgb(0x8e8e93), Gdiplus::LinearGradientModeHorizontal);
            dobra::setStops(metal, dobra::evenly({dobra::rgb(0x8e8e93), dobra::rgb(0xffffff), dobra::rgb(0xc6d6dc), dobra::rgb(0x8e8e93)}));
            g.FillPath(&metal, &shape);
        }
        g.Restore(turned);
    }

    {
        const GraphicsState turned = g.Save();
        g.TranslateTransform(98.0f, 58.0f);
        const RectF face(-66.5f, -66.5f, 133.0f, 133.0f);
        dobra::shadow(g, face, 66.5f, 9.0f, 13.0f, 0x000000, 0.19);
        dobra::shadow(g, face, 66.5f, 1.0f, 4.0f, 0x000000, 0.2);
        g.RotateTransform(9.0f);
        LinearGradientBrush dial(PointF(face.X, face.Y), PointF(face.GetRight(), face.GetBottom()), dobra::rgb(0xffffff), dobra::rgb(0xd6e8ea));
        g.FillEllipse(&dial, face);
        Pen rim(dobra::rgb(0xffffff), 2.0f);
        g.DrawEllipse(&rim, -65.5f, -65.5f, 131.0f, 131.0f);
        const auto stroke = [&](REAL wide, REAL from, REAL to, REAL degrees, double strength) {
            Pen pen(dobra::rgb(0x151d26, strength), wide);
            pen.SetStartCap(Gdiplus::LineCapRound);
            pen.SetEndCap(Gdiplus::LineCapRound);
            const GraphicsState here = g.Save();
            g.RotateTransform(degrees);
            g.DrawLine(&pen, 0.0f, from, 0.0f, to);
            g.Restore(here);
        };
        for (int i = 0; i < 60; ++i) {
            if (i % 5 == 0) stroke(2.0f, -59.5f, -52.5f, i * 6.0f, 1);
            else stroke(1.0f, -58.0f, -54.0f, i * 6.0f, 0.52);
        }
        stroke(5.0f, -30.0f, -2.0f, -60.0f, 1);
        stroke(4.0f, -44.0f, -2.0f, 0.0f, 1);
        SolidBrush white(dobra::rgb(0xffffff)), red(dobra::rgb(0xff383c));
        g.FillEllipse(&white, -5.5f, -5.5f, 11.0f, 11.0f);
        g.FillEllipse(&red, -3.5f, -3.5f, 7.0f, 7.0f);
        g.Restore(turned);
    }

    {
        const FontFamily semibold(L"Segoe UI Semibold"), plain(L"Segoe UI");
        const Font font(semibold.IsAvailable() ? &semibold : &plain, 16.0f, FontStyleRegular, UnitPixel);
        RectF words;
        g.MeasureString(prompt.c_str(), static_cast<INT>(prompt.size()), &font, PointF(0, 0), StringFormat::GenericTypographic(), &words);
        const REAL wide = 12 + 32 + 8 + words.Width + 19;
        const RectF pill(-82.0f - wide / 2, 109.0f, wide, 50.0f);
        dobra::shadow(g, pill, 25.0f, 8.0f, 7.0f, 0x000000, 0.2);
        GraphicsPath shape;
        dobra::roundRect(shape, pill, 25.0f);
        LinearGradientBrush fill(pill, dobra::rgb(0x303640), dobra::rgb(0x111720), LinearGradientModeVertical);
        g.FillPath(&fill, &shape);
        Pen edge(dobra::rgb(0xffffff, 0.2), 1.0f);
        g.DrawPath(&edge, &shape);
        dobra::ribbon(g, pill.X + 12.0f, pill.Y + 9.0f, 32.0f);
        SolidBrush white(dobra::rgb(0xffffff));
        g.DrawString(prompt.c_str(), static_cast<INT>(prompt.size()), &font, PointF(pill.X + 52.0f, pill.Y + (pill.Height - words.Height) / 2),
                     StringFormat::GenericTypographic(), &white);
    }

    dobra::arrow(g, PointF(-159.0f, 32.0f), 1.08f, 0, false);
    g.Restore(saved);
}

// The calculator of the Mac (CalculatorDemo), still: "0" and pale with the pointer coming, and then "42" with it on the equals sign.
inline void drawCalculatorScene(Graphics& g, const RECT& r, bool success, bool light, UINT dpi) {
    const REAL rw = static_cast<REAL>(r.right - r.left), rh = static_cast<REAL>(r.bottom - r.top);
    const REAL scale = (std::min)({px(1, dpi), rw / 320.0f, rh / 354.0f}); // with the pointer, which goes past its left side
    const GraphicsState saved = g.Save();
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAlias);
    g.TranslateTransform(r.left + rw / 2.0f, r.top + rh / 2.0f);
    g.ScaleTransform(scale, scale);
    g.RotateTransform(-5.0f);

    const double alpha = success ? 1.0 : 0.53;
    const RectF body(-120.0f, -156.5f, 240.0f, 313.0f);
    GraphicsPath shape;
    dobra::roundRect(shape, body, 32.0f);
    const GraphicsState around = g.Save();
    g.SetClip(&shape, Gdiplus::CombineModeExclude); // it does not show through the body while that is pale
    dobra::shadow(g, body, 32.0f, 10.0f, 10.0f, 0x000000, 0.24 * alpha); // the scene ends a little below
    g.Restore(around);
    LinearGradientBrush fill(body, Color(), Color(), LinearGradientModeVertical);
    dobra::setStops(fill, dobra::evenly({dobra::rgb(0x5d6871, alpha), dobra::rgb(0x4d5863, alpha), dobra::rgb(0x3a4650, alpha), dobra::rgb(0x2a3944, alpha), dobra::rgb(0x293844, alpha)}));
    g.FillPath(&fill, &shape);
    Pen edge(dobra::rgb(0xffffff, 0.22 * alpha), 1.0f);
    g.DrawPath(&edge, &shape);

    drawString(g, success ? L"42" : L"0", RectF(body.X + 20.0f, body.Y + 20.0f, 194.0f, 65.0f),
               50.0f, false, dobra::rgb(0xffffff, alpha), StringAlignmentFar, StringAlignmentCenter);
    const wchar_t* keys[16] = {L"7", L"8", L"9", L"\x00F7", L"4", L"5", L"6", L"\x00D7",
                               L"1", L"2", L"3", L"\x2212", L"0", L",", L"=", L"+"};
    for (int i = 0; i < 16; ++i) {
        const RectF cell(body.X + 20.0f + static_cast<REAL>(i % 4) * 52.0f, body.Y + 93.0f + static_cast<REAL>(i / 4) * 52.0f, 44.0f, 44.0f);
        SolidBrush key(i % 4 == 3 ? dobra::rgb(light ? 0xff8d28 : 0xff9230, alpha) : dobra::rgb(0xffffff, 0.16 * alpha));
        g.FillEllipse(&key, cell);
        drawString(g, keys[i], cell, 21.0f, true, dobra::rgb(0xffffff, alpha));
    }
    dobra::arrow(g, success ? Gdiplus::PointF(19.0f, 111.0f) : Gdiplus::PointF(-152.0f, 82.0f), 1.05f, 0, false);
    g.Restore(saved);
}

// The corners of the Mac, which begin to turn before those of a circle.
inline void squircle(GraphicsPath& path, const RectF& r, REAL radius) {
    static constexpr REAL kTurn[10][2] = {{1.528665f, 0}, {1.088493f, 0}, {0.868407f, 0}, {0.631494f, 0.074911f}, {0.631494f, 0.074911f},
                                          {0.372824f, 0.169060f}, {0.169060f, 0.372824f}, {0.074911f, 0.631494f}, {0, 0.868407f}, {0, 1.088493f}};
    path.Reset();
    // Clockwise from the upper right corner; in every other one the way goes along the other side first.
    for (int corner = 0; corner < 4; ++corner) {
        const bool right = corner < 2, bottom = corner == 1 || corner == 2, turned = corner % 2;
        PointF at[10 + 1];
        for (int i = 0; i <= 10; ++i) {
            REAL across = i < 10 ? kTurn[i][0] : 0, down = i < 10 ? kTurn[i][1] : 1.528665f;
            if (turned) std::swap(across, down);
            at[i] = PointF(right ? r.GetRight() - across * radius : r.X + across * radius, bottom ? r.GetBottom() - down * radius : r.Y + down * radius);
        }
        path.AddBezier(at[0], at[1], at[2], at[3]);
        path.AddBezier(at[4], at[5], at[6], at[7]);
        path.AddBezier(at[7], at[8], at[9], at[10]);
    }
    path.CloseFigure();
}

// The ribbon of the Mac in its dark tile (CompletionDemo), still.
inline void drawCompletionScene(Graphics& g, const RECT& r, UINT dpi) {
    const REAL rw = static_cast<REAL>(r.right - r.left), rh = static_cast<REAL>(r.bottom - r.top);
    const REAL tile = (std::min)({px(165, dpi), rw - px(8, dpi), rh - px(8, dpi)}), line = px(1, dpi);
    const RectF box(r.left + (rw - tile) / 2.0f, r.top + (rh - tile) / 2.0f, tile, tile);
    GraphicsPath path, edge;
    squircle(path, box, tile * 40 / 165);
    LinearGradientBrush fill(box, dobra::rgb(0x3e4042), dobra::rgb(0x141718), LinearGradientModeVertical);
    g.FillPath(&fill, &path);
    squircle(edge, RectF(box.X + line / 2, box.Y + line / 2, tile - line, tile - line), tile * 40 / 165 - line / 2);
    LinearGradientBrush prism(box, Color(), Color(), Gdiplus::LinearGradientModeForwardDiagonal);
    dobra::setStops(prism, dobra::prism(1));
    Pen rim(&prism, line);
    g.DrawPath(&rim, &edge);
    const REAL ribbon = tile * 118 / 165;
    dobra::ribbon(g, box.X + (tile - ribbon) / 2.0f, box.Y + (tile - ribbon) / 2.0f, ribbon);
}

} // namespace settings_setup
