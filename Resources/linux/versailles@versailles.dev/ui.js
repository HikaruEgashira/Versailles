// What Versailles shows on the screen: the pill, the questions, the answer, the bar to speak or type, and the icon beside the
// clock. It only shows and tells what the person did: what each thing means is decided by the program.
import Atk from 'gi://Atk';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {SortGroup} from 'resource:///org/gnome/shell/ui/ctrlAltTab.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {ReadingTime} from './answer.js';
import {drawnFor} from './asked.js';
import {Bar} from './bar.js';
import {Cursor, TargetMark} from './cursor.js';
import {dress} from './letters.js';
import {palette, symbol} from './look.js';
import {OpenMicrophone} from './microphone.js';
import {BAR_WIDTH, below} from './motion.js';
import {Pill} from './pill.js';
import {Shortcut} from './shortcut.js';

// As in `WindowsOverlay.stateCode`.
const IDLE = 0, LISTENING = 1, THINKING = 2, ACTING = 3, ASKING = 4, INTERRUPTED = 6, FAILED = 7;
const STATES = [['ready', 'Pronto', 'Ready'], ['listening', 'Ouvindo', 'Listening'], ['thinking', 'Pensando', 'Thinking'], ['acting', 'Agindo', 'Working'],
    ['asking'], ['speaking', 'Falando', 'Speaking'], ['interrupted', 'Interrompido', 'Interrupted'], ['failed', 'Erro', 'Error']];
// How long the words of what went wrong, of a question back and of a refusal are there to be read, as in `PillReadingTime.swift`; and
// those of an action that ended first, from when they can be read.
const READ_MS = 6000, EXPLAINED_MS = 3000, ACTION_MS = 250;
// As on the Mac (`NotchOverlay.render`): a question can be read before it can be answered, and a click already on its way is no answer.
const TO_BE_READ_MS = 850;
// The keys that press a button.
const PRESSES = [Clutter.KEY_space, Clutter.KEY_Return, Clutter.KEY_KP_Enter, Clutter.KEY_ISO_Enter];

/** Whether it came from a mouse or a keyboard that does not exist: the ones the compositor makes for who asks, this program's too. */
export const isVirtual = event => /^Virtual \w+ device for /.test((event.get_source_device() ?? event.get_device())?.get_device_name() ?? '');

const isOn = (actor, x, y) => {
    const [left, top] = actor.get_transformed_position(), [width, height] = actor.get_transformed_size();
    return actor.visible && x >= left && x < left + width && y >= top && y < top + height;
};

const {KEY_PRESS, KEY_RELEASE, BUTTON_PRESS, BUTTON_RELEASE, TOUCH_BEGIN, TOUCH_END, TOUCH_CANCEL, IM_COMMIT} = Clutter.EventType;

export class Interface {
    /**
     * @param {(kind: string, details?: object, life?: {lasts?: number, about?: number}) => number} tell what the person did, for how many
     *     ms it holds and what it goes on from
     * @param {(event: Clutter.Event) => boolean} isOwnInput whether the program itself did it
     * @param {() => void} keysMoved the keys are to be heard from now on, or not any more (`isShortcutDown` and `wantsEscape`)
     * @param {string} folder of the extension
     * @param {string} letters the file of their face
     */
    constructor(tell, isOwnInput, keysMoved, folder, letters, {portuguese, icon}) {
        this._tell = tell;
        this._isOwnInput = isOwnInput;
        this._keysMoved = keysMoved;
        this._folder = folder;
        this._pt = portuguese;
        this._state = IDLE;
        this._timers = new Map();
        this._drawings = [];
        this._shortcut = new Shortcut((phase, about) => {
            // The microphone hears from the press on, and what is not a press is about one.
            // Over what is written nobody talks: as on the Mac, the shortcut closes what it opened. Over an empty bar the program decides,
            // for a tap closes it and a hold talks.
            const closes = phase === 'pressed' && this._bar.visible && !!this._entry.text;
            const id = !closes && (phase === 'pressed' || about) ? this._tell('gesture', {phase}, {about}) : null;
            if (phase === 'pressed' && !id) this._cancelBar();
            if (phase !== 'repeated') this._keysMoved();
            return id;
        }, isOwnInput);

        this._layer = new St.Widget({name: 'versailles', layout_manager: new Clutter.FixedLayout()});
        dress(this._layer, letters);
        Main.layoutManager.addTopChrome(this._layer);
        this._marks = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        this._layer.add_child(this._marks);
        Shell.util_set_hidden_from_pick(this._marks, true);
        this._buildPill();
        this._microphone = new OpenMicrophone(this._layer, this._say.bind(this), () => {
            this.hideMicrophone();
            this._tell('quiet');
        });
        this._buildBar();
        this._target = new TargetMark(this._marks);
        this._cursor = new Cursor(this._marks, folder);

        this._style = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this._access = new Gio.Settings({schema_id: 'org.gnome.desktop.a11y.interface'});
        this._style.connectObject('changed::color-scheme', () => this._paint(), this);
        this._access.connectObject('changed::high-contrast', () => this._paint(), this);
        // To the screen in use.
        global.display.connectObject('notify::focus-window', () => this._place(), this);
        this.setTheme('system');
        Main.layoutManager.connectObject('monitors-changed', () => this._place(), this);
        // A notice of the system comes down where the pill hangs, and it is to be read and clicked with nothing closed.
        const later = () => this._after('notice', 0, () => this._makeRoom());
        Main.messageTray.connectObject('notify::visible', later, this);
        Main.messageTray.get_first_child()?.connectObject('notify::allocation', later, this);
        if (icon) this._buildIcon();
    }

