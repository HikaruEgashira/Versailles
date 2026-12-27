// What the Settings window draws by hand: the dark round marks, the keys, the voice and the bar of each theme. Every sign is our own
// drawing, in the size and the thickness of the Mac's.
import Adw from 'gi://Adw?version=1';
import Cairo from 'cairo';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Graphene from 'gi://Graphene';
import Gtk from 'gi://Gtk?version=4.0';
import Pango from 'gi://Pango';
import PangoCairo from 'gi://PangoCairo';
import {capsule, microphone, palette, ribbon, surface} from './look.js';

const TURN = 2 * Math.PI;
const NIGHT = 0x060b1c, ACTION = 0xa9edff, GRAPHITE = 0x142449;
const PRISM = [0xffffff, 0x9eeaff, 0x3abfff, 0x1162ff, 0x1925c4, 0xa185ff, 0xffffff];

const parts = rgb => [(rgb >> 16) / 255, (rgb >> 8 & 255) / 255, (rgb & 255) / 255];
export const paint = (cr, rgb, alpha = 1) => cr.setSourceRGBA(...parts(rgb), alpha);

export function fade(gradient, colours, alpha = 1) {
    colours.forEach((rgb, i) => gradient.addColorStopRGBA(i / (colours.length - 1), ...parts(rgb), alpha));
    return gradient;
}

/** A picture with nothing to press. `draw`: with the size it has, and the picture itself as the last one: GTK keeps the function as long
 *  as the picture, and one that held the picture would keep both for good. The same goes for every signal here: it uses what comes in it. */
export function picture(width, height, draw) {
    const art = new Gtk.DrawingArea({content_width: width, content_height: height, valign: Gtk.Align.CENTER, halign: Gtk.Align.CENTER,
        can_target: false, accessible_role: Gtk.AccessibleRole.PRESENTATION});
    art.set_draw_func((area, cr, across, down) => {
        draw(cr, across, down, area);
        cr.$dispose();
    });
    return art;
}

/** `text`, in the face the window uses, with its middle at `x` and `y`, or its start at `x`. Says how wide it is, and with no `cr` only that. */
export function write(cr, art, text, size, weight, x = 0, y = 0, isStart = false, spacing = 0) {
    const layout = art.create_pango_layout(text), face = art.get_pango_context().get_font_description().copy();
    face.set_absolute_size(size * Pango.SCALE);
    face.set_weight(weight);
    layout.set_font_description(face);
    if (spacing) {
        const attributes = new Pango.AttrList();
        attributes.insert(Pango.attr_letter_spacing_new(spacing * Pango.SCALE));
        layout.set_attributes(attributes);
    }
    const [, box] = layout.get_pixel_extents();
    if (!cr) return box.width;
    cr.moveTo(isStart ? x : x - box.width / 2, y - box.height / 2);
    PangoCairo.show_layout(cr, layout);
    return box.width;
}

