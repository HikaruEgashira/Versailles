// The microphone still open after a request: a small capsule under what the pill shows, with how long it still listens and, when there is
// any, what it hears. A click ends it. The Mac's own (`OpenMicrophoneIndicator.swift`).
import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Pango from 'gi://Pango';
import St from 'gi://St';
import {Glass, reach, typeset} from './glass.js';
import {capsule, css, microphone, shaded, voice} from './look.js';
import {ease, spring} from './motion.js';

const HEIGHT = 48, READY = 246, WIDE = 380, RING = 32, GLOW = 10, LINE = 2.5;
const LEFT = 8 + RING + 11, RIGHT = 8 + RING + 6;
const APPEARS = 0.2, WIDENS = 0.42;

const now = () => GLib.get_monotonic_time() / 1e6;

export class OpenMicrophone {
    /** @param {() => void} end the person closed it */
    constructor(layer, say, end) {
        this._say = say;
        this._level = this._drawnLevel = 0;
        this.actor = new St.Button({visible: false, can_focus: true, layout_manager: new Clutter.FixedLayout(), height: HEIGHT,
            accessible_name: say('Microfone aberto. Clique para encerrar.', 'Microphone open. Click to end.')});
        this.actor.connect('clicked', end);
        this._glass = new Glass(this.actor, [WIDE, HEIGHT], HEIGHT / 2, {shadows: [[28, 9], [8, 3]]});
        this._ring = this._drawing(8 - GLOW, RING + 2 * GLOW, context => this._drawRing(context));
        this._words = new St.Widget({layout_manager: new Clutter.FixedLayout(), x: LEFT, height: HEIGHT});
        [this._title, this._detail] = [new St.Label(), new St.Label()];
        for (const label of [this._title, this._detail]) this._words.add_child(label);
        this.actor.add_child(this._words);
        this._stop = this._drawing(0, RING, context => this._drawStop(context));
        this.actor.connect('notify::hover', () => this._stop.queue_repaint());
        layer.add_child(this.actor);
        this._clock = new Clutter.Timeline({actor: this.actor, duration: 1000, repeat_count: -1});
        this._clock.connect('new-frame', () => this._draw());
    }

    destroy() {
        this.hide();
        this.actor.destroy();
    }

    _drawing(x, side, draw) {
        const area = new St.DrawingArea({x, y: (HEIGHT - side) / 2, width: side, height: side});
        area.connect('repaint', () => {
            const context = area.get_context();
            if (this._colours && this._shown) draw(context);
            context.$dispose();
        });
        this.actor.add_child(area);
        return area;
    }

    get isOpen() { return !!this._shown; }

    /** It is the session that listens: the next state of the pill takes this away too. */
    get isOfTheSession() { return !!this._shown?.ofTheSession; }

    paint(colours) {
        this._colours = colours;
        this._glass.paint(colours);
        if (this._shown) this._tell();
        this._detail.style = `font-size: 12px; font-feature-settings: "tnum"; color: ${css(colours.detail)};`;
        for (const area of [this._ring, this._stop]) area.queue_repaint();
    }

