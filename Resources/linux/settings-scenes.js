// Local artwork for the guide. Only the illustration moves, never the real pointer.
import Adw from 'gi://Adw?version=1';
import Cairo from 'cairo';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Graphene from 'gi://Graphene';
import Gsk from 'gi://Gsk?version=4.0';
import Gtk from 'gi://Gtk?version=4.0';
import {ribbon} from './look.js';
import {box, dot, fade, paint, playWhenSeen, tile, write} from './settings-art.js';

const TURN = 2 * Math.PI, DEGREE = TURN / 360;
const GRAPHITE = 0x142449, INK = 0x141b23, HANDS = 0x151d26, WHITE = 0xffffff, PAPER = 0xf7fafc;
// How long each one moves, in thousandths of a second: the waits and the steps of the Mac, one after the other.
const LONG = {calendar: 1900, calculator: 2272};
const SIZE = {calendar: {width: 391, height: 348}, calculator: {width: 340, height: 354}};
const isPortuguese = (GLib.get_language_names()[0] ?? '').startsWith('pt');

const point = (x, y) => new Graphene.Point({x, y});
const across = (from, to, part) => from + (to - from) * part;
/** How far something that begins at `start` and takes `length` has gone. */
const gone = (now, start, length) => Adw.Easing.ease(Adw.Easing.EASE_IN_OUT_CUBIC, Math.min(1, Math.max(0, (now - start) / length)));
const down = (y, height, ...colours) => fade(new Cairo.LinearGradient(0, y, 0, y + height), colours);

function fill(cr, source, alpha = 1) {
    if (typeof source === 'number') paint(cr, source, alpha);
    else cr.setSource(source);
    cr.fill();
}

function edge(cr, rgb, alpha, width = 1) {
    paint(cr, rgb, alpha);
    cr.setLineWidth(width);
    cr.stroke();
}

/** The arrow of the pointer, with its tip at the origin. */
function pointer(cr, scale) {
    cr.scale(scale, scale);
    cr.moveTo(0, 0);
    for (const [first, second, end] of [[[.7, -1.3], [2, -1.3], [4, 0]], null, [[28.7, 19], [28, 23], [24, 23]], [17, 23],
        [[15.7, 23], [14.7, 23.7], [14, 25]], [10, 32], [[8.7, 34.7], [4.7, 34.3], [4, 31]], [-.6, 4], [[-.9, 2], [-.7, .7], [0, 0]]].map(line => line ?? [26, 17])
        .map(line => Array.isArray(line[0]) ? line : [null, null, line])) {
        if (first) cr.curveTo(...first, ...second, ...end);
        else cr.lineTo(...end);
    }
    cr.closePath();
    cr.setSource(fade(new Cairo.LinearGradient(0, 0, 24, 32), [0xe8ffff, 0x63f2ff, 0x0f52f7, 0x1a26c4, 0x29abff]));
    cr.fillPreserve();
    cr.setLineJoin(Cairo.LineJoin.ROUND);
    edge(cr, WHITE, .9, 1.2);
}

function sheet(cr, art, day, number) {
    cr.save();
    box(cr, -109, -118.5, 218, 237, 31);
    cr.clip();
    cr.rectangle(-109, -118.5, 218, 237);
    fill(cr, PAPER);
    cr.rectangle(-109, -118.5, 218, 62);
    fill(cr, down(-118.5, 62, 0x3f4b69, GRAPHITE));
    paint(cr, WHITE);
    write(cr, art, day, 21, 600, 0, -87.5, false, 1.6);
    paint(cr, INK);
    write(cr, art, number, 144, 500, -3, 31, false, -6);
    cr.restore();
}

function calendar(cr, art, friday, now) {
    for (let i = 1; i <= 3; i++) {
        box(cr, -105 - i, -118.5 + (4 - i) * 3.5, 218, 237, 31);
        fill(cr, WHITE);
        box(cr, -104.5 - i, -118 + (4 - i) * 3.5, 217, 236, 30.5);
        edge(cr, 0x8e8e93, .35);
    }
    sheet(cr, art, friday, '19');
    const turned = gone(now, 905, 620);
    if (turned < 1) {
        cr.save();
        cr.pushGroup();
        // The page goes up around its top, and is gone before it is over.
        cr.translate(0, -118.5);
        cr.scale(1, Math.cos(112 * DEGREE * turned) || .001);
        cr.translate(0, 118.5);
        sheet(cr, art, isPortuguese ? 'QUI' : 'THU', '18');
        cr.popGroupToSource();
        cr.paintWithAlpha(1 - turned);
        cr.restore();
    }
    for (const x of [-61, 47]) {
        for (let i = 0; i < 4; i++) {
            box(cr, x - i * .7, -127 - i * .7, 14 + i * 1.4, 36 + i * 1.4, 7 + i * .7);
            fill(cr, 0, .2);
        }
        box(cr, x, -131, 14, 36, 7);
        fill(cr, fade(new Cairo.LinearGradient(x, 0, x + 14, 0), [0x8e8e93, WHITE, 0xc6d6dc, 0x8e8e93]));
    }
}