/** Each sign around the middle, as wide as `1` allows in a circle of radius 1. */
const SIGNS = {
    plus(cr) { stroke(cr, [[-.64, 0], [.64, 0]], [[0, -.64], [0, .64]]); },
    close(cr) { stroke(cr, [[-.42, -.42], [.42, .42]], [[.42, -.42], [-.42, .42]]); },
    left(cr) { stroke(cr, [[.6, 0], [-.58, 0]], [[-.08, -.5], [-.58, 0], [-.08, .5]]); },
    right(cr) { stroke(cr, [[-.6, 0], [.58, 0]], [[.08, -.5], [.58, 0], [.08, .5]]); },
    check(cr, light) {
        cr.arc(0, 0, .665, 0, TURN);
        cr.setSource(light(.27));
        cr.fill();
        cr.setSource(light(1));
        stroke(cr, [[-.29, .03], [-.08, .28], [.29, -.25]]);
    },
    /** What is in use now: a full circle in the flat colour, and its sign cut out of it. */
    done(cr) {
        cr.arc(0, 0, .53, 0, TURN);
        cr.fill();
        paint(cr, NIGHT);
        stroke(cr, [[-.23, .03], [-.06, .2], [.23, -.2]]);
    },
    ring(cr) {
        cr.arc(0, 0, .6, 0, TURN);
        cr.stroke();
    },
    keyboard(cr) {
        box(cr, -.66, -.42, 1.32, .84, .14);
        cr.stroke();
        for (const y of [-.2, .02]) for (const x of [-.42, -.21, 0, .21, .42]) dot(cr, x, y, .07);
        stroke(cr, [[-.26, .23], [.26, .23]]);
    },
    /** The same keyboard, as large as the other signs of the choices. */
    typing(cr) {
        cr.scale(.8, .8);
        SIGNS.keyboard(cr);
    },
    /** What is held to be pasted, paler, and the page in front of it. */
    paste(cr, light) {
        box(cr, -.2, -.54, .68, .9, .12);
        cr.setSource(light(.45));
        cr.fill();
        cr.setSource(light(1));
        box(cr, -.46, -.24, .64, .82, .1);
        cover(cr);
        stroke(cr, [[-.29, .08], [.01, .08]], [[-.29, .27], [.01, .27]]);
    },
    /** A window, with the buttons of its corner. */
    foreground(cr, light) {
        box(cr, -.52, -.4, 1.04, .8, .14);
        cr.setSource(light(.6));
        cr.stroke();
        cr.setSource(light(1));
        for (const x of [-.33, -.19, -.05]) dot(cr, x, -.22, .05);
    },
    /** What is behind shows only its edge. */
    background(cr, light) {
        box(cr, -.47, -.22, .94, .74, .13);
        cr.stroke();
        cr.setSource(light(.75));
        stroke(cr, [[-.34, -.37], [.34, -.37]], [[-.23, -.52], [.23, -.52]]);
    },
    computer(cr) {
        box(cr, -.52, -.44, 1.04, .7, .1);
        cr.stroke();
        stroke(cr, [[-.66, .48], [.66, .48]]);
    },
    cloud(cr, light) {
        cr.newPath();
        cr.arc(-.32, .12, .25, TURN / 4, TURN * .72);
        cr.arc(-.02, -.12, .32, TURN * .56, TURN * .95);
        cr.arc(.38, .13, .24, TURN * .72, TURN * 1.25);
        cr.closePath();
        cr.setSource(light(.27));
        cr.fillPreserve();
        cr.setSource(light(1));
        cr.stroke();
    },
    attention(cr, light) {
        cr.newPath();
        for (const [x, y] of [[0, -.5], [.56, .42], [-.56, .42]]) cr.lineTo(x, y);
        cr.closePath();
        cr.setSource(light(.27));
        cr.fillPreserve();
        cr.stroke();
        cr.setSource(light(1));
        stroke(cr, [[0, -.16], [0, .1]]);
        dot(cr, 0, .28, .07);
    },
    /** What is written: a letter and the place to write. */
    words(cr) {
        stroke(cr, [[-.56, .34], [-.24, -.36], [.08, .34]], [[-.45, .1], [-.03, .1]], [[.4, -.5], [.4, .5]], [[.26, -.5], [.54, -.5]], [[.26, .5], [.54, .5]]);
    },
    bars(cr) {
        [.2, .42, .62, .34, .5, .16].forEach((half, i) => stroke(cr, [[-.5 + .2 * i, -half], [-.5 + .2 * i, half]]));
    },
    key(cr) {
        cr.setLineWidth(.24);
        cr.arc(0, -.36, .24, 0, TURN);
        cr.stroke();
        cr.setLineWidth(.2);
        stroke(cr, [[0, -.1], [0, .66]], [[0, .28], [.2, .28]], [[0, .56], [.2, .56]]);
    },
};

export function box(cr, x, y, width, height, radius) { capsule(cr, x, y, width, height, radius); }
export function dot(cr, x, y, radius, rgb = null, alpha = 1) {
    if (rgb !== null) paint(cr, rgb, alpha);
    cr.newPath();
    cr.arc(x, y, radius, 0, TURN);
    cr.fill();
}
function stroke(cr, ...lines) {
    for (const line of lines) {
        cr.newPath();
        for (const [x, y] of line) cr.lineTo(x, y);
        cr.stroke();
    }
}
/** What is in front hides what is behind it. */
function cover(cr) {
    const front = cr.getSource();
    paint(cr, NIGHT);
    cr.fillPreserve();
    cr.setSource(front);
    cr.stroke();
}

