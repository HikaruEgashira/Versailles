// The colours and the drawings of the Dobra, the Mac's own (`DobraTheme.swift`, `DobraArtwork.swift` and `DobraPill.swift`), drawn with
// Cairo over the glass in glass.js.
import Cairo from 'cairo';
import {ease, spring, CAPSULE} from './motion.js';

/** 0xrrggbb, and how much of it. */
const ink = (rgb, alpha = 1) => [(rgb >> 16 & 255) / 255, (rgb >> 8 & 255) / 255, (rgb & 255) / 255, alpha];
const white = alpha => ink(0xffffff, alpha);
/** `rgb` over `other`, `amount` of it. */
const mixed = (rgb, other, amount, alpha) => {
    const [to, from] = [ink(rgb), ink(other)];
    return [...[0, 1, 2].map(i => from[i] + (to[i] - from[i]) * amount), alpha];
};
export const css = ([r, g, b, a]) => `rgba(${[r, g, b].map(part => Math.round(part * 255)).join(',')},${a})`;

const REFLECTION = 0x65f3ff, ACTION = 0xa9edff, NIGHT = 0x101b30;

/**
 * What everything is painted with. `theme`: `dark`, `light` or `system`, which follows the desktop.
 * @param {{theme: string, isDesktopDark: boolean, hasContrast: boolean}} choice
 */
export function palette({theme, isDesktopDark, hasContrast}) {
    const isGlass = theme === 'system', isLight = theme === 'light' || (isGlass && !isDesktopDark);
    const pick = (light, dark, lightGlass = light, darkGlass = dark) => isGlass ? isLight ? lightGlass : darkGlass : isLight ? light : dark;
    const translucent = !hasContrast;
    const word = isLight ? NIGHT : 0xffffff;
    /** A colour of what the person points at: by day, by night and with more contrast. */
    const chosen = (day, night, dayContrast, nightContrast) => hasContrast ? isLight ? ink(NIGHT, dayContrast) : ink(ACTION, nightContrast)
        : isLight ? ink(0x1355b8, day) : ink(ACTION, night);
    return {
        isLight, isGlass, hasContrast, translucent,
        body: isGlass ? null : isLight ? [0xf4f7fb, 0xebeff6, 0xe3e9f3] : [0x142449, 0x060b1c, 0x141335],
        glass: ink(isLight ? 0xf0f2f7 : 0x1b202b),
        light: isLight ? white(translucent ? 0.4 : 0.38) : ink(0x639eff, translucent ? 0.35 : 0.28),
        text: ink(word),
        prompt: pick(ink(0x354866), white(0.76), ink(0x1f2f49), white(0.9)),
        detail: ink(pick(0x15468c, ACTION, 0x0b3270, 0xc4f2ff)),
        failed: ink(pick(0xb51532, 0xff9caf, 0x9e0f29)),
        paused: ink(isLight ? 0x33486e : 0xb9cbff),
        shield: ink(isLight ? 0x114ea8 : ACTION),
        accent: ink(isLight ? 0x1152b5 : ACTION),
        meterAccent: ink(isLight ? 0x1254bf : ACTION),
        meter: (isLight ? [0x0e47b0, 0x176ae0, 0x2382eb] : [0xffffff, REFLECTION, 0x7096ff]).map(rgb => ink(rgb)),
        ring: [ink(ACTION), ink(0x228bff), null, ink(0xb7b6ff), ink(0x6760ff), null, ink(ACTION)],
        borderWidth: hasContrast ? 2 : isGlass ? 1.2 : 1,
        border: hasContrast ? {
            stops: isGlass ? [isLight ? ink(0x0e1729, 0.72) : white(0.9), isLight ? ink(0x0e1729, 0.59) : white(0.74)]
                : isLight ? [ink(NIGHT, 0.72), ink(NIGHT, 0.58)] : [white(0.95), ink(ACTION, 0.8), ink(ACTION, 0.95)],
        } : isGlass ? {isAcross: true, stops: [white(0.83), white(0.16), isLight ? ink(0, 0.16) : white(0.16), white(0.57)]}
            : {stops: isLight ? [white(0.92), ink(0x162a4d, 0.18), ink(0x162a4d, 0.24)] : [white(0.6), null, ink(ACTION, 0.6)]},
        // How far each shadow spreads, how far down it falls, and its colour.
        shadows: [[32, 12, pick(ink(0x0c1a36, 0.18), ink(0x03153d, 0.31), ink(0, 0.16), ink(0, 0.3))],
            [8, 4, pick(ink(0x0c1a36, 0.1), ink(0x04194a, 0.21), ink(0, 0.08), ink(0, 0.18))]],
        tag: {fill: isLight ? ink(0x1355b8, translucent ? 0.11 : 0.14) : ink(ACTION, translucent ? 0.18 : 0.24), border: chosen(0.24, 0.36, 0.68, 0.92)},
        row: {fill: isLight ? ink(0x1355b8, translucent ? 0.13 : 0.16) : ink(ACTION, translucent ? 0.19 : 0.24), border: chosen(0.28, 0.38, 0.65, 0.88)},
        markShadow: isLight ? [ink(0x0e2247, 0.22), 3] : [ink(0x398aff, 0.6), 6],
    };
}