function clock(cr, now) {
    const turned = gone(now, 905, 620);
    dot(cr, 0, 4, 66.5, 0x000000, .2);
    cr.arc(0, 0, 66.5, 0, TURN);
    fill(cr, fade(new Cairo.LinearGradient(-47, -47, 47, 47), [WHITE, 0xd6e8ea]));
    cr.arc(0, 0, 65.5, 0, TURN);
    edge(cr, WHITE, 1, 2);
    const hand = (width, length, start, angle, alpha = 1) => {
        cr.save();
        cr.rotate(angle * DEGREE);
        box(cr, -width / 2, start, width, length, width / 2);
        fill(cr, HANDS, alpha);
        cr.restore();
    };
    for (let i = 0; i < 60; i++) {
        if (i % 5) hand(1, 5, -58.5, 6 * i, .52);
        else hand(2, 9, -60.5, 6 * i);
    }
    hand(5, 33, -32.5, across(-80, -60, turned));
    hand(4, 46, -46, 360 * turned);
    dot(cr, 0, 0, 5.5, WHITE);
    dot(cr, 0, 0, 3.5, 0xff3b30);
}

function request(cr, art, words, middle) {
    const width = 12 + 32 + 8 + 19 + write(null, art, words, 15, 500), x = middle - width / 2;
    box(cr, x, -25, width, 50, 25);
    fill(cr, down(-25, 50, 0x303640, 0x111720));
    box(cr, x + .5, -24.5, width - 1, 49, 24.5);
    edge(cr, WHITE, .2);
    cr.save();
    cr.translate(x + 12, -16);
    ribbon(cr, 32);
    cr.restore();
    paint(cr, WHITE);
    write(cr, art, words, 15, 500, x + 52, 0, true);
}

/** `there`: how much of it is seen before it is open. Each layer has it, as on the Mac, and lets the one under it through. */
function calculator(cr, art, now, success, there) {
    const KEYS = '789÷456×123−0,=+', SEQUENCE = [6, 7, 0, 14], STEP = 568;
    const steps = success ? Math.min(4, now / STEP) : 0;
    // A key is pressed once the pointer is on it.
    const at = Math.floor(steps), inside = (steps - at) * STEP, count = Math.min(4, at + (at < 4 && inside > 320 ? 1 : 0));
    box(cr, -121, -156.5, 242, 313, 32);
    fill(cr, fade(new Cairo.LinearGradient(0, -156.5, 0, 156.5), [0x3f4850, 0x202a34], there));
    box(cr, -120.5, -156, 241, 312, 31.5);
    edge(cr, WHITE, .22 * there);
    paint(cr, WHITE, there);
    const words = ['0', '6', '6 ×', '7', '42'][count];
    write(cr, art, words, 50, 300, 95 - write(null, art, words, 50, 300), -104, true);
    for (let i = 0; i < KEYS.length; i++) {
        const isPressed = at < 4 && SEQUENCE[at] === i && inside > 320 && inside < 440, isOrange = i % 4 === 3;
        cr.save();
        cr.translate(-79 + i % 4 * 52, -41.5 + Math.floor(i / 4) * 52);
        if (isPressed) cr.scale(.75, .75);
        dot(cr, 0, 0, 22, isOrange ? 0xff8d28 : WHITE, (isOrange ? 1 : .16) * there);
        paint(cr, WHITE, there);
        write(cr, art, KEYS[i], 21, 500, 0, 0);
        cr.restore();
    }
}

/** Where the tip of the pointer is over the calculator. */
function overKeys(now, success) {
    const SEQUENCE = [6, 7, 0, 14], rest = [-149, 82];
    const spot = i => i < 0 ? rest : [-82 + SEQUENCE[i] % 4 * 52, -44.5 + Math.floor(SEQUENCE[i] / 4) * 52];
    if (!success) return rest;
    const at = Math.min(3, Math.floor(now / 568)), part = gone(now, at * 568, 310), [x, y] = spot(at - 1), [toX, toY] = spot(at);
    return [across(x, toX, part), across(y, toY, part)];
}

