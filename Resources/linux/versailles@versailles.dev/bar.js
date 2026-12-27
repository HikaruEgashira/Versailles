// The bar to type a request in: the Mac's own (`InvocationPanel.swift`), with its measures and its colours. It only draws: what a key or a
// button means is decided in `ui.js`.
import Atk from 'gi://Atk';
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Pango from 'gi://Pango';
import St from 'gi://St';
import {DEEP, Glass} from './glass.js';
import {DROP, css, drop, microphone, ribbon, shaded, smooth} from './look.js';
import {Mentions} from './mentions.js';
import {BAR_WIDTH, FALL, FIELD, Motion, ease, fieldHeight} from './motion.js';

const PADDING = 14, GAP = 10, MARK = 32, ROUND = 28, LEFT = PADDING + MARK + GAP, SIGN = 20, GLOW = 3, INSET = 2;
const METER = {bars: 7, width: 39, height: 24}, LINES = 4, HIGHEST = 320, GAP_TO_LIST = 8;

const now = () => GLib.get_monotonic_time() / 1e6;

export class Bar {
    /**
     * @param {St.Widget} layer where it is drawn
     * @param {{talk: St.Button, close: St.Button}} buttons which it only places
     * @param {{request: string, typeHere: string, programs: string, none: string, suggested: string}} words
     * @param {() => void} moved its height is another
     * @param {object} does what `Mentions` asks for
     */
    constructor(layer, {talk, close}, {request, typeHere, ...words}, moved, does) {
        this._moved = moved;
        [this._talk, this._close] = [talk, close];
        this._middle = this._top = 0;
        this._height = 0;
        const fixed = () => new Clutter.FixedLayout();
        this._drop = this._drawing(DROP.width, DROP.height, context => {
            if (this._frame?.drop != null) drop(context, this._frame.drop, this._colours);
        });
        this._drop.visible = false;
        this.actor = new St.Widget({style_class: 'versailles-bar', layout_manager: fixed(), visible: false, reactive: true, width: BAR_WIDTH,
            offscreen_redirect: Clutter.OffscreenRedirect.AUTOMATIC_FOR_OPACITY, accessible_role: Atk.Role.DIALOG, accessible_name: 'Versailles'});
        this.actor.set_pivot_point(0.5, 0.5);
        this._glass = new Glass(this.actor, [BAR_WIDTH, HIGHEST], 28, {shape: smooth, depth: DEEP});
        this._inside = new St.Widget({layout_manager: fixed(), width: BAR_WIDTH});
        this.actor.add_child(this._inside);

        this._mark = this._drawing(MARK, MARK, context => ribbon(context, MARK));
        this._mark.set_position(PADDING, PADDING);
        this.title = new St.Label();
        this.title.clutter_text.set({line_wrap: true, line_wrap_mode: Pango.WrapMode.WORD_CHAR});
        this._meter = new St.Widget({layout_manager: fixed(), visible: false, width: METER.width, height: METER.height});
        for (let i = 0; i < METER.bars; i++) this._meter.add_child(new St.Widget({x: i * 6, y: METER.height / 2 - 2, width: 3, height: 4}));
        this._sign = this._drawing(SIGN + 2 * GLOW, SIGN + 2 * GLOW, context => {
            const [colour, spread] = this._colours.markShadow;
            shaded(context, GLOW, SIGN + 2 * GLOW, SIGN + 2 * GLOW, [colour, spread / 2], target => microphone(target, SIGN));
        });
        this._sign.set({x_align: Clutter.ActorAlign.CENTER, y_align: Clutter.ActorAlign.CENTER});
        talk.set_child(this._sign);
        for (const button of [talk, close]) button.set_size(ROUND, ROUND);

        this.entry = new St.Entry({style_class: 'versailles-entry', hint_text: typeHere, can_focus: true, accessible_name: request, width: FIELD.width - 2});
        // Long words go on in the next line. Enter still sends them.
        this.entry.clutter_text.set({single_line_mode: false, activatable: true, line_wrap: true, line_wrap_mode: Pango.WrapMode.WORD_CHAR});
        this._scroll = new St.ScrollView({style_class: 'versailles-field', hscrollbar_policy: St.PolicyType.NEVER, vscrollbar_policy: St.PolicyType.EXTERNAL,
            x: PADDING, width: FIELD.width, child: new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL})});
        const page = new St.Widget({layout_manager: new Clutter.BinLayout()});
        page.add_child(this.entry);
        this._scroll.child.add_child(page);
        this.entry.clutter_text.connect('text-changed', () => {
            this._lay();
            this._show();
        });
        this.entry.clutter_text.connect('cursor-changed', () => this._keepInSight());
        this._scroll.vadjustment.connect('changed', () => this._keepInSight());
        this._hint = new St.Label({x: PADDING + FIELD.padding + 2});
        for (const child of [this._mark, this.title, this._meter, talk, close, this._scroll, this._hint]) this._inside.add_child(child);
        layer.add_child(this._drop);
        layer.add_child(this.actor);
        this.mentions = new Mentions(layer, this.entry, page, {...does, moved}, words);
        this._clock = new Clutter.Timeline({actor: this.actor, duration: 1000, repeat_count: -1});
        this._clock.connect('new-frame', () => this._step());
    }

    destroy() {
        this._clock.stop();
        this.mentions.destroy();
        this._drop.destroy();
        this.actor.destroy();
    }

    _drawing(width, height, draw) {
        const area = new St.DrawingArea({width, height});
        area.connect('repaint', () => {
            const context = area.get_context();
            if (this._colours) draw(context);
            context.$dispose();
        });
        return area;
    }

    get visible() { return this.actor.visible; }

    /** With the list under it. */
    get height() { return this._height + (this.mentions.isOpen ? GAP_TO_LIST + this.mentions.height : 0); }

    paint(colours) {
        this._colours = colours;
        this._glass.paint(colours);
        this.mentions.paint(colours);
        this.title.style = `font-size: 15px; font-weight: 600; color: ${css(colours.text)};`;
        this._hint.style = `font-size: 12px; color: ${css(colours.prompt)};`;
        for (const bar of this._meter.get_children()) bar.style = `border-radius: 1.5px; background-color: ${css(colours.meterAccent)};`;
        for (const area of [this._mark, this._sign, this._drop]) area.queue_repaint();
        this._lay();
    }

    /** @param {{title: string, hears: boolean, offersTalk: boolean, hint: ?string}} face `hint`: how to talk without the button */
    say(face) {
        this._face = face;
        this._lay();
        this._show();
    }

    open() {
        this._scroll.vadjustment.value = 0;
        this.mentions.reset();
        this._motion = Motion.to(null, now(), BAR_WIDTH, {reduced: !St.Settings.get().enable_animations});
        this.actor.show();
        // Only on the screen do its words have their letters, and so their height.
        this._lay();
        this._draw();
        this._clock.start();
    }

    /** At once: on its way out it would still be there for the program's first look at the screen. */
    close() {
        this._clock.stop();
        this.mentions.reset();
        this._motion = this._frame = null;
        this._drop.hide();
        this.actor.hide();
    }

    /** `middle` and `top`: of the screen, and where it hangs from. */
    place(middle, top) {
        [this._middle, this._top] = [middle, top];
        this.actor.set_position(Math.round(middle - BAR_WIDTH / 2), top + FALL);
        this._drop.set_position(middle - DROP.width / 2, top);
        this._glass.setSize(BAR_WIDTH, this._height);
        this.mentions.place(this.actor.x, this.actor.y + this._height + GAP_TO_LIST);
    }

    /** `level`: 0 to 1. */
    setLevel(level) {
        if (!this._meter.visible) return;
        this._meter.get_children().forEach((bar, i) => {
            const height = 4 + level * (20 - Math.abs(i - 3) * 5);
            bar.ease({height, y: (METER.height - height) / 2, duration: 180, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
        });
    }

    /** What changes with the first letter. The line under the field keeps its place, so that the field does not jump. */
    _show() {
        if (!this._face) return;
        const isEmpty = !this.entry.text;
        // With something written it waits: to listen would take the words away.
        this._talk.set({reactive: isEmpty, can_focus: isEmpty, opacity: isEmpty ? 255 : 128});
        this._hint.opacity = isEmpty ? 255 : 0;
    }

    _lay() {
        if (!this._face || !this._colours) return;
        const {title, hears, offersTalk, hint} = this._face;
        let right = BAR_WIDTH - PADDING - ROUND;
        const ends = [[this._close, ROUND, true], [this._talk, ROUND, offersTalk], [this._meter, METER.width, hears]].filter(([piece, , isOn]) => {
            piece.visible = isOn;
            return isOn;
        });
        const places = ends.map(([, width], i) => {
            if (i) right -= width + GAP;
            return right;
        });
        this.title.text = title;
        this.title.width = right - GAP - LEFT;
        const line = this._lineHeight(), wide = this.title.get_preferred_height(this.title.width)[1], words = Math.min(wide, LINES * line);
        this.title.height = words;
        this.title.clutter_text.ellipsize = wide > words ? Pango.EllipsizeMode.END : Pango.EllipsizeMode.NONE;
        const row = Math.max(MARK, words), middle = PADDING + row / 2;
        this._mark.y = middle - MARK / 2;
        this.title.set_position(LEFT, Math.round(middle - words / 2));
        ends.forEach(([piece], i) => piece.set_position(places[i], middle - (piece === this._meter ? METER.height : ROUND) / 2));
        const field = fieldHeight(this.entry.get_preferred_height(FIELD.width - 2)[1] + 2 * FIELD.above), top = PADDING + row + GAP;
        this._scroll.set({y: top, height: field});
        let height = top + field;
        this._hint.visible = offersTalk && !!hint;
        if (this._hint.visible) {
            this._hint.text = hint;
            this._hint.y = height + GAP;
            height += GAP + this._hint.get_preferred_height(-1)[1];
        }
        height = Math.ceil(height + PADDING);
        if (height === this._height) return;
        this._height = height;
        this.actor.height = this._inside.height = height;
        this._moved();
    }

    _lineHeight() {
        const layout = this.title.create_pango_layout('Ag'), font = this.title.get_theme_node().get_font();
        layout.set_font_description(font);
        return layout.get_pixel_size()[1] / this.title.get_resource_scale();
    }

    /** Where the person writes, when the words are more than what is seen. */
    _keepInSight() {
        const {vadjustment} = this._scroll, box = this.entry.clutter_text.get_cursor_rect(), top = this.entry.clutter_text.y + box.get_y();
        const bottom = top + box.get_height() + INSET;
        if (top - INSET < vadjustment.value) vadjustment.value = Math.max(0, top - INSET);
        else if (bottom > vadjustment.value + vadjustment.page_size) vadjustment.value = bottom - vadjustment.page_size;
    }

    _step() {
        if (now() >= this._motion.start + this._motion.duration) this._clock.stop();
        this._draw();
    }

    _draw() {
        const frame = this._frame = this._motion.at(now()), {reduced} = this._motion;
        this.actor.set({opacity: Math.round(255 * frame.opacity), scale_x: frame.width / BAR_WIDTH, scale_y: reduced ? 1 : 0.6 + 0.4 * frame.content});
        this._inside.opacity = Math.round(255 * (reduced ? 1 : frame.content));
        this._drop.visible = frame.drop !== null;
        if (this._drop.visible) {
            this._drop.opacity = Math.round(255 * (1 - frame.opacity) * ease(frame.drop / 0.09));
            this._drop.queue_repaint();
        }
    }
}