/** One stop for each colour, evenly. Null: nothing there, on both sides of it in the colour of that side. */
function blend(gradient, colours, places = colours.map((_, i) => i / (colours.length - 1))) {
    colours.forEach((colour, i) => {
        const sides = colour ? [colour] : [colours[i - 1], colours[i + 1]].filter(Boolean).map(([r, g, b]) => [r, g, b, 0]);
        for (const [r, g, b, a] of sides) gradient.addColorStopRGBA(places[i], r, g, b, a);
    });
    return gradient;
}

const down = (height, colours, places) => blend(new Cairo.LinearGradient(0, 0, 0, height), colours, places);
const around = (x, y, radius, colours, places, inner = 0) => blend(new Cairo.RadialGradient(x, y, inner, x, y, radius), colours, places);

export function capsule(context, x, y, width, height, radius) {
    const r = Math.max(0, Math.min(radius, width / 2, height / 2));
    context.newPath();
    for (const [cx, cy, turn] of [[x + width - r, y + r, -1], [x + width - r, y + height - r, 0], [x + r, y + height - r, 1], [x + r, y + r, 2]])
        context.arc(cx, cy, r, turn * Math.PI / 2, (turn + 1) * Math.PI / 2);
    context.closePath();
}

/** The corners of the Mac's windows, which turn little by little (`RoundedCornerStyle.continuous`): `capsule` where they do not fit. */
export function smooth(context, x, y, width, height, radius) {
    if (Math.min(width, height) < 2 * 1.52866 * radius) {
        capsule(context, x, y, width, height, radius);
        return;
    }
    // One corner, from the side at its left on: how far each point is from its two sides, in radii.
    const turn = [[[1.08849, 0], [0.86841, 0], [0.63149, 0.07491]], [[0.37282, 0.16906], [0.16906, 0.37282], [0.07491, 0.63149]], [[0, 0.86841], [0, 1.08849], [0, 1.52866]]];
    const [right, bottom] = [x + width, y + height], from = 1.52866 * radius;
    context.newPath();
    context.moveTo(right - from, y);
    for (const place of [(a, b) => [right - a, y + b], (a, b) => [right - b, bottom - a], (a, b) => [x + a, bottom - b], (a, b) => [x + b, y + a]]) {
        context.lineTo(...place(from, 0));
        for (const curve of turn) context.curveTo(...curve.flatMap(([a, b]) => place(a * radius, b * radius)));
    }
    context.closePath();
}