/** A sign on the dark circle with the prism around it: `DobraIcon` on the Mac. */
export function mark(name, side, thickness = 1.4, isFlat = name === 'key') {
    const art = picture(side, side, (cr, width, height) => {
        cr.translate(width / 2, height / 2);
        const radius = side / 2;
        cr.arc(0, 0, radius, 0, TURN);
        paint(cr, NIGHT);
        cr.fill();
        if (name === 'voice') {
            cr.translate(3 - radius, 3 - radius);
            microphone(cr, side - 6);
            return;
        }
        // The key, and what is before the title of a group, have one flat colour and no prism, there too.
        if (!isFlat) {
            cr.arc(0, 0, radius - .4, 0, TURN);
            cr.setSource(fade(new Cairo.LinearGradient(-radius, -radius, radius, radius), PRISM));
            cr.setLineWidth(.8);
            cr.stroke();
        }
        cr.scale(radius, radius);
        cr.setLineWidth(thickness / radius);
        cr.setLineCap(Cairo.LineCap.ROUND);
        cr.setLineJoin(Cairo.LineJoin.ROUND);
        const light = alpha => fade(new Cairo.LinearGradient(0, -.65, 0, .65), [0xffffff, ACTION], alpha);
        if (isFlat) paint(cr, 0x65f3ff);
        else cr.setSource(light(1));
        SIGNS[name](cr, light);
    });
    art.add_css_class('mark');
    return art;
}

/** The sign over the circle of the chosen option, in the colour the style gives it. */
export function tick(side) {
    return picture(side, side, (cr, width, height, art) => {
        const {red, green, blue, alpha} = art.get_color();
        cr.setSourceRGBA(red, green, blue, alpha);
        cr.translate(width / 2, height / 2);
        cr.scale(side / 2, side / 2);
        cr.setLineWidth(3 / side);
        cr.setLineCap(Cairo.LineCap.ROUND);
        cr.setLineJoin(Cairo.LineJoin.ROUND);
        stroke(cr, [[-.38, .06], [-.11, .36], [.38, -.35]]);
    });
}

/** What takes a phrase away: a minus in a thin circle, in the colour the style gives it. */
export function minus() {
    return picture(16, 16, (cr, width, height, art) => {
        const {red, green, blue, alpha} = art.get_color();
        cr.setSourceRGBA(red, green, blue, alpha);
        cr.translate(width / 2, height / 2);
        cr.setLineWidth(1.4);
        cr.arc(0, 0, 7.3, 0, TURN);
        cr.stroke();
        cr.setLineCap(Cairo.LineCap.ROUND);
        stroke(cr, [[-3.2, 0], [3.2, 0]]);
    });
}

/** Closed for good: before what no choice changes. It stands on the page, with no circle behind it. */
export function padlock() {
    return picture(13, 16, (cr, width, height, art) => {
        const {red, green, blue, alpha} = art.get_color();
        cr.setSourceRGBA(red, green, blue, alpha);
        capsule(cr, 1, 7.2, 9.6, 7.3, 1.8);
        cr.fill();
        cr.setLineWidth(1.5);
        cr.newPath();
        cr.moveTo(3.2, 7.2);
        cr.lineTo(3.2, 4.6);
        cr.arc(5.8, 4.6, 2.6, TURN / 2, TURN);
        cr.lineTo(8.4, 7.2);
        cr.stroke();
    });
}

/** Six dots: what a row is dragged by. */
export function grip() {
    return picture(30, 44, (cr, width, height, art) => {
        const {red, green, blue, alpha} = art.get_color();
        cr.setSourceRGBA(red, green, blue, alpha);
        for (const x of [-3, 3]) for (const y of [-6, 0, 6]) dot(cr, width / 2 + x, height / 2 + y, 1.5);
    });
}

