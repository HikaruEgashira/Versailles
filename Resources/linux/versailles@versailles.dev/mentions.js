// The `@` of the bar: the list of programs under it, and the ones tagged in the field, as on the Mac (`AppMentionListView` and
// `MentionPillImageRenderer` in `InvocationPanel.swift`). Which programs an `@` may be is decided by the program.
import Atk from 'gi://Atk';
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Meta from 'gi://Meta';
import Pango from 'gi://Pango';
import Shell from 'gi://Shell';
import St from 'gi://St';
import {DEEP, Glass, typeset} from './glass.js';
import {css, smooth, symbol} from './look.js';
import {follow, inField, letters, marked, outside, room, spoken, units} from './marks.js';
import {BAR_WIDTH} from './motion.js';

const EDGE = 6, HEAD = 26, ROW = {width: BAR_WIDTH - 2 * EDGE, height: 36, gap: 2, padding: 10, icon: 22}, MOST = 6;
const LENS = 16;
const TAG = {height: 22, icon: 15, before: 5, gap: 4.5, after: 8, words: 240};
const APPEARS_MS = 180;
// How long Enter waits for the list. The program answers in a few: this is for one that does not.
const PATIENCE_MS = 300;
const ENTER = [Clutter.KEY_Return, Clutter.KEY_KP_Enter, Clutter.KEY_ISO_Enter];
const MOVES = new Map([[Clutter.KEY_Up, -1], [Clutter.KEY_KP_Up, -1], [Clutter.KEY_Down, 1], [Clutter.KEY_KP_Down, 1]]);

const SELECTED = Atk.StateType.SELECTED;

const fixed = () => new Clutter.FixedLayout();
const listHeight = count => HEAD + Math.max(1, count) * (ROW.gap + ROW.height) + EDGE;

/** Over the field, and laid out after it: only then is it known where its lines break. */
const Over = GObject.registerClass(class VersaillesTags extends St.Widget {
    vfunc_allocate(box) {
        this.set_allocation(box);
        for (const {actor, from} of this.tags()) {
            const [, x, y, line] = this.field.position_to_coords(from);
            actor.allocate_preferred_size(this.field.x + x, Math.round(this.field.y + y + (line - TAG.height) / 2));
        }
    }
});

export class Mentions {
    /**
     * @param {St.Widget} layer where the list is drawn
     * @param {St.Entry} entry
     * @param {St.Widget} page where the field is
     * @param {object} does
     * @param {(asked: {turn: number, text: string, caret: number}) => void} does.ask which programs there are, answered with `offer`
     * @param {() => void} does.send Enter, once it is known that it was not for the list
     * @param {() => void} does.moved the list came or went
     * @param {(name: string) => void} does.tagged
     * @param {(event: Clutter.Event) => boolean} does.isOwnInput
     * @param {{programs: string, none: string, suggested: string}} words
     */
    constructor(layer, entry, page, does, words) {
        Object.assign(this, {_entry: entry, _field: entry.clutter_text, _over: new Over({x_expand: true, y_expand: true}), _does: does, isWriting: false, isOpen: false});
        this._tags = [];
        this._text = '';
        this._caret = this._turn = this._selected = this._later = this._patience = 0;
        this._over.field = this._field;
        this._over.tags = () => this._tags.map(({actor, at}) => ({actor, from: letters(this._text, at)}));
        page.add_child(this._over);
        this._field.connect('text-changed', () => this._changed());
        this._field.connect('cursor-changed', () => this._changed());
        entry.connect('style-changed', () => this._changed());

        this.actor = new St.Widget({layout_manager: fixed(), visible: false, reactive: true, width: BAR_WIDTH, accessible_name: words.suggested,
            offscreen_redirect: Clutter.OffscreenRedirect.AUTOMATIC_FOR_OPACITY});
        this.actor.set_pivot_point(0.5, 0);
        this._glass = new Glass(this.actor, [BAR_WIDTH, listHeight(MOST)], 20, {shadows: [[28, 10], [6, 3]], shape: smooth, depth: DEEP});
        this._at = new St.Label({text: '@', x: EDGE + 12, y: 8});
        this._head = new St.Label({text: words.programs, y: 8});
        this._none = new St.Label({text: words.none, x: EDGE + 36});
        this._lens = this._drawing('search', LENS);
        this._lens.set_position(EDGE + 12, HEAD + ROW.gap + (ROW.height - LENS) / 2);
        this._band = new St.Widget({x: EDGE, width: ROW.width, height: ROW.height});
        this._enter = this._drawing('enter', 12);
        this._rows = Array.from({length: MOST}, (_, i) => this._row(i));
        for (const child of [this._at, this._head, this._none, this._lens, this._band, ...this._rows.map(({button}) => button), this._enter]) this.actor.add_child(child);
        layer.add_child(this.actor);
    }

