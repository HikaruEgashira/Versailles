// What only the shell can do on Wayland, for the Versailles program: tell where the windows are, move the mouse, press
// keys, take the picture of the screen, open programs in front and show the pill over them. All decisions, the safety gate's included, are made by
// that program; here is only the hand.
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Mtk from 'gi://Mtk';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as MessageTray from 'resource:///org/gnome/shell/ui/messageTray.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {NAME, PATH, Program} from './channel.js';
import {WayBack} from './back.js';
import {Movement} from './mouse.js';
import {isOn, place, spot} from './place.js';
import {Interface, isVirtual} from './ui.js';
import {Drawings, WindowNews, box, describe} from './windows.js';

// All that is on the bus for everyone: to ask for the Versailles program, or for its Settings when it is open. Whoever asks gets
// nothing back, and what the two say to each other never passes there (`channel.js`).
// Read once, as in `channel.js`.
const DOOR = Gio.DBusInterfaceInfo.new_for_xml(`<node><interface name="${NAME}"><method name="Open"/><method name="StartQuietly"/></interface></node>`);

// Where the package installs the program, which only the administrator can write to.
export const PROGRAMS = '/usr/lib/versailles/';
// Turning any other extension off takes this one off for a moment too.
const BACK_SOON_MS = 2000;
// Events of the virtual devices this soon after one of ours are ours.
const OWN_INPUT_MS = 250;
// Minimum interval between reported wheel scroll events so touchpad bursts stay bounded.
const SCROLL_AGAIN_MS = 100;
// Shift, Ctrl, Caps Lock, Meta, Alt, Super and Hyper of both sides, and AltGr.
const MODIFIERS = new Set([Clutter.KEY_ISO_Level3_Shift, ...Array.from({length: 14}, (_, i) => Clutter.KEY_Shift_L + i)]);

const later = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    done();
    return GLib.SOURCE_REMOVE;
}));

export default class Versailles extends Extension {
    constructor(metadata) {
        super(metadata);
        // They outlive the lock of the screen, which takes the extension off: the same program goes on when the person is back.
        this._programs = new Set();
        this._app = null;
        this._wayBack = new WayBack(PROGRAMS, metadata['version-name'], MessageTray);
        // What is still to be told of why the person is away.
        this._why = 0;
        this._lockWatch = 0;
    }

    enable() {
        if (this._ending) GLib.source_remove(this._ending);
        this._ending = 0;
        this._turn = (this._turn ?? 0) + 1;
        this._stopSayingWhy();
        // The buttons of the mouse a program holds down.
        this._held = new Map();
        const seat = global.stage.get_context().get_backend().get_default_seat();
        this._pointer = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        this._keyboard = seat.create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        this._lastInput = 0;
        // When the person last clicked or typed, on the clock the program counts on too, and up to which attempt each program gave up.
        this._touched = 0;
        this._left = new WeakMap();
        this._watchers = new Set();
        // Who is also told of the movements of the mouse, and what tells them apart from a tremor.
        this._movers = new Set();
        this._movement = null;
        this._copies = 0;
        this._copied = global.display.get_selection().connect('owner-changed', (_selection, kind) => {
            if (kind === Meta.SelectionType.SELECTION_CLIPBOARD) this._copies++;
        });
        this._door = Gio.DBusExportedObject.wrapJSObject(DOOR, this);
        this._door.export(Gio.DBus.session, PATH);
        this._isOn = true;
        for (const program of this._programs) program.tell('presence', {here: true});
        // Only in the folder of whoever builds it (`docs/arquitetura/linux.md`): the package does not have it.
        if (GLib.file_test(`${this.path}/development.js`, GLib.FileTest.EXISTS)) import('./development.js').then(({Development}) => {
            if (this._isOn) this._development ??= new Development(this);
        });
    }

    disable() {
        // Also when the screen locks: nobody uses the computer through here meanwhile.
        this._isOn = false;
        this._letGo();
        this._forgetDrawings();
        const isLocked = Main.sessionMode.isLocked;
        if (isLocked) this._sayWhy();
        else this._tellAway('off');
        this._development?.destroy();
        this._watchers.clear();
        this._movers.clear();
        this._updateWatch();
        this._attach(null);
        global.display.get_selection().disconnect(this._copied);
        this._door.unexport();
        this._door = this._development = this._pointer = this._keyboard = null;
        // Turned off by the person, there is no screen nor hand left for the program.
        if (!isLocked) this._ending = GLib.timeout_add(GLib.PRIORITY_DEFAULT, BACK_SOON_MS, () => {
            this._ending = 0;
            for (const program of [...this._programs]) program.close();
            return GLib.SOURCE_REMOVE;
        });
    }