/** How many of them are done, one arc for each: `PermissionDial` on the Mac. */
export function dial(done, of) {
    // As far apart as the five of the Mac, however many they are.
    const SIDE = 122, RADIUS = 55, GAP = TURN * .04, part = TURN / of;
    return picture(SIDE, SIDE, (cr, width, height, art) => {
        const {red, green, blue, alpha} = art.get_color(), ink = opacity => cr.setSourceRGBA(red, green, blue, alpha * opacity);
        cr.translate(width / 2, height / 2);
        cr.setLineWidth(8);
        cr.setLineCap(Cairo.LineCap.ROUND);
        for (let i = 0; i < of; i++) {
            cr.newPath();
            cr.arc(0, 0, RADIUS, i * part - TURN / 4, (i + 1) * part - TURN / 4 - GAP);
            if (i < done) paint(cr, Adw.StyleManager.get_default().dark ? 0xa8edff : 0x14458c);
            else ink(.1);
            cr.stroke();
        }
        const count = String(done), total = `/ ${of}`, first = write(null, art, count, 31, 600), whole = first + 3 + write(null, art, total, 13, 700);
        ink(1);
        write(cr, art, count, 31, 600, -whole / 2, 0, true);
        ink(.82);
        write(cr, art, total, 13, 700, first + 3 - whole / 2, 6, true);
    });
}

export function ribbonArt(side) { return picture(side, side, cr => ribbon(cr, side)); }

const across = (from, part) => from + (1 - from) * part;

/** Moves once each time it is seen. `make`: the movement, for the widget it gets. It is let go when it ends, or it would keep the widget. */
export function playWhenSeen(widget, make) {
    let playing = null;
    widget.connect('map', seen => {
        playing = make(seen);
        playing.connect('done', () => { playing = null; });
        playing.play();
    });
    widget.connect('unmap', () => playing?.skip());
}

/** Comes to its place once, when it is first seen. */
function springIn(art, damping, stiffness, move) {
    playWhenSeen(art, widget => new Adw.SpringAnimation({widget, value_from: 0, value_to: 1, spring_params: Adw.SpringParams.new(damping, 1, stiffness),
        target: Adw.CallbackAnimationTarget.new(value => {
            move(value);
            widget.queue_draw();
        })}));
}

/** The mark on its dark tile, for the end of the guide. */
export function tile() {
    let shown = 1;
    const art = picture(200, 200, (cr, width, height) => {
        cr.translate(width / 2, height / 2);
        cr.scale(across(.35, shown), across(.35, shown));
        cr.rotate(-54 * TURN / 360 * (1 - shown));
        cr.translate(-82.5, -82.5);
        capsule(cr, 0, 0, 165, 165, 40);
        cr.setSource(fade(new Cairo.LinearGradient(0, 0, 0, 165), [0x26272a, 0x151619]));
        cr.fill();
        capsule(cr, .5, .5, 164, 164, 39.5);
        cr.setSource(fade(new Cairo.LinearGradient(0, 0, 165, 165), PRISM));
        cr.setLineWidth(1);
        cr.stroke();
        cr.translate(23.5, 23.5);
        ribbon(cr, 118);
    });
    springIn(art, .72, 113, value => { shown = value; });
    return art;
}

/** A soft edge, which Cairo has none of: the same shape many times, each a little smaller. */
function shadow(cr, x, y, width, height, radius, [r, g, b, a], spread) {
    const STEPS = 8;
    cr.setSourceRGBA(r, g, b, 1 - (1 - a) ** (1 / STEPS));
    for (let i = 0; i < STEPS; i++) {
        const out = spread * (1 - 2 * i / (STEPS - 1));
        capsule(cr, x - out, y - out, width + 2 * out, height + 2 * out, radius + out);
        cr.fill();
    }
}

/** A light with no edge: a circle blurred by `spread`, as the Mac draws it. */
function blot(cr, x, y, radius, rgb, alpha, spread) {
    const glow = new Cairo.RadialGradient(x, y, 0, x, y, radius + 2 * spread);
    const [r, g, b] = [rgb >> 16, rgb >> 8 & 255, rgb & 255].map(part => part / 255);
    // How much is left at each distance from the edge, in spreads.
    for (const [away, left] of [[-2, 1], [-1.5, .93], [-1, .84], [-.5, .69], [0, .5], [.5, .31], [1, .16], [1.5, .07], [2, 0]])
        glow.addColorStopRGBA((radius + away * spread) / (radius + 2 * spread), r, g, b, alpha * left);
    cr.setSource(glow);
    cr.arc(x, y, radius + 2 * spread, 0, TURN);
    cr.fill();
}