const Scene = GObject.registerClass(class VersaillesScene extends Gtk.Widget {
    start(kind, extra) {
        this.kind = kind;
        this.isDone = extra === '1';
        [this.day, this.words] = extra.split('\x1f');
        this.now = kind === 'calendar' || this.isDone ? LONG[kind] : 0;
        if (!this.now) return;
        const long = this.now;
        playWhenSeen(this, widget => new Adw.TimedAnimation({
            widget, value_from: 0, value_to: long, duration: long, easing: Adw.Easing.LINEAR,
            target: Adw.CallbackAnimationTarget.new(value => {
                widget.now = value;
                widget.queue_draw();
            }),
        }));
    }

    vfunc_measure(orientation) {
        const {width, height} = SIZE[this.kind];
        // A narrow window has it smaller, never cut.
        return orientation === Gtk.Orientation.HORIZONTAL ? [Math.min(200, width), width, -1, -1] : [height, height, -1, -1];
    }

    /** One piece, around the origin, with the soft shadow under it when it has one. */
    piece(snapshot, draw, soft = null) {
        const bounds = new Graphene.Rect().init(-240, -240, 480, 480);
        const put = () => {
            const cr = snapshot.append_cairo(bounds);
            draw(cr);
            cr.$dispose();
        };
        if (soft) {
            const {x = 0, y, radius, alpha, shape} = soft;
            snapshot.save();
            snapshot.translate(point(x, y));
            snapshot.push_blur(radius * 2);
            const cr = snapshot.append_cairo(bounds);
            box(cr, ...shape);
            fill(cr, 0, alpha);
            cr.$dispose();
            snapshot.pop();
            snapshot.restore();
        }
        put();
    }

    vfunc_snapshot(snapshot) {
        const width = this.get_width(), {kind, now} = this;
        const scale = Math.min(1, width / SIZE[kind].width);
        snapshot.translate(point(width / 2, this.get_height() / 2));
        snapshot.scale(scale, scale);
        if (kind === 'calculator') this.calculator(snapshot, now);
        else this.calendar(snapshot, now);
    }

    calendar(snapshot, now) {
        snapshot.save();
        snapshot.translate(point(-4, -18));
        // Without a graphics card there is no depth, and the program would draw a plain colour in its place.
        if (!(this.get_native().get_renderer() instanceof Gsk.CairoRenderer)) {
            const x = new Graphene.Vec3().init(1, 0, 0), y = new Graphene.Vec3().init(0, 1, 0);
            snapshot.perspective(740);
            snapshot.rotate_3d(-14, y);
            snapshot.rotate_3d(10, x);
        }
        snapshot.rotate(7);
        this.piece(snapshot, cr => calendar(cr, this, this.day, now), {x: 8, y: 18, radius: 15, alpha: .19, shape: [-109, -118, 218, 246, 31]});
        snapshot.restore();
        snapshot.save();
        snapshot.translate(point(98, 58));
        snapshot.rotate(9);
        this.piece(snapshot, cr => clock(cr, now), {y: 13, radius: 9, alpha: .19, shape: [-66.5, -66.5, 133, 133, 66.5]});
        snapshot.restore();
        snapshot.save();
        snapshot.translate(point(0, 134));
        this.piece(snapshot, cr => request(cr, this, this.words, -82), {y: 7, radius: 8, alpha: .2, shape: [-206, -25, 248, 50, 25]});
        snapshot.restore();
        const there = gone(now, 250, 610) * (1 - gone(now, 905, 800));
        snapshot.translate(point(across(-139, -50, there) - 19, across(55, 10, there) - 22));
        this.piece(snapshot, cr => pointer(cr, across(1.13, .82, there)));
    }

    calculator(snapshot, now) {
        snapshot.rotate(-5);
        const there = this.isDone ? 1 : .53;
        this.piece(snapshot, cr => calculator(cr, this, now, this.isDone, there), {y: 16, radius: 11, alpha: .24 * there, shape: [-121, -156.5, 242, 313, 32]});
        snapshot.translate(point(...overKeys(now, this.isDone)));
        this.piece(snapshot, cr => pointer(cr, 1.1));
    }
});

export function scene([kind, label, extra]) {
    if (kind === 'completion') return tile();
    const art = new Scene({hexpand: true, can_target: false, accessible_role: Gtk.AccessibleRole.IMG});
    art.start(kind, extra);
    if (label) art.update_property([Gtk.AccessibleProperty.LABEL], [label]);
    return art;
}
