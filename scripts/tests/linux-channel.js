// The private way of the extension, with the real `channel.js` and no GNOME Shell: each program it starts asks one thing and is answered.
// `gjs -m scripts/tests/linux-channel.js`; started by the test with `ask`, it is the program.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import System from 'system';
// Not a dynamic import: after an `await` here the main loop would hold back every promise of the channel.
import {Program} from '../../Resources/linux/versailles@versailles.dev/channel.js';

const PROGRAMS = 40;

if (System.programArgs[0] === 'ask') {
    const stream = Gio.Socket.new_from_fd(3).connection_factory_create_connection();
    const bus = Gio.DBusConnection.new_sync(stream, null, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT, null, null);
    const answer = bus.call_sync(null, '/dev/versailles/Shell', 'dev.versailles.Shell', 'Call',
        new GLib.Variant('(ss)', ['Windows', '{}']), null, Gio.DBusCallFlags.NONE, 5000, null);
    System.exit(answer.deepUnpack()[0] === '"here"' ? 0 : 1);
}

// What only the shell has.
globalThis.global = {create_app_launch_context: () => ({get_environment: () => GLib.get_environ()})};
const hands = {call: () => 'here', picture: () => {}, left: () => {}};
const [self] = GLib.filename_from_uri(import.meta.url);
const loop = new GLib.MainLoop(null, false);
let answered = 0;
const next = () => {
    // As in the shell, where what the last program left behind is thrown away at any time.
    System.gc();
    const {process} = new Program(['gjs', '-m', self, 'ask'], hands, '');
    process.wait_async(null, () => {
        if (process.get_if_exited() && process.get_exit_status() === 0 && ++answered < PROGRAMS) next();
        else loop.quit();
    });
};
next();
loop.run();

// What the keys did counts from when they moved, and not from when a busy shell read it. A time of another clock is not believed.
const read = GLib.get_monotonic_time(), told = new Program(['true'], hands, '');
for (const at of [read - 300_000, undefined, 0, read + 60e6, read - 60e6]) told.tell('gesture', {phase: 'pressed'}, {at});
const [late, ...others] = told._early.map(message => JSON.parse(message));
const isTimed = late.at === read - 300_000 && late.until >= read + 1_500_000 && others.every(({at}) => at >= read && at < read + 5e6);
if (!isTimed) print('a key is told with the wrong time');
print(`${answered} of ${PROGRAMS} programs answered`);
System.exit(answered === PROGRAMS && isTimed ? 0 : 1);