/** How a theme draws the bar, small, over a piece of wallpaper: `PillThemePreview` on the Mac. */
export function themePreview(theme, word) {
    const ROOM = 12, WIDTH = 146, HEIGHT = 48, PILL = {x: 10, y: 8, width: 126, height: 32};
    const art = picture(WIDTH, HEIGHT + 2 * ROOM, (cr, _width, _height, area) => {
        const style = Adw.StyleManager.get_default(), {dark} = style;
        const colours = palette({theme, isDesktopDark: dark, hasContrast: style.high_contrast});
        cr.translate(0, ROOM);
        capsule(cr, 0, 0, WIDTH, HEIGHT, 10);
        cr.setSource(fade(new Cairo.LinearGradient(0, 0, WIDTH, HEIGHT), dark ? [0x162954, 0x2c4b85, 0x452c6b] : [0x8ec5ff, 0xc2d8ff, 0xb7a8ff]));
        cr.fill();
        for (const [x, y, radius, rgb, alpha] of [[37, 18, 24, dark ? 0x3b82f6 : 0x38bdf8, .45], [107, 34, 22, dark ? 0xa855f7 : 0x6366f1, .38]]) {
            blot(cr, x, y, radius, rgb, alpha, 6);
        }
        cr.save();
        // Through the clear one the wallpaper is seen, not its own shadow.
        if (colours.isGlass) {
            capsule(cr, PILL.x, PILL.y, PILL.width, PILL.height, PILL.height / 2);
            cr.rectangle(0, -ROOM, WIDTH, HEIGHT + 2 * ROOM);
            cr.setFillRule(Cairo.FillRule.EVEN_ODD);
            cr.clip();
        }
        shadow(cr, PILL.x, PILL.y + 2, PILL.width, PILL.height, PILL.height / 2, [0, 0, 0, colours.shadows[0][2][3] * .45], 5);
        cr.restore();
        cr.translate(PILL.x, PILL.y);
        // The light one has frosted glass under its colour: the wallpaper does not come through.
        if (colours.isLight && !colours.isGlass) {
            capsule(cr, 0, 0, PILL.width, PILL.height, PILL.height / 2);
            paint(cr, dark ? 0x000000 : 0xa8b4b8);
            cr.fill();
        }
        surface(cr, PILL.width, PILL.height, colours, PILL.height / 2);
        cr.save();
        cr.translate(8, 6);
        ribbon(cr, 20);
        cr.restore();
        cr.setSourceRGBA(...colours.text);
        write(cr, area, word, 11, 600, 34, PILL.height / 2, true);
        paint(cr, colours.isLight ? 0x101b30 : 0xffffff, colours.isLight ? .09 : .14);
        dot(cr, PILL.width - 18, PILL.height / 2, 10);
        cr.setSourceRGBA(...colours.text);
        capsule(cr, PILL.width - 21, PILL.height / 2 - 3, 6, 6, 1.5);
        cr.fill();
    });
    art.halign = Gtk.Align.END;
    return art;
}

/**
 * How large `names` are drawn in `room`: as on the Mac, or as much smaller as it takes to fit.
 * The Mac makes three of them small, and here three are the usual, with words where it has a sign.
 */
export function keysIn(room, names) {
    const GAP = 14, SPACE = 210, KEY = 88, SHADOW = 24;
    const widths = names.map(name => /^(espaço|space)$/i.test(name) ? SPACE : KEY);
    const whole = widths.reduce((sum, width) => sum + width, GAP * (names.length - 1));
    return {gap: GAP, widths, whole, scale: Math.min(1, (room - SHADOW) / whole)};
}