/** The surface of the pill, the bar and the answer, with its outline. `shape`: how its corners turn. */
export function surface(context, width, height, colours, radius = CAPSULE / 2, shape = capsule) {
    shape(context, 0, 0, width, height, radius);
    if (colours.body) {
        const amounts = colours.isLight ? [0.84, 0.88, 0.85] : [0.9, 0.96, 0.91];
        context.setSource(down(height, colours.body.map((rgb, i) => ink(rgb, colours.translucent ? amounts[i] : 1))));
        context.fillPreserve();
        context.setSource(around(width * 0.07, 0, 115, [colours.light, null]));
    } else {
        const veil = colours.isLight ? white(0.36) : ink(0x0b1326, 0.57);
        context.setSourceRGBA(...(colours.translucent ? veil : colours.glass));
        context.fillPreserve();
        context.setSource(blend(new Cairo.LinearGradient(0, 0, width, height), [white(0.13), null, ink(0, 0.045)]));
    }
    context.fill();
    const {stops, isAcross} = colours.border, line = colours.borderWidth;
    shape(context, line / 2, line / 2, width - line, height - line, radius - line / 2);
    context.setSource(isAcross ? blend(new Cairo.LinearGradient(0, 0, width, height), stops) : down(height, stops));
    context.setLineWidth(line);
    context.stroke();
}

/** The mark of the Dobra, in a square of `side`. `hasTip`: not while the tip is out, pointing. */
export function ribbon(context, side, hasTip = true) {
    context.save();
    context.scale(side / 400, side / 400);
    // Every gradient goes over the whole square, not over the piece it fills: so SwiftUI lays them on the Mac.
    const across = colours => blend(new Cairo.LinearGradient(0, 0, 400, 400), colours.map(rgb => ink(rgb)));
    const RIM = [0xffffff, REFLECTION, 0x669cff, 0xffffff];
    context.moveTo(144, 305);
    context.curveTo(179, 246, 237, 121, 266, 70);
    context.curveTo(284, 38, 317, 30, 346, 44);
    context.curveTo(378, 60, 382, 91, 367, 124);
    context.lineTo(265, 324);
    context.curveTo(238, 378, 164, 373, 144, 305);
    context.setSource(across([0xffffff, 0x9eeaff, 0x3abfff, 0x1162ff, 0x1925c4, 0xa185ff, 0xffffff]));
    context.fillPreserve();
    context.setSource(across(RIM));
    context.setLineWidth(10);
    context.stroke();
    context.moveTo(240, 237);
    context.curveTo(283, 134, 314, 25, 357, 56);
    context.setSourceRGBA(1, 1, 1, 0.92);
    context.setLineWidth(9);
    context.stroke();
    if (hasTip) {
        let [atX, atY] = [27, 89];
        const quad = (cx, cy, x, y) => {
            context.curveTo(atX + (cx - atX) * 2 / 3, atY + (cy - atY) * 2 / 3, x + (cx - x) * 2 / 3, y + (cy - y) * 2 / 3, x, y);
            [atX, atY] = [x, y];
        }, line = (x, y) => {
            context.lineTo(x, y);
            [atX, atY] = [x, y];
        };
        context.moveTo(27, 89);
        context.curveTo(19, 57, 40, 39, 70, 51);
        line(200, 111);
        quad(237, 128, 203, 149);
        line(179, 163);
        quad(166, 171, 176, 193);
        line(229, 290);
        quad(247, 326, 265, 324);
        context.curveTo(243, 376, 168, 376, 140, 325);
        line(109, 263);
        quad(102, 249, 90, 259);
        quad(73, 274, 66, 247);
        context.closePath();
        context.setSource(down(400, [0xffffff, REFLECTION, 0x309fff, 0x305bff, ACTION].map(rgb => ink(rgb))));
        context.fillPreserve();
        context.setSource(around(80, 40, 158, [white(1), white(0.55), white(0)], undefined, 5));
        context.fillPreserve();
        context.setSource(across(RIM));
        context.setLineWidth(10);
        context.stroke();
    }
    context.restore();
}

