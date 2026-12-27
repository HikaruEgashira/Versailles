// The answer, written in the same pill that was thinking of it: its words, its mark, how big it makes the pill and how long it stays.
// The measures and the times are the Mac's (`AnswerLayout.swift`, `AnswerPill.swift` and `AnswerReadingTime.swift`).
import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import GLib from 'gi://GLib';
import Graphene from 'gi://Graphene';
import Pango from 'gi://Pango';
import St from 'gi://St';
import {reach, typeset} from './glass.js';
import {ribbon, shaded, symbol} from './look.js';
import {CAPSULE, Spring, ease} from './motion.js';

const SIZE = 17, LINE = 23, MOST_LINES = 5, WIDEST = 400, NARROWEST = 150;
const LEFT = 58, TOP = 16;
const RIGHT = 24;
const MARK = 32, GLOW = 18;
/** In seconds. */
const TITLE = 0.09, WORD = 0.2, SIGN = 0.18, ASIDE = 0.12;
const FADES = 16;

export const HIGHEST = CAPSULE + (MOST_LINES - 1) * LINE;

const bytes = text => new TextEncoder().encode(text).length;
/** As the person counts them: a flag or a face with a skin tone is one. */
const letters = text => [...new Intl.Segmenter().segment(text)].length;

/** How long an answer stays: enough to read it, and stopped while the pointer is over the pill. In milliseconds. */
export class ReadingTime {
    static COURTESY = 1500;
    /** What is left at least once the pointer goes away: the pill never leaves under a hand still moving. */
    static AFTER_POINTER = 1500;

    static of(text) { return Math.min(12000, 3000 + 60 * letters(text)); }

    constructor(lasting, now) { Object.assign(this, {_whole: lasting, _left: lasting, _since: now}); }

    pause(now) {
        if (this._since === null) return;
        this._left -= now - this._since;
        this._since = null;
    }

    resume(now) {
        if (this._since !== null) return;
        this._left = Math.max(this._left, ReadingTime.AFTER_POINTER);
        this._since = now;
    }

    restart(now) {
        this._left = this._whole;
        if (this._since !== null) this._since = now;
    }

    /** Null while the pointer holds it. */
    remaining(now) { return this._since === null ? null : Math.max(0, this._left - (now - this._since)); }
}

