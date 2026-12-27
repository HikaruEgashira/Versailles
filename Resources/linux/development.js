// Only for who builds Versailles, and never in the package: beside `extension.js`, it lets a program of the folder below be started from
// a terminal with the way to this shell that only the installed app has, and draws the pill for a picture (`docs/arquitetura/linux.md`).
import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {PROGRAMS} from './extension.js';

const PATH = '/dev/versailles/Development';
// Read once, as in `channel.js`.
const INTERFACE = Gio.DBusInterfaceInfo.new_for_xml(`<node><interface name="dev.versailles.Development"><method name="Run">
  <arg type="as" direction="in" name="command"/><arg type="s" direction="in" name="folder"/>
  <arg type="h" direction="in" name="input"/><arg type="h" direction="in" name="output"/><arg type="h" direction="in" name="errors"/>
  <arg type="i" direction="out" name="status"/>
</method><method name="Draw">
  <arg type="s" direction="in" name="scene"/><arg type="s" direction="in" name="wall"/><arg type="s" direction="in" name="picture"/>
  <arg type="s" direction="out" name="places"/>
</method></interface></node>`);
const SIGTERM = 15;
// What a scene may ask for: only what draws.
const DRAWS = new Set(['Pill', 'Level', 'Ask', 'MoreTime', 'Hint', 'Invite', 'Answer', 'Hide', 'Highlight', 'Arrow', 'Bar', 'BarStatus', 'CloseBar', 'Theme', 'Notice', 'Microphone']);

const later = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    done();
    return GLib.SOURCE_REMOVE;
}));

export class Development {
    constructor(extension) {
        this._extension = extension;
        // Given to the shell itself when the session starts.
        this._folder = GLib.getenv('VERSAILLES_SHELL_TRUSTS') || PROGRAMS;
        this._object = Gio.DBusExportedObject.wrapJSObject(INTERFACE, this);
        this._object.export(Gio.DBus.session, PATH);
    }

    destroy() { this._object.unexport(); }

    /** The app to open: the one just built, when there is one. */
    get app() {
        const built = `${this._folder}VersaillesLinuxApp`;
        return GLib.file_test(built, GLib.FileTest.IS_EXECUTABLE) ? built : null;
    }

    RunAsync([command, folder], invocation) {
        try {
            const file = Gio.File.new_for_path(command[0]).get_path();
            if (![PROGRAMS, this._folder].some(f => file.startsWith(f))) throw new Error('Not of the folder of Versailles');
            const files = invocation.get_message().get_unix_fd_list().steal_fds();
            const {process} = this._extension.start(command, {files, folder});
            const caller = Gio.bus_watch_name_on_connection(Gio.DBus.session, invocation.get_sender(), Gio.BusNameWatcherFlags.NONE, null,
                () => process.send_signal(SIGTERM));
            process.wait_async(null, () => {
                Gio.bus_unwatch_name(caller);
                invocation.return_value(new GLib.Variant('(i)', [process.get_if_exited() ? process.get_exit_status() : 1]));
            });
        } catch (e) {
            invocation.return_dbus_error('dev.versailles.Development.Failed', `${e.message ?? e}`);
        }
    }
    /**
     * What a scene looks like, without an app and without the desktop of who draws it: over a wall of one colour, as a PNG.
     *
     * `scene`: what the app would ask, in order, and between two of them how many ms to wait:
     * `[["Pill", {"state": 2}], 900, ["Ask", {"id": "a", "summary": "Enviar?", "seconds": 20}], 1100]`.
     * Answers where each thing is by then: `{"pill": {"x", "y", "width", "height", "opacity"}}`.
     */
    async DrawAsync([scene, wall, picture], invocation) {
        const extension = this._extension, nobody = {tell: () => 0};
        const [isColour, colour] = Cogl.Color.from_string(wall);
        const behind = new Clutter.Actor({background_color: colour, width: global.stage.width, height: global.stage.height});
        const hadWhoShows = extension._shower;
        try {
            if (hadWhoShows) throw new Error('Close the app first: it is showing its own');
            if (!isColour || colour.alpha !== 255) throw new Error('The wall hides the desktop: it has to be one whole colour');
            extension.call(nobody, 'Attach', {portuguese: true, icon: false});
            const ui = extension._ui;
            Main.layoutManager.uiGroup.insert_child_below(behind, ui._layer);
            // The glass, too, must see only the wall, never a window on the developer's desktop.
            for (const piece of [ui._pill, ui._microphone, ui._bar]) piece._glass.wall = behind;
            for (const step of JSON.parse(scene)) {
                if (typeof step === 'number') await later(step);
                else if (DRAWS.has(step[0])) extension.call(nobody, ...step);
                else throw new Error(`${step[0]} draws nothing`);
            }
            const places = Object.fromEntries([['pill', ui._pill.actor], ['microphone', ui._microphone.actor], ['bar', ui._bar.actor], ['arrow', ui._cursor._sprite], ['target', ui._target._box]].filter(([, a]) => a.visible).map(([name, a]) => {
                const [x, y] = a.get_transformed_position(), [width, height] = a.get_transformed_size();
                return [name, {x, y, width, height, opacity: a.opacity}];
            }));
            const file = Gio.File.new_for_path(picture).replace(null, false, Gio.FileCreateFlags.PRIVATE, null), camera = new Shell.Screenshot();
            await new Promise((done, failed) => camera.screenshot(false, file, (_c, result) => {
                try { done(camera.screenshot_finish(result)); } catch (e) { failed(e); }
            }));
            file.close(null);
            invocation.return_value(new GLib.Variant('(s)', [JSON.stringify(places)]));
        } catch (e) {
            invocation.return_dbus_error('dev.versailles.Development.Failed', `${e.message ?? e}`);
        } finally {
            // An app that came meanwhile keeps what is its own.
            if (extension._shower === nobody) extension._attach(null);
            behind.destroy();
        }
    }
}