/** The mark of thinking, still: who shows it turns it. Its colours go around it, which Cairo has no gradient for. */
export function ring(context, side, colours) {
    const SLICES = 180, turn = 2 * Math.PI / SLICES, last = colours.ring.length - 1;
    context.setLineWidth(5);
    for (let i = 0; i < SLICES; i++) {
        const place = i / SLICES * last, k = Math.floor(place), [a, b] = [colours.ring[k], colours.ring[k + 1]];
        const [r, g, blue] = a && b ? [0, 1, 2].map(c => a[c] + (b[c] - a[c]) * (place - k)) : a ?? b;
        context.setSourceRGBA(r, g, blue, (a ? 1 - (place - k) : 0) + (b ? place - k : 0));
        // A little over the next one, or a line is seen between the two.
        const from = Math.PI / 6 + i * turn;
        context.newPath();
        context.arc(side / 2, side / 2, 11.5, from, from + turn * (a && b ? 1.6 : 1));
        context.stroke();
    }
}

/** The colours of the voice, from `top` to `bottom`. */
export const voice = (top, bottom, colours) => blend(new Cairo.LinearGradient(0, top, 0, bottom), colours.meter);

/** The voice, seven bars in the middle of `height`. */
export function meter(context, height, heights, colours) {
    heights.forEach((tall, i) => {
        capsule(context, i * 6, (height - tall) / 2, 3, tall, 1.5);
        context.setSource(voice((height - tall) / 2, (height + tall) / 2, colours));
        context.fill();
    });
}

/** `shield`, `pause`, `failed`, `stop` and `close`, as wide, as high, as thick and where the Mac has them, in a square of `side`. */
export function symbol(context, name, side, colour) {
    context.save();
    context.translate(side / 2, side / 2);
    context.setSourceRGBA(...colour);
    context.setLineCap(Cairo.LineCap.ROUND);
    context.setLineJoin(Cairo.LineJoin.ROUND);
    // The line of the two signs drawn over (`copy`, `copied`).
    context.setLineWidth(2);
    if (name === 'shield') {
        context.setLineWidth(2.25);
        context.moveTo(0, -10.85);
        context.curveTo(3, -9.6, 6, -8.7, 8.85, -8.3);
        context.lineTo(8.85, -1);
        context.curveTo(8.85, 4.9, 5.1, 8.7, 0, 10.85);
        context.curveTo(-5.1, 8.7, -8.85, 4.9, -8.85, -1);
        context.lineTo(-8.85, -8.3);
        context.curveTo(-6, -8.7, -3, -9.6, 0, -10.85);
        context.closePath();
        context.stroke();
        context.moveTo(-4.2, 0.4);
        context.lineTo(-1.3, 3.6);
        context.lineTo(4.2, -3.9);
        context.stroke();
    } else if (name === 'pause') {
        // This and the next sit a point below the middle, as there.
        for (const x of [-7.55, 1.45]) {
            capsule(context, x, -9, 6.1, 20, 1.3);
            context.fill();
        }
    } else if (name === 'failed') {
        context.setLineWidth(2.55);
        context.arc(0, 1, 10.85, 0, 2 * Math.PI);
        context.stroke();
        context.setLineWidth(2.35);
        context.moveTo(0, -3.9);
        context.lineTo(0, 1.7);
        context.stroke();
        context.arc(0, 5.5, 1.5, 0, 2 * Math.PI);
        context.fill();
    } else if (name === 'stop') {
        capsule(context, -6, -6, 12, 12, 3);
        context.fill();
    } else if (name === 'close') {
        // 14 points and medium in a square of 16, 13 and regular in a smaller one.
        const reach = side < 16 ? 4.4 : 4.8;
        for (const way of [1, -1]) {
            context.moveTo(-reach, -reach * way);
            context.lineTo(reach, reach * way);
        }
        context.setLineWidth(side < 16 ? 1.3 : 1.5);
        context.stroke();
    } else if (name === 'copy') {
        context.setLineWidth(1.8);
        capsule(context, -3.5, -3.5, 12, 12, 3);
        context.stroke();
        context.arc(-5.5, -5.5, 3, Math.PI, 1.5 * Math.PI);
        context.lineTo(0.5, -8.5);
        context.arc(0.5, -5.5, 3, 1.5 * Math.PI, 1.9 * Math.PI);
        context.moveTo(-8.5, -5.5);
        context.lineTo(-8.5, 0.5);
        context.arcNegative(-5.5, 0.5, 3, Math.PI, 0.6 * Math.PI);
        context.stroke();
    } else if (name === 'enter') {
        // Down from the end of the line above, and back to the beginning of the next one.
        context.setLineWidth(1.4);
        context.moveTo(0.4, -3.6);
        context.lineTo(3.6, -3.6);
        context.curveTo(4.6, -3.6, 5.2, -3, 5.2, -2);
        context.lineTo(5.2, 0);
        context.curveTo(5.2, 1, 4.6, 1.6, 3.6, 1.6);
        context.lineTo(-4.8, 1.6);
        context.moveTo(-2.2, -1);
        context.lineTo(-4.8, 1.6);
        context.lineTo(-2.2, 4.2);
        context.stroke();
    } else if (name === 'search') {
        context.setLineWidth(1.4);
        context.arc(-1.1, -1.1, 4.9, 0, 2 * Math.PI);
        context.moveTo(2.6, 2.6);
        context.lineTo(6.2, 6.2);
        context.stroke();
    } else if (name === 'copied') {
        context.arc(0, 0, 10, 0, 2 * Math.PI);
        // The mark is a hole in it: under it is what the pill is made of.
        context.fill();
        context.setOperator(Cairo.Operator.DEST_OUT);
        context.moveTo(-4.4, 0.4);
        context.lineTo(-1.2, 3.8);
        context.lineTo(4.6, -3.6);
        context.stroke();
    }
    context.restore();
}