    destroy() {
        this.closeBar();
        this._unwatchFrame();
        for (const timer of this._timers.values()) GLib.source_remove(timer);
        this._timers.clear();
        this._shortcut.destroy();
        this._style.disconnectObject(this);
        this._access.disconnectObject(this);
        global.display.disconnectObject(this);
        this._pill.destroy();
        this._bar.destroy();
        this._microphone.destroy();
        this._dropAnswer();
        Main.layoutManager.disconnectObject(this);
        Main.messageTray.disconnectObject(this);
        Main.messageTray.get_first_child()?.disconnectObject(this);
        this._icon?.destroy();
        this._layer.destroy();
    }

    _say(portuguese, english) { return this._pt ? portuguese : english; }

    /** One timer of each kind: a new one takes the place of the last. */
    _after(name, ms, work) {
        this._cancel(name);
        this._timers.set(name, GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
            if (work() === GLib.SOURCE_CONTINUE) return GLib.SOURCE_CONTINUE;
            this._timers.delete(name);
            return GLib.SOURCE_REMOVE;
        }));
    }

    _cancel(name) {
        if (this._timers.has(name)) GLib.source_remove(this._timers.get(name));
        this._timers.delete(name);
    }

    /** A button the person clicks. The program's own mouse never presses one. */
    _button(style, label, icon, name, work) {
        const button = new St.Button({style_class: `versailles-button ${style}`, label, reactive: true, can_focus: true, accessible_name: name});
        if (icon) {
            const side = style.includes('versailles-small') ? 14 : 16;
            const drawing = new St.DrawingArea({width: side, height: side, x_align: Clutter.ActorAlign.CENTER, y_align: Clutter.ActorAlign.CENTER});
            drawing.connect('repaint', () => {
                const context = drawing.get_context();
                symbol(context, icon, side, this._colours.text);
                context.$dispose();
            });
            this._drawings.push(drawing);
            button.set_child(drawing);
        }
        button.connect('captured-event', (_b, event) =>
            this._isOwnInput(event) ? Clutter.EVENT_STOP : Clutter.EVENT_PROPAGATE);
        button.connect('clicked', work);
        return button;
    }

    /** Reached as the panel is, with Ctrl+Alt+Tab: Tab goes from button to button, and Esc gives the keyboard back. */
    _reach(actor, name, escape) {
        actor.accessible_name = name;
        Main.ctrlAltTabManager.addGroup(actor, name, 'dev.versailles.Versailles', {sortGroup: SortGroup.TOP});
        actor.connect('key-press-event', (_a, event) => {
            if (event.get_key_symbol() !== Clutter.KEY_Escape) return Clutter.EVENT_PROPAGATE;
            escape?.();
            this._giveKeyboardBack(actor);
            return Clutter.EVENT_STOP;
        });
    }

    /** To the window the person was in, when what had the keyboard here goes away. */
    _giveKeyboardBack(actor) {
        const focus = global.stage.get_key_focus();
        if (focus && actor.contains(focus) && Main.modalCount === 0) global.display.focus_default_window(global.get_current_time());
    }

    /** For who does not see the screen: a screen reader says it. A question and a failure do not wait for what it is saying. */
    say(where, text) {
        const isUrgent = where === 'pill' && [ASKING, FAILED].includes(this._state);
        (where === 'pill' ? this._pill : this._bar).actor.get_accessible().emit('notification', text, isUrgent ? Atk.Live.ASSERTIVE : Atk.Live.POLITE);
    }

    /** What waits, listens or points goes at once. The rest is with the program. */
    _stopAll() {
        this._shortcut.giveUp();
        this._stopListening();
        this.closeBar();
        if (this._pill.hasAnswer) this._closeAnswer();
        else if (this._question) this._closePill();
        this._endQuestion();
        this.hideMicrophone();
        this._clearMarks();
        this._tell('stop');
    }

    /** Without what this draws: the picture for the model shows only the person's screen. */
    whileHidden(work) {
        this._layer.opacity = 0;
        try { return work(); } finally { this._layer.opacity = 255; }
    }

    /** The mouse of the program reaches what is under the pill, never the pill. */
    letInputThrough() {
        for (const actor of [this._pill.actor, this._microphone.actor]) Shell.util_set_hidden_from_pick(actor, true);
        this._after('input', 400, () => {
            for (const actor of [this._pill.actor, this._microphone.actor]) Shell.util_set_hidden_from_pick(actor, false);
        });
    }

    holds(x, y) {
        return [this._pill, this._microphone, this._bar, this._bar.mentions].map(({actor}) => actor).some(actor => actor.reactive && isOn(actor, x, y));
    }

    get holdsQuestionFocus() {
        const focus = global.stage.get_key_focus();
        return Boolean(this._question && focus && this._pill.actor.contains(focus));
    }

    // MARK: Look

    setTheme(theme) {
        this._theme = theme;
        this._paint();
    }

    _paint() {
        const isDark = this._style.get_string('color-scheme') === 'prefer-dark';
        const colours = this._colours = palette({theme: this._theme, isDesktopDark: isDark, hasContrast: this._access.get_boolean('high-contrast')});
        const looks = {'versailles-light': colours.isLight, 'versailles-dark': !colours.isLight, 'versailles-glass': colours.isGlass, 'versailles-contrast': colours.hasContrast};
        for (const {actor} of [this._pill, this._microphone, this._bar])
            for (const [name, isOn] of Object.entries(looks)) actor[isOn ? 'add_style_class_name' : 'remove_style_class_name'](name);
        for (const drawing of this._drawings) drawing.queue_repaint();
        this._pill.paint(colours);
        this._microphone.paint(colours);
        this._bar.paint(colours);
    }

    /** On the screen in use, in the middle, hanging from the panel or from the edge where there is none. Each thing under the one before. */
    _place() {
        const {primaryIndex, monitors, panelBox} = Main.layoutManager, focus = global.display.focus_window;
        const index = focus ? focus.get_monitor() : global.display.get_current_monitor(), monitor = monitors[index] ?? monitors[primaryIndex];
        if (!monitor) return;
        const edge = monitor.y + (monitor === monitors[primaryIndex] && Main.panel.visible && panelBox.visible ? Math.max(0, panelBox.y + panelBox.height - monitor.y) : 0);
        const middle = Math.round(monitor.x + monitor.width / 2);
        let under = this._underNotice(middle, edge);
        if (this._bar.visible) {
            this._bar.place(middle, edge + under);
            under += this._bar.height + 8;
        }
        const key = [middle, edge, monitor.width, under].join();
        if (this._placed !== key) {
            this._placed = key;
            this._pill.place({middle, edge, width: monitor.width - 16}, under);
            // Its buttons are somewhere else: a click on its way there, or to where they were, answers nothing.
            if (this._question) this._offerSoon();
        }
        // Under what is being read, or in its place once that is gone.
        if (this._pill.isShown) under = this._pill.bottom - edge - 36 + 12;
        this._microphone.place(middle, edge + 36 + under);
    }

    /** How much lower everything hangs while a notice of the system is there. The notice is measured where it stops, not on its way. */
    _underNotice(middle, edge) {
        const tray = Main.messageTray, notice = tray.get_first_child();
        if (!tray.visible || !notice) return 0;
        return below({left: tray.x + notice.x, top: tray.y, width: notice.width, height: notice.height}, middle, edge);
    }

    /** Goes down under a notice, and back up once it is gone. */
    _makeRoom() {
        const actors = [this._pill, this._microphone, this._bar].map(({actor}) => actor).filter(actor => actor.visible), before = actors.map(actor => actor.y);
        this._place();
        actors.forEach((actor, i) => {
            const moved = before[i] - actor.y;
            if (!moved) return;
            actor.translation_y += moved;
            actor.ease({translation_y: 0, duration: 200, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
        });
    }

    // MARK: Pill

    _buildPill() {
        const round = (name, says, work) => {
            const button = this._button('versailles-round', null, name, says, work);
            button.set_size(36, 36);
            return button;
        }, wide = (style, label, says, width, work) => {
            const button = this._button(style, label, null, says, work);
            button.set_size(width, 36);
            return button;
        };
        this._deny = wide('versailles-plain', this._say('Cancelar', 'Cancel'), null, 90, () => this._answerQuestion('denied'));
        this._approve = wide('versailles-main', this._say('Confirmar', 'Confirm'), null, 100, () => {
            const isYes = this._hand?.up && this._hand.question === this._question;
            this._hand = null;
            if (isYes) this._answerQuestion('approved');
        });
        this._pill = new Pill(this._layer, {
            stop: round('stop', this._say('Parar', 'Stop'), () => this._stopAll()),
            retry: wide('versailles-plain', this._say('Tentar de novo', 'Try Again'), null, 124, () => {
                this._endReading();
                // As on the Mac: it listens again.
                this._tell('shortcut');
            }),
            close: round('close', this._say('Fechar', 'Close'), () => this._endReading()),
            deny: this._deny, approve: this._approve,
        }, () => this._place(), () => this._copyAnswer());
        this._pill.actor.track_hover = true;
        this._pill.actor.connect('notify::hover', () => this._pointsAtAnswer(this._pill.actor.hover));
        // Read by the wheel: the time starts over.
        this._pill.answer.onScroll = () => {
            this._reading?.restart(this._now());
            this._waitForReading();
        };
        // As on the Mac, a yes is only a click of the person's own mouse or finger, down and up on the same question. No key, no other
        // program and no virtual device gives one.
        this._approve.connect('captured-event', (_b, event) => {
            const kind = event.type();
            if (kind === KEY_PRESS || kind === KEY_RELEASE) {
                if (!PRESSES.includes(event.get_key_symbol())) return Clutter.EVENT_PROPAGATE;
                if (kind === KEY_PRESS) {
                    this.setHint(this._say('Clique ou responda “sim” na barra', 'Click, or answer “yes” in the bar'));
                    this.say('pill', this._hint);
                }
                return Clutter.EVENT_STOP;
            }
            if (kind === TOUCH_CANCEL) this._hand = null;
            const isDown = kind === BUTTON_PRESS || kind === TOUCH_BEGIN;
            if (!isDown && kind !== BUTTON_RELEASE && kind !== TOUCH_END) return Clutter.EVENT_PROPAGATE;
            if (!event.get_source_device() || isVirtual(event)) return Clutter.EVENT_STOP;
            if (kind !== TOUCH_BEGIN && kind !== TOUCH_END && event.get_button() !== Clutter.BUTTON_PRIMARY) return Clutter.EVENT_STOP;
            // As for what is typed (`_send`), counted to when the button went down: a Shell that stalls hears it long after, when the
            // question is drawn and answers, which it was not then.
            const isRead = () => drawnFor(this._seenAt, event.get_time(), GLib.get_monotonic_time() / 1000) >= TO_BE_READ_MS;
            if (isDown) this._hand = isRead() ? {question: this._question, up: false} : null;
            // Let go of elsewhere, it is a change of mind.
            else if (!isOn(this._approve, ...event.get_coords())) this._hand = null;
            else if (this._hand) this._hand.up = true;
            // What this release does not press, nothing later does.
            if (!isDown) this._after('hand', 0, () => { this._hand = null; });
            return Clutter.EVENT_PROPAGATE;
        });
        this._reach(this._pill.actor, 'Versailles', () => { if (this._pill.hasAnswer) this._closeAnswer(); });
    }

    setLevel(level) {
        if (this._microphone.isOpen) return this._microphone.setLevel(level);
        if (!this._bar.visible) return this._pill.setLevel(level);
        // A voice is far below the full scale.
        this._bar.setLevel(Math.min(1, Math.max(0, level) * 6));
    }

    show(state, title, detail) {
        // Only `ask` puts a question on the screen.
        if (state === ASKING) return;
        if (this._microphone.isOpen) {
            // It already says that it listens, with the time left.
            if (state === LISTENING) {
                this._listensToo = true;
                return;
            }
            // One of its own stays open while something is read. A request that begins closes it.
            if (this._microphone.isOfTheSession || (state !== IDLE && state < INTERRUPTED)) this.hideMicrophone();
        }
        if (state === IDLE && this._holding) return;
        let from = null;
        if (this._bar.visible && this._barHears) {
            if (state <= LISTENING || state >= INTERRUPTED) {
                this._state = state;
                this._setBarListening(state === LISTENING, state === FAILED ? detail : null);
                return;
            }
            // It goes on from the bar, in the same place.
            this.closeBar();
            from = BAR_WIDTH;
        }
        if (state === IDLE && !this._pill.isOpen) {
            this._state = IDLE;
            return;
        }
        // An answer outlives its session, when all of it came.
        if (state === IDLE && this._pill.hasAnswer) {
            this._state = IDLE;
            return this._pill.hasWholeAnswer ? this._isAnswerSaid() : this._closeAnswer();
        }
        if (state === IDLE && this._waitsForAction(() => this.show(state, title, detail))) return;
        if (state !== ACTING) this._clearMarks();
        // Said again, it is what is already there, unless it was about to leave.
        const isSame = this._state === state && this._drawn === `${title ?? ''}\n${detail ?? ''}` && this._pill.isOpen && !this._question && !this._pill.hasWholeAnswer;
        if (isSame && state !== FAILED && !this._timers.has('pill')) return;
        this._dropAnswer();
        // The words of a failure or a notice stay for as long as they take to read.
        this._holding = !!detail && (state === INTERRUPTED || state === FAILED);
        const isQuestion = state === INTERRUPTED && !!detail?.trim().endsWith('?');
        // What takes its place ends it, as on the Mac.
        if (this._question) this._endQuestion();
        // How wide the screen in use is, which tells what fits.
        this._place();
        // An explanation stays under the name of its state, as on the Mac, in a pill as wide as it takes not to cut it.
        const isMessage = this._holding && (state === FAILED || isQuestion || !this._pill.fitsInLine(detail));
        this._draw(state, title, detail, {isMessage, isWide: this._holding && !isMessage, from});
        this._actionUntil = state === ACTING && detail ? this._pill.readableAt * 1000 + ACTION_MS : 0;
        if (this._holding) this._after('pill', state === FAILED || isQuestion ? READ_MS : EXPLAINED_MS, () => this._endReading());
        else if (state === IDLE) this._after('pill', 1500, () => this.hide());
        else this._cancel('pill');
    }

    /** A word of the program itself, with nothing going on. False when the place is taken. */
    notice({title, text}) {
        if (this._pill.isOpen || this._microphone.isOpen || this._bar.visible || this._question) return false;
        this._holding = true;
        this._place();
        this._draw(IDLE, title, text, {isNotice: true, isWide: true});
        this._after('pill', READ_MS, () => this._endReading());
        return true;
    }

    _draw(state, title, detail, {isMessage = false, isNotice = false, isWide = false, from = null} = {}) {
        this._state = state;
        this._drawn = `${title ?? ''}\n${detail ?? ''}`;
        const [name, ...words] = STATES[state], isAsking = state === ASKING;
        const kind = isAsking ? 'question' : state === FAILED ? 'retry' : state === INTERRUPTED ? 'close' : state === IDLE ? null : 'stop';
        // On the screen in use by now, which it is measured for.
        this._place();
        this._pill.actor.accessible_role = isAsking ? Atk.Role.ALERT : Atk.Role.NOTIFICATION;
        // What went wrong says it all by itself.
        this._pill.show({state: name, title: isMessage ? detail : title || this._say(...words), detail: isMessage ? null : detail, isMessage, isNotice, isWide, kind},
            {inPlace: this._bar.visible || state === THINKING || state === INTERRUPTED, from});
        this._keysMoved();
    }

    _endReading() {
        this._holding = false;
        this.hide();
    }

    /** An action that is over before its words could be read stays until they were. Nothing it does waits for that. */
    _waitsForAction(next) {
        const left = this._actionUntil - GLib.get_monotonic_time() / 1000;
        if (this._state !== ACTING || !this._pill.isOpen || !(left > 0)) return false;
        this._clearMarks();
        this._after('pill', left, () => {
            this._actionUntil = 0;
            next();
        });
        return true;
    }

    _closePill() {
        this._giveKeyboardBack(this._pill.actor);
        this._pill.leave();
    }

    hide() {
        if (!this._holding && !this._question && this._waitsForAction(() => this.hide())) return;
        this._clearMarks();
        this._endQuestion();
        // A whole answer stays for as long as it takes to read.
        if (this._pill.hasWholeAnswer) return this._isAnswerSaid();
        this._dropAnswer();
        if (!this._holding) this._closePill();
    }

    // MARK: Questions

    ask({id, summary, seconds}) {
        this._holding = false;
        this._cancel('pill');
        this._dropAnswer();
        this.hideMicrophone();
        this._question = id;
        this._sayBar();
        this._hint = '';
        this._deadline = GLib.get_monotonic_time() / 1e6 + seconds;
        this._actionUntil = 0;
        this._draw(ASKING, summary, null);
        this._offerSoon();
        this._watchFrame();
    }

    /** When the question was first on the screen: what was just drawn is not seen until the Shell paints it. */
    _watchFrame() {
        this._unwatchFrame();
        this._seenAt = null;
        this._firstFrame = global.stage.connect('after-paint', () => {
            this._seenAt = GLib.get_monotonic_time() / 1000;
            this._unwatchFrame();
        });
    }

    _unwatchFrame() {
        if (this._firstFrame) global.stage.disconnect(this._firstFrame);
        this._firstFrame = 0;
    }

    /** The question on the screen waits that long from now, and not until when it was going to. */
    giveMoreTime(seconds) { if (this._question) this._deadline = GLib.get_monotonic_time() / 1e6 + seconds; }

    /** Once it was there to be read. */
    _offerSoon() {
        this._offerAnswers(false);
        this._after('answers', TO_BE_READ_MS, () => this._offerAnswers(true));
    }

    /** Their place is kept while they cannot be used. */
    _offerAnswers(isOn) {
        this._hand = null;
        this._pill.offer(isOn);
    }

    /** Under the question: how to answer by voice, or what was wrong with the answer, which comes first. */
    setHint(hint, isHeard = false) {
        this._hint = hint ?? '';
        if (this._question && this._pill.setHint(this._hint, isHeard)) this._holdAnswers();
    }

    setInvitation(invitation) { if (this._question && this._pill.setInvitation(invitation)) this._holdAnswers(); }

    /** Its buttons moved with the edges of the pill: a click on its way there, or to where they were, answers nothing. */
    _holdAnswers() {
        // Not on it yet: their whole time starts over.
        if (!this._pill.hasButtons) return this._offerSoon();
        this._hand = null;
        this._pill.hold(true);
        this._after('answers', TO_BE_READ_MS, () => this._pill.hold(false));
    }

    _answerQuestion(answer) {
        const id = this._question, left = this._deadline * 1000 - GLib.get_monotonic_time() / 1000;
        this._endQuestion();
        // What was approved acts on the person's program, which needs the keyboard back. What was being written stays after a no.
        if (answer === 'approved' || !this._entry.text) this.closeBar();
        // A yes is worth nothing after the time the question gave for it. A no always is.
        if (id) this._tell(answer, {id}, answer === 'approved' ? {lasts: left} : {});
    }

    _endQuestion() {
        this._question = this._hand = null;
        this._sayBar();
        this._deny.reactive = this._approve.reactive = false;
        this._cancel('answers');
        this._unwatchFrame();
    }

    // MARK: Answer

    /** `brief`: a word back to a "thank you", gone in a moment. */
    showAnswer(text, complete, brief) {
        // A question on the screen is never covered.
        if (!text || this._question) return;
        // Without movement it comes once, whole.
        if (!complete && !St.Settings.get().enable_animations) return;
        this._holding = false;
        this._actionUntil = 0;
        this._cancel('pill');
        this._dropAnswer();
        this._clearMarks();
        this._place();
        // All that goes on beside a whole answer is its reading aloud, which can be stopped.
        this._isSaying = !complete || [THINKING, ACTING].includes(this._state);
        this._pill.actor.accessible_role = Atk.Role.NOTIFICATION;
        this._pill.write(text, {isComplete: complete});
        this._keysMoved();
        if (!complete) return;
        this._reading = new ReadingTime(brief ? ReadingTime.COURTESY : ReadingTime.of(text), this._now());
        if (this._pill.actor.hover) this._pointsAtAnswer(true);
        this._waitForReading();
    }

    _now() { return GLib.get_monotonic_time() / 1000; }

    /** Leaves once it was read, unless it is still being read aloud. */
    _waitForReading() {
        const left = this._reading?.remaining(this._now()) ?? null;
        if (left === null) return this._cancel('answer');
        this._after('answer', left, () => { if (!this._isSaying) this._closeAnswer(); });
    }

    /** Nothing goes on any more beside the answer. */
    _isAnswerSaid() {
        this._isSaying = false;
        if (!this._reading || this._reading.remaining(this._now()) === 0) this._closeAnswer();
    }

    _pointsAtAnswer(isThere) {
        if (!this._pill.hasWholeAnswer) return;
        this._pill.sign(isThere ? 'copy' : 'ribbon');
        this._reading?.[isThere ? 'pause' : 'resume'](this._now());
        this._waitForReading();
    }

    _copyAnswer() {
        if (!this._pill.hasWholeAnswer) return;
        St.Clipboard.get_default().set_text(St.ClipboardType.CLIPBOARD, this._pill.answer.text);
        this._pill.sign('copied');
        this.say('pill', this._say('Copiado', 'Copied'));
    }

    _closeAnswer() {
        this._closePill();
        this._dropAnswer();
    }

    /** No time to read, no key and no pointer of it is left. */
    _dropAnswer() {
        this._cancel('answer');
        this._reading = null;
        this._isSaying = false;
        this._keysMoved();
    }

    /** An answer is there, which Esc closes from anywhere, as on the Mac. It still is what it is for the program of the person. */
    get wantsEscape() { return this._pill.hasWholeAnswer; }

    escaped() { if (this.wantsEscape) this._closeAnswer(); }

    // MARK: Microphone

    /** The microphone is open for the next request (`OpenMicrophone.show`), or, with nothing, not any more. */
    showMicrophone(shown) {
        if (!shown?.total) {
            const goesOn = this._listensToo;
            this.hideMicrophone();
            if (goesOn) this.show(LISTENING, null, null);
        } else if (!this._question && !this._bar.visible) {
            this._place();
            this._microphone.show(shown);
        }
    }

    hideMicrophone() {
        this._listensToo = false;
        this._giveKeyboardBack(this._microphone.actor);
        this._microphone.hide();
    }

    // MARK: Where it acts

    highlight({style, ...target}) { this._target.show(target, style); }

    /** What the arrow does. Going somewhere, how many ms until it is there. */
    arrow({does, x, y}) { return this._cursor[{travel: 'travelTo', click: 'click', type: 'type', leave: 'leave'}[does]](x, y); }

    _clearMarks() {
        this._target.hide();
        this._cursor.leave();
    }

    // MARK: Bar

    _buildBar() {
        const round = (name, says, work) => this._button('versailles-round versailles-small', null, name, says, work);
        const talk = round(null, this._say('Ativar escuta', 'Start Listening'), () => this._tell('voice'));
        this._bar = new Bar(this._layer, {talk, close: round('close', this._say('Fechar', 'Close'), () => this._cancelBar())},
            {request: this._say('Pedido', 'Request'), typeHere: this._say('Digite aqui…', 'Type here…'), programs: this._say('Aplicativos', 'Applications'),
                none: this._say('Nenhum aplicativo encontrado', 'No apps found'), suggested: this._say('Aplicativos sugeridos', 'Suggested applications')},
            () => this._place(), {ask: asked => this._tell('mention', asked), send: () => this._send(), isOwnInput: this._isOwnInput,
                tagged: name => this.say('bar', this._say(`Aplicativo ${name} marcado`, `Tagged ${name}`))});
        this._entry = this._bar.entry;
        this._entry.get_accessible().set_description(this._say('Digite @ para marcar um aplicativo. Enter envia. Escape fecha.',
            'Type @ to tag an application. Enter sends. Escape closes.'));
        this._entry.clutter_text.connect('activate', () => {
            // Enter is a key: another program may run this without one.
            if (Clutter.get_current_event()?.type() === KEY_PRESS) this._send();
        });
        this._entry.clutter_text.connect('text-changed', () => {
            // By no key: through accessibility, or from the clipboard.
            if (!this._entry.text) this._isWrittenByProgram = false;
            else if (!this._bar.mentions.isWriting && ![KEY_PRESS, IM_COMMIT].includes(Clutter.get_current_event()?.type())) this._isWrittenByProgram = true;
            if (this._bar.visible && this._entry.text) this._stopListening();
            this._sayBar();
            if (this._bar.visible) this._tellField(this._entry.text.trim() ? 'written' : 'touched');
        });
        global.focus_manager.add_group(this._bar.actor);
    }

    _send() {
        // No question is answered before there was time to read it, counted to when the key went down and not to when it is heard: a
        // Shell that stalls hears it long after. The words wait for another Enter.
        const question = this._question;
        const seen = question ? drawnFor(this._seenAt, Clutter.get_current_event()?.get_time() ?? 0, GLib.get_monotonic_time() / 1000) : 0;
        if (question && (!this._deny.reactive || seen < TO_BE_READ_MS)) return;
        const written = this._bar.mentions.written;
        written.text = written.text.trim();
        this._stopListening();
        // First, so that the request finds the person's program in front.
        this.closeBar();
        // Nor is a yes written by another program one. The question is still there.
        if (this._question && this._isWrittenByProgram) return;
        // Which question was there: the program takes the words for a yes to that one alone.
        if (written.text) this._tell('text', question ? {...written, question, drawnFor: seen} : written);
    }

    /** The programs that what follows an `@` may be. */
    offerApplications(found) { if (this._bar.visible) this._bar.mentions.offer(found); }

    /** `talk`: there is a voice to talk with. `hint`: how to, without the button. */
    openBar({voice, talk = true, hint = null}) {
        if (this._bar.visible) {
            // There to type in, and now somebody talks in its place.
            if (!voice || this._entry.text) return;
            this._barHears = true;
            this._barTalks = {talk, hint};
            this._sayBar();
            return;
        }
        this._barHears = voice;
        this._barTalks = {talk, hint};
        this._entry.text = '';
        this._isWrittenByProgram = false;
        this._setBarListening(false);
        // What is being asked stays in sight, and its buttons too.
        if (!this._question) {
            this._dropAnswer();
            this._giveKeyboardBack(this._pill.actor);
            this._pill.stepAside();
            this._keysMoved();
        }
        this.hideMicrophone();
        this._bar.open();
        this._place();
        // Or nothing of what is pressed is seen here before it gets where it goes.
        this._layer.reactive = true;
        this._grab = Main.pushModal(this._layer, {actionMode: Shell.ActionMode.POPUP});
        this._entry.grab_key_focus();
        this._layer.connectObject('captured-event', (_l, event) => {
            if ([KEY_PRESS, KEY_RELEASE].includes(event.type()) && this._shortcut.isLeftOver(event)) return Clutter.EVENT_STOP;
            if (event.type() === KEY_PRESS && isVirtual(event)) this._isWrittenByProgram = true;
            if (event.type() === KEY_PRESS && this._bar.mentions.takes(event)) return Clutter.EVENT_STOP;
            // While the bar has every key, the desktop does not see this one, and the buttons would be out of reach.
            if (event.type() === KEY_PRESS && [Clutter.KEY_Tab, Clutter.KEY_ISO_Left_Tab].includes(event.get_key_symbol())
                && global.focus_manager.navigate_from_event(event)) return Clutter.EVENT_STOP;
            const outside = event.type() === Clutter.EventType.BUTTON_PRESS && !this.holds(...event.get_coords());
            const escape = event.type() === Clutter.EventType.KEY_PRESS && event.get_key_symbol() === Clutter.KEY_Escape;
            if (!outside && !escape) return Clutter.EVENT_PROPAGATE;
            this._cancelBar();
            return Clutter.EVENT_STOP;
        }, this);
        this._tell('opened');
        this._tellField('blank');
    }

    /** How the field is, for who counts how long nobody uses it. What is written in it is told only when it is sent. */
    _tellField(state) {
        // Each key that writes nothing is still somebody there.
        if (state === this._field && state !== 'touched') return;
        this._field = state;
        this._tell('field', {state});
    }

    /** Words were heard: the bar leaves, unless the person is typing. */
    giveWay() {
        if (this._bar.visible && this._entry.text) return false;
        if (this._bar.visible) {
            const heard = this._barHears;
            this.closeBar();
            if (heard) this.show(LISTENING, null, null);
        }
        return true;
    }

    closeBar() {
        if (!this._bar.visible) return;
        this._layer.disconnectObject(this);
        this._layer.reactive = false;
        // The keyboard goes back with it to the window that had it.
        if (this._grab) Main.popModal(this._grab);
        this._grab = null;
        // At once: a bar on its way out would still be there for the program's first look at the screen.
        this._bar.close();
        this._place();
        this._tellField('gone');
    }

    _cancelBar() {
        this._stopListening();
        this.closeBar();
        this._tell('cancelled');
    }

    _stopListening() {
        if (!this._listening) return;
        this._setBarListening(false);
        this._tell('quiet');
    }

    _setBarListening(on, problem) {
        this._listening = on;
        this._barSays = problem || null;
        this._sayBar();
        // Typed before the microphone opened.
        if (on && this._entry.text) this._stopListening();
    }

    setBarStatus(text) {
        this._barSays = text;
        this._sayBar();
    }

    /** As on the Mac (`InvocationEditor.title`): who types is told nothing of the microphone, and over a question to speak would be another request. */
    _sayBar() {
        const isTyping = !!this._entry.text || !this._barHears, {talk, hint} = this._barTalks ?? {};
        const title = this._entry.text ? null : this._barSays;
        // While the microphone is on its way there is nothing to offer yet.
        this._bar.say({hears: !!this._listening, offersTalk: !!talk && (isTyping || !!this._barSays) && !this._listening && !this._question, hint,
            title: title || (this._listening ? this._say('Ouvindo', 'Listening') : isTyping ? this._say('Digite seu pedido', 'Type your request')
                : this._say('Pronto. Fale ou digite.', 'Ready. Speak or type.'))});
    }

    // MARK: Keys and icon

    /** False when another program has them: the ones before stay. */
    setShortcut({accelerator, name}) {
        if (!this._shortcut.set(accelerator)) return false;
        this._shortcutName = name;
        this._talk?.label.set_text(this._talkWords());
        return true;
    }

    get isShortcutDown() { return this._shortcut.isDown; }

    /** A key or a button was pressed: with the ones of the shortcut down, it makes them something else. */
    joinShortcut(event) { this._shortcut.joined(event); }
    isOfTheShortcut(event) { return this._shortcut.isHeld(event); }

    _talkWords() { return this._say('Falar agora', 'Speak now') + (this._shortcutName ? `  (${this._shortcutName})` : ''); }

    _buildIcon() {
        this._icon = new PanelMenu.Button(0.5, 'Versailles');
        this._icon.add_child(new St.Icon({gicon: Gio.icon_new_for_string(`${this._folder}/versailles-symbolic.svg`), style_class: 'system-status-icon'}));
        const add = (words, kind) => {
            const item = new PopupMenu.PopupMenuItem(words);
            item.connect('activate', () => kind === 'stop' ? this._stopAll() : this._tell(kind));
            this._icon.menu.addMenuItem(item);
            return item;
        };
        this._talk = add(this._talkWords(), 'shortcut');
        this._icon.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        add(this._say('Configurações…', 'Settings…'), 'settings');
        add(this._say('Assistente inicial…', 'Welcome guide…'), 'welcome');
        this._icon.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        add(this._say('Parar agente', 'Stop agent'), 'stop');
        add(this._say('Sair do Versailles', 'Quit Versailles'), 'quit');
        Main.panel.addToStatusArea('versailles', this._icon);
    }
}
