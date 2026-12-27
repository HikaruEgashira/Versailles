// The keys that call Versailles, as they move: down, still down, up, and given up because something else joined them. What each
// means, a tap or a hold, is decided by the program (`ShortcutHold.swift`).
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

// How often the held keys are looked at. The shell tells nothing when Ctrl or Alt comes up before the other key.
const LOOK_MS = 16;
const {CONTROL_MASK, MOD1_MASK, SHIFT_MASK, SUPER_MASK} = Clutter.ModifierType;
const MASKS = new Map([[Clutter.KEY_Control_L, CONTROL_MASK], [Clutter.KEY_Control_R, CONTROL_MASK], [Clutter.KEY_Alt_L, MOD1_MASK],
    [Clutter.KEY_Alt_R, MOD1_MASK], [Clutter.KEY_Meta_L, MOD1_MASK], [Clutter.KEY_Meta_R, MOD1_MASK], [Clutter.KEY_Shift_L, SHIFT_MASK],
    [Clutter.KEY_Shift_R, SHIFT_MASK], [Clutter.KEY_Super_L, SUPER_MASK], [Clutter.KEY_Super_R, SUPER_MASK]]);

const isRepeated = event => !!(event?.get_flags() & Clutter.EventFlags.FLAG_REPEATED);

export class Shortcut {
    /**
     * @param {(phase: string, about?: number, at?: number) => ?number} tell says how the keys moved and when, and gives the number of
     *     what was said. The first bar of a session takes long to draw, and a tap read after it is still a tap. For a press, null when
     *     it was for something else: nothing more is said of it
     * @param {(event: Clutter.Event) => boolean} isOwnInput whether the program itself pressed them
     */
    constructor(tell, isOwnInput) {
        this._tell = tell;
        this._isOwnInput = isOwnInput;
        this._actions = new Map();
        this._isDown = false;
        global.display.connectObject(
            'accelerator-activated', (_d, action) => { if (this._actions.has(action)) this._down(Clutter.get_current_event()); },
            'accelerator-deactivated', (_d, action) => { if (this._actions.has(action)) this._end('released', Clutter.get_current_event()?.get_time_us()); }, this);
    }

    destroy() {
        this._end('cancelled');
        global.display.disconnectObject(this);
        this._letGo();
    }

    /** False when another program has the keys: the ones before stay. */
    set(accelerator) {
        const {TRIGGER_RELEASE} = Meta.KeyBindingFlags;
        const action = global.display.grab_accelerator(accelerator, TRIGGER_RELEASE);
        if (action === Meta.KeyBindingAction.NONE) return [...this._actions.values()].includes(accelerator);
        this._end('cancelled');
        this._letGo();
        this._actions.set(action, accelerator);
        const {NORMAL, OVERVIEW, POPUP} = Shell.ActionMode;
        Main.wm.allowKeybinding(Meta.external_binding_name_for_action(action), NORMAL | OVERVIEW | POPUP);
        return true;
    }

    get isDown() { return this._isDown; }

    /** Whatever they were held for was stopped. */
    giveUp() { this._end('cancelled'); }

    /** A key or a button that was pressed: any but the last one of the shortcut makes it something else. */
    joined(event) {
        // The input method gives back late, in the bar, the Ctrl and the Alt that came before it.
        if (event.get_time_us() <= this._at) return;
        if (event.type() !== Clutter.EventType.KEY_PRESS || event.get_key_code() !== this._key) this._end('cancelled', event.get_time_us());
    }

    /** A key came up. Of Ctrl or Alt before the last one, nobody else says when. */
    cameUp(event) {
        if (event.get_time_us() > this._at && this._held & MASKS.get(event.get_key_symbol())) this._end('released', event.get_time_us());
    }

    /** Whether it is still the last key of the shortcut, held on after the others came up: it writes nothing where the bar opened. */
    isLeftOver(event) {
        if (event.get_key_code() !== this._typed) return false;
        if (event.type() === Clutter.EventType.KEY_PRESS && isRepeated(event)) return true;
        this._typed = null;
        return false;
    }

    /** The last key of the shortcut, as it goes down or still down: held to talk, it comes again and again, and it is not somebody typing. */
    isHeld(event) {
        return event.get_key_code() === this._typed && (this._isDown || isRepeated(event))
            // Seen here before the shell says that it is the shortcut.
            || this._actions.has(global.display.get_keybinding_action(event.get_key_code(), event.get_state()));
    }

    _letGo() {
        for (const action of this._actions.keys()) {
            Main.wm.allowKeybinding(Meta.external_binding_name_for_action(action), Shell.ActionMode.NONE);
            global.display.ungrab_accelerator(action);
        }
        this._actions.clear();
    }

    _down(event) {
        if (isRepeated(event)) {
            if (this._isDown && this._press) this._tell('repeated', this._press);
            return;
        }
        // Up without a word from the shell: a dialog of the system took the keyboard meanwhile.
        this._end('released', this._cameUp ?? event?.get_time_us());
        if (event && this._isOwnInput(event)) return;
        this._isDown = true;
        this._key = this._typed = event?.get_key_code();
        this._at = event?.get_time_us() ?? 0;
        this._press = this._tell('pressed', undefined, this._at);
        // As they were when it was pressed. A quick tap may be over by now.
        const held = this._held = (event?.get_state() ?? 0) & (CONTROL_MASK | MOD1_MASK | SHIFT_MASK | SUPER_MASK);
        this._look = GLib.timeout_add(GLib.PRIORITY_DEFAULT, LOOK_MS, () => {
            if ((global.get_pointer()[2] & held) === held) return GLib.SOURCE_CONTINUE;
            // The event itself may be a moment behind, and knows better when it was.
            if (!this._cameUp) {
                this._cameUp = GLib.get_monotonic_time();
                return GLib.SOURCE_CONTINUE;
            }
            this._look = 0;
            this._end('released', this._cameUp);
            return GLib.SOURCE_REMOVE;
        });
    }

    _end(phase, at) {
        if (!this._isDown) return;
        this._isDown = false;
        this._cameUp = null;
        if (this._look) GLib.source_remove(this._look);
        this._look = 0;
        this._tell(phase, this._press, at);
    }
}