    destroy() {
        this.reset();
        this.actor.destroy();
    }

    get height() { return listHeight(this._found?.apps.length ?? 0); }

    _drawing(name, side) {
        const area = new St.DrawingArea({width: side, height: side});
        area.connect('repaint', () => {
            const context = area.get_context();
            if (this._colours) symbol(context, name, side, this._colours.prompt);
            context.$dispose();
        });
        return area;
    }

    _row(i) {
        const inside = new St.Widget({layout_manager: fixed(), width: ROW.width, height: ROW.height});
        const icon = new St.Bin({x: ROW.padding, y: (ROW.height - ROW.icon) / 2, width: ROW.icon, height: ROW.icon});
        const label = new St.Label({x: ROW.padding + ROW.icon + 10});
        label.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        inside.add_child(icon);
        inside.add_child(label);
        const button = new St.Button({child: inside, x: EDGE, y: HEAD + ROW.gap + i * (ROW.height + ROW.gap), width: ROW.width, height: ROW.height});
        button.connect('captured-event', (_b, event) => this._does.isOwnInput(event) ? Clutter.EVENT_STOP : Clutter.EVENT_PROPAGATE);
        // Not when the list comes under a pointer that rests there.
        button.connect('motion-event', () => {
            this._select(i);
            return Clutter.EVENT_PROPAGATE;
        });
        button.connect('clicked', () => this._take(i));
        return {button, icon, label};
    }

    paint(colours) {
        this._colours = colours;
        this._glass.paint(colours);
        this._at.style = `font-size: 11px; font-weight: 700; color: ${css(colours.accent)};`;
        this._head.style = `font-size: 11px; font-weight: 600; color: ${css(colours.prompt)};`;
        this._none.style = `font-size: 13.5px; color: ${css(colours.prompt)};`;
        this._band.style = `border-radius: 11px; background-color: ${css(colours.row.fill)}; border: ${colours.hasContrast ? 2 : 1}px solid ${css(colours.row.border)};`;
        for (const drawing of [this._lens, this._enter]) drawing.queue_repaint();
        for (const tag of this._tags) this._paintTag(tag);
        this._lay();
    }

    /** `top`: right under the bar. */
    place(x, top) {
        this.actor.set_position(x, top);
        if (this.isOpen) this._glass.setSize(BAR_WIDTH, this.height);
    }

    /** Nothing written any more, nor asked. */
    reset() {
        if (this._later) global.compositor.get_laters().remove(this._later);
        this._later = 0;
        this._stopWaiting();
        for (const {actor} of this._tags) actor.destroy();
        [this._tags, this._text, this._caret] = [[], '', 0];
        this._layTags();
        this._leave();
        this.actor.remove_all_transitions();
        this.actor.hide();
    }

    // MARK: What is written

    /** The field is in the middle of its own change when it says so, and would put the caret elsewhere right after. */
    _changed() {
        if (this.isWriting) return;
        this._later ||= global.compositor.get_laters().add(Meta.LaterType.BEFORE_REDRAW, () => {
            this._later = 0;
            this._settle();
            return GLib.SOURCE_REMOVE;
        });
    }

    /** With what was typed before this key too. */
    _catchUp() {
        if (!this._later) return;
        global.compositor.get_laters().remove(this._later);
        this._later = 0;
        this._settle();
    }

    _settle() {
        const seen = this._field.text, hasSelection = this._field.selection_bound !== this._field.cursor_position;
        let caret = units(seen, this._field.cursor_position);
        if (seen !== this._text) {
            const left = follow(this._text, seen, caret, this._tags), stay = new Set(left.tags.map(({actor}) => actor));
            for (const {actor} of this._tags) if (!stay.has(actor)) actor.destroy();
            [this._tags, this._text] = [left.tags, left.text];
            if (left.cuts.length) {
                caret = this._caret = left.caret;
                this._write(() => {
                    for (const [from, to] of left.cuts.reverse()) this._field.delete_text(letters(seen, from), letters(seen, to));
                    this._field.set_cursor_position(letters(left.text, caret));
                });
            }
        }
        const free = outside(caret, this._caret, this._tags);
        if (free !== caret) this._write(() => {
            const at = letters(this._text, free);
            if (hasSelection) this._field.set_selection(at, this._field.selection_bound);
            else this._field.set_cursor_position(at);
        });
        this._caret = free;
        this._layTags();
        if (!hasSelection) this._look();
    }

    /** Of this one, and of nobody who writes in the place of the person. */
    _write(work) {
        this.isWriting = true;
        try { work(); } finally { this.isWriting = false; }
    }

