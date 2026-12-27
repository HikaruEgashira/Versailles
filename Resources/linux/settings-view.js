// The Settings window. The program says what each page has, in the lines of `SettingsPage.swift`, and hears what the person
// changes; nothing is decided here. It is a program of its own, there only while the window is open.
import Adw from 'gi://Adw?version=1';
import Gdk from 'gi://Gdk?version=4.0';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import Pango from 'gi://Pango';
import {scene} from './settings-scenes.js';
import {dial, grip, guideGlass, keycaps, mark, minus, padlock, ribbonArt, themePreview, tick, wave} from './settings-art.js';
import {Rows} from './settings-rows.js';

// `height` is what is under the title bar, the whole window on the Mac. The guide has no title bar and uses all of it.
const SHELL = {width: 864, height: 554, titleBar: 46, wide: 805, side: 24, inset: 8, groupGap: 18, pageTurn: 450};
/** How far apart the cards of a page are. The others: 10. */
const ROW_GAPS = {actions: 8, confirmations: 8, privacy: 8, setup3: 9};
/** The sign of each choice of the page Ações. */
const CHOICE_SIGNS = {fastTyping: 'typing', paste: 'paste', foreground: 'foreground', background: 'background'};
const THEMES = {both: 'system'};

const APP_ICON = 'dev.versailles.Versailles';
const TONES = {ok: 'dim-label', bad: 'error', key: 'key', accent: 'accent', plain: 'dim-label', small: 'caption', current: 'now'};
/** The signs that have another name in the lines of the program. */
const MARKS = {voice: 'bars', microphone: 'voice'};
const sign = (name, side, ...how) => mark(MARKS[name] ?? name, side, ...how);
/** What a button without words draws: `SettingsLine.Icon` has the characters of the icon font of Windows. */
const DRAWINGS = {
    '\uE74A': 'go-up-symbolic', '\uE74B': 'go-down-symbolic', '\uE70F': 'document-edit-symbolic', '\uE74D': 'user-trash-symbolic', 
};
/** The one that takes away the field beside it: a circle with a minus, which no icon of the system is. */
const MINUS = '\uE738';
/** The groups of the voice page that are one long card on the Mac, by their sign, and the controls that belong there. */
const LONG_CARDS = {words: /^words/, voice: /^(wake|followUp)\./};
/** The buttons of the editor of a provider that say by themselves what they do: the words beside them are for a screen reader. */
const SAYS_ALL = /^provider\.(keyPage:|geminiWrite|edit\.(otherUse|paidTest|test|testClaude|save)$)/;
const isEditor = ({rows}) => rows.some(({controls = []}) => controls.some(({fields}) => fields[0] === 'provider.edit.enabled'));
/** These are not named by the program, and their first field is something else. */
const UNNAMED = new Set(['status', 'progress', 'level']);
const NARROWEST = 320;
/** These take the whole width, under the words of their row. */
const WIDE = new Set(['paragraph', 'preview', 'search', 'scene']);
const pt = (GLib.get_language_names()[0] ?? '').startsWith('pt');

const output = new GioUnix.OutputStream({fd: 1, close_fd: false});
/** `id`, a tab and the value, as the program expects them, in one line of JSON. */
const say = (id, value = '') => output.write_all(new TextEncoder().encode(`${JSON.stringify(`${id}\t${value}`)}\n`), null);

/** The pages of a description: each with groups, each group with rows, each row with its controls. In the setup there is one page, the
 *  step, with its story over it and a footer. */
function read(description) {
    const window = {title: '', at: '', pages: [], setup: null, footer: [], typed: new Set(), keys: new Map()};
    let page, group, row, last, side;
    const newGroup = (title = '', detail = '', drawing = '') => side.push(group = {title, detail, mark: drawing, rows: [], extra: []});
    for (const line of description.split('\n')) {
        const [kind, ...fields] = line.split('\t');
        switch (kind) {
        case 'window': [window.title, window.at = ''] = fields; break;
        case 'setup': {
            const [step, of, label, width, title, body, detail] = fields;
            window.setup = {step: Number(step), of: Number(of), label, width: Number(width), title, body, detail};
            window.pages.push(page = {id: `setup${step}`, title: window.title, detail: '', groups: [], left: [], story: window.setup});
            side = page.groups;
            group = row = null;
            break;
        }
        case 'request': [window.setup.request] = fields; break;
        case 'footer_button': case 'footer_status': case 'footer_hint':
            // Settings says it after each page, and it is the same in all of them.
            if (window.setup || page === window.pages[0]) window.footer.push({kind, fields});
            break;
        case 'page':
            window.pages.push(page = {id: fields[0], title: fields[1], detail: fields[2] ?? '', groups: []});
            side = page.groups;
            group = row = null;
            break;
        case 'group': newGroup(...fields); row = null; break;
        case 'column':
            side = fields[0] === 'left' && page.left || page.groups;
            group = row = null;
            break;
        case 'row':
            if (!group) newGroup();
            group.rows.push(row = {kind, title: fields[0], detail: fields[1] ?? '', mark: fields[2] ?? '', surface: fields[3] ?? '', controls: []});
            break;
        case 'option':
            if (!group) newGroup();
            group.rows.push({kind, id: fields[0], value: fields[1], on: fields[2] === '1', title: fields[3], detail: fields[4], badge: fields[5], sample: fields[6], word: fields[7],
                mark: fields[8] ?? '', surface: fields[9] ?? '', aside: fields[10] ?? '', controls: []});
            row = null;
            break;
        case 'note':
            if (!group) newGroup();
            // It is about what is right over it.
            group.rows.push({kind, fields});
            row = null;
            break;
        case 'item': last.items.push({value: fields[0], title: fields[1]}); break;
        case '': break;
        default: {
            if (!group) newGroup();
            const control = last = {kind, fields, items: []};
            if (kind === 'secret') {
                // The field of every provider has one name. What is written around it says whose key it takes.
                fields[3] = [page.id, group.title, row?.title, row?.detail].join('\n');
                window.keys.set(fields[0], fields[3]);
                if (fields[1] === '1') window.typed.add(fields[0]);
            }
            if (WIDE.has(kind)) group.rows.push(control);
            else if (row) row.controls.push(control);
            // Without a row of its own it goes beside the title of the group, or alone, where it comes.
            else if (group.rows.some(one => one.kind !== 'note')) group.rows.push({kind: 'alone', control});
            else group.extra.push(control);
        }
        }
    }
    return window;
}