    /**
     * @param {{remaining: number, total: number, words: ?string, reason: ?string, ofTheSession: boolean}} shown in seconds. `words`: what it
     *     hears. `reason`: why what it heard was set aside.
     */
    show(shown) {
        const wasOpen = this.isOpen, width = shown.words || shown.reason ? WIDE : READY, isReduced = !St.Settings.get().enable_animations;
        this._from = wasOpen && !isReduced ? this._width() : width;
        this._to = width;
        this._changed = now();
        if (!wasOpen) this._opened = this._changed;
        this._shown = shown;
        this._until = this._changed + shown.remaining;
        this._isReduced = isReduced;
        if (this._ticking) GLib.source_remove(this._ticking);
        this._ticking = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1000, () => {
            this._tell();
            return GLib.SOURCE_CONTINUE;
        });
        this._tell();
        this.actor.show();
        this._clock.start();
        this._draw();
    }

    hide() {
        if (this._ticking) GLib.source_remove(this._ticking);
        this._ticking = 0;
        this._clock.stop();
        this._shown = null;
        this._level = this._drawnLevel = 0;
        if (this.actor.visible) this.actor.hide();
    }

    setLevel(level) {
        if (!this._shown || !Number.isFinite(level)) return;
        // A voice is far below the full scale, as in `OpenWindowHearing.shown`.
        this._level = level > 0 ? Math.round(Math.min(1, Math.sqrt(level * 6)) * 20) / 20 : 0;
        this._clock.start();
    }

    place(middle, top) {
        [this._middle, this._top] = [middle, top];
        if (this._shown) this._draw();
    }

    /** Whole seconds left, rounded up: 0 only once it is over. */
    get _left() { return Math.max(0, Math.ceil(this._until - now() - 0.001)); }

    _width() {
        const time = now() - this._changed;
        return time >= WIDENS ? this._to : this._from + (this._to - this._from) * (spring(time, 0.32, 0.9) * (1 - ease(time / WIDENS)) + ease(time / WIDENS));
    }

    _tell() {
        const {words, reason} = this._shown, isReady = !words && !reason, room = this._to - LEFT - RIGHT;
        const text = words || reason || this._say('Pode falar', 'Go ahead'), weight = words ? 500 : 600;
        // As in `LiveWordsLine`: a reason is written smaller to fit, and on up to three lines when even so it would be cut. Three of them, in
        // the higher letters of here, need the last pixel.
        const wide = reason && !words ? this._measure(text, 16, weight)[0] : 0, isLong = wide * 0.8 > room;
        const size = isReady ? 14 : !isLong ? Math.min(16, 16 * room / Math.max(1, wide)) : this._measure(text, 13, weight, room)[2] < 3 ? 13 : 12;
        this._title.style = `font-size: ${size}px; font-weight: ${weight}; color: ${css(this._colours.text)};`;
        this._title.text = text;
        this._title.clutter_text.set({line_wrap: isLong, line_wrap_mode: Pango.WrapMode.WORD_CHAR});
        const [, high, lines] = this._measure(text, size, weight, isLong ? room : -1), height = Math.ceil(high / lines * Math.min(3, lines));
        this._title.set_size(room, height);
        // The two lines of "Pode falar" are one block in the middle, as on the Mac.
        const under = isReady ? this._measure('Ag', 12, 400)[1] : 0;
        this._title.y = Math.round((HEIGHT - height - under) / 2);
        this._detail.y = this._title.y + height;
        this._title.clutter_text.ellipsize = words ? Pango.EllipsizeMode.START : Pango.EllipsizeMode.END;
        this._detail.visible = isReady;
        this._detail.text = this._say(`Microfone aberto · ${this._left} s`, `Microphone open · ${this._left} s`);
        this._detail.width = room;
        this._ring.queue_repaint();
    }

    _measure(text, size, weight, width = -1) {
        const {layout, size: [wide, high]} = typeset(this.actor, text, size, weight, width);
        return [wide, high, layout.get_line_count()];
    }

    _draw() {
        const time = now(), width = this._width();
        // A little on the way at each frame: 120 ms to be there.
        const missing = this._level - this._drawnLevel, isStill = Math.abs(missing) < 0.01;
        if (!isStill || this._drawnLevel !== this._level) {
            this._drawnLevel = isStill ? this._level : this._drawnLevel + missing * 0.3;
            this._ring.queue_repaint();
        }
        this.actor.set({x: this._middle - width / 2, y: this._top, width, opacity: Math.round(255 * ease((time - this._opened) / (this._isReduced ? 0.16 : APPEARS)))});
        this._glass.setSize(width, HEIGHT);
        this._words.set_size(this._to - LEFT - RIGHT, HEIGHT);
        reach(this._words, this._to - LEFT - RIGHT, Math.max(1, width - LEFT - RIGHT), HEIGHT);
        this._stop.x = width - 8 - RING;
        if (isStill && time > this._changed + WIDENS && time > this._opened + APPEARS) this._clock.stop();
    }

    _drawRing(context) {
        const {total} = this._shown, [r, g, b] = this._colours.text, level = this._drawnLevel, middle = RING / 2 + GLOW, radius = RING / 2;
        const round = (from, to) => {
            context.newPath();
            context.arc(middle, middle, radius, from, to);
        };
        context.setLineWidth(LINE);
        round(0, 2 * Math.PI);
        context.setSourceRGBA(r, g, b, 0.14);
        context.stroke();
        // The voice: a light that fills the ring, and the microphone growing with it. Nothing in silence.
        if (level > 0) {
            const [ar, ag, ab] = this._colours.meterAccent;
            context.arc(middle, middle, radius * (this._isReduced ? 1 : 0.62 + 0.38 * level), 0, 2 * Math.PI);
            context.setSourceRGBA(ar, ag, ab, 0.42 * level);
            context.fill();
        }
        const left = Math.min(1, this._left / Math.max(1, total));
        if (left > 0) {
            context.setLineCap(Cairo.LineCap.ROUND);
            round(-Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * left);
            context.setSource(voice(GLOW, GLOW + RING, this._colours));
            context.stroke();
        }
        const side = 20 * (this._isReduced ? 1 : 1 + 0.16 * level), [colour, spread] = this._colours.markShadow;
        context.translate(middle - side / 2 - GLOW, middle - side / 2 - GLOW);
        shaded(context, GLOW, side + 2 * GLOW, side + 2 * GLOW, [colour, spread / 2], target => microphone(target, side));
    }

    _drawStop(context) {
        const {isLight, isGlass, hasContrast, text: [r, g, b]} = this._colours, isUnder = this.actor.hover;
        context.arc(RING / 2, RING / 2, RING / 2, 0, 2 * Math.PI);
        context.setSourceRGBA(r, g, b, isLight ? isUnder ? 0.16 : 0.09 : isUnder ? 0.27 : 0.14);
        context.fill();
        const line = hasContrast ? 1.5 : isLight || isGlass ? 1 : 0;
        if (line) {
            context.arc(RING / 2, RING / 2, (RING - line) / 2, 0, 2 * Math.PI);
            context.setSourceRGBA(r, g, b, hasContrast ? 0.6 : isLight ? 0.14 : 0.22);
            context.setLineWidth(line);
            context.stroke();
        }
        capsule(context, RING / 2 - 5, RING / 2 - 5, 10, 10, 3);
        context.setSourceRGBA(r, g, b, 1);
        context.fill();
    }
}