export class Answer {
    /** @param {Clutter.Actor} parent the pill @param {() => void} copy the person asked for all of it */
    constructor(parent, copy) {
        this._pill = parent;
        this.isOn = false;
        this.movingUntil = 0;
        this._text = new Clutter.Text({line_wrap: false, single_line_mode: false});
        this._text.connect('resource-scale-changed', () => this._ink());
        this._lines = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL});
        this._lines.add_child(this._text);
        this._scroll = new St.ScrollView({hscrollbar_policy: St.PolicyType.NEVER, vscrollbar_policy: St.PolicyType.EXTERNAL, child: this._lines});
        // All over the words, for the pointer, a finger or the keyboard.
        this.button = new St.Button({style_class: 'versailles-words', visible: false, reactive: false, can_focus: true});
        this.button.connect('clicked', copy);
        this.button.connect('scroll-event', (_b, event) => {
            // A turn of a wheel comes twice, and this one is made from the other.
            if (event.get_flags() & Clutter.EventFlags.FLAG_POINTER_EMULATED) return Clutter.EVENT_STOP;
            const {UP, DOWN, SMOOTH} = Clutter.ScrollDirection, way = event.get_scroll_direction();
            this.scroll(way === SMOOTH ? event.get_scroll_delta()[1] : way === DOWN ? 1 : way === UP ? -1 : 0);
            return Clutter.EVENT_STOP;
        });
        this.button.connect('key-press-event', (_b, event) => {
            const lines = {[Clutter.KEY_Down]: 1, [Clutter.KEY_Up]: -1, [Clutter.KEY_Page_Down]: MOST_LINES - 1, [Clutter.KEY_Page_Up]: 1 - MOST_LINES}[event.get_key_symbol()];
            if (!lines || this._rows.length <= MOST_LINES) return Clutter.EVENT_PROPAGATE;
            this.scroll(lines);
            return Clutter.EVENT_STOP;
        });
        this._sheet = new St.Widget({layout_manager: new Clutter.FixedLayout(), visible: false});
        this._sheet.add_child(this._scroll);
        this._signs = [0, 1].map(() => new St.DrawingArea({
            pivot_point: new Graphene.Point({x: 0.5, y: 0.5}), x: 14 - GLOW, y: (CAPSULE - MARK) / 2 - GLOW, width: MARK + 2 * GLOW, height: MARK + 2 * GLOW, visible: false,
        }));
        for (const area of this._signs) area.connect('repaint', () => {
            const context = area.get_context(), {kind} = area;
            if (this._colours && kind) {
                shaded(context, GLOW, area.width, area.height, this._colours.markShadow,
                    target => kind === 'ribbon' ? ribbon(target, MARK) : symbol(target, kind, MARK, this._colours.accent));
            }
            context.$dispose();
        });
        for (const actor of [this._sheet, ...this._signs, this.button]) parent.add_child(actor);
    }

    get text() { return this._written; }

    get isComplete() { return this._isComplete; }

    /** Of a long one, by the wheel or the keys. */
    scroll(lines) {
        if (!lines || this._rows.length <= MOST_LINES) return;
        this._scroll.vadjustment.value += lines * LINE;
        this.onScroll?.();
    }

    paint(colours) {
        this._colours = colours;
        this._ink();
        for (const area of this._signs) area.queue_repaint();
    }

    /**
     * It begins where the pill is. `mark`: what is drawn there, which gives its place to the ribbon. `fadesIn`: there is no pill, or it is
     * only appearing.
     */
    begin(now, {width, height, mark, fadesIn, reduced, available}) {
        this.end();
        Object.assign(this, {
            isOn: true, _begin: now, _fadesIn: fadesIn || reduced, _reduced: reduced, _written: '', _isComplete: false, _arrivals: [], _aside: null,
            _width: new Spring(width, now), _height: new Spring(height, now), movingUntil: now, _oldSign: fadesIn ? null : mark, _pillMark: mark,
            _room: Math.min(WIDEST, available - LEFT - RIGHT),
        });
        this._scroll.reactive = true;
        this._scroll.vadjustment.value = 0;
        this.sign('ribbon', now);
    }

    end() {
        this.isOn = false;
        this._pillMark?.set({opacity: 255, scale_x: 1, scale_y: 1});
        this._newSign = null;
        for (const actor of [this._sheet, this.button, ...this._signs]) actor.hide();
    }

    write(now, text, isComplete) {
        if (text !== this._written) {
            // Words that did not come again start over. The usual case only adds.
            const kept = text.startsWith(this._written) ? this._written.length : 0;
            if (!kept) this._scroll.vadjustment.value = 0;
            this._arrivals = this._arrivals.filter(({end}) => end <= kept);
            // The first ones wait until the word of before is gone: two texts are never one over the other.
            this._arrivals.push({end: text.length, at: !this._arrivals.length && !this._fadesIn ? Math.max(now, this._begin + TITLE * 0.8) : now});
        }
        this._written = text;
        this._isComplete = isComplete;
        this._lay(text, isComplete);
        const {width, height} = this.size;
        if (this._reduced || (this._fadesIn && this._arrivals.length <= 1)) {
            this._width = new Spring(width, now);
            this._height = new Spring(height, now);
        } else {
            this._width.move(width, now);
            this._height.move(height, now);
        }
        this._moves(Spring.LASTS, now);
        this.button.set({visible: isComplete, reactive: isComplete, accessible_name: text});
        this.button.set_position(0, 0);
        this.button.set_size(width, height);
    }

    /** The mark at the left: the ribbon, `copy` under the pointer and `copied` once it was. */
    sign(kind, now) {
        if (this._newSign?.kind === kind) return;
        if (this._newSign) this._oldSign = this._newSign;
        const area = this._signs.find(other => other !== this._newSign);
        area.kind = kind;
        area.queue_repaint();
        this._newSign = area;
        this._signedAt = now;
        this._moves(SIGN, now);
    }

    /** On its way out: what is under it can be clicked from now on. */
    letClicksThrough() { this._scroll.reactive = this.button.reactive = false; }

    /** Something else takes its place: no way back up, only a fade. */
    stepAside(now) {
        this.letClicksThrough();
        this._aside = now;
        this._moves(ASIDE, now);
    }

    get isAside() { return this._aside !== null; }

    _moves(seconds, now) { this.movingUntil = Math.max(this.movingUntil, now + seconds); }

    // MARK: Words

    /** What it makes of the pill. */
    get size() {
        const shown = Math.min(Math.max(1, this._rows.length), MOST_LINES) * LINE;
        // An odd one would put everything between two pixels.
        return {width: 2 * Math.ceil(Math.max(NARROWEST, LEFT + this._widest + RIGHT) / 2), height: shown + CAPSULE - LINE};
    }

    /** By the pill: what is not on the screen yet still has the letters of the last one it was on. */
    _typeset(text, width = -1) { return typeset(this._pill, text, SIZE, Pango.Weight.MEDIUM, width); }

    _font() {
        const font = this._sheet.get_theme_node().get_font().copy();
        font.set_absolute_size(SIZE * Pango.SCALE);
        font.set_weight(Pango.Weight.MEDIUM);
        return font;
    }

    /**
     * Where each word goes: lines broken at one fixed width from the first one on, so a word already there never moves to another line while
     * the rest is still being written.
     */
    _lay(text, isComplete) {
        const {layout} = this._typeset(text, this._room), raw = new TextEncoder().encode(text), words = new TextDecoder();
        const wide = row => this._typeset(row.trim()).size[0];
        let rows = [], at = 0;
        for (let i = 0; i < layout.get_line_count(); i++) {
            const {start_index: start, length} = layout.get_line_readonly(i), next = layout.get_line_readonly(i + 1)?.start_index ?? raw.length;
            // Between two lines there may be what broke them, which is of neither.
            const row = words.decode(raw.subarray(start, next));
            rows.push({row, at, isBroken: next > start + length});
            at += row.length;
        }
        const last = rows.at(-1), above = rows.at(-2);
        // Nothing else comes: a last line of one short word may take the word before it. A text in lines of its own keeps them.
        if (isComplete && above && !above.isBroken && wide(last.row) < this._room * 0.2) {
            const space = above.row.trimEnd().lastIndexOf(' '), kept = above.row.slice(0, space + 1), moved = above.row.slice(space + 1) + last.row;
            if (space > 0 && wide(moved) <= this._room && wide(kept) >= wide(moved)) rows = [...rows.slice(0, -2), {row: kept, at: above.at}, {row: moved, at: above.at + kept.length}];
        }
        this._rows = rows.map(({row, at: from}) => ({text: row.trim(), at: from + (row.length - row.trimStart().length)}));
        this._widest = Math.ceil(Math.max(0, ...this._rows.map(row => wide(row.text))));
        const shown = Math.min(Math.max(1, this._rows.length), MOST_LINES) * LINE, scrolls = this._rows.length > MOST_LINES;
        this._text.text = this._rows.map(row => row.text).join('\n');
        this._text.font_description = this._font();
        this._scroll.style = scrolls ? `-st-vfade-offset: ${FADES}px;` : '';
        this._scroll.set({x: LEFT, y: TOP, width: this._room + 4, height: shown});
        this._ink();
    }

    /** The words that just came fade in, and the others stay as they are. */
    _ink(now = GLib.get_monotonic_time() / 1e6) {
        if (!this._colours || !this._rows) return;
        const [r, g, b] = this._colours.text.map(part => Math.round(part * 255));
        this._text.color = new Cogl.Color({red: r, green: g, blue: b, alpha: 255});
        const looks = new Pango.AttrList(), put = (look, from, to) => {
            look.start_index = from;
            look.end_index = to;
            looks.insert(look);
        };
        // The shell enlarges the letters for the screen by itself, but not a height given in pixels: at 200% the lines went one over the other.
        put(Pango.attr_line_height_new_absolute(LINE * this._text.get_resource_scale() * Pango.SCALE), 0, bytes(this._text.text));
        let start = 0;
        this._isInked = true;
        for (const {end, at} of this._arrivals) {
            const seen = this._reduced ? 1 : ease((now - at) / WORD);
            if (seen < 1) {
                this._isInked = false;
                let before = 0;
                for (const row of this._rows) {
                    const from = Math.max(start, row.at) - row.at, to = Math.min(end, row.at + row.text.length) - row.at;
                    if (from < to) {
                        const [first, last] = [from, to].map(place => before + bytes(row.text.slice(0, place)));
                        put(Pango.attr_foreground_new(r * 257, g * 257, b * 257), first, last);
                        put(Pango.attr_foreground_alpha_new(Math.max(1, Math.round(65535 * seen))), first, last);
                    }
                    before += bytes(row.text) + 1;
                }
            }
            start = end;
        }
        this._text.set_attributes(looks);
    }

    // MARK: Movement

    /** `motion`: of the pill, which counts when it is on its way out. */
    frame(now, motion) {
        const age = Math.max(0, now - this._begin), frame = {
            width: this._width.at(now), height: this._height.at(now), drop: null, offset: 0, content: 1,
            opacity: this._fadesIn ? ease(age / 0.16) : 1, title: this._fadesIn ? 0 : 1 - ease(age / TITLE),
        };
        if (motion.closing) {
            const out = motion.at(now);
            Object.assign(frame, out, {opacity: Math.min(frame.opacity, out.opacity)});
        }
        if (this.isAside) frame.opacity *= 1 - ease((now - this._aside) / ASIDE);
        return frame;
    }

    draw(now, {width, height, content}) {
        if (!this._isInked) this._ink(now);
        const seen = Math.round(255 * content), target = this.size.width, change = ease((now - this._signedAt) / SIGN);
        this._sheet.set({visible: true, opacity: seen});
        this._sheet.set_size(target, this.size.height);
        reach(this._sheet, target, width, height);
        for (const area of this._signs) area.visible = area === this._newSign || (area === this._oldSign && change < 1);
        const size = 1 - 0.25 * change;
        this._oldSign?.set({opacity: seen * (1 - change), scale_x: size, scale_y: size});
        this._newSign.set({opacity: seen * change, scale_x: 0.75 + 0.25 * change, scale_y: 0.75 + 0.25 * change});
        if (this._pillMark !== this._oldSign) this._pillMark.opacity = 0;
    }
}