const CONTROLS = {
    switch([id, on, off]) {
        const control = new Gtk.Switch({active: on === '1', valign: Gtk.Align.CENTER, sensitive: off !== 'off'});
        control.connect('notify::active', ({active}) => say(id, active ? '1' : '0'));
        return control;
    },

    list([id, value, width], items) {
        const control = Gtk.DropDown.new_from_strings(items.map(i => i.title));
        control.set({valign: Gtk.Align.CENTER, width_request: Math.min(220, Number(width)), enable_search: false});
        control.selected = Math.max(0, items.findIndex(i => i.value === value));
        control.get_first_child().focus_on_click = false;
        control.connect('notify::selected', ({selected}) => say(id, items[selected]?.value ?? ''));
        return control;
    },

    text([id, value, width, hint, , off]) {
        const control = new Gtk.Entry({text: value, placeholder_text: hint, valign: Gtk.Align.CENTER, width_request: Math.min(220, Number(width)), sensitive: off !== 'off'});
        sendWhenDone(control, id, value);
        return control;
    },

    secret([id, typed, hint, place]) {
        const isTyped = typed === '1', own = secrets.get(id);
        const text = own?.place === place && (isTyped || unheard.has(id)) ? own.text : '';
        // What was typed is not said back to this window: it stays in the field, and nowhere else. One that went with its field is not lost.
        const kept = pt ? 'Chave digitada, falta salvar' : 'Key typed, not saved yet';
        const control = new Gtk.PasswordEntry({text, placeholder_text: isTyped && !text ? kept : hint, valign: Gtk.Align.CENTER, width_request: 220});
        control.connect('changed', one => secrets.set(id, {text: one.text, place}));
        sendWhenDone(control, id, control.text);
        return control;
    },

    button([id, title, look, off, drawing]) {
        const control = new Gtk.Button({valign: Gtk.Align.CENTER, sensitive: off !== 'off', css_classes: ['command']});
        if (look === 'icon' || look === 'chip') {
            if (look === 'chip' || DRAWINGS[drawing]) {
                control.icon_name = look === 'chip' ? 'window-close-symbolic' : DRAWINGS[drawing];
                control.add_css_class('small');
            } else if (drawing === MINUS) {
                control.child = minus();
                control.add_css_class('small');
                control.add_css_class('take-out');
            } else {
                control.child = mark('plus', 22);
                control.add_css_class('add');
            }
            control.tooltip_text = title;
            control.update_property([Gtk.AccessibleProperty.LABEL], [title]);
        } else {
            control.label = title;
        }
        if (look === 'main') control.add_css_class('suggested-action');
        if (look === 'link' || look === 'quiet') control.add_css_class('link');
        if (id === 'voice.credit' || look === 'quiet') control.add_css_class('underlined');
        if (id === 'provider.back') {
            const inside = new Gtk.Box({spacing: 8, halign: Gtk.Align.CENTER});
            inside.append(mark('left', 20, 1.4, true));
            inside.append(new Gtk.Label({label: title}));
            draws(control, title, inside);
        }
        if (look === 'add') draws(control, title, new Adw.ButtonContent({icon_name: 'list-add-symbolic', label: title}));
        control.connect('clicked', () => {
            // The field being typed in is said before the button that saves it.
            finishTyping();
            say(id);
        });
        return control;
    },

    /** Choices side by side, in one capsule: `SetupTabs` on the Mac. */
    tabs([id, value, ...choices]) {
        const all = new Gtk.Box({spacing: 1, valign: Gtk.Align.CENTER, halign: Gtk.Align.START, accessible_role: Gtk.AccessibleRole.RADIO_GROUP, css_classes: ['tabs']});
        for (let i = 0; i + 1 < choices.length; i += 2) {
            const [own, title] = [choices[i], choices[i + 1]];
            const button = new Gtk.ToggleButton({label: title, group: all.get_first_child(), active: own === value, focus_on_click: false, accessible_role: Gtk.AccessibleRole.RADIO});
            const tell = one => one.update_state([Gtk.AccessibleState.CHECKED], [Number(one.active)]);
            tell(button);
            button.connect('toggled', one => {
                tell(one);
                if (one.active) {
                    one.get_parent().versaillesKeyboard = one;
                    say(id, own);
                }
            });
            if (button.active || !i) all.versaillesKeyboard = button;
            all.append(button);
        }
        return all;
    },

    /** What a row is dragged by. The arrows move it too. */
    handle([id, up, down]) {
        const control = new Adw.Bin({child: grip(), focusable: true, valign: Gtk.Align.CENTER, accessible_role: Gtk.AccessibleRole.BUTTON, css_classes: ['handle']});
        control.set_cursor_from_name('grab');
        control.versaillesMove = places => say(id, String(places));
        const keys = new Gtk.EventControllerKey();
        keys.connect('key-pressed', ({widget}, key) => {
            const places = {[Gdk.KEY_Up]: -1, [Gdk.KEY_KP_Up]: -1, [Gdk.KEY_Down]: 1, [Gdk.KEY_KP_Down]: 1}[key];
            if (places) widget.versaillesMove(places);
            return !!places;
        });
        control.add_controller(keys);
        control.versaillesSays = `${up}: ↑. ${down}: ↓.`;
        return control;
    },

    ring([done, of, label]) {
        const control = dial(Number(done), Number(of));
        control.accessible_role = Gtk.AccessibleRole.IMG;
        control.update_property([Gtk.AccessibleProperty.LABEL], [label]);
        control.halign = Gtk.Align.START;
        return control;
    },

    recorder([id, title, recording]) {
        const words = new Gtk.Label({label: title}), inside = new Gtk.Box({spacing: 16, margin_start: 4});
        inside.append(mark('keyboard', 23, 1.1));
        inside.append(words);
        const control = new Gtk.ToggleButton({child: inside, css_classes: ['recorder']});
        control.update_property([Gtk.AccessibleProperty.LABEL], [title]);
        const keys = new Gtk.EventControllerKey({propagation_phase: Gtk.PropagationPhase.CAPTURE});
        control.connect('toggled', button => {
            words.label = button.active ? recording : title;
            button.update_property([Gtk.AccessibleProperty.LABEL], [words.label]);
            // The keys the system already uses do what they do and do not come here: holding them back takes a question of GNOME.
            if (button.active) button.grab_focus();
        });
        keys.connect('key-pressed', ({widget: button}, key, code, state) => {
            if (!button.active) return false;
            const held = [[Gdk.ModifierType.ALT_MASK, 1], [Gdk.ModifierType.CONTROL_MASK, 2], [Gdk.ModifierType.SHIFT_MASK, 4], [Gdk.ModifierType.SUPER_MASK, 8]]
                .reduce((sum, [mask, value]) => state & mask ? sum + value : sum, 0);
            if (key === Gdk.KEY_Escape && !held) {
                button.active = false;
                return true;
            }
            if (/^(Shift|Control|Alt|Super|Meta|Hyper|ISO_|Caps|Num)/.test(Gdk.keyval_name(key) ?? '')) return true;
            button.active = false;
            // The key without Shift: Shift+1 is not "!".
            const [, plain] = Gdk.Display.get_default().translate_key(code, 0, 0);
            say(id, `${held},${Gdk.keyval_to_lower(plain || key)}`);
            return true;
        });
        control.add_controller(keys);
        return control;
    },

    status([tone, text]) {
        // Two words by themselves are never cut in two lines, and more of them only where there is no room.
        const words = new Gtk.Label({label: text, wrap: text.length > 24, valign: Gtk.Align.CENTER, xalign: 1, max_width_chars: 36,
            // It is said again when it changes.
            accessible_role: tone === 'small' ? Gtk.AccessibleRole.STATUS : Gtk.AccessibleRole.LABEL,
            natural_wrap_mode: Gtk.NaturalWrapMode.NONE, css_classes: [TONES[tone] ?? 'dim-label', 'status']});
        if (tone !== 'key') return words;
        const control = new Gtk.Box({spacing: 6, valign: Gtk.Align.CENTER});
        control.append(mark('key', 19));
        control.append(words);
        return control;
    },

    progress([percent]) {
        return new Gtk.ProgressBar({fraction: Number(percent) / 100, valign: Gtk.Align.CENTER, width_request: 140});
    },

    level() {
        return new Gtk.LevelBar({max_value: 100, valign: Gtk.Align.CENTER, width_request: 160, css_classes: ['versailles-level']});
    },

    /** Text of many lines, which come here as one. */
    paragraph([id, value, lines, hint]) {
        const text = new Gtk.TextView({wrap_mode: Gtk.WrapMode.WORD_CHAR, accepts_tab: false, left_margin: 10, right_margin: 10, top_margin: 8, bottom_margin: 8});
        text.buffer.text = inLines(value);
        const words = new Gtk.Label({label: hint, xalign: 0, yalign: 0, wrap: true, can_target: false, margin_start: 11, margin_top: 9, css_classes: ['dim-label']});
        const showHint = buffer => { words.visible = !!hint && !buffer.text; };
        text.buffer.connect('changed', showHint);
        showHint(text.buffer);
        sendWhenDone(text, id, text.buffer.text, text.buffer);
        const all = new Gtk.Overlay({child: new Gtk.ScrolledWindow({child: text, min_content_height: Number(lines) * 22 + 16, css_classes: ['card']})});
        all.add_overlay(words);
        all.versaillesKeyboard = text;
        return all;
    },

    preview([value, lines]) {
        const text = new Gtk.TextView({
            editable: false, cursor_visible: false, monospace: true, wrap_mode: Gtk.WrapMode.WORD_CHAR, accepts_tab: false,
            left_margin: 10, right_margin: 10, top_margin: 8, bottom_margin: 8,
        });
        text.buffer.text = inLines(value);
        return new Gtk.ScrolledWindow({child: text, min_content_height: Number(lines) * 20 + 16, css_classes: ['card']});
    },

    /** The window finds by itself. What comes back is the choice, or that Esc gave it up. */
    search([id, value, hint, of, none, rows], items) {
        const field = new Gtk.SearchEntry({placeholder_text: hint, text: searches.get(id) ?? '', search_delay: 0});
        const count = new Gtk.Label({xalign: 0, css_classes: ['dim-label', 'caption']});
        const list = new Gtk.ListBox({selection_mode: Gtk.SelectionMode.SINGLE, css_classes: ['boxed-list']});
        for (const item of items) {
            const row = new Adw.ActionRow({title: item.title, use_markup: false, activatable: true});
            row.versaillesItem = {...item, plain: plain(`${item.title} ${item.value}`)};
            if (item.value === value) row.add_suffix(new Gtk.Image({icon_name: 'object-select-symbolic'}));
            list.append(row);
        }
        let first = null;
        const wanted = filterOf(list);
        const find = ({text}) => {
            wanted.words = plain(text).split(/\s+/).filter(Boolean);
            searches.set(id, text);
            list.invalidate_filter();
            const found = items.map((_i, place) => list.get_row_at_index(place)).filter(row => wanted.has(row));
            first = found[0] ?? null;
            count.label = found.length ? `${found.length} ${of} ${items.length}` : none;
        };
        const choose = row => {
            if (!row) return;
            searches.delete(id);
            say(id, row.versaillesItem.value);
        };
        field.connect('search-changed', find);
        field.connect('activate', () => choose(first));
        field.connect('stop-search', () => {
            searches.delete(id);
            say(`${id}.close`);
        });
        list.connect('row-activated', (_l, row) => choose(row));
        find(field);
        const all = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 8});
        all.append(field);
        all.append(count);
        all.append(new Gtk.ScrolledWindow({child: list, hscrollbar_policy: Gtk.PolicyType.NEVER, min_content_height: Math.min(Number(rows), items.length) * 51}));
        all.versaillesKeyboard = field;
        return all;
    },

    scene,

    keys(names) {
        const control = new Gtk.Box({spacing: 4, valign: Gtk.Align.CENTER});
        for (const name of names) {
            const key = new Gtk.Label({label: name});
            key.add_css_class('versailles-key');
            control.append(key);
        }
        return control;
    },
};

