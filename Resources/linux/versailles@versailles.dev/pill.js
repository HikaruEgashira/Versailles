// The pill: a capsule that falls from the panel as a drop, opens, and changes its size from one state to the next without leaving. The
// measures are the Mac's (`DobraPill.swift`, `DobraLayout.swift` and `NotchOverlay.swift`). What it shows, and for how long, is
// decided in `ui.js`.
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Graphene from 'gi://Graphene';
import Pango from 'gi://Pango';
import Shell from 'gi://Shell';
import St from 'gi://St';
import {Answer} from './answer.js';
import {Glass, reach} from './glass.js';
import {DROP, css, drop, meter, ribbon, ring, shaded, symbol} from './look.js';
import {CAPSULE, Motion, barHeight, ease} from './motion.js';

/** How far under the edge the capsule stops. */
const FALL = 36;
/** The highest it gets. What does not fit in it is scrolled. */
const MOST_HIGH = 148, MOST_WIDE = 640;
/** The room a question leaves for the line under it, which comes later: making the pill wider then would move its buttons. */
const LINE = 250;
const MARK = 32, METER = 77, GLOW = 18;
const TURN_MS = 1450, SWAY = {by: 1.5, ms: 2000 * Math.PI / 5};
const BUTTONS_COME_MS = 160;
const WORDS = {size: 15, small: 15 * 0.85, detail: 13, hint: 12};

const now = () => GLib.get_monotonic_time() / 1e6;

