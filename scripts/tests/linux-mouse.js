// Which movements of the mouse the extension tells of, by the `extension.js` itself with stand-ins for what only the shell has.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {Movement} from '../../Resources/linux/versailles@versailles.dev/mouse.js';

const check = (is, said) => { if (!is) throw new Error(said); };

// 1. The rule of Windows.
{
    const movement = new Movement(100, 100);
    const at = [[102, 101, 0], [99, 100, 10], [103, 102, 20], [100, 100, 30]];
    check(at.every(([x, y, now]) => !movement.moved(x, y, now)), 'A tremor is no movement');
    check(!movement.moved(100, 100, 40), 'Nor an event that goes nowhere');
    check(movement.moved(108, 100, 50), 'Six points away it is one');
    check(!movement.moved(130, 100, 60), 'Told again only after a moment');
    check(movement.moved(150, 100, 100), 'and then it is');
    movement.put(400, 400);
    check(!movement.moved(402, 401, 110), 'From where it was put, a tremor is none');
}
{
    const movement = new Movement(0, 0);
    check([2, 4].every((x, i) => !movement.moved(x, 0, i * 10)) && movement.moved(6, 0, 20), 'Small steps without rest add up');
    check([8, 10, 12, 14].every((x, i) => !movement.moved(x, 0, 1000 * (i + 1))), 'Those with a rest between them do not');
}

async function extension() {
    const folder = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/versailles@versailles.dev');
    const [, bytes] = folder.get_child('extension.js').load_contents(null);
    globalThis.standIns = {
        Gio, GLib, Extension: class {}, NAME: 'dev.versailles.Test',
        Clutter: {EventType: {KEY_PRESS: 1, BUTTON_PRESS: 2, MOTION: 3, SCROLL: 4}, KEY_Escape: 27, KEY_Shift_L: 100, KEY_ISO_Level3_Shift: 99},
        isVirtual: event => event.isOfAProgram, WindowNews: class { destroy() {} }, Drawings: class { destroy() {} },
        Main: {overview: {visible: false}, layoutManager: {modalDialogGroup: {get_children: () => []}}},
    };
    const source = `const {${Object.keys(globalThis.standIns)}} = globalThis.standIns;\n`
        + `import {Movement} from '${folder.get_child('mouse.js').get_uri()}';\n`
        + new TextDecoder().decode(bytes).replace(/^import .*$/gm, '');
    const file = `${GLib.dir_make_tmp('versailles-mouse-XXXXXX')}/extension.js`;
    GLib.file_set_contents(file, source);
    return (await import(GLib.filename_to_uri(file, null))).default;
}

const Versailles = await extension();
globalThis.global = {
    get_pointer: () => [100, 100, 0],
    stage: {connect: () => 1, disconnect: () => {}},
    backend: {get_core_idle_monitor: () => ({add_user_active_watch: () => 1, remove_watch: () => {}})},
};

/** A request under way: the extension with a program that asked to be told. */
function watched(moves = true) {
    const told = [], program = {tell: kind => told.push(kind)};
    const shell = Object.assign(Object.create(Versailles.prototype), {
        _isOn: true, _watchers: new Set(), _movers: new Set(), _lastInput: 0, _touched: 0, _rememberDrawings() {},
        _pointer: {notify_absolute_motion() {}},
    });
    shell.call(program, 'Watch', {on: true, moves});
    const event = (type, x, y, isOfAProgram, keySymbol = 65) => ({type: () => type, get_coords: () => [x, y], get_key_symbol: () => keySymbol, isOfAProgram});
    return {shell, program, told,
        move: (x, y, isOfAProgram = false) => shell._sawEvent(event(3, x, y, isOfAProgram)),
        click: (x, y) => shell._sawEvent(event(2, x, y, false)),
        key: (symbol = 65) => shell._sawEvent(event(1, 0, 0, false, symbol)),
        scroll: (x, y, isOfAProgram = false) => shell._sawEvent(event(4, x, y, isOfAProgram))};
}

const wait = ms => GLib.usleep(ms * 1000);

// 2. A real movement is told, a tremor is not, and it is no touch of the window that `PlaceAgain` leaves to the person.
{
    const {shell, told, move} = watched();
    move(102, 101);
    move(100, 100);
    check(told.length === 0, `A tremor told: ${told}`);
    move(140, 100);
    check(`${told}` === 'move', `A movement: ${told}`);
    check(shell._touched === 0, 'A movement is no touch');
}