    // MARK: Who is there

    _tellAway(why) {
        for (const program of this._programs) program.tell('presence', {here: false, why});
    }

    // The shield that locks also comes up when the screen only goes dark after a while. Which of the two it is shows once GNOME
    // is done putting it up; a lock that comes later is told as it happens.
    _sayWhy() {
        this._why = GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
            this._why = 0;
            const shield = Main.screenShield;
            if (shield?.locked !== false) {
                this._tellAway('locked');
                return GLib.SOURCE_REMOVE;
            }
            this._tellAway('dark');
            this._lockWatch = shield.connect('locked-changed', () => {
                if (!shield.locked) return;
                this._stopSayingWhy();
                this._tellAway('locked');
            });
            return GLib.SOURCE_REMOVE;
        });
    }

    _stopSayingWhy() {
        if (this._why) GLib.source_remove(this._why);
        if (this._lockWatch) Main.screenShield.disconnect(this._lockWatch);
        this._why = this._lockWatch = 0;
    }

    // MARK: The program

    /** Anyone may ask for it, as anyone may open a program: it does what the icon of Versailles does. */
    Open() {
        if (this._app) this._app.tell('settings');
        else this._openApp([]);
    }

    StartQuietly() {
        if (!this._app) this._openApp(['--quiet']);
    }

    _openApp(args) {
        this._app = this.start([this._development?.app ?? `${PROGRAMS}VersaillesLinuxApp`, ...args]);
        this._wayBack.began();
    }

    start(argv, terminal) {
        const program = new Program(argv, this, this.metadata['version-name'] ?? '', terminal);
        this._programs.add(program);
        return program;
    }

    /** However the program ended, nothing of it stays. */
    left(program) {
        this._programs.delete(program);
        if (program === this._app) {
            this._app = null;
            if (this._isOn) this._wayBack.left();
        }
        if (!this._isOn) return;
        this._letGo(program);
        this._watchers.delete(program);
        this._movers.delete(program);
        this._updateWatch();
        if (program === this._shower) this._attach(null);
    }

    /** A drag nobody is left to end. */
    _letGo(program) {
        for (const [button, by] of this._held) if (!program || by === program) {
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.RELEASED);
            this._held.delete(button);
        }
    }

    call(program, method, args) {
        if (!Object.hasOwn(METHODS, method)) throw new Error('No such method');
        if (!this._isOn) throw new Error('Nobody is at the computer');
        return METHODS[method].call(this, args, program);
    }

    /**
     * The whole desktop, or only `area` of it already at `scale`: most of the time of a picture goes in writing it down.
     * @returns {{writing: Promise}} once it is painted
     */
    async picture(program, stream, cursor, area, scale) {
        if (!this._isOn) throw new Error('Nobody is at the computer');
        // In the overview the windows are drawn small and elsewhere: what is painted over the passwords would miss them.
        await this._leaveOverview(program, false);
        // It paints before it returns, and only the writing goes on after: what we show is not in it, and does not blink.
        const unseen = paint => {
            program.pictured = GLib.get_monotonic_time();
            return this._ui ? this._ui.whileHidden(paint) : paint();
        };
        if (area) {
            const [x, y, width, height] = area, {FORCE_CURSORS, NO_CURSORS} = Clutter.PaintFlag;
            const texture = unseen(() => global.stage.paint_to_content(new Mtk.Rectangle({x, y, width, height}), scale, null,
                cursor ? FORCE_CURSORS : NO_CURSORS)).get_texture();
            return {writing: new Promise((done, failed) => Shell.Screenshot.composite_to_stream(texture, 0, 0, -1, -1, 1, null, 0, 0, 1, stream, (_s, result) => {
                try { done(Shell.Screenshot.composite_to_stream_finish(result)); } catch (e) { failed(e); }
            }))};
        }
        const camera = new Shell.Screenshot();
        return {writing: new Promise((done, failed) => {
            unseen(() => camera.screenshot(cursor, stream, (_c, result) => {
                try { done(camera.screenshot_finish(result)); } catch (e) { failed(e); }
            }));
        })};
    }

    // MARK: What the person does

    /** The program that shows things on the screen, one at a time. They leave with it. */
    _attach(program, options) {
        this._ui?.destroy();
        this._ui = this._shower = null;
        if (program) {
            this._shower = program;
            this._ui = new Interface((kind, details, life) => {
                if (kind === 'stop') this._letGo(program);
                return program.tell(kind, details, life);
            }, event => this._isOwnInput(event), () => this._updateWatch(), this.path, `${PROGRAMS}AdwaitaSans-Regular.ttf`, options);
        }
    }

    /** The mouse and the keyboard are listened to only while a program asks for it, which is while a request runs: an idle
     *  assistant costs nothing. */
    _updateWatch() {
        const isWatched = this._watchers.size > 0;
        if (isWatched !== !!this._news) {
            this._news?.destroy();
            this._news = isWatched ? new WindowNews((kind, details) => { for (const program of this._watchers) program.tell(kind, details); }) : null;
        }
        if (isWatched) this._rememberDrawings();
        if (this._movers.size === 0) this._movement = null;
        else this._movement ??= new Movement(...global.get_pointer().slice(0, 2));
        // The keys that joined the ones of the shortcut are heard here too.
        const on = isWatched || !!this._ui?.isShortcutDown || !!this._ui?.wantsEscape;
        if (on === !!this._captured) return;
        if (this._captured) global.stage.disconnect(this._captured);
        if (this._active) global.backend.get_core_idle_monitor().remove_watch(this._active);
        this._captured = this._active = 0;
        this._lastScroll = undefined;
        if (!on) return;
        this._captured = global.stage.connect('captured-event', (_stage, event) => {
            this._sawEvent(event);
            return Clutter.EVENT_PROPAGATE;
        });
        this._waitForActivity();
    }

    /** What the windows draw is remembered while a program watches or takes pictures, and for a moment after. */
    _rememberDrawings() {
        this._drawings ??= new Drawings();
        if (this._forgetting) GLib.source_remove(this._forgetting);
        this._forgetting = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 5000, () => {
            if (this._watchers.size > 0) return GLib.SOURCE_CONTINUE;
            this._forgetting = 0;
            this._forgetDrawings();
            return GLib.SOURCE_REMOVE;
        });
    }

    _forgetDrawings() {
        if (this._forgetting) GLib.source_remove(this._forgetting);
        this._forgetting = 0;
        this._drawings?.destroy();
        this._drawings = null;
    }

    _waitForActivity() {
        this._active = global.backend.get_core_idle_monitor().add_user_active_watch(() => {
            this._active = 0;
            const event = Clutter.get_current_event();
            if (event) this._sawEvent(event);
            // A watch tells of one event only.
            GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
                if (this._captured && !this._active) this._waitForActivity();
                return GLib.SOURCE_REMOVE;
            });
        });
    }

    _sawEvent(event) {
        if (event.type() === Clutter.EventType.MOTION) return this._sawMotion(event);
        const kinds = {[Clutter.EventType.KEY_PRESS]: 'key', [Clutter.EventType.BUTTON_PRESS]: 'click', [Clutter.EventType.SCROLL]: 'scroll'};
        let kind = kinds[event.type()];
        if (!kind) return;
        if (this._isOwnInput(event)) return;
        // The hand that clicks may shake: what moves counts from the click.
        if (kind === 'click') this._movement?.put(...event.get_coords());
        if (kind !== 'scroll') this._ui?.joinShortcut(event);
        // Ctrl alone says nothing yet.
        if (kind === 'key' && MODIFIERS.has(event.get_key_symbol())) return;
        // What the person says with it held may be running already.
        if (kind === 'key' && this._ui?.isOfTheShortcut(event)) return;
        if (kind === 'key' && event.get_key_symbol() === Clutter.KEY_Escape) kind = 'escape';
        if (kind === 'escape') this._ui?.escaped();
        if (kind === 'key' && this._ui?.holdsQuestionFocus) return;
        const [x, y] = kind === 'click' || kind === 'scroll' ? event.get_coords() : global.get_pointer();
        // What is done on the pill or in the bar is said by them.
        if (this._ui?.holds(x, y)) return;
        if (kind === 'scroll') {
            const nowMs = GLib.get_monotonic_time() / 1000;
            if (this._lastScroll !== undefined && nowMs - this._lastScroll < SCROLL_AGAIN_MS) return;
            this._lastScroll = nowMs;
        }
        if (kind !== 'scroll') this._touched = GLib.get_monotonic_time();
        for (const program of this._watchers) program.tell(kind, {x, y});
    }

    /** Only while a program asks for it, which is while a request is under way. No movement goes to it but one that passed the
     *  rule of `mouse.js`, and none is a touch of the window that `PlaceAgain` leaves to the person. */
    _sawMotion(event) {
        if (!this._movement) return;
        const [x, y] = event.get_coords();
        if (this._isOwnInput(event)) return this._movement.put(x, y);
        if (!this._movement.moved(x, y, GLib.get_monotonic_time() / 1000) || this._ui?.holds(x, y)) return;
        for (const program of this._movers) program.tell('move', {x, y});
    }

    _isOwnInput(event) {
        return isVirtual(event) && GLib.get_monotonic_time() / 1000 - this._lastInput < OWN_INPUT_MS;
    }

    // MARK: The hand

    _now() {
        this._lastInput = GLib.get_monotonic_time() / 1000;
        return GLib.get_monotonic_time();
    }

    /** Twice: the first move of a session that had no mouse yet stops at the edge of the screen. */
    _go(x, y) {
        this._ui?.letInputThrough();
        // Said here too: not every event of ours is heard back.
        this._movement?.put(x, y);
        for (let i = 0; i < 2; i++) this._pointer.notify_absolute_motion(this._now(), x, y);
    }

    /** The overview takes every click and key; it also opens by itself when the session starts. A question of the system, as
     *  the one for the administrator's password, is only for the person: nothing is pressed, and no picture taken, while one is open.
     *  What is done right after this is for the program that asked, with the person still there. */
    async _leaveOverview(program, forInput = true) {
        const turn = this._turn;
        const check = () => {
            if (!this._isOn || this._turn !== turn || program.isGone) throw new Error('Nobody is there for it any more');
            if (this._systemAsks()) throw new Error('The system is asking the person something');
        };
        check();
        // A menu of the panel left open would take the keys and the clicks.
        if (forInput) Main.panel.menuManager.activeMenu?.close();
        const isFree = () => { if (forInput && Main.modalCount > 0) throw new Error('The shell has the keyboard'); };
        if (!Main.overview.visible) return isFree();
        const hidden = new Promise(done => {
            const signal = Main.overview.connect('hidden', () => {
                Main.overview.disconnect(signal);
                done();
            });
        });
        Main.overview.hide();
        await Promise.race([hidden, later(1000)]);
        // The program in front gets the keyboard back, and says again which field takes text: what comes before is lost.
        await later(250);
        check();
        if (Main.overview.visible) throw new Error('The overview stayed open');
        isFree();
    }

    _systemAsks() { return Main.layoutManager.modalDialogGroup.get_children().some(dialog => dialog.visible); }

    _shown(program) { return program === this._shower ? this._ui : null; }

    _window(id) {
        const window = global.get_window_actors().map(a => a.meta_window).find(w => w.get_id() === id);
        if (!window) throw new Error('No such window');
        return window;
    }
}