const inLines = text => text.replaceAll('\u001F', '\n');
/** As people search: without accents, and without minding the capitals. */
const plain = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

/** What a list shows. By itself, because the list keeps the function: written among the others, it would keep the list. */
function filterOf(list) {
    const wanted = {words: [], has: row => wanted.words.every(word => row.versaillesItem.plain.includes(word))};
    list.set_filter_func(row => wanted.has(row));
    return wanted;
}

/** By themselves for the same reason. A click on the words of a switch, and a field that has something to add. */
const pressBefore = ({widget}) => {
    const one = widget.get_prev_sibling();
    if (one.sensitive) one.activate();
};
const allowNext = field => field.get_next_sibling()?.set_sensitive(!!field.text.trim());

const secrets = new Map(), searches = new Map();
/** The keys just said. A page made before the program heard one still says that nothing was typed. */
const unheard = new Set();
let typing = null;

/** Puts a drawing where the words of `button` were. The toolkit goes on taking its name from the words that left, and a screen reader would say none. */
function draws(button, title, child) {
    button.child = child;
    button.reset_relation(Gtk.AccessibleRelation.LABELLED_BY);
    button.update_property([Gtk.AccessibleProperty.LABEL], [title]);
}

function finishTyping() {
    const done = typing;
    typing = null;
    done?.send();
}

/** A field is said once, when the person leaves it. `words`: where its text is. */
function sendWhenDone(control, id, first, words = control) {
    const field = {said: first};
    words.connect('changed', one => {
        if (typing?.field !== field) finishTyping();
        typing = {field, send() {
            if (one.text === field.said) return;
            field.said = one.text;
            say(id, field.said);
            if (secrets.has(id)) unheard[field.said ? 'add' : 'delete'](id);
        }};
    });
    // Enter begins another line in a text of many.
    if (words === control) control.connect('activate', finishTyping);
    const focus = new Gtk.EventControllerFocus();
    focus.connect('leave', () => { if (typing?.field === field) finishTyping(); });
    control.add_controller(focus);
    // It was emptied by this window: there is nothing to say of that.
    control.versaillesForgets = () => {
        field.said = '';
        if (typing?.field === field) typing = null;
    };
}

/** A field of a list, with the button `adder` beside it: a comma ends a word as Enter does, and Backspace with nothing written takes the last one. */
function takesMany(field, adder) {
    // All that is there goes, as on the Mac: many words may be pasted at once. It is emptied here, for the next word may be on its way.
    field.connect('changed', one => {
        if (!one.text.includes(',')) return;
        finishTyping();
        one.text = '';
        one.versaillesForgets();
    });
    let isHeld = false;
    const keys = new Gtk.EventControllerKey({propagation_phase: Gtk.PropagationPhase.CAPTURE});
    keys.connect('key-pressed', ({widget: one}, key) => {
        if (key !== Gdk.KEY_BackSpace) return false;
        // Only a new press: held to erase what is written, it must not go on into the list.
        const isNew = !isHeld;
        isHeld = true;
        if (one.text || !isNew) return false;
        say(adder, 'newest');
        return true;
    });
    keys.connect('key-released', (_keys, key) => { if (key === Gdk.KEY_BackSpace) isHeld = false; });
    field.add_controller(keys);
}