/** `draw`, over the shadow of what it draws. `room`: how far the shadow may go on each side, in a square that is `width` by `height`. */
export function shaded(context, room, width, height, [colour, spread], draw) {
    // The shadow is the same picture, very small and then made big again, which spreads it.
    const coarse = 2 * spread, small = new Cairo.ImageSurface(Cairo.Format.ARGB32, ...[width, height].map(side => Math.ceil(side / coarse) + 1));
    const inSmall = new Cairo.Context(small);
    inSmall.scale(1 / coarse, 1 / coarse);
    inSmall.translate(room, room);
    draw(inSmall);
    inSmall.$dispose();
    context.save();
    context.scale(coarse, coarse);
    context.setSourceRGBA(...colour);
    context.maskSurface(small, 0, 0);
    context.restore();
    context.translate(room, room);
    draw(context);
}

/** The microphone of a conversation that goes on, folded as the ribbon is, in a square of `side`. */
export function microphone(context, side) {
    context.save();
    context.scale(side / 400, side / 400);
    const across = colours => blend(new Cairo.LinearGradient(0, 0, 400, 400), colours.map(rgb => ink(rgb)));
    const PRISM = [0xffffff, 0x9eeaff, 0x3abfff, 0x1162ff, 0x1925c4, 0xa185ff, 0xffffff];
    context.setLineCap(Cairo.LineCap.ROUND);
    context.setLineWidth(38);
    context.moveTo(88, 178);
    context.curveTo(88, 254, 134, 300, 200, 300);
    context.curveTo(266, 300, 312, 254, 312, 178);
    context.setSource(across(PRISM));
    context.stroke();
    context.moveTo(200, 300);
    context.curveTo(200, 340, 214, 364, 246, 368);
    context.setSource(across(PRISM));
    context.stroke();
    context.arc(200, 86, 62, Math.PI, 0);
    context.arc(200, 180, 62, 0, Math.PI);
    context.closePath();
    context.setSource(across([0xffffff, REFLECTION, 0x309fff, 0x305bff, ACTION]));
    context.fillPreserve();
    context.setSource(across([0xffffff, REFLECTION, 0x669cff, 0xffffff]));
    context.setLineWidth(12);
    context.stroke();
    context.moveTo(172, 190);
    context.curveTo(158, 116, 184, 62, 226, 58);
    context.setSourceRGBA(1, 1, 1, 0.92);
    context.setLineWidth(13);
    context.stroke();
    context.restore();
}