const APPS = () => Shell.AppSystem.get_default();
/** When a window is asked to come to the front. The shell's own idea of now may be older than the last key of the person, who has
 *  just typed the request, and then the window stays where it is and a notice says that it is ready. */
const NOW = () => Math.floor(GLib.get_monotonic_time() / 1000) >>> 0;

const METHODS = {
    /** Every window, the one in front first, with the screens and the mouse, all at the same instant. */
    Windows() {
        // Pictures come after it.
        this._rememberDrawings();
        const primary = Main.layoutManager.primaryIndex;
        return {
            windows: global.get_window_actors().reverse().map(describe),
            screens: Main.layoutManager.monitors.map((m, i) => ({
                frame: box(m), primary: i === primary, scale: global.display.get_monitor_scale(i),
            })),
            pointer: global.get_pointer().slice(0, 2),
            overview: Main.overview.visible, asking: this._systemAsks(),
        };
    },

    /** It got to the end of its opening. */
    Opened(_none, program) { if (program === this._app) this._wayBack.opened(); },

    /** When the last picture of this program was painted, and what the windows drew before and after it, in microseconds. */
    Drawn(_none, program) {
        return {now: GLib.get_monotonic_time(), pictured: program.pictured ?? 0, ...this._drawings?.told ?? {since: GLib.get_monotonic_time(), drawn: []}};
    },

    Watch({on, moves}, program) {
        this._watchers[on ? 'add' : 'delete'](program);
        this._movers[on && moves ? 'add' : 'delete'](program);
        this._updateWatch();
    },

    async Move({x, y}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
    },

    async Button({x, y, button, down}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        if (down) this._held.set(button, program);
        else this._held.delete(button);
        this._pointer.notify_button(this._now(), button, down ? Clutter.ButtonState.PRESSED : Clutter.ButtonState.RELEASED);
    },

    async Click({x, y, button, count}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        for (let i = 0; i < count; i++) {
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.PRESSED);
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.RELEASED);
        }
    },

    async Scroll({x, y, dx, dy}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        this._pointer.notify_scroll_continuous(this._now(), dx, dy, Clutter.ScrollSource.WHEEL, Clutter.ScrollFinishFlags.NONE);
    },

    /** Presses the keys in order and lets go of them backwards. */
    async Keys({symbols}, program) {
        await this._leaveOverview(program);
        for (const symbol of symbols) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.PRESSED);
        for (const symbol of symbols.toReversed()) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.RELEASED);
    },

    /** Gives the text to the field that takes input, whole and in any language, as the screen keyboard does. False when no
     *  field told the shell that it takes text. */
    async Commit({text}, program) {
        await this._leaveOverview(program);
        if (!Main.inputMethod.currentFocus) return false;
        this._now();
        Main.inputMethod.commit(text);
        return true;
    },

    async Activate({id}, program) {
        await this._leaveOverview(program);
        Main.activateWindow(this._window(id), NOW());
    },

    /** As its close button: the program may still ask about what was not saved. */
    Close({id}) {
        const window = this._window(id);
        if (!window.can_close()) throw new Error('This window does not close');
        window.delete(NOW());
    },

    /** Puts a window in full screen or takes it out. False when there was nothing to take out: a page or a program may still
     *  fill its own window, and it leaves that with Esc. `byKey` is for browsers: Chrome taken out by the shell leaves its
     *  notice about Esc on the screen for good, and in other programs F11 may be something else. */
    async FullScreen({id, on, byKey}, program) {
        const window = this._window(id);
        if (!on && !window.is_fullscreen()) return false;
        if (on) window.make_fullscreen();
        else if (byKey) await METHODS.Keys.call(this, {symbols: [Clutter.KEY_F11]}, program);
        else window.unmake_fullscreen();
        return true;
    },

    /** Puts a window on a part of its own screen: [x, y, width, height], from 0 to 1, of what the bar of the shell leaves free there, so
     *  that no number falls outside it, whatever the screen and its scale. Without a key: the person may be holding the shortcut to talk,
     *  and Super+Right with Ctrl and Alt down is an arrow for the program; they may also have turned those keys off. A window in full
     *  screen leaves it, a browser's with F11. The answer says why it did not go: "refused", "timeout" or "taken", when the person took
     *  the window in the hand and nothing more is done to it. On a refusal it is as it was. The steps are in `place.js`. `isLeft`, only
     *  for `PlaceAgain`: asked before every move, and once it says so the window stays as it is by then, and the answer is "left". */
    async Place({id, part, byKey}, program, isLeft = () => false) {
        await this._leaveOverview(program, false);
        const window = this._window(id);
        // The person may take the window with the mouse while it moves: the loop stops then, and the app is not told it placed it.
        let grabbed = false;
        const signal = global.display.connect('grab-op-begin', (_display, taken, _op) => {
            if (taken === window) grabbed = true;
        });
        try {
            return await place(window, part, {
                byKey,
                keys: symbols => METHODS.Keys.call(this, {symbols}, program),
                taken: () => grabbed,
                // One that closed meanwhile is no window any more, and asking for it says so.
                isLeft: () => { this._window(id); return isLeft(); },
                scale: global.display.get_monitor_scale(window.get_monitor()),
            });
        } finally {
            global.display.disconnect(signal);
        }
    },

    /** Puts back a window that just opened, whose program changed it after it was placed. Only that one: never another that took its place in
     *  front, as a dialog of the same program. And only while it is the program's: `since` is when it opened, and a click or a key after
     *  that makes it the person's. All of it is asked here, with nothing in between that and the move. `attempt` is what `LeavePlaced`
     *  gives up, and `seen` where the program last heard that the window was. "there" when it never left its place, "changing" when it is
     *  not as it was heard of, and the news is on its way, "put" when it is back, "left" when it was left alone or did not go. */
    async PlaceAgain({id, part, since, attempt, seen}, program) {
        const window = this._window(id);
        const isLeft = () => !this._isOn || this._touched >= since || attempt <= (this._left.get(program) ?? 0)
            || global.display.focus_window !== window || Main.overview.visible || this._systemAsks();
        if (window.is_fullscreen() || isLeft()) return 'left';
        if (isOn(window, spot(window, part), global.display.get_monitor_scale(window.get_monitor()))) return 'there';
        const {x, y, width, height} = window.get_frame_rect();
        if ([x, y, width, height].some((value, i) => value !== seen[i])) return 'changing';
        return await METHODS.Place.call(this, {id, part}, program, isLeft) === true ? 'put' : 'left';
    },

    /** The person said to stop, or asked for something else. */
    LeavePlaced({attempt}, program) { this._left.set(program, attempt); },

    /** Brings a program to the front, opening it first when it is not open. The shell gives it the right to come to the front;
     *  opened by another program, Wayland leaves it behind the others. */
    async Open({app}, program) {
        const found = APPS().lookup_app(app);
        if (!found) throw new Error('No such application');
        await this._leaveOverview(program);
        found.activate_full(-1, NOW());
    },

    async OpenAddress({address, app}, program) {
        if (!/^(https?|mailto):/i.test(address)) throw new Error('Only pages and mail addresses are opened');
        await this._leaveOverview(program);
        const context = global.create_app_launch_context(NOW(), -1);
        const browser = app ? APPS().lookup_app(app)?.get_app_info() : null;
        if (browser) browser.launch_uris([address], context);
        else Gio.AppInfo.launch_default_for_uri(address, context);
    },

    async OpenFolder({folder}, program) {
        const file = Gio.File.new_for_path(folder);
        // Without waiting: a folder of the network that does not answer would stop the whole desktop.
        const kind = await new Promise(done => file.query_info_async('standard::type', Gio.FileQueryInfoFlags.NONE, GLib.PRIORITY_DEFAULT, null, (_f, result) => {
            try { done(file.query_info_finish(result).get_file_type()); } catch { done(null); }
        }));
        if (kind !== Gio.FileType.DIRECTORY) throw new Error('Not a folder');
        await this._leaveOverview(program, false);
        Gio.AppInfo.launch_default_for_uri(file.get_uri(), global.create_app_launch_context(NOW(), -1));
    },

    // MARK: What it shows

    Attach(options, program) { this._attach(program, options); },
    Pill({state, title, detail}, program) { this._shown(program)?.show(state, title, detail); },
    Level({level}, program) { this._shown(program)?.setLevel(level); },
    Ask(question, program) { this._shown(program)?.ask(question); },
    MoreTime({seconds}, program) { this._shown(program)?.giveMoreTime(seconds); },
    Hint({text, isHeard}, program) { this._shown(program)?.setHint(text, isHeard); },
    Invite({text}, program) { this._shown(program)?.setInvitation(text); },
    Answer({text, complete, brief}, program) { this._shown(program)?.showAnswer(text, complete, brief); },
    Say({where, text}, program) { this._shown(program)?.say(where, text); },
    Hide(_none, program) { this._shown(program)?.hide(); },
    Notice(words, program) { return this._shown(program)?.notice(words) ?? false; },
    Microphone(shown, program) { this._shown(program)?.showMicrophone(shown); },
    Highlight(place, program) { this._shown(program)?.highlight(place); },
    Arrow(move, program) { return this._shown(program)?.arrow(move) ?? 0; },
    Bar(options, program) { this._shown(program)?.openBar(options); },
    GiveWay(_none, program) { return this._shown(program)?.giveWay() ?? true; },
    CloseBar(_none, program) { this._shown(program)?.closeBar(); },
    Mentions(found, program) { this._shown(program)?.offerApplications(found); },
    BarStatus({text}, program) { this._shown(program)?.setBarStatus(text); },
    Theme({theme}, program) { this._shown(program)?.setTheme(theme); },
    Shortcut(keys, program) { return this._shown(program)?.setShortcut(keys) ?? false; },

    /** How many times something was copied, never what. */
    Copies() { return this._copies; },

    /** '' for nothing copied, null for something that is not text. */
    async Copied() {
        const board = St.Clipboard.get_default();
        const types = board.get_mimetypes(St.ClipboardType.CLIPBOARD);
        if (!types.length) return '';
        if (!types.some(t => /^text\/plain|^UTF8_STRING$/.test(t))) return null;
        return new Promise(done => board.get_text(St.ClipboardType.CLIPBOARD, (_b, text) => done(text)));
    },
};