export class Settings {
    constructor(app) {
        this.stack = new Gtk.Stack({transition_duration: SHELL.pageTurn});
        // The room around the names of the pages is inside of what scrolls: around it, a narrow window would leave it less than nothing.
        this.tabs = new Gtk.Box({spacing: 1, halign: Gtk.Align.CENTER, accessible_role: Gtk.AccessibleRole.TAB_LIST, css_classes: ['tabs'],
            margin_top: 20, margin_bottom: 20, margin_start: 20, margin_end: 20});
        this.strip = new Gtk.ScrolledWindow({
            child: this.tabs, vscrollbar_policy: Gtk.PolicyType.NEVER, hscrollbar_policy: Gtk.PolicyType.AUTOMATIC,
        });
        this.strip.get_child().scroll_to_focus = true;
        this.tabs.connect('map', () => {
            const current = this.buttons.get(this.stack.visible_child_name);
            if (current) this.strip.get_child().scroll_to(current, null);
        });
        this.bar = new Gtk.Box({css_classes: ['footer', 'closing']});
        this.main = new Adw.ToolbarView({content: this.stack});
        this.titleBar = new Adw.HeaderBar();
        this.main.add_top_bar(this.titleBar);
        this.main.add_top_bar(this.strip);
        this.main.add_bottom_bar(this.bar);
        this.steps = new Gtk.Stack({transition_duration: SHELL.pageTurn, hhomogeneous: false, vhomogeneous: false});
        this.footer = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 9, css_classes: ['footer']});
        this.setup = new Adw.ToolbarView({content: this.steps});
        this.setup.add_top_bar(this.guideHeader());
        this.setup.add_bottom_bar(this.footer);
        this.guide = guideGlass(this.setup);
        this.heights = {main: SHELL.height + SHELL.titleBar, setup: SHELL.height};
        this.window = new Adw.ApplicationWindow({
            application: app, default_width: SHELL.width, default_height: this.heights.main, content: this.main,
            icon_name: APP_ICON,
        });
        this.window.add_css_class('versailles');
        const theme = Adw.StyleManager.get_default(), system = Gtk.Settings.get_default();
        const follow = (source, key, name, enabled) => {
            const update = () => {
                if (enabled()) this.window.add_css_class(name);
                else this.window.remove_css_class(name);
            };
            const signal = source.connect('notify::' + key, update);
            this.window.connect('close-request', () => { source.disconnect(signal); return false; });
            update();
        };
        follow(theme, 'dark', 'night', () => theme.dark);
        follow(theme, 'high-contrast', 'contrast', () => theme.high_contrast);
        follow(system, 'gtk-enable-animations', 'motion', () => system.gtk_enable_animations);
        this.window.connect('notify::is-active', () => { if (this.window.is_active) say('window.activated'); });
        // While the pointer is over it, or the keyboard on one of its buttons, the last step of the setup does not leave by itself.
        const pointer = new Gtk.EventControllerMotion();
        this.isHeld = false;
        const look = () => {
            const held = pointer.contains_pointer || this.window.focus_visible && this.window.focus_widget instanceof Gtk.Button;
            if (held !== this.isHeld) say('held', (this.isHeld = held) ? '1' : '0');
        };
        pointer.connect('notify::contains-pointer', look);
        this.window.add_controller(pointer);
        for (const of of ['focus-visible', 'focus-widget']) this.window.connect(`notify::${of}`, look);
        this.window.connect('close-request', () => {
            finishTyping();
            say('window.closed');
            return false;
        });
        this.drawn = new Map();
        this.controls = new Map();
        this.buttons = new Map();
        this.keycaps = null;
        const narrow = new Adw.Breakpoint({condition: Adw.BreakpointCondition.parse(`max-width: ${SHELL.wide - 1}sp`)});
        const resize = compact => {
            this.compact = compact;
            if (compact) this.setup.add_css_class('compact');
            else this.setup.remove_css_class('compact');
            for (const page of this.drawn.values()) page.layout?.(compact);
            // Folded, a page takes less.
            if (this.window.content === this.main) this.fit();
        };
        narrow.connect('apply', () => resize(true));
        narrow.connect('unapply', () => resize(false));
        this.window.set_size_request(NARROWEST, 300);
        this.window.add_breakpoint(narrow);
    }

    /** The guide has no title bar: its own header moves the window, and closes it. */
    guideHeader() {
        const header = new Gtk.CenterBox({css_classes: ['guide-header']});
        const close = new Gtk.Button({child: mark('close', 18), valign: Gtk.Align.CENTER, tooltip_text: pt ? 'Fechar' : 'Close', css_classes: ['leave']});
        close.update_property([Gtk.AccessibleProperty.LABEL], [pt ? 'Fechar' : 'Close']);
        close.connect('clicked', () => this.window.close());
        const start = new Gtk.Box({spacing: 7});
        start.append(close);
        const ribbon = ribbonArt(32);
        ribbon.margin_start = 5;
        start.append(ribbon);
        start.append(new Gtk.Label({label: 'Versailles', css_classes: ['brand']}));
        this.progress = new Gtk.Box({spacing: 6, valign: Gtk.Align.CENTER, accessible_role: Gtk.AccessibleRole.GROUP});
        header.start_widget = start;
        header.end_widget = this.progress;
        return new Gtk.WindowHandle({child: header});
    }

    /** Settings and the guide are the same window with other clothes. */
    wear(content) {
        if (this.window.content === content) return false;
        const isGuide = content === this.guide, {main, setup} = this.heights;
        this.window.content = content;
        if (isGuide) this.window.add_css_class('guide');
        else this.window.remove_css_class('guide');
        // One that the person made another size stays so.
        if (this.window.default_height === (isGuide ? main : setup)) this.window.default_height = isGuide ? setup : main;
        return true;
    }

    choose(id) {
        const tab = this.buttons.get(id);
        if (!tab) return;
        const before = this.stack.visible_child_name;
        if (before && before !== id) say('window.section', id);
        this.stack.set_visible_child_full(id, this.stack.get_mapped() ? Gtk.StackTransitionType.ROTATE_LEFT_RIGHT : Gtk.StackTransitionType.NONE);
        if (this.tabs.get_mapped()) this.strip.get_child().scroll_to(tab, null);
    }

    show(description, section) {
        const told = read(description);
        // A key stays here only while the program says that there is one typed and not saved. One being typed now it does not know yet, nor
        // one just said, whose field another page may have taken meanwhile.
        if (!typing) for (const id of [...secrets.keys()]) {
            const isHere = [undefined, secrets.get(id).place].includes(told.keys.get(id));
            if (isHere && !told.typed.has(id) && unheard.has(id)) continue;
            unheard.delete(id);
            if (!isHere || !told.typed.has(id)) secrets.delete(id);
        }
        this.window.title = told.title;
        if (told.setup) {
            this.showStep(told);
            return;
        }
        this.wear(this.main);
        const names = told.pages.map(p => p.id + p.title).join();
        if (names !== this.names) {
            this.names = names;
            for (const button of this.buttons.values()) this.tabs.remove(button);
            this.buttons.clear();
            for (const {id, title} of told.pages) {
                const tab = new Gtk.ToggleButton({label: title, group: this.tabs.get_first_child(), accessible_role: Gtk.AccessibleRole.TAB});
                tab.connect('toggled', () => {
                    tab.update_state([Gtk.AccessibleState.SELECTED], [Number(tab.active)]);
                    if (tab.active) this.choose(id);
                });
                this.buttons.set(id, tab);
                this.tabs.append(tab);
            }
        }
        this.drawFooter(this.bar, told.footer);
        for (const page of told.pages) this.draw(page, this.stack);
        this.fit();
        const now = section || this.stack.visible_child_name || told.pages[0]?.id;
        const tab = this.buttons.get(now);
        if (tab) tab.active = true;
        this.goTo(told.at);
    }

    /** One step of the setup takes the whole window. */
    showStep({setup, pages: [page], footer, at}) {
        const isNew = this.wear(this.guide);
        if (this.progressLabel !== setup.label) {
            this.progressLabel = setup.label;
            this.progress.update_property([Gtk.AccessibleProperty.LABEL], [setup.label]);
            while (this.progress.get_first_child()) this.progress.remove(this.progress.get_first_child());
            for (let i = 1; i <= setup.of; i++) {
                const dot = new Gtk.Box({css_classes: ['dot']});
                if (i <= setup.step) dot.add_css_class('reached');
                if (i === setup.step) dot.add_css_class('current');
                this.progress.append(dot);
            }
        }
        this.draw(page, this.steps);
        const before = this.steps.visible_child_name;
        this.steps.set_visible_child_full(page.id, isNew || before === page.id ? Gtk.StackTransitionType.NONE : Gtk.StackTransitionType.ROTATE_LEFT_RIGHT);
        this.drawFooter(this.footer, footer);
        // Its two columns go one under the other when the person makes it narrow.
        this.window.width_request = NARROWEST;
        this.goTo(at);
    }

    /** The window does not get narrower than its widest row, which would be cut: how wide that is depends on the language and on the letters of the desktop. */
    fit() {
        const [least] = this.window.content.measure(Gtk.Orientation.HORIZONTAL, -1);
        this.window.width_request = Math.min(SHELL.width, Math.max(NARROWEST, least));
    }

    drawFooter(place, lines) {
        const text = JSON.stringify(lines);
        if (place.versaillesText === text) return;
        place.versaillesText = text;
        const held = this.held;
        while (place.get_first_child()) place.remove(place.get_first_child());
        // The buttons go to another line before they are cut.
        const bar = new Adw.WrapBox({child_spacing: 14, line_spacing: 8, wrap_policy: Adw.WrapPolicy.NATURAL, hexpand: true}), start = new Gtk.Box({spacing: 5, hexpand: true, valign: Gtk.Align.CENTER});
        bar.append(start);
        for (const {kind, fields} of lines) {
            if (kind === 'footer_button') {
                const [id, title, look, off, side] = fields;
                const button = this.control({kind: 'button', fields: [id, title, look, off]});
                if (id === 'welcome.back') {
                    draws(button, title, mark('left', 21));
                    button.tooltip_text = title;
                    button.add_css_class('back');
                } else if (look === 'main' && !id.endsWith('.close')) {
                    const inside = new Gtk.Box({spacing: 14, halign: Gtk.Align.CENTER});
                    inside.append(new Gtk.Label({label: title}));
                    inside.append(mark('right', 20));
                    draws(button, title, inside);
                    button.add_css_class('next');
                }
                (side === 'left' ? start : bar).append(button);
            } else if (kind === 'footer_status') {
                const status = this.control({kind: 'status', fields});
                status.set({wrap: true, xalign: 0, max_width_chars: -1});
                place.append(status);
            } else {
                const [words, ...keys] = fields;
                start.append(CONTROLS.keys(keys));
                start.append(new Gtk.Label({label: words, wrap: true, margin_start: 2, css_classes: ['detail']}));
            }
        }
        // Laid in less than its buttons take it ends the program (`adw-wrap-layout.c`). In here it always has what they take.
        const room = new Gtk.ScrolledWindow({child: bar, hscrollbar_policy: Gtk.PolicyType.EXTERNAL, vscrollbar_policy: Gtk.PolicyType.NEVER, hexpand: true, overflow: Gtk.Overflow.VISIBLE});
        room.get_child().overflow = Gtk.Overflow.VISIBLE;
        place.append(room);
        if (held && this.controls.get(held.name)?.is_ancestor(place)) this.controls.get(held.name).grab_focus();
    }

    /** What the person just did put this control here, or is about it. */
    goTo(name) {
        const control = name && this.controls.get(name);
        if (control) (control.versaillesKeyboard ?? control).grab_focus();
    }

    showLevel(percent) {
        const bar = this.controls.get('level');
        if (bar?.hear) bar.hear(percent);
        else if (bar) bar.value = percent;
    }

    /** The control that has the keyboard, and what is selected in it. Null for none of a page. */
    get held() {
        let control = this.window.focus_widget;
        while (control && this.controls.get(control.name) !== control) control = control.get_parent();
        return control && {name: control.name, selected: control.get_selection_bounds?.() ?? null};
    }

    /** A page is built again only when it says something else, and stays where the person had it, the keyboard included. */
    draw(page, stack) {
        const text = JSON.stringify(page), last = this.drawn.get(page.id);
        if (last?.text === text) return;
        const lastControls = new Map(this.controls);
        // What is being typed stays, and so does an open list: the program hears of it when the person is done.
        const isBusy = typing || Rows.held || this.window.focus_widget?.get_ancestor(Gtk.Popover);
        if (last && isBusy && stack.visible_child_name === page.id) {
            last.text = '';
            // A row that goes back to its place says nothing, and what came meanwhile is drawn then.
            last.late = Rows.held && {page, stack};
            return;
        }
        const place = last?.widget.vadjustment.value ?? 0, held = this.held;
        const inside = new Gtk.Box({spacing: SHELL.groupGap, orientation: Gtk.Orientation.VERTICAL, css_classes: ['page', `page-${page.id}`],
            margin_top: SHELL.inset, margin_bottom: SHELL.inset, margin_start: SHELL.side, margin_end: SHELL.side});
        const cards = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: SHELL.groupGap, hexpand: true, valign: page.story ? Gtk.Align.CENTER : Gtk.Align.START});
        // What changes place when the window is narrow.
        const folds = [];
        if (page.story) {
            const story = this.story(page), isTest = page.story.step === 6 && !page.left.length;
            // The last test keeps on the right only what is tried. The rest goes under the words, as on the Mac.
            if (isTest) for (const row of page.groups.flatMap((group, i) => i ? group.rows : group.rows.splice(1))) this.underStory(story, row);
            for (const {title, rows, extra} of page.left) {
                if (title) story.append(new Gtk.Label({label: title, wrap: true, xalign: 0, css_classes: ['heading']}));
                for (const row of [...extra.map(control => ({kind: 'alone', control})), ...rows]) this.underStory(story, row);
            }
            // A long list of providers must not push its heading below the first screen.
            const column = new Adw.Clamp({child: story, valign: Gtk.Align.START});
            inside.append(column);
            folds.push(compact => {
                inside.set({orientation: compact ? Gtk.Orientation.VERTICAL : Gtk.Orientation.HORIZONTAL,
                    spacing: compact ? 20 : 28, margin_start: compact ? SHELL.side : 48, margin_end: compact ? SHELL.side : 48,
                    height_request: compact ? -1 : 368});
                const {width} = page.story, most = compact ? SHELL.wide : width;
                column.set({height_request: compact ? -1 : 368, width_request: compact ? -1 : width, hexpand: !!compact, maximum_size: most, tightening_threshold: most});
            });
            if (isTest) page = {...page, groups: page.groups.slice(0, 1)};
        }
        if (page.detail) cards.append(new Gtk.Label({label: page.detail, wrap: true, xalign: 0, css_classes: ['detail']}));
        // Without a title of its own, a button goes on with the group above it.
        const groups = page.groups.reduce((all, group) => {
            const above = all.at(-1);
            if (!above || group.title || group.extra.some(({kind}) => kind !== 'button')) return [...all, group];
            return all.with(-1, {...above, rows: [...above.rows, ...group.extra.map(control => ({kind: 'alone', control})), ...group.rows]});
        }, []);
        for (const group of groups) cards.append(this.group(group, page, folds));
        // The editor of a provider is one more of what is over it, and not another part of the page.
        if (groups.some(isEditor)) cards.spacing = 10;
        this.lastSwitch = null;
        inside.append(cards);
        const layout = compact => folds.forEach(fold => fold(compact));
        layout(!!this.compact);
        const widget = new Gtk.ScrolledWindow({child: inside, hscrollbar_policy: Gtk.PolicyType.NEVER});
        const visible = stack.visible_child_name;
        if (last) {
            stack.remove(last.widget);
            for (const [name, control] of lastControls) if (this.controls.get(name) === control && !control.get_root()) this.controls.delete(name);
        }
        stack.add_named(widget, page.id);
        if (visible && stack.get_child_by_name(visible)) stack.visible_child_name = visible;
        this.drawn.set(page.id, {text, widget, layout});
        const again = held && visible === page.id && this.controls.get(held.name);
        if (again) {
            (again.versaillesKeyboard ?? again).grab_focus();
            if (held.selected) again.select_region?.(held.selected[1], held.selected[2]);
        }
        if (place) GLib.idle_add(GLib.PRIORITY_LOW, () => {
            widget.vadjustment.value = place;
            return GLib.SOURCE_REMOVE;
        });
    }

    /** Nobody holds a row of the page any more. */
    drawLate(id) {
        const late = this.drawn.get(id)?.late;
        if (late) this.draw(late.page, late.stack);
    }

    control({kind, fields, items}) {
        const control = CONTROLS[kind]?.(fields, items) ?? null;
        if (kind === 'switch') this.lastSwitch = control;
        return control && this.known(control, kind === 'level' ? kind : fields[0]);
    }

    story({story: {step, width, title, body, detail, request}, groups}) {
        const story = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 17, valign: Gtk.Align.CENTER, css_classes: ['story']});
        const line = (label, style) => new Gtk.Label({label, wrap: true, wrap_mode: Pango.WrapMode.WORD_CHAR,
            xalign: 0, max_width_chars: 1, css_classes: [style]});
        // A word of one letter does not end a line, as on the Mac.
        const heading = line(title.replace(/ (\p{L}) /gu, ' $1\u00A0'), step === 1 ? 'hero' : width < 260 ? 'short-title' : 'step-title');
        heading.accessible_role = Gtk.AccessibleRole.HEADING;
        story.append(heading);
        const isDone = step === 6 && groups[0]?.rows[0]?.fields?.[2] === '1';
        if (request) {
            // What to say, large.
            const say = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 2, css_classes: ['asked']});
            say.append(line(body, 'hold'));
            say.append(line(request, 'to-say'));
            story.append(say);
        } else {
            story.append(line(body, isDone ? 'it-was-you' : step === 1 ? 'intro' : 'body-copy'));
        }
        // On the Mac it is said once, on the card.
        if (detail && detail !== groups[0]?.rows[0]?.detail) story.append(line(detail, isDone ? 'it-opened' : 'detail'));
        return story;
    }

    /** What the switch right before a note does is said with it by a screen reader. */
    describe({kind, fields}) {
        if (kind === 'note' && fields[1] === 'switch') this.lastSwitch?.update_property([Gtk.AccessibleProperty.DESCRIPTION], [fields[0]]);
    }

    /** A note goes near what it explains. */
    underStory(story, row) {
        this.describe(row);
        const last = story.get_last_child();
        if (row.kind === 'note' && last?.has_css_class('aside'))
            last.append(new Gtk.Label({label: row.fields[0], wrap: true, xalign: 0, max_width_chars: 1, css_classes: ['caption']}));
        else
            story.append(this.aside(row));
    }

    /** One row of the last test under its story, with no card. */
    aside(row) {
        if (row.kind === 'note') return new Gtk.Label({label: row.fields[0], wrap: true, xalign: 0, max_width_chars: 1, css_classes: ['detail']});
        if (row.kind === 'alone' || WIDE.has(row.kind)) {
            const control = this.control(row.control ?? row);
            control.halign = WIDE.has(row.kind) ? Gtk.Align.FILL : Gtk.Align.START;
            return control;
        }
        const {title, detail, controls} = row;
        const box = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 4, css_classes: ['aside']});
        for (const {kind, fields, items} of controls) {
            const control = this.control({kind, fields, items});
            if (!control) continue;
            control.halign = Gtk.Align.START;
            if (kind === 'switch') {
                const line = new Gtk.Box({spacing: 9}), words = new Gtk.Label({label: title, wrap: true, xalign: 0, hexpand: true, max_width_chars: 1, css_classes: ['row-title']});
                line.append(control);
                line.append(words);
                const press = new Gtk.GestureClick();
                press.connect('released', () => { if (control.sensitive) control.activate(); });
                words.add_controller(press);
                box.append(line);
                control.update_property([Gtk.AccessibleProperty.LABEL, Gtk.AccessibleProperty.DESCRIPTION], [title, detail]);
            } else {
                box.append(control);
                control.update_property([Gtk.AccessibleProperty.DESCRIPTION], [[title, detail].join(' ')]);
            }
        }
        const isLink = controls.some(({fields}) => fields[2] === 'link');
        if (detail && !isLink) box.append(new Gtk.Label({label: detail, wrap: true, xalign: 0, max_width_chars: 1, css_classes: ['caption']}));
        return box;
    }

    /** A click leaves the keyboard where it is: what was typed is said by the click itself, and not between the press and the
     *  release, when the page would be built again under the mouse. */
    known(control, name) {
        control.name = name;
        if (control instanceof Gtk.Button || control instanceof Gtk.CheckButton) control.focus_on_click = false;
        this.controls.set(name, control);
        return control;
    }

    group({title, detail, mark: drawing, rows, extra}, page, folds) {
        const gap = ROW_GAPS[page.id] ?? 10;
        const group = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: gap});
        const beside = [], last = [];
        let tabs = null;
        if (isEditor({rows})) {
            // What is said of all of them comes after the card.
            const end = rows.findIndex(row => row.surface === 'bare'), here = end < 0 ? rows : rows.slice(0, end);
            group.append(this.editor(title, extra, here));
            for (const row of rows.slice(here.length)) group.append(this.row(row, page, folds, false).widget);
            return group;
        }
        for (let control of extra) {
            // A button by a title is a button there, never a link. The one that looks again at what is allowed comes last.
            if (control.kind === 'button' && control.fields[2] === 'link') control = {...control, fields: control.fields.with(2, 'plain')};
            if (control.kind === 'button' && page.id === 'permissions') {
                last.push({kind: 'alone', control});
                continue;
            }
            // The keys stand alone, large, and the title is what they are called.
            if (control.kind === 'keys') {
                const keys = this.keycaps = keycaps(control.fields);
                keys.update_property([Gtk.AccessibleProperty.LABEL], [[title, control.fields.join(' + ')].filter(Boolean).join(': ')]);
                group.append(keys);
                title = '';
            } else if (control.kind === 'tabs' || tabs) {
                // They divide the page, and what comes after them is at the other end of their line.
                if (!tabs) tabs = new Gtk.Box({spacing: 8});
                const drawn = this.control(control);
                if (control.kind === 'tabs') drawn.hexpand = true;
                tabs.append(drawn);
            } else {
                beside.push(this.control(control));
            }
        }
        // On the Mac the wave of the voice has no title over it.
        const isVoiceTest = page.story && rows.some(row => row.controls?.some(c => c.kind === 'level'));
        if (title && !isVoiceTest || beside.length) {
            const header = new Gtk.Box({spacing: 8});
            if (drawing) header.append(drawing === 'lock' ? padlock() : sign(drawing, 24, drawing === 'words' ? 1.7 : 1.3, true));
            header.append(new Gtk.Label({label: title, wrap: true, xalign: 0, hexpand: true,
                accessible_role: Gtk.AccessibleRole.HEADING, css_classes: ['heading']}));
            for (const control of beside.filter(Boolean)) header.append(control);
            if (detail) {
                const both = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 3});
                both.append(header);
                both.append(new Gtk.Label({label: detail, wrap: true, xalign: 0, css_classes: ['detail', 'under-title']}));
                group.append(both);
            } else {
                group.append(header);
            }
        }
        if (tabs) group.append(tabs);
        const choices = new Map();
        // Rows with a line under them touch each other.
        let run = null, isFirst = true, talk = null;
        if (LONG_CARDS[drawing]) {
            const end = rows.findIndex(({controls = []}) => controls.some(({kind, fields}) => !UNNAMED.has(kind) && !LONG_CARDS[drawing].test(fields[0])));
            const here = end < 0 ? rows : rows.slice(0, end);
            group.append(this.longCard(here, title, folds));
            rows = rows.slice(here.length);
            isFirst = false;
        }
        // The one that looks again comes after what it looks at, and before what is said of it.
        const said = rows.findLastIndex(row => row.kind !== 'note') + 1;
        for (const row of last.length ? rows.toSpliced(said, 0, ...last) : rows) {
            this.describe(row);
            // What is said on the page itself, and what can be done about it, stay together.
            const isBare = row.surface === 'bare', goesOn = row.kind === 'note' || isBare && row.controls.length && row.controls.every(({kind}) => kind === 'button');
            if (!goesOn) talk = null;
            if (isBare && row.title && !row.detail && !row.mark && !row.controls?.length) {
                run = null;
                isFirst = false;
                talk = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 6});
                talk.append(new Gtk.Label({label: row.title, wrap: true, xalign: 0, css_classes: ['said']}));
                group.append(talk);
                continue;
            }
            if (row.kind === 'note' && talk) {
                talk.append(new Gtk.Label({label: row.fields[0], wrap: true, xalign: 0, css_classes: ['caption']}));
                continue;
            }
            if (row.kind === 'note' || row.kind === 'alone') {
                run = null;
                const line = row.kind === 'alone' ? this.control(row.control)
                    // Right under the title it explains the group, and is larger.
                    : new Gtk.Label({label: row.fields[0], wrap: true, xalign: 0, css_classes: isFirst ? ['detail', 'strong'] : ['caption']});
                if (row.kind === 'alone') line.halign = Gtk.Align.START;
                // Two of them together are read as one.
                else if (group.get_last_child()?.has_css_class('caption')) line.add_css_class('goes-on');
                group.append(line);
                if (row.kind === 'note') isFirst = false;
                continue;
            }
            isFirst = false;
            if (WIDE.has(row.kind)) {
                run = null;
                group.append(this.control(row));
                continue;
            }
            const {widget, isDivided} = row.kind === 'option' ? this.option(row, page, choices) : this.row(row, page, folds, isVoiceTest && row.controls.some(c => c.kind === 'level'));
            if (!isDivided) {
                run = null;
                (talk ?? group).append(widget);
                continue;
            }
            if (!run) group.append(run = this.places(page.id));
            run.append(widget);
        }
        return group;
    }

    /** What can be changed of a provider, in one card: `ProviderEditor` on the Mac. */
    editor(title, extra, rows) {
        const content = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 10}), top = new Gtk.Box({spacing: 8});
        const label = (text, ...styles) => new Gtk.Label({label: text, wrap: true, wrap_mode: Pango.WrapMode.WORD_CHAR, xalign: 0, css_classes: styles});
        for (const control of extra) top.append(this.control({...control, fields: control.fields.with(2, 'plain')}));
        const heading = label(title, 'heading');
        heading.set({accessible_role: Gtk.AccessibleRole.HEADING, hexpand: true});
        top.append(heading);
        content.append(top);
        for (const row of rows) {
            if (row.kind === 'note') {
                content.append(label(row.fields[0], 'caption'));
                continue;
            }
            if (row.kind === 'alone' || WIDE.has(row.kind)) {
                const control = this.control(row.control ?? row);
                if (row.kind === 'alone') control.halign = Gtk.Align.START;
                content.append(control);
                continue;
            }
            const {title: name, detail, controls} = row;
            // An address, or what else the key is for.
            if (!controls.length) {
                if (detail || name) content.append(label(detail || name, 'caption'));
                continue;
            }
            const line = new Adw.WrapBox({child_spacing: 8, line_spacing: 8}), isField = ({kind}) => kind === 'text' || kind === 'secret';
            const field = controls.find(isField), isSaid = controls.every(({kind, fields}) => kind === 'button' && SAYS_ALL.test(fields[0]) || kind === 'status');
            const isOn = controls.some(({fields}) => fields[0] === 'provider.edit.enabled');
            // Whoever saves comes first, and what is said of a test before both.
            for (const one of controls.toSorted((a, b) => (b.fields[2] === 'main') - (a.fields[2] === 'main'))) {
                const control = this.control(one), {kind} = one;
                if (!control) continue;
                if (kind !== 'button' && kind !== 'status') control.update_property([Gtk.AccessibleProperty.LABEL, Gtk.AccessibleProperty.DESCRIPTION], [name, detail]);
                else if (kind === 'button' && detail) control.update_property([Gtk.AccessibleProperty.DESCRIPTION], [detail]);
                if (kind === 'switch') {
                    const words = new Gtk.Label({label: name});
                    const press = new Gtk.GestureClick();
                    press.connect('released', pressBefore);
                    words.add_controller(press);
                    words.margin_start = 2;
                    top.append(control);
                    top.append(words);
                } else if (kind === 'status' && (isOn || isSaid)) {
                    control.halign = Gtk.Align.START;
                    if (control instanceof Gtk.Label) control.set({xalign: 0, max_width_chars: -1});
                    else control.height_request = 25;
                    content.append(control);
                } else {
                    line.append(control);
                }
            }
            if (isOn) continue;
            if (field) {
                // The field takes what the button beside it leaves.
                const both = new Gtk.Box({spacing: 8});
                for (let one = line.get_first_child(); one; one = line.get_first_child()) {
                    line.remove(one);
                    one.hexpand = !(one instanceof Gtk.Button);
                    both.append(one);
                }
                content.append(both);
                if (field.kind === 'secret' && detail) content.append(label(detail, 'caption'));
                continue;
            }
            if (!isSaid) line.prepend(this.words({title: name, detail}));
            // Beside the buttons, what the test does.
            else if (!name && detail) line.append(label(detail, 'caption', 'beside'));
            if (line.get_first_child()) content.append(line);
        }
        return this.card(content, ['surface', 'editor'], {}).widget;
    }

    /** One card for all the rows, with a line between its parts. */
    longCard(rows, name, folds) {
        const content = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 12});
        let part = null;
        for (const row of rows) {
            if (row.kind === 'note') {
                (part ?? content).append(new Gtk.Label({label: row.fields[0], wrap: true, xalign: 0, css_classes: ['caption']}));
                continue;
            }
            if (part && row.controls[0]?.fields[2] === 'chip') {
                const chips = new Adw.WrapBox({child_spacing: 6, line_spacing: 6});
                for (const control of row.controls) chips.append(this.chip(control));
                part.append(chips);
                continue;
            }
            // Without a title, or as one line of fields, it goes on with what is over it.
            if (!part || row.title && row.surface !== 'inline') {
                if (part && row.surface === 'parted') content.append(new Gtk.Separator());
                content.append(part = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: row.title ? 7 : 10}));
            }
            this.inLongCard(part, row, name, folds);
        }
        return this.card(content, ['surface'], {}).widget;
    }

    inLongCard(part, {title, detail, controls, surface}, name, folds) {
        const label = (text, ...styles) => new Gtk.Label({label: text, wrap: true, xalign: 0, css_classes: styles});
        const say = () => { if (detail) part.append(label(detail, 'detail', 'strong')); };
        const end = new Gtk.Box({spacing: 8});
        let toggle = null, field = null;
        for (const {kind, fields, items} of controls) {
            const control = this.control({kind, fields, items});
            if (!control) continue;
            if (kind !== 'button') control.update_property([Gtk.AccessibleProperty.LABEL, Gtk.AccessibleProperty.DESCRIPTION], [kind === 'status' ? fields[1] : kind === 'text' && fields[4] || title || name, detail]);
            if (kind === 'switch') {
                toggle = control;
                continue;
            }
            if (kind === 'text') field = control;
            end.append(control);
        }
        if (toggle) {
            const line = new Gtk.Box({spacing: 9}), words = new Gtk.Label({label: title, wrap: true, xalign: 0, hexpand: true, css_classes: ['heading']});
            line.append(toggle);
            line.append(words);
            const press = new Gtk.GestureClick();
            press.connect('released', pressBefore);
            words.add_controller(press);
            part.append(line);
            say();
            if (end.get_first_child()) part.append(end);
            return;
        }
        if (field && surface === 'inline') {
            // As narrow as what is typed in it, which stays in its middle.
            field.set({width_chars: 4, max_width_chars: 4, xalign: .5});
            end.prepend(new Gtk.Label({label: title}));
            end.append(label(detail, 'detail', 'strong'));
            part.append(end);
            return;
        }
        if (field || !title) {
            // There is nothing to add before something is written.
            const adds = field && controls.some(({kind, fields}) => kind === 'button' && fields[3] === 'typed');
            if (field) field.hexpand = true;
            if (adds) {
                field.add_css_class('of-words');
                field.connect('changed', allowNext);
                takesMany(field, controls.find(({kind}) => kind === 'button').fields[0]);
            }
            say();
            if (end.get_first_child()) part.append(end);
            if (adds) allowNext(field);
            return;
        }
        // Two buttons are beside the title alone, and one is beside all the words.
        const isTitleAlone = controls.length > 1 && controls.every(({kind}) => kind === 'button');
        const line = new Gtk.Box({spacing: 12}), words = isTitleAlone || !detail ? label(title, 'heading') : this.words({title, detail}, 'strong-detail');
        words.hexpand = true;
        line.append(words);
        if (end.get_first_child()) {
            line.append(end);
            folds.push(compact => {
                line.set({orientation: compact ? Gtk.Orientation.VERTICAL : Gtk.Orientation.HORIZONTAL, spacing: compact ? 8 : 12});
                end.halign = compact ? Gtk.Align.START : Gtk.Align.END;
            });
        }
        part.append(line);
        if (isTitleAlone) say();
    }

    /** A word of the person, with what takes it out. */
    chip(control) {
        const [, , , , word, isLit] = control.fields, chip = new Gtk.Box({spacing: 2, css_classes: isLit === '1' ? ['chip', 'lit'] : ['chip']});
        chip.append(new Gtk.Label({label: word, ellipsize: Pango.EllipsizeMode.MIDDLE, max_width_chars: 40}));
        chip.append(this.control(control));
        return chip;
    }

    places(id) {
        const rows = new Rows({orientation: Gtk.Orientation.VERTICAL}).start();
        rows.whenFree = () => this.drawLate(id);
        return rows;
    }

    /** The name of a row and what it says of it. `isSaid`: a screen reader hears it each time it changes. */
    words({title, detail, badge}, style = 'detail', spacing = 3, isSaid = false) {
        const words = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing, hexpand: true, valign: Gtk.Align.CENTER});
        const line = (label, name) => new Gtk.Label({label, wrap: true, wrap_mode: Pango.WrapMode.WORD_CHAR, xalign: 0, css_classes: [name],
            accessible_role: isSaid ? Gtk.AccessibleRole.STATUS : Gtk.AccessibleRole.LABEL});
        if (title) {
            const heading = new Gtk.Box({spacing: 6});
            heading.append(line(title, 'row-title'));
            if (badge) heading.append(new Gtk.Label({label: badge, valign: Gtk.Align.CENTER, css_classes: ['badge']}));
            words.append(heading);
        }
        if (detail) words.append(line(detail, style));
        return words;
    }

    /** One card. `toggle`: what a click anywhere in it changes. */
    card(content, styles, {title, detail}, toggle = null) {
        const line = new Gtk.ListBoxRow({child: content, activatable: !!toggle, focusable: false, css_classes: styles});
        const list = new Gtk.ListBox({selection_mode: Gtk.SelectionMode.NONE, css_classes: ['panel']});
        if (toggle) {
            toggle.update_property([Gtk.AccessibleProperty.LABEL, Gtk.AccessibleProperty.DESCRIPTION], [title, detail]);
            list.connect('row-activated', () => { if (toggle.sensitive) toggle.activate(); });
        }
        list.append(line);
        return {widget: list};
    }

    /** `toggle`, inside its card. */
    static marksWhenOn(toggle) {
        const show = one => one.get_ancestor(Gtk.ListBoxRow)[one.active ? 'add_css_class' : 'remove_css_class']('chosen');
        toggle.connect('notify::active', show);
        show(toggle);
    }

    option(row, page, choices) {
        const isTheme = !!row.sample, side = isTheme ? 18 : 17;
        const check = new Gtk.CheckButton({active: row.on, valign: Gtk.Align.CENTER, group: choices.get(row.id) ?? null});
        if (!choices.has(row.id)) choices.set(row.id, check);
        check.connect('toggled', ({active}) => { if (active) say(row.id, row.value); });
        const isDrawn = !!row.mark || row.surface === 'bare';
        const chosen = isDrawn ? null : tick(side), choice = new Gtk.Overlay({child: check, valign: Gtk.Align.CENTER, css_classes: [isDrawn ? 'choice-drawing' : 'choice-mark']});
        if (chosen) choice.add_overlay(chosen);
        let drawn = null;
        const show = one => {
            if (chosen) chosen.visible = one.active;
            if (!isDrawn) return;
            const over = one.get_parent();
            if (drawn) over.remove_overlay(drawn);
            // Without a drawing of its own the circle says if it is chosen, as on the Mac.
            over.add_overlay(drawn = sign(row.mark || (one.active ? 'check' : 'ring'), 29));
            if (one.active && row.mark && row.mark !== 'check') over.add_css_class('chosen');
            else over.remove_css_class('chosen');
        };
        check.connect('notify::active', show);
        show(check);
        this.known(check, row.id + row.value);
        const content = new Gtk.Box({spacing: isTheme ? 16 : isDrawn ? 12 : 13, margin_start: isTheme || isDrawn ? 0 : 1});
        content.append(choice);
        content.append(this.words(row, 'detail', isTheme || isDrawn ? 3 : 1));
        if (isTheme) content.append(themePreview(THEMES[row.sample] ?? row.sample, row.word));
        else if (CHOICE_SIGNS[row.value]) content.append(mark(CHOICE_SIGNS[row.value], 28, 1.1));
        if (row.aside) content.append(new Gtk.Label({label: row.aside, valign: Gtk.Align.CENTER, css_classes: ['accent']}));
        const {widget} = this.card(content, [row.surface === 'bare' ? 'bare' : row.surface === 'line' ? 'permission' : isTheme ? 'theme' : 'choice'], row, check);
        if (!row.surface) Settings.marksWhenOn(check);
        return {widget, isDivided: row.surface === 'line'};
    }

    row(row, page, folds, isVoiceTest) {
        const {title, detail} = row;
        const isOf = (kind, start) => row.controls.some(c => c.kind === kind && c.fields[0]?.startsWith(start));
        const isPermission = (page.id === 'permissions' || page.id === 'setup2') && isOf('status', '');
        const isProvider = isOf('button', 'provider.edit:'), isDivided = !row.surface && (isPermission || isProvider) || row.surface === 'line';
        const isBare = row.surface === 'bare', isWarning = row.mark === 'attention' && !row.surface;
        const isHeard = row.surface === 'said' || row.surface === 'heard';
        const recorder = row.controls.find(c => c.kind === 'recorder');
        const lead = [], trail = [];
        let toggle = null, word = '', now = '';
        if (isBare && !title && detail && !row.mark && row.controls.every(({kind, fields}) => kind === 'button' && fields[2] === 'link')) {
            const words = new Gtk.Label({label: detail, wrap: true, xalign: 0, css_classes: ['detail', 'strong']});
            if (!row.controls.length) return {widget: words};
            // The links follow the words.
            const line = new Adw.WrapBox({child_spacing: 14, line_spacing: 4, css_classes: ['links']});
            line.append(words);
            for (const {kind, fields, items} of row.controls) {
                const link = this.control({kind, fields, items});
                link.update_property([Gtk.AccessibleProperty.DESCRIPTION], [detail]);
                line.append(link);
            }
            return {widget: line};
        }
        if (row.mark) lead.push(sign(row.mark, isWarning ? 21 : isDivided || isBare ? 29 : 26));
        else if (isPermission) lead.push(mark(isOf('status', 'ok') ? 'check' : 'ring', 29));
        for (const {kind, fields, items} of row.controls) {
            // The one in force is at the end of the title, with its sign.
            if (recorder && kind === 'status' && fields[0] === 'current') {
                [, now] = fields;
                continue;
            }
            const control = kind === 'level' && isVoiceTest ? this.known(wave(title), 'level') : this.control({kind, fields, items});
            if (!control) continue;
            if (kind !== 'button' && kind !== 'recorder' && control.tooltip_text === null) control.update_property([Gtk.AccessibleProperty.LABEL], [title]);
            if (kind === 'recorder' && this.keycaps) {
                const {keycaps: keys} = this;
                control.connect('notify::active', ({active}) => keys.press(active));
            }
            if (kind === 'handle') {
                control.update_property([Gtk.AccessibleProperty.DESCRIPTION], [control.versaillesSays]);
                lead.unshift(control);
                continue;
            }
            if (kind !== 'switch') {
                if (isProvider && kind === 'status' && fields[0] === 'plain') control.add_css_class('missing');
                // What is recommended is said in one line where there is room for it.
                if (kind === 'status' && fields[0] === 'accent') folds.push(compact => { control.wrap = !!compact; });
                trail.push(control);
                continue;
            }
            word = fields[3] ?? '';
            // What is asked before, and each provider, is turned on at the end of its row. All the others, at its start.
            if (fields[4] !== 'left' && (word || isProvider)) trail.push(control);
            else lead.push(control);
            if (!isProvider) toggle = control;
        }
        if (isVoiceTest) {
            const box = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 2}), line = new Gtk.Box({spacing: 8});
            for (const control of trail) line.append(control);
            box.append(line);
            if (detail) box.append(new Gtk.Label({label: detail, wrap: true, xalign: 0, css_classes: ['detail']}));
            return {widget: box};
        }
        if (!title && !detail) {
            const line = new Gtk.Box({spacing: 14});
            for (const control of trail) line.append(control);
            return {widget: line};
        }
        if (recorder) {
            const box = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 10});
            const heading = new Gtk.Box({spacing: 6});
            heading.append(new Gtk.Label({label: title, wrap: true, xalign: 0, hexpand: true, css_classes: ['heading']}));
            if (now) {
                heading.append(mark('done', 23, 1.4, true));
                heading.append(new Gtk.Label({label: now, css_classes: ['now']}));
            }
            box.append(heading);
            const say = text => { if (text) box.append(new Gtk.Label({label: text, wrap: true, xalign: 0, css_classes: ['detail', 'strong']})); };
            const [, , , , hint] = recorder.fields;
            // With a hint of its own, the words of the row stay over the field.
            if (hint) say(detail);
            for (const control of trail) {
                if (control instanceof Gtk.Button && !control.has_css_class('recorder')) control.halign = Gtk.Align.START;
                box.append(control);
            }
            say(hint || detail);
            return this.card(box, ['surface'], row);
        }
        const content = new Gtk.Box({spacing: 12}), front = new Gtk.Box({spacing: toggle ? 9 : isPermission ? 10 : 12, hexpand: true});
        for (const control of lead) {
            control.valign = Gtk.Align.CENTER;
            front.append(control);
        }
        const words = this.words(row, 'detail', isHeard ? 4 : word ? 1 : 3, row.surface === 'said');
        // The sign is beside the first line, wherever the second one ends.
        if (isHeard) {
            front.valign = Gtk.Align.CENTER;
            for (const control of lead) control.valign = Gtk.Align.START;
            words.set({valign: Gtk.Align.START, margin_top: 4});
        }
        front.append(words);
        content.append(front);
        if (trail.length) {
            const end = new Gtk.Box({spacing: word ? 9 : isProvider ? 12 : 8, valign: Gtk.Align.CENTER});
            for (const control of trail) end.append(control);
            if (word) end.append(new Gtk.Label({label: word, css_classes: ['ask-before']}));
            content.append(end);
            // No button is ever cut: where there is no room for both, it goes under the words.
            if (!(trail.length === 1 && trail[0] instanceof Gtk.Switch && !word)) folds.push(compact => {
                content.set({orientation: compact ? Gtk.Orientation.VERTICAL : Gtk.Orientation.HORIZONTAL, spacing: compact ? 8 : 12});
                end.halign = compact ? Gtk.Align.START : Gtk.Align.END;
            });
        }
        const styles = isWarning ? ['attention'] : isBare ? toggle && !(title && detail) ? ['bare', 'plain'] : ['bare'] : row.surface === 'line' ? [isProvider ? 'provider' : 'permission'] : isPermission ? ['permission'] : isProvider ? ['provider'] : isHeard ? ['surface', 'heard-card'] : word ? ['choice'] : ['surface'];
        if (row.mark) styles.push('drawn');
        if (!detail) styles.push('short');
        if (isBare && row.controls.some(({kind}) => kind === 'tabs')) styles.push('divided');
        const {widget} = this.card(content, styles, row, toggle);
        if (word) Settings.marksWhenOn(toggle);
        return {widget, isDivided};
    }

    ask({title, body, yes}) {
        const dialog = new Adw.AlertDialog({heading: title, body});
        // Without a yes there is nothing to answer, only to read.
        dialog.add_response('no', yes ? pt ? 'Cancelar' : 'Cancel' : pt ? 'Fechar' : 'Close');
        if (yes) {
            dialog.add_response('yes', yes);
            dialog.set_response_appearance('yes', Adw.ResponseAppearance.DESTRUCTIVE);
        }
        dialog.close_response = dialog.default_response = 'no';
        dialog.connect('response', (_d, answer) => say('ask', answer));
        dialog.present(this.window);
    }

    /** Says nothing when the person gives up. */
    save({name, text}) {
        new Gtk.FileDialog({initial_name: name}).save(this.window, null, (dialog, chosen) => {
            let file;
            try { file = dialog.save_finish(chosen); } catch { return; }
            // What went wrong is in it: for this person only.
            const flags = Gio.FileCreateFlags.PRIVATE | Gio.FileCreateFlags.REPLACE_DESTINATION;
            file.replace_contents_bytes_async(new GLib.Bytes(new TextEncoder().encode(text)), null, false, flags, null, (_f, written) => {
                try { file.replace_contents_finish(written); say('saved.report', '1'); } catch { say('saved.report', '0'); }
            });
        });
    }
}

export function installStyle() {
    const style = new Gtk.CssProvider();
    style.load_from_file(Gio.File.new_for_uri(import.meta.url).get_parent().get_child('settings.css'));
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), style, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
}