/** The keys of the shortcut, in relief: `ShortcutKeyRow` on the Mac. `press`: while the new ones are being asked for. */
export function keycaps(names) {
    const HEIGHT = 92, CORNER = 20, TILT = -5;
    let isDown = false, landed = 1;
    const art = picture(200, 156, (cr, width, height, area) => {
        const {dark} = Adw.StyleManager.get_default(), {gap, widths, whole, scale} = keysIn(width, names);
        const [top, foot, base] = isDown ? [0x3b6cbf, 0x2559b1, GRAPHITE] : dark ? [0x585f70, 0x373f50, 0x1a1f2a] : [0xfafbff, 0xe1e2e6, 0xa9b5c8];
        cr.translate(width / 2, height / 2);
        cr.scale(scale, scale);
        let x = -whole / 2;
        names.forEach((name, i) => {
            const across = widths[i], drop = isDown ? 8 : -64 * (1 - landed);
            cr.save();
            cr.translate(x + across / 2, drop);
            cr.rotate(TILT * TURN / 360);
            cr.translate(-across / 2, -HEIGHT / 2);
            const deep = isDown ? 2 : 10;
            shadow(cr, 0, 1, across, HEIGHT + deep, CORNER, [0, 0, 0, .12], 5);
            capsule(cr, 0, deep, across, HEIGHT, CORNER);
            paint(cr, base);
            cr.fill();
            capsule(cr, 0, 0, across, HEIGHT, CORNER);
            cr.setSource(fade(new Cairo.LinearGradient(0, HEIGHT * .2, 0, HEIGHT), [top, foot]));
            cr.fill();
            capsule(cr, .5, .5, across - 1, HEIGHT - 1, CORNER - .5);
            paint(cr, 0xffffff, .38);
            cr.setLineWidth(1);
            cr.stroke();
            paint(cr, isDown || dark ? 0xffffff : 0x142037);
            write(cr, area, name, [...name].length === 1 ? 34 : 20, 500, across / 2, HEIGHT / 2);
            cr.restore();
            x += across + gap;
        });
    });

    art.halign = Gtk.Align.FILL;
    art.press = down => {
        isDown = down;
        art.queue_draw();
    };
    springIn(art, .74, 170, value => { landed = value; });
    // It has a name: the keys, which are only drawn.
    art.accessible_role = Gtk.AccessibleRole.IMG;
    return art;
}

/** The voice, as a wave: `MareWave` on the Mac. It moves only while somebody tells it how loud it is. */
export function wave(label) {
    const LINES = 38, POINTS = 124;
    let level = 0, time = 0, heard = 0, clock = 0;
    const art = picture(120, 68, (cr, width, height) => {
        const accent = Adw.StyleManager.get_default().dark ? 0xa8edff : 0x14458c;
        const colours = new Cairo.LinearGradient(0, 0, width, 0);
        [[0x65f3ff, .35], [accent, 1], [0xebc993, 1], [0x747882, 1], [ACTION, 1]]
            .forEach(([rgb, alpha], i) => colours.addColorStopRGBA(i / 4, ...parts(rgb), alpha));
        cr.setSource(colours);
        cr.setLineWidth(.78);
        for (let j = 0; j < LINES; j++) {
            const k = j / LINES;
            cr.newPath();
            for (let x = 0; x <= POINTS; x++) {
                const u = x / POINTS, envelope = Math.max(0, Math.sin(u * Math.PI)) ** 1.6;
                const waves = .74 * Math.sin(16 * u - 3 * time + k * 2.6) + .5 * Math.cos(25 * u + 5 * time + k * 2);
                cr.lineTo(width * u, height * (.5 + envelope * ((.11 + .22 * level) * waves + (k - .5) * .33)));
            }
            cr.stroke();
        }
    });
    art.set({hexpand: true, halign: Gtk.Align.FILL, accessible_role: Gtk.AccessibleRole.IMG});
    art.update_property([Gtk.AccessibleProperty.LABEL], [label]);
    const stop = () => {
        if (clock) art.remove_tick_callback(clock);
        clock = 0;
    };
    art.hear = percent => {
        level = Math.min(1, percent / 100);
        heard = GLib.get_monotonic_time();
        if (!clock && art.get_mapped() && art.get_settings().gtk_enable_animations) clock = art.add_tick_callback((_art, frame) => {
            time = frame.get_frame_time() / 1e6 % 1000;
            // The test ended: still again, and nothing runs.
            if (GLib.get_monotonic_time() - heard > 6e5) {
                level = time = clock = 0;
                art.queue_draw();
                return GLib.SOURCE_REMOVE;
            }
            art.queue_draw();
            return GLib.SOURCE_CONTINUE;
        });
        art.queue_draw();
    };
    art.connect('unmap', stop);
    return art;
}