    /** @returns {{text: string, apps?: {id: string, name: string}[]}} for the program */
    get written() {
        this._catchUp();
        const {text} = marked(this._text, 0, this._tags);
        return this._tags.length ? {text, apps: this._tags.map(({id, name}) => ({id, name}))} : {text};
    }

    // MARK: The list

    _look() {
        if (!this._text.slice(0, this._caret).includes('@')) return this._leave();
        const {text, caret} = marked(this._text, this._caret, this._tags), asked = `${caret} ${text}`;
        if (asked === this._asked) return;
        this._asked = asked;
        this._waits = true;
        this._does.ask({turn: ++this._turn, text, caret});
    }

    _leave() {
        this._turn++;
        this._asked = this._dismissed = null;
        this._waits = false;
        this._close();
    }

    /** What the program found for what was written at `turn`. `at` and `size`: the `@` and what follows it. Without them there is none. */
    offer({turn, at, size, apps}) {
        if (turn !== this._turn || !this._waits) return;
        this._waits = false;
        if (at === undefined || at === this._dismissed) {
            if (at === undefined) this._dismissed = null;
            this._close();
        } else {
            this._dismissed = null;
            const from = inField(at, this._tags), query = this._text.slice(from, from + size);
            if (!this.isOpen || query !== this._found.query || this._selected >= apps.length) this._selected = 0;
            this._show({at, from, size, query, apps});
        }
        const held = this._held;
        this._stopWaiting();
        if (held) this._enterOrTab(held === 'enter');
    }