/** The size of what `drop` draws, from the edge it falls from. */
export const DROP = {width: 180, height: 116};

/** The pill before it is one: the glass of the edge lets go of a drop, which falls and opens. `time`: `Motion.at(now).drop`. */
export function drop(context, time, colours) {
    const y = -23 + 75 * ease(time / 0.47) + 12 * spring(time - 0.34, 0.46, 0.81), radius = 18 + 10 * ease(time / 0.325);
    const neck = 35 * (1 - ease((time - 0.285) / 0.145)), release = Math.min(1, Math.max(0, (time - 0.31) / 0.18)), middle = DROP.width / 2;
    // The drop and the edge are one shape. A thin neck breaks, and leaves two.
    let lobe = [], bottom = 0;
    context.newPath();
    const close = () => {
        if (!lobe.length) return;
        lobe.forEach(([half, at], i) => context[i ? 'lineTo' : 'moveTo'](middle - half, at));
        for (const [half, at] of lobe.reverse()) context.lineTo(middle + half, at);
        context.closePath();
        lobe = [];
    };
    for (let at = 0; at < 112; at += 0.32) {
        const r = radius + (at < neck ? (Math.sqrt(neck) - Math.sqrt(at)) ** 2 : 0), squared = r * r - (at - y) ** 2;
        if (squared > 0) {
            lobe.push([Math.sqrt(squared), at]);
            bottom = at;
        } else {
            close();
        }
    }
    close();
    const top = Math.max(0, y - radius), base = Math.max(1, bottom), glow = ease((base - 16) / 32);
    const fall = (stops, places) => blend(new Cairo.LinearGradient(0, top, 0, base), stops, places);
    const lit = (rgb, over, alpha, dim) => mixed(rgb, over, glow, dim + (alpha - dim) * glow);
    const paint = (source, alpha) => {
        context.save();
        context.clipPreserve();
        context.setSource(source);
        context.paintWithAlpha(alpha);
        context.restore();
    };
    if (colours.isLight) {
        paint(fall([ink(0xf7f9fc), ink(0xc7eaff), ink(0x8ac6ff), lit(0xffffff, 0x8ac6ff, 1, 1)], [0, 0.55, 0.88, 1]),
            colours.translucent ? colours.isGlass ? 0.68 : 0.94 : 1);
        paint(around(middle - 15, y - 5, 17, [white(1), white(0)]), 0.6 * (1 - release) * glow);
        context.setSource(down(base, [white(0.92), ink(0x162a4d, 0.28), white(0.8)]));
    } else {
        const alpha = colours.translucent && colours.isGlass ? 0.65 : 1;
        paint(fall([ink(0x06070c), ink(0x12265e, 0.9), ink(0x2559b1, 0.68), lit(0x84eeff, 0x2559b1, 0.88, 0.68), lit(0xffffff, 0x2559b1, 1, 0.68)], [0, 0.4, 0.72, 0.91, 1]), alpha);
        paint(fall([ink(0x233866), ink(0x070e25), ink(0x171d43)]), release * alpha);
        paint(around(middle - 15, y - 5, 17, [white(1), white(0)]), 0.54 * (1 - release) * glow);
        context.setSource(down(base, [null, ink(ACTION), ink(0x85acff), lit(0xffffff, 0x85acff, 1, 0.6)]));
    }
    context.setLineWidth(1.35);
    context.stroke();
}