// The glass of the guide, as `SetupGlass` and its shader (`Mare.metal`) have it on the Mac: a veil thin at the edge, four folds of light and
// a rim that shines towards one point. There the light follows the pointer: here it stays where it begins, and nothing is drawn again for it.
const GUIDE = {radius: 43, rim: 22, light: {x: 516, y: 70}, folds: 4, seen: 0.789};
const smoothstep = (from, to, at) => {
    const t = Math.min(1, Math.max(0, (at - from) / (to - from)));
    return t * t * (3 - 2 * t);
};

/** How much of the light comes back at a point of the rim, `depth` inside it, whose edge looks to `(nx, ny)`. */
export function gleam(x, y, nx, ny, depth) {
    const [dx, dy] = [GUIDE.light.x - x, GUIDE.light.y - y], shine = Math.abs((dx * nx + dy * ny) / Math.max(1, Math.hypot(dx, dy))) ** 9;
    const bevel = 1 - smoothstep(0, GUIDE.rim, depth), lip = Math.exp(-Math.abs(1.4 - depth) * 1.36);
    return Math.min(1, lip * (0.31 + shine * 0.67) + bevel * shine * 0.26);
}

/** `night`: dark. In the size of the window, on what its words are over. */
function drawGlass(cr, width, height, night) {
    const {radius: r, rim} = GUIDE;
    // What the words are over, and the system's glass, which the veil leaves in sight only at the edge.
    const [ground, glass] = night ? [[25, 34, 38], [68, 72, 74]] : [[247, 252, 255], [236, 241, 243]];
    const whole = depth => box(cr, depth, depth, width - 2 * depth, height - 2 * depth, Math.max(0, r - depth));
    const put = ([red, green, blue], alpha) => cr.setSourceRGBA(red / 255, green / 255, blue / 255, alpha);
    whole(0);
    cr.clip();
    put(ground, 1);
    cr.paint();
    for (let i = 0; i < GUIDE.folds; i++) {
        const y = height * (0.24 + i * 0.25), light = new Cairo.LinearGradient(0, y, width, y);
        for (const [at, red, green, blue, alpha] of [[0, 0x59, 0x92, 0x98, 0.09], [0.5, 0x59, 0x92, 0x98, 0], [0.5, 255, 255, 255, 0], [1, 255, 255, 255, 0.055]])
            light.addColorStopRGBA(at, red / 255, green / 255, blue / 255, alpha);
        cr.moveTo(0, y);
        cr.curveTo(width * 0.48, y + height * 0.45, width * 0.62, y - height * 0.56, width, y - height * 0.3);
        cr.lineTo(width, height);
        cr.lineTo(0, height);
        cr.closePath();
        cr.setSource(light);
        cr.fill();
    }
    // From the edge in, each layer takes the place of what the one before left inside it. One next to the other, they would show their joints.
    const layers = (x, y, across, down, light) => {
        cr.save();
        cr.rectangle(x, y, across, down);
        cr.clip();
        cr.pushGroup();
        cr.setOperator(Cairo.Operator.SOURCE);
        for (let depth = 0; depth <= rim; depth += 0.5) {
            whole(depth);
            light(depth + 0.25);
            cr.fill();
        }
        cr.popGroupToSource();
        cr.paint();
        cr.restore();
    };
    layers(0, 0, width, height, depth => put(glass, GUIDE.seen * (1 - smoothstep(-7, 15, depth))));
    layers(0, 0, width, height, depth => put([8, 26, 36], 0.16 * Math.exp(-Math.abs(6 - depth) * 0.55)));
    /** What comes back from `(x1, y1)` to `(x2, y2)`. `at`: where a part of the way is, and where the edge looks to there. */
    const shine = (x1, y1, x2, y2, depth, at) => {
        const along = new Cairo.LinearGradient(x1, y1, x2, y2), length = (x2 - x1) ** 2 + (y2 - y1) ** 2;
        for (let i = 0; i <= 24; i++) {
            const [x, y, nx, ny] = at(i / 24);
            along.addColorStopRGBA(((x - x1) * (x2 - x1) + (y - y1) * (y2 - y1)) / length, 0.96, 1, 1, gleam(x, y, nx, ny, depth));
        }
        cr.setSource(along);
    };
    // Along each side it changes little by little, and round a corner with where the edge looks to.
    for (const [x, y, across, down, nx, ny] of [[r, 0, width - 2 * r, r, 0, -1], [r, height - r, width - 2 * r, r, 0, 1], [0, r, r, height - 2 * r, -1, 0], [width - r, r, r, height - 2 * r, 1, 0]]) {
        layers(x, y, across, down, depth => {
            const [x1, y1, x2, y2] = nx ? [nx < 0 ? depth : width - depth, r, nx < 0 ? depth : width - depth, height - r] : [r, ny < 0 ? depth : height - depth, width - r, ny < 0 ? depth : height - depth];
            shine(x1, y1, x2, y2, depth, part => [x1 + (x2 - x1) * part, y1 + (y2 - y1) * part, nx, ny]);
        });
    }
    for (const [x, y, turn] of [[width - r, 0, -1], [width - r, height - r, 0], [0, height - r, 1], [0, 0, 2]]) {
        layers(x, y, r, r, depth => {
            const [cx, cy] = [x ? x : r, y ? y : r], at = part => {
                const [nx, ny] = [Math.cos((turn + part) * Math.PI / 2), Math.sin((turn + part) * Math.PI / 2)];
                return [cx + nx * (r - depth), cy + ny * (r - depth), nx, ny];
            }, [x1, y1] = at(0), [x2, y2] = at(1);
            shine(x1, y1, x2, y2, depth, at);
        });
    }
    const edge = new Cairo.LinearGradient(0, 0, width, height), ink = night ? 1 : 0;
    [[1, 0.83], [1, 0.12], [ink, 0.12], [1, 0.57]].forEach(([tone, alpha], i) => edge.addColorStopRGBA(i / 3, tone, tone, tone, alpha));
    whole(0.6);
    cr.setSource(edge);
    cr.setLineWidth(1.2);
    cr.stroke();
}