export class Pill {
    /**
     * @param {St.Widget} layer where it is drawn
     * @param {{stop, close, retry, deny, approve}} buttons which it only places
     * @param {() => void} moved its size or its place is another
     * @param {() => void} copy the person asked for all of the answer
     */
    constructor(layer, buttons, moved, copy) {
        this._moved = moved;
        this._buttons = buttons;
        this._motion = this._face = null;
        this._level = 0;
        this._middle = this._edge = this._under = 0;

        const fixed = () => new Clutter.FixedLayout();
        this._drop = new St.DrawingArea({...DROP, visible: false});
        this._drop.connect('repaint', () => this._paint(this._drop, context => {
            if (this._frame?.drop != null) drop(context, this._frame.drop, this._colours);
        }));
        this.actor = new St.Widget({style_class: 'versailles-pill', layout_manager: fixed(), visible: false, reactive: true,
            offscreen_redirect: Clutter.OffscreenRedirect.AUTOMATIC_FOR_OPACITY});
        this._glass = new Glass(this.actor, [MOST_WIDE, MOST_HIGH], CAPSULE / 2);
        this._words = new St.Widget({layout_manager: fixed(), clip_to_allocation: true});

        // Its shadow goes around it, and is not cut.
        this._mark = new St.DrawingArea({pivot_point: new Graphene.Point({x: 0.5, y: 0.5}), height: MARK + 2 * GLOW});
        this._mark.connect('repaint', () => this._paint(this._mark, context => this._drawMark(context)));
        this._title = new St.Label();
        this._detail = new St.Label();
        this._title.clutter_text.set({line_wrap_mode: Pango.WrapMode.WORD_CHAR});
        this._lines = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL, y_expand: true, y_align: Clutter.ActorAlign.CENTER});
        this._lines.add_child(this._title);
        this._scroll = new St.ScrollView({hscrollbar_policy: St.PolicyType.NEVER, vscrollbar_policy: St.PolicyType.EXTERNAL, child: this._lines});
        // That a question goes on, and where one is in it: thin, not something to press. The Shell's own bar is wider and longer.
        this._more = new St.Widget({visible: false, width: 4});
        this._scroll.vadjustment.connect('changed', () => this._markMore());
        this._scroll.vadjustment.connect('notify::value', () => this._markMore());
        for (const child of [this._mark, this._scroll, this._detail, this._more]) this._words.add_child(child);
        this.actor.add_child(this._words);
        this.answer = new Answer(this.actor, copy);
        for (const button of Object.values(buttons)) this.actor.add_child(button);
        for (const button of Object.values(buttons)) button.hide();
        layer.add_child(this._drop);
        layer.add_child(this.actor);
        Shell.util_set_hidden_from_pick(this._drop, true);

        this._clock = new Clutter.Timeline({actor: this.actor, duration: 1000, repeat_count: -1});
        this._clock.connect('new-frame', () => this._step());
    }

    destroy() {
        this._motion = null;
        this._clock.stop();
        this._cancelButtons();
        this._drop.destroy();
        this.actor.destroy();
    }

    /** On the screen, and not on its way out. */
    get isOpen() { return !!this._motion && !this._motion.closing; }

    /** Something of it is still on the screen. */
    get isShown() { return !!this._motion; }

    /** Where what comes under it begins. On its way out it still is as high as it was. */
    get bottom() { return this._edge + this._under + FALL + (this.isOpen ? this._motion.toHeight : this.isShown ? this._stood : 0); }

    /** An answer is on it, and not on its way out. */
    get hasAnswer() { return this.isOpen && this.answer.isOn && !this.answer.isAside; }

    get hasWholeAnswer() { return this.hasAnswer && this.answer.isComplete; }

    get state() { return this._face?.state; }

    /** From when its words can be read, in seconds of the monotonic clock. */
    get readableAt() { return this._motion ? this._motion.start + this._motion.readableDelay : 0; }

    paint(colours) {
        this._colours = colours;
        this._glass.paint(colours);
        this.answer.paint(colours);
        this._dress();
        for (const area of [this._mark, this._drop]) area.queue_repaint();
    }

    /** `middle` and `edge`: of the screen, where it hangs from. `under`: how much is already hanging there. */
    place({middle, edge, width}, under) {
        const isWider = this._available !== width;
        [this._middle, this._edge, this._under, this._available] = [middle, edge, under, width];
        if (this.isOpen && isWider && !this.answer.isOn) {
            // Another screen: laid out again for it, where it is.
            const {width: most, height} = this._measure();
            this._motion = Motion.to(this._motion, now(), most, {height, inPlace: true, reduced: !St.Settings.get().enable_animations});
            this._dress();
            this._go();
        } else if (this._motion) {
            this._draw();
        }
    }

    /**
     * `kind`: of what the person can do, a group of buttons. `isMessage`: `title` is all there is to read, in two lines at most.
     * `isNotice`: a word of the program. `isWide`: as wide as its detail.
     * @param {{state: string, title: string, detail: ?string, isMessage: boolean, isNotice: ?boolean, isWide: ?boolean, kind: ?string}} face
     * @param {{inPlace: boolean, from: ?number}} options `from`: the width of what was there until now, in the same place
     */
    show(face, {inPlace = false, from = null} = {}) {
        const keepsButtons = this.isOpen && this._face?.kind === face.kind && face.kind !== 'question' && this._areButtonsIn;
        this._face = face;
        this._hint = this._invitation = '';
        const isReduced = !St.Settings.get().enable_animations;
        this._leaveAnswer();
        const {width, height} = this._measure();
        if (from) this._motion = new Motion({start: now() - 10, fromWidth: from, toWidth: from, reduced: isReduced});
        this._motion = Motion.to(this._motion, now(), width, {height, inPlace, reduced: isReduced});
        this._dress();
        this._move();
        this.actor.show();
        this.actor.reactive = this._scroll.reactive = true;
        if (!keepsButtons) this._bringButtons(face.kind === 'question' ? null : this._motion.start + this._motion.duration - now());
        this._go();
    }

    /** The answer, as much of it as came, in the pill that was thinking of it. It has no button, as on the Mac. */
    write(text, {isComplete}) {
        const time = now(), reduced = !St.Settings.get().enable_animations, {answer} = this, isNew = !this.hasAnswer;
        if (isNew) {
            const frame = this.isOpen && !answer.isOn ? this._motion.at(time) : null, isAppearing = this._motion?.opening && time - this._motion.start < 0.16;
            answer.begin(time, {width: frame?.width ?? CAPSULE, height: CAPSULE, mark: this._mark, fadesIn: !frame || isAppearing, reduced, available: this._available});
        }
        answer.write(time, text, isComplete);
        const {width, height} = answer.size;
        this._face = {state: this._face?.state ?? 'ready', title: '', detail: null, isMessage: false, kind: null};
        this._motion = new Motion({start: time - 10, fromWidth: width, toWidth: width, fromHeight: height, toHeight: height, reduced});
        this.actor.show();
        this.actor.reactive = true;
        this._cancelButtons();
        this._go();
    }

    /** What the mark of the answer says. */
    sign(kind) {
        this.answer.sign(kind, now());
        this._go();
    }

    /** What comes now goes on from the size the answer has. */
    _leaveAnswer() {
        if (!this.answer.isOn) return;
        if (this.isOpen) this._stopGrowing();
        this.answer.end();
        this._shownMark = null;
        this._scroll.opacity = this._detail.opacity = this._more.opacity = 255;
    }

    _stopGrowing() {
        const {width, height} = this.answer.frame(now(), this._motion);
        this._motion = new Motion({start: now() - 10, fromWidth: width, toWidth: width, fromHeight: height, toHeight: height});
    }

    /** The answer gives its place to something else, which is not a pill: it fades where it is. */
    stepAside() {
        if (!this.isOpen || !this.answer.isOn) return this.leave();
        this.answer.stepAside(now());
        this._cancelButtons();
        this.actor.reactive = this._scroll.reactive = false;
        this._go();
    }

    leave() {
        if (!this.isOpen) return;
        this._stood = this._motion.toHeight;
        if (this.answer.isOn) this._stopGrowing();
        this._motion = Motion.to(this._motion, now(), CAPSULE, {closing: true, reduced: !St.Settings.get().enable_animations});
        this._cancelButtons();
        // What is under it can be clicked from now on.
        this.actor.reactive = this._scroll.reactive = false;
        this.answer.letClicksThrough();
        this._go();
    }

    /** At once: nothing of it is there for the first look at the screen of who asked. */
    vanish() {
        this._clock.stop();
        this._cancelButtons();
        this._motion = this._frame = null;
        this._leaveAnswer();
        this._mark.remove_all_transitions();
        for (const actor of [this.actor, this._drop]) actor.hide();
        this._moved();
    }

    setLevel(level) {
        if (this._face?.state !== 'listening') return;
        this._level = Math.min(1, Math.max(0, Number.isFinite(level) ? level : 0));
        this._mark.queue_repaint();
    }

    // MARK: Under a question

    /** What is wrong with the answer, or what is heard of it. It takes a line of the room of the question, which moves nothing. */
    setHint(text, isHeard) {
        this._hint = text ?? '';
        this._detail.clutter_text.ellipsize = isHeard ? Pango.EllipsizeMode.START : Pango.EllipsizeMode.END;
        this._lay();
    }

    /** How to answer it by voice. A long question keeps its place and is scrolled. */
    setInvitation(text) {
        this._invitation = text ?? '';
        this._lay();
    }

    scroll(lines) {
        const place = this._scroll.vadjustment;
        place.value += lines * 18;
    }

    _markMore() {
        const {value, upper, page_size: page} = this._scroll.vadjustment;
        this._more.visible = this._face?.kind === 'question' && upper > page + 1;
        if (!this._more.visible) return;
        const height = Math.max(12, Math.round(page * page / upper));
        this._more.set({y: this._scroll.y + Math.round((page - height) * value / (upper - page)), height});
    }

    /** They come in only when they can be used. */
    offer(isOn) {
        if (isOn) this._bringButtons(0);
        else this._cancelButtons();
    }

    // MARK: Measures

    _group() { return {stop: ['stop'], close: ['close'], retry: ['retry', 'close'], question: ['deny', 'approve']}[this._face.kind] ?? []; }

    _widthOfButtons() {
        const WIDTHS = {stop: 36, close: 36, retry: 124, deny: 90, approve: 100};
        const all = this._group().map(name => WIDTHS[name]);
        return all.reduce((sum, width) => sum + width, 0) + 10 * Math.max(0, all.length - 1);
    }

    /** Whether, under the name of the state, it is seen whole in a pill as wide as they get, with its button. */
    fitsInLine(text) {
        const room = Math.min(MOST_WIDE, this._available) - 112;
        return this._size(text, WORDS.detail, -1, false)[0] <= room && !text.includes('\n');
    }

    _size(text, size, width = -1, isBold = true) {
        const layout = this.actor.create_pango_layout(text), font = this.actor.get_theme_node().get_font().copy();
        font.set_absolute_size(size * Pango.SCALE);
        font.set_weight(isBold ? Pango.Weight.SEMIBOLD : Pango.Weight.NORMAL);
        layout.set_font_description(font);
        layout.set_wrap(Pango.WrapMode.WORD_CHAR);
        layout.set_width(width < 0 ? -1 : width * Pango.SCALE);
        return [...layout.get_pixel_size(), layout.get_line_count()];
    }

    /** How wide and how high this face is, with its words where they go. */
    _measure() {
        const {state, title, detail, isMessage, isNotice, kind} = this._face, buttons = this._widthOfButtons();
        // A pill made wider not to cut its detail leaves it a little away from what comes after.
        const [wide] = detail ? this._size(detail, WORDS.detail, -1, false) : [0], extra = wide + 76 + buttons;
        const least = {ready: 162, listening: 230, thinking: 190, speaking: 190, acting: 168, interrupted: 220, failed: 232}[state];
        const most = Math.min(MOST_WIDE, this._available);
        let width = detail ? Math.max(least, 350) : least;
        this._size15 = WORDS.size;
        if (kind === 'question') width = Math.max(LINE, Math.ceil(this._size(title, WORDS.size)[0])) + 68 + buttons + 20;
        else if (isMessage || isNotice) for (width = 396 + buttons; width < MOST_WIDE && this._size(isNotice ? detail : title, WORDS.small, width - 88 - buttons)[2] > 2;) width += 10;
        if (this._face.isWide) width = Math.max(width, extra);
        // In the middle of the screen, an odd one would put everything between two pixels.
        width = 2 * Math.ceil(Math.min(most, width) / 2);
        const left = kind === 'question' ? 58 : 14 + (state === 'listening' ? METER : MARK) + 12;
        const right = buttons + (kind === 'question' ? 20 : state === 'failed' && buttons ? 18 : 10), room = width - left - right;
        // A little smaller when it does not fit in two lines.
        if (isMessage && this._size(title, WORDS.size, room)[2] > 2) this._size15 = WORDS.small;
        this._place = {width, height: CAPSULE, left, room};
        return {width, height: CAPSULE};
    }

    /** Puts everything of the face in its place. Only its reach and its buttons move with the pill. */
    _lay() {
        if (!this._face) return;
        const {width, height, left, room} = this._place, {title, detail, kind, state} = this._face, isQuestion = kind === 'question';
        const isListening = state === 'listening', wide = isListening ? METER : MARK;
        this._mark.set_position((isQuestion ? 18 : 14) - GLOW, (height - MARK) / 2 - GLOW);
        this._mark.width = wide + 2 * GLOW;
        const line = !isQuestion ? detail ?? '' : this._hint || this._invitation;
        this._detail.text = line;
        this._detail.visible = !!line;
        this._title.text = title;
        // What is wrong with an answer, or what is heard of it, is written smaller before it is cut.
        let size = isQuestion ? WORDS.hint : WORDS.detail;
        if (isQuestion && line) size = Math.max(0.8 * size, Math.min(size, size * room / this._size(line, size, -1, false)[0]));
        this._detail.style = `font-size: ${size}px; color: ${css(this._colours.detail)};`;
        const under = line ? this._size('Ag', size, -1, false)[1] + 1 : 0, words = this._size(title, this._size15, this._title.clutter_text.line_wrap ? room : -1)[1];
        // Two whole lines in the capsule, and one when there is a line under them. The rest of a question is scrolled to.
        const most = (under ? 1 : 2) * this._size('Ag', this._size15)[1], shown = Math.min(words, most), top = Math.round((height - shown - under) / 2);
        // Of what is only read, the rest is cut with an ellipsis.
        this._title.set_height(this._face.isMessage ? shown : -1);
        this._scroll.set({x: left, y: top, width: room, height: shown});
        this._detail.set({x: left, y: top + shown + 1, width: room});
        this._more.x = left + room + 2;
        this._more.style = `border-radius: 2px; background-color: ${css([...this._colours.text.slice(0, 3), 0.3])};`;
        this._markMore();
        this._words.set_size(width, height);
    }

    // MARK: Look

    _paint(area, draw) {
        const context = area.get_context();
        if (this._colours && this._face) draw(context);
        context.$dispose();
    }

    _dress() {
        if (!this._colours || !this._face) return;
        const {state, kind, isMessage} = this._face, isLong = isMessage || kind === 'question';
        this._title.style = `font-weight: 600; font-size: ${this._size15 ?? WORDS.size}px; color: ${css(this._colours.text)};`;
        this._title.clutter_text.set({line_wrap: isLong, ellipsize: kind === 'question' ? Pango.EllipsizeMode.NONE : Pango.EllipsizeMode.END});
        this._detail.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        this._scroll.vadjustment.value = 0;
        this._lay();
        if (this._shownMark !== state) {
            this._shownMark = state;
            this._level = 0;
            this._mark.remove_all_transitions();
            this._mark.set({rotation_angle_z: 0, translation_y: 0});
        }
        this._mark.queue_repaint();
    }

    _drawMark(context) {
        const {state} = this._face, isReduced = this._motion?.reduced ?? true;
        const picture = {thinking: c => ring(c, MARK, this._colours), asking: c => symbol(c, 'shield', MARK, this._colours.shield),
            interrupted: c => symbol(c, 'pause', MARK, this._colours.paused), failed: c => symbol(c, 'failed', MARK, this._colours.failed)}[state];
        const draw = target => {
            if (picture) return picture(target);
            if (state !== 'listening') return ribbon(target, MARK);
            const time = now() - this._motion.start, pulse = isReduced ? 0 : this._level * (0.5 + 0.5 * Math.sin(time * 16));
            target.save();
            target.translate(MARK / 2, MARK);
            target.scale(1 - 0.09 * pulse, 1 + 0.14 * pulse);
            target.translate(-MARK / 2, -MARK);
            ribbon(target, MARK);
            target.restore();
            target.translate(MARK + 6, 0);
            target.pushGroup();
            meter(target, MARK, Array.from({length: 7}, (_, i) => barHeight(i, this._level, time, isReduced)), this._colours);
            target.popGroupToSource();
            // Without movement the voice is seen by how strong they are.
            target.paintWithAlpha(isReduced ? 0.25 + 0.75 * this._level : 1);
        };
        shaded(context, GLOW, this._mark.width, this._mark.height, this._colours.markShadow, draw);
    }

    /** What moves by itself. It turns by the clock, not by when it began: another ring goes on from the very same angle. */
    _move() {
        const {state} = this._face, isReduced = this._motion.reduced;
        const go = (property, from, to, duration, mode, options, begun) => {
            if (this._mark.get_transition(property)) return;
            const change = new Clutter.PropertyTransition({property_name: property, duration, progress_mode: mode, repeat_count: -1,
                interval: new Clutter.Interval({value_type: this._mark.find_property(property).value_type}), ...options});
            change.set_from(from);
            change.set_to(to);
            this._mark.add_transition(property, change);
            change.advance(begun);
        };
        if (isReduced) this._mark.remove_all_transitions();
        else if (state === 'thinking') go('rotation-angle-z', 0, 360, TURN_MS, Clutter.AnimationMode.LINEAR, {}, now() * 1000 % TURN_MS);
        else if (state === 'acting') go('translation-y', -SWAY.by, SWAY.by, SWAY.ms / 2, Clutter.AnimationMode.EASE_IN_OUT_SINE, {auto_reverse: true}, SWAY.ms / 4);
    }

    // MARK: Buttons

    _bringButtons(seconds) {
        this._cancelButtons();
        if (seconds === null || !this._group().length) return;
        const bring = () => {
            this._waiting = 0;
            this._areButtonsIn = true;
            for (const name of this._group()) {
                const button = this._buttons[name];
                button.set({opacity: 0, visible: true, reactive: true, can_focus: true});
                button.ease({opacity: 255, duration: BUTTONS_COME_MS, mode: Clutter.AnimationMode.EASE_OUT});
            }
            this._draw();
            return GLib.SOURCE_REMOVE;
        };
        if (seconds <= 0) bring();
        else this._waiting = GLib.timeout_add(GLib.PRIORITY_DEFAULT, Math.ceil(seconds * 1000), bring);
    }

    _cancelButtons() {
        if (this._waiting) GLib.source_remove(this._waiting);
        this._waiting = 0;
        this._areButtonsIn = false;
        for (const button of Object.values(this._buttons)) {
            button.remove_all_transitions();
            button.set({visible: false, reactive: false, can_focus: false});
        }
    }

    // MARK: Movement

    _go() {
        this._step();
        if (this._motion) this._clock.start();
    }

    _step() {
        const motion = this._motion, {answer} = this;
        if (now() < Math.max(motion.start + motion.duration, answer.isOn ? answer.movingUntil : 0)) return this._draw();
        this._clock.stop();
        if (motion.closing || (answer.isOn && answer.isAside)) this.vanish();
        else this._draw();
    }

    _draw() {
        const time = now(), motion = this._motion, answer = this.answer.isOn ? this.answer : null;
        const frame = this._frame = answer ? answer.frame(time, motion) : motion.at(time), {width, height} = frame, top = this._edge + this._under;
        this.actor.set({x: this._middle - width / 2, y: top + FALL + frame.offset, width, height, opacity: Math.round(255 * frame.opacity)});
        this._glass.setSize(width, height);
        if (answer) {
            answer.draw(time, frame);
            // The words of before, on their way out.
            this._scroll.opacity = this._detail.opacity = this._more.opacity = Math.round(255 * frame.title);
            this._words.y = 0;
        } else {
            const whole = motion.contentWidth, {width: most, height: high} = this._place;
            this._words.set({y: (height - high) / 2, opacity: Math.round(255 * frame.content)});
            this._words.set_size(Math.min(whole, most), high);
            reach(this._words, whole, width, high);
        }
        let x = width - 10 - this._widthOfButtons();
        for (const name of this._group()) {
            const button = this._buttons[name];
            // Beside the first line of an answer, however long it gets.
            button.set_position(x, answer ? (CAPSULE - 36) / 2 : (height - 36) / 2);
            x += button.width + 10;
        }
        const falling = frame.drop !== null;
        this._drop.visible = falling;
        if (falling) {
            this._drop.set({x: this._middle - DROP.width / 2, y: top, opacity: Math.round(255 * (1 - frame.opacity) * ease(frame.drop / 0.09))});
            this._drop.queue_repaint();
        }
        this._moved();
    }
}