    _show(found) {
        const isNew = !this.isOpen;
        this._found = found;
        this.isOpen = true;
        this._lay();
        this._does.moved();
        if (!isNew) return;
        this.actor.remove_all_transitions();
        this.actor.set({visible: true, opacity: 0, translation_y: -6, scale_x: 0.985, scale_y: 0.985});
        // Only on the screen do its words have their letters, and so their size.
        this._lay();
        this.actor.ease({opacity: 255, translation_y: 0, scale_x: 1, scale_y: 1, duration: APPEARS_MS, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
    }

    _close() {
        this._found = null;
        if (!this.isOpen) return;
        this.isOpen = false;
        this._does.moved();
        this.actor.ease({opacity: 0, duration: APPEARS_MS, mode: Clutter.AnimationMode.EASE_OUT_QUAD, onComplete: () => this.actor.hide()});
    }

    _lay() {
        if (!this._found || !this._colours) return;
        const {apps} = this._found, middle = label => (ROW.height - label.get_preferred_height(-1)[1]) / 2;
        this._head.x = this._at.x + this._at.get_preferred_width(-1)[1] + 6;
        this._none.visible = this._lens.visible = !apps.length;
        this._none.y = HEAD + ROW.gap + middle(this._none);
        this._band.visible = this._enter.visible = apps.length > 0;
        this._rows.forEach(({button, icon, label}, i) => {
            button.visible = i < apps.length;
            if (!button.visible) return;
            const {id, name} = apps[i];
            if (button.accessible_name !== name || !icon.child) icon.child = this._icon(id, ROW.icon);
            button.accessible_name = label.text = name;
            label.width = ROW.width - label.x - ROW.padding - 20;
        });
        this.actor.height = this.height;
        this._mark();
    }

    _select(i) {
        if (i === this._selected || !this.isOpen) return;
        this._selected = i;
        this._mark();
    }

    _mark() {
        this._rows.forEach(({button, label}, i) => {
            const isSelected = i === this._selected;
            label.style = `font-size: 14px; font-weight: ${isSelected ? 600 : 500}; color: ${css(this._colours.text)};`;
            label.y = (ROW.height - label.get_preferred_height(-1)[1]) / 2;
            button[isSelected ? 'add_accessible_state' : 'remove_accessible_state'](SELECTED);
        });
        this._band.y = HEAD + ROW.gap + this._selected * (ROW.height + ROW.gap);
        this._enter.set_position(EDGE + ROW.width - ROW.padding - 12, this._band.y + (ROW.height - 12) / 2);
    }

    /** The one of the desktop, which knows the person's own icons. */
    _icon(id, side) {
        return Shell.AppSystem.get_default().lookup_app(`${id}.desktop`)?.create_icon_texture(side)
            ?? new St.Icon({icon_name: 'application-x-executable', icon_size: side});
    }

    // MARK: Keys

    /** True when a key was for the list. */
    takes(event) {
        const key = event.get_key_symbol(), isEnter = ENTER.includes(key);
        this._catchUp();
        if (event.get_state() & Clutter.ModifierType.CONTROL_MASK) return this._copy(key);
        if (isEnter || key === Clutter.KEY_Tab) {
            if (!this._waits) return this.isOpen && this._enterOrTab(isEnter);
            // Typed faster than the list came: it may still be for it.
            this._stopWaiting();
            this._held = isEnter ? 'enter' : 'tab';
            this._patience = GLib.timeout_add(GLib.PRIORITY_DEFAULT, PATIENCE_MS, () => {
                this._patience = 0;
                this._leave();
                this._held = null;
                if (isEnter) this._does.send();
                return GLib.SOURCE_REMOVE;
            });
            return true;
        }
        if (!this.isOpen) return false;
        if (key === Clutter.KEY_Escape) {
            this._dismiss();
            return true;
        }
        const count = this._found.apps.length;
        if (!MOVES.has(key)) return false;
        if (count) this._select((this._selected + MOVES.get(key) + count) % count);
        return true;
    }

    _enterOrTab(isEnter) {
        if (!this.isOpen) {
            if (isEnter) this._does.send();
        } else if (this._found.apps.length) this._take(this._selected);
        else if (isEnter) this._dismiss();
        return true;
    }

    _stopWaiting() {
        if (this._patience) GLib.source_remove(this._patience);
        this._patience = 0;
        this._held = null;
    }

    /** It stays closed while what follows this `@` is typed. */
    _dismiss() {
        this._dismissed = this._found.at;
        this._close();
    }

    /** With a tag in it, what is copied is read by the person and not by this. */
    _copy(key) {
        const isCut = [Clutter.KEY_x, Clutter.KEY_X].includes(key);
        if (!isCut && ![Clutter.KEY_c, Clutter.KEY_C].includes(key)) return false;
        const [from, to] = [this._field.cursor_position, this._field.selection_bound].map(at => units(this._text, at)).sort((a, b) => a - b);
        if (!this._tags.some(({at}) => at >= from && at < to)) return false;
        St.Clipboard.get_default().set_text(St.ClipboardType.CLIPBOARD, spoken(this._text, from, to, this._tags));
        if (isCut) this._field.delete_selection();
        return true;
    }

    // MARK: Tags

    _take(i) {
        const {from, size, apps} = this._found, {id, name} = apps[i], tag = {id, name, at: from, ...this._drawTag(id, name)};
        const text = this._text, moved = tag.size - size;
        this._write(() => {
            this._field.delete_text(letters(text, from), letters(text, from + size));
            this._field.insert_text(tag.room, letters(text, from));
            this._field.set_cursor_position(letters(text, from) + tag.size);
        });
        this._text = this._field.text;
        this._caret = from + tag.size;
        this._tags = [...this._tags.map(other => other.at < from ? other : {...other, at: other.at + moved}), tag].sort((a, b) => a.at - b.at);
        this._layTags();
        this._leave();
        this._does.tagged(name);
    }

    _drawTag(id, name) {
        const actor = new St.Widget({layout_manager: fixed(), height: TAG.height, accessible_name: name});
        const icon = this._icon(id, TAG.icon), label = new St.Label({text: name});
        icon.set_position(TAG.before, (TAG.height - TAG.icon) / 2);
        label.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        actor.add_child(icon);
        actor.add_child(label);
        this._over.add_child(actor);
        const tag = {actor, label};
        this._paintTag(tag);
        const words = Math.min(TAG.words, Math.ceil(label.get_preferred_width(-1)[1]));
        label.set({x: TAG.before + TAG.icon + TAG.gap, width: words, y: (TAG.height - label.get_preferred_height(-1)[1]) / 2});
        const blank = this._blank(), count = Math.ceil((label.x + words + TAG.after) / blank);
        actor.width = count * blank;
        return {...tag, room: room(count), size: count + 2};
    }

    /** How wide one blank of the room is. */
    _blank() {
        return typeset(this._entry, '\u00a0'.repeat(100), 16, Pango.Weight.NORMAL).size[0] / 100;
    }

    _paintTag({actor, label}) {
        const {fill, border} = this._colours.tag;
        actor.style = `border-radius: ${TAG.height / 2}px; background-color: ${css(fill)}; border: 1px solid ${css(border)};`;
        label.style = `font-size: 13.5px; font-weight: 600; color: ${css(this._colours.text)};`;
    }

    /** Lines as tall as the tags, or those of two would touch. The desktop takes it away whenever it dresses the field again. */
    _space() {
        const now = this._field.get_attributes(), isSpaced = now?.to_string().includes('line-height') ?? false;
        if (isSpaced === this._tags.length > 0) return;
        let next = this._plain;
        if (!isSpaced) {
            this._plain = now;
            next = now?.copy() ?? new Pango.AttrList();
            next.insert(Pango.attr_line_height_new(1.2));
        }
        this._write(() => this._field.set_attributes(next));
    }

    _layTags() {
        this._space();
        this._over.queue_relayout();
    }
}