// Under the wave of the voice the desktop goes over a drawing again and again. Drawn once for each size, scale and theme, and one picture from then
// on, the glass costs nothing that can be measured.
const Glass = GObject.registerClass(class VersaillesGuideGlass extends Gtk.Widget {
    vfunc_snapshot(snapshot) {
        const [width, height] = [this.get_width(), this.get_height()], native = this.get_native(), surface = native?.get_surface(), {dark, high_contrast: hasContrast} = Adw.StyleManager.get_default();
        // Before the window is on the screen there is nothing to draw for, and being shown asks for it again.
        // All of the screen has no rim, and who asks for more contrast gets the plain paper of the window.
        if (!width || !height || !surface || hasContrast || native.maximized || native.fullscreened) return;
        const scale = surface.get_scale(), of = [width, height, scale, dark].join();
        if (this.of !== of) {
            const all = new Graphene.Rect().init(0, 0, width, height), strokes = new Gtk.Snapshot();
            strokes.scale(scale, scale);
            const cr = strokes.append_cairo(all);
            drawGlass(cr, width, height, dark);
            cr.$dispose();
            this.picture = native.get_renderer().render_texture(strokes.to_node(), new Graphene.Rect().init(0, 0, Math.ceil(width * scale), Math.ceil(height * scale)));
            this.of = of;
        }
        snapshot.append_texture(this.picture, new Graphene.Rect().init(0, 0, Math.ceil(width * scale) / scale, Math.ceil(height * scale) / scale));
    }

    /** Out of sight it keeps nothing. */
    vfunc_unmap() {
        this.of = this.picture = null;
        super.vfunc_unmap();
    }
});

/** Behind `child`, all over the window. */
export function guideGlass(child) {
    const glass = new Glass({accessible_role: Gtk.AccessibleRole.PRESENTATION, can_target: false}), style = Adw.StyleManager.get_default();
    for (const change of ['notify::dark', 'notify::high-contrast']) style.connect(change, () => glass.queue_draw());
    const all = new Gtk.Overlay({child: glass});
    all.add_overlay(child);
    all.set_measure_overlay(child, true);
    return all;
}