// 3. What the program moves is not the person: neither its events, nor a tremor where it left the mouse, heard or not.
{
    const {shell, told, move} = watched();
    shell._go(500, 400);
    move(500, 400, true);
    move(300, 200, true);
    move(302, 201);
    check(told.length === 0, `Its own movement told: ${told}`);
    shell._go(700, 500);
    move(702, 501);
    check(told.length === 0, `A tremor where it left the mouse, with no event of its own heard: ${told}`);
    wait(300);
    move(740, 501);
    check(`${told}` === 'move', `The person after it: ${told}`);
}

// 4. A click and a key go on being told, and a hand that shakes as it clicks moves nothing.
{
    const {told, move, click, key} = watched();
    click(300, 300);
    move(302, 301);
    key();
    check(`${told}` === 'click,key', `Click and key: ${told}`);
}

// 5. Without a request under way, as while a window is kept in its place, no movement is told. Once it ends, none either.
{
    const {shell, program, told, move, click} = watched(false);
    move(400, 400);
    click(400, 400);
    check(`${told}` === 'click', `No request: ${told}`);
    shell.call(program, 'Watch', {on: true, moves: true});
    move(200, 200);
    shell.call(program, 'Watch', {on: false, moves: false});
    move(600, 600);
    check(`${told}` === 'click,move', `After it: ${told}`);
}

// 6. On the pill the movement is the pill's.
{
    const {shell, told, move} = watched();
    shell._ui = {holds: x => x < 200, isShortcutDown: false, wantsEscape: false};
    move(150, 100);
    check(told.length === 0, `Over the pill: ${told}`);
    wait(50);
    move(260, 100);
    check(`${told}` === 'move', `Out of it: ${told}`);
}

// 7. A real scroll is told as scroll without touching _touched or joining a held shortcut; the program's own scroll and one over the pill are ignored, and a click still joins the shortcut.
{
    const {shell, told, scroll, click} = watched();
    const joined = [];
    shell._ui = {holds: x => x < 200, isShortcutDown: true, wantsEscape: false, joinShortcut: ev => joined.push(ev.type())};
    scroll(300, 300);
    check(`${told}` === 'scroll', `Real scroll: ${told}`);
    check(shell._touched === 0, 'A scroll is no touch of PlaceAgain');
    check(joined.length === 0, `Scroll joined shortcut: ${joined}`);
    scroll(150, 100);
    check(`${told}` === 'scroll', `Scroll over pill: ${told}`);
    shell._now();
    scroll(300, 300, true);
    check(`${told}` === 'scroll', `Own scroll: ${told}`);
    click(300, 300);
    check(`${joined}` === '2', `Click did not join shortcut: ${joined}`);
    check(`${told}` === 'scroll,click', `Click after scroll: ${told}`);
}

// 8. Pressing the configured shortcut key does not tell a key intervention; ordinary keys still do.
{
    const {shell, told, key} = watched();
    shell._ui = {holds: () => false, holdsQuestionFocus: false, isOfTheShortcut: ev => ev.get_key_symbol() === 32, joinShortcut() {}, escaped() {}};
    key(32);
    check(told.length === 0, `Shortcut key told: ${told}`);
    key(65);
    check(`${told}` === 'key', `Ordinary key: ${told}`);
}

// 9. Keys pressed while an open question pill holds keyboard focus do not count as intervention; Escape still does.
{
    const {shell, told, key} = watched();
    shell._ui = {holds: () => false, holdsQuestionFocus: true, isOfTheShortcut: () => false, joinShortcut() {}, escaped() {}};
    key(65);
    check(told.length === 0, `Question pill key told: ${told}`);
    key(27);
    check(`${told}` === 'escape', `Escape with question focus: ${told}`);
    shell._ui.holdsQuestionFocus = false;
    key(65);
    check(`${told}` === 'escape,key', `Key after focus left pill: ${told}`);
}

// 10. Scroll events within 100 ms are throttled to one; a scroll after 100 ms is told.
{
    const {shell, told, scroll} = watched();
    shell._ui = {holds: () => false, holdsQuestionFocus: false, isOfTheShortcut: () => false, joinShortcut() {}, escaped() {}};
    scroll(300, 300);
    scroll(300, 300);
    check(`${told}` === 'scroll', `Burst scroll throttled: ${told}`);
    wait(110);
    scroll(300, 300);
    check(`${told}` === 'scroll,scroll', `Scroll after 100 ms: ${told}`);
}

print('linux-mouse: all 10 cases passed');
