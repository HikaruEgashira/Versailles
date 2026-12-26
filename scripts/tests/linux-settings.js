// Measure the real controls without presenting a window or starting the assistant.
import Adw from 'gi://Adw?version=1';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import System from 'system';
import {Settings, installStyle} from '../../Resources/linux/settings-view.js';
import {Rows, placesMoved} from '../../Resources/linux/settings-rows.js';

Adw.init();
installStyle();
const settings = new Settings(null);
const pages = 'window\tExample\npage\tvoice\tVoice\ngroup\tOne\nrow\tLocal\npage\tgeneral\tGeneral\ngroup\tTwo\nrow\tVersion';
settings.show(pages, 'general');
const {window} = settings;
window.content.allocate(864, 554, -1, null);
function* labels(widget) {
    if (widget instanceof Gtk.Label) yield widget;
    for (let child = widget.get_first_child(); child; child = child.get_next_sibling()) yield* labels(child);
}
const words = [...labels(window.content)];
function bounds(text) {
    const label = words.find(w => w.label === text && w.get_width());
    if (!label) throw new Error(text);
    return label.compute_bounds(window.content)[1];
}
const voice = bounds('Voice'), general = bounds('General'), version = bounds('Version');
if (voice.get_y() !== general.get_y() || voice.get_x() >= general.get_x() || general.get_y() >= version.get_y())
    throw new Error('Both sections must sit side by side above the selected page');

/** Draws one description again and says where each word is. */
function draw(description, page, height = 554) {
    settings.show(description, page);
    window.content.allocate(864, height, -1, null);
    words.splice(0, words.length, ...labels(window.content));
}
function* all(widget, type) {
    if (widget instanceof type) yield widget;
    for (let child = widget.get_first_child(); child; child = child.get_next_sibling()) yield* all(child, type);
}
const place = widget => widget.compute_bounds(window.content)[1];
const middle = box => box.get_y() + box.get_height() / 2;
function check(isRight, what) { if (!isRight) throw new Error(what); }

const close = 'footer_button\twindow.close\tClose\tmain\t\tright';
draw(`window\tExample\npage\tasking\tAsking\ngroup\tAsk before\nrow\tSend\tA message\nswitch\tsend\t1\t\tAsk before that\nrow\tHistory\tOf the browser\nswitch\thistory\t1\n${close}`, 'asking');
const [asked, plain] = [...all(window.content, Gtk.Switch)];
const word = bounds('Ask before that');
check(place(asked).get_x() > bounds('Send').get_x() && word.get_x() - place(asked).get_x() - place(asked).get_width() === 9, 'The word goes after its switch, 9 away, at the end of the row');
check(asked.get_ancestor(Gtk.ListBoxRow).has_css_class('chosen'), 'What is asked before is marked');
check(place(plain).get_x() < bounds('History').get_x() && !plain.get_ancestor(Gtk.ListBoxRow).has_css_class('chosen'), 'Other switches go before their words');
const button = [...all(window.content, Gtk.Button)].find(b => b.name === 'window.close'), end = place(button);
check(Math.abs(end.get_x() + end.get_width() - 822) < 1 && end.get_height() === 32, 'The button that closes stays 42 from the edge');

// The step of the setup has its story at the left, as wide as it says, whatever its rows have.
draw('window\tSetup\nsetup\t6\t7\tStep\t316\tLast\tDone.\nscene\tcalculator\tCalculator\t0\ngroup\tMore\nrow\tA switch with a long name\tAnd a longer explanation, which would take all of the width when nothing held it\nswitch\ta\t0\n'
    + 'footer_button\twelcome.back\tBack\t\t\tleft\nfooter_button\twelcome.next\tNext\tmain\t\tright');
const story = bounds('Last'), key = [...all(window.content, Gtk.Switch)][0], switchName = bounds('A switch with a long name');
check(place(key).get_x() === story.get_x() && switchName.get_x() + switchName.get_width() <= 48 + 316, 'The rows of the last test stay under the story');
const back = place([...all(window.content, Gtk.Button)].find(b => b.name === 'welcome.back'));
check(back.get_width() === 46 && back.get_height() === 46, 'The way back is round');
check(Math.abs(middle(place(key)) - middle(switchName)) <= 1, 'A switch is level with its name');

// The capsule that divides a page is at the left, and the button after it at the right. A note stays under what it explains.
draw('window\tExample\npage\tparts\tParts\ntabs\tpart\tb\ta\tFirst\tb\tSecond\nbutton\tadd\tAdd\ticon\nnote\tWhat it is\nrow\tAlpha\tOne\t\tline\nhandle\tmove:a\tUp\tDown\n'
    + `row\tBeta\tTwo\t\tline\nhandle\tmove:b\tUp\tDown\nrow\tGamma\tThree\t\tline\nhandle\tmove:c\tUp\tDown\nnote\tAbout Gamma\nrow\tDelta\tFour\tcheck\tbare\nswitch\tdelta\t1\t\t\tleft\n${close}`, 'parts');
const named = name => [...all(window.content, Gtk.Widget)].find(w => w.name === name);
const [first, second] = ['First', 'Second'].map(title => [...all(named('part'), Gtk.ToggleButton)].find(b => b.label === title));
check(!first.active && second.active, 'The capsule shows the choice');
const line = place(named('part')), plus = place(named('add'));
check(line.get_x() === 24 && Math.abs(plus.get_x() + plus.get_width() - 840) < 1 && Math.abs(middle(line) - middle(plus)) <= 1, 'The capsule and its button share a line');
check(bounds('Gamma').get_y() < bounds('About Gamma').get_y() && bounds('About Gamma').get_y() < bounds('Delta').get_y(), 'A note is under its row');
check(place(named('delta')).get_x() < bounds('Delta').get_x(), 'A switch of the left side is there');

// A row that is dragged changes places with those it passes, and says how many.
const list = named('move:a').get_ancestor(Rows), [alpha, beta, gamma] = list.all, moves = [];
check(list.all.length === 3, 'Rows with a line touch each other');
check(placesMoved([50, 50, 50], 0, 20) === 0 && placesMoved([50, 50, 50], 0, 60) === 1 && placesMoved([50, 50, 50], 2, -110) === -2, 'It counts the places');
named('move:a').versaillesMove = places => moves.push(places);
const controllers = list.observe_controllers();
const hand = Array.from({length: controllers.get_n_items()}, (_none, i) => controllers.get_item(i)).find(c => c instanceof Gtk.GestureDrag), grip = named('move:a').compute_bounds(list)[1];
hand.emit('drag-begin', bounds('Alpha').get_x(), 10);
check(!list.lifted, 'Only the handle takes a row');
const wasAt = bounds('Alpha').get_x();
hand.emit('drag-begin', grip.get_x() + grip.get_width() / 2, middle(grip));
check(list.lifted === alpha, 'The handle takes its row');
list.lift = 0;
list.allocate(list.get_width(), list.get_height(), -1, null);
const raised = alpha.compute_bounds(list)[1];
check(raised.get_x() === -8 && raised.get_width() === list.get_width() + 16 && bounds('Alpha').get_x() === wasAt, 'Its card goes 8 past the others at each side, and its words stay');
hand.emit('drag-update', 0, 1000);
check(list.moved === 2 && list.away.get(alpha) === beta.get_height() + gamma.get_height(), 'It stays inside its list');
hand.emit('drag-end', 0, 1000);
check(moves.join() === '2', 'It says how many places it moved');
list.motion?.skip();
list.forget();

// The column at the left of a step, with its ring.
draw('window\tSetup\nsetup\t2\t7\tStep\t226\tAllow\tWhat it needs.\ncolumn\tleft\nring\t1\t2\tOne of two\nbutton\tagain\tCheck again\ncolumn\tright\nrow\tMicrophone\tTo hear\tcheck\tline\nstatus\tok\tAllowed', null);
check(place(named('again')).get_x() === 48 && bounds('Microphone').get_x() > 48 + 226, 'Each side has what is its own');


// The shortcut is drawn, and a screen reader says it.
draw(`window\tExample\npage\tshortcut\tShortcut\ngroup\tShortcut\nkeys\tCtrl\tAlt\tSpace\n${close}`, 'shortcut');
const drawnKeys = settings.keycaps;
check(Gtk.test_accessible_has_role(drawnKeys, Gtk.AccessibleRole.IMG) && Gtk.test_accessible_has_property(drawnKeys, Gtk.AccessibleProperty.LABEL), 'The keys have a name');

// What the program says while a row is in the hand waits for it to be let go.
const rowsOf = detail => `window\tExample\npage\torder\tOrder\nrow\tAlpha\t${detail}\t\tline\nhandle\torder:a\tUp\tDown\nrow\tBeta\tTwo\t\tline\nhandle\torder:b\tUp\tDown\n${close}`;
draw(rowsOf('One'), 'order');
const held = named('order:a').get_ancestor(Rows), taken = named('order:a').compute_bounds(held)[1], said = [];
named('order:a').versaillesMove = places => said.push(places);
check(held.take(taken.get_x() + 5, middle(taken)), 'The row is in the hand');
draw(rowsOf('Another'), 'order');
check(named('order:a').get_ancestor(Rows) === held && Rows.held === held, 'The page stays while a row is in the hand');
held.follow(1000);
held.drop();
check(said.join() === '1' && !Rows.held, 'The move is not lost');
held.forget();
check(held.take(taken.get_x() + 5, middle(taken)), 'It is taken again');
draw(rowsOf('The last'), 'order');
held.drop();
window.content.allocate(864, 554, -1, null);
words.splice(0, words.length, ...labels(window.content));
check(bounds('The last').get_y() > 0 && named('order:a').get_ancestor(Rows) !== held, 'What came meanwhile is drawn when it goes back to its place');

// A key is here only while the program says that it was typed and not saved.
const secretPage = (typed, detail) => `window\tExample\npage\tkeys\tKeys\t${detail}\nrow\tKey\nsecret\tkey\t${typed}\tPaste it\n${close}`;
draw(secretPage(0, 'a'), 'keys');
named('key').text = 'invented-key';
named('key').emit('activate');
draw(secretPage(1, 'b'), 'keys');
check(named('key').text === 'invented-key', 'A key that was typed stays in its field');
draw(secretPage(0, 'c'), 'keys');
draw(secretPage(1, 'd'), 'keys');
check(named('key').text === '', 'A key does not come back after the program let it go');

// Nothing of a page stays after it is drawn again.
const everything = i => `window\tExample\npage\tall\tAll\t${i}\ntabs\tpart\tb\ta\tFirst\tb\tSecond\nrow\tAlpha\tOne\t\tline\nhandle\tmove:a\tUp\tDown\nstatus\tkey\tSaved\nring\t1\t2\tOne of two\n`
    + 'group\tTyped\nrow\tKey\nsecret\tkey\t0\tPaste it\nrow\tName\ntext\tname\tAna\t200\tName\nrow\tLong\nparagraph\tlong\tWords\t3\tWrite\n'
    + 'row\tModel\nsearch\tmodel\ta\tSearch\tof\tNone\t3\nitem\ta\tOne\nitem\tb\tTwo\nrow\tList\nlist\tlist\ta\t100\nitem\ta\tOne\n'
    + 'group\tChosen\noption\ttheme\tdark\t1\tDark\tAlways\t\tdark\tHearing\noption\tvoice\tcloud\t1\tCloud\tFar\t\t\t\tcloud\tbare\nrow\tAsk\tBefore\nswitch\task\t1\t\tAsk before\n'
    + `group\tShortcut\nkeys\tCtrl\tAlt\tSpace\nrow\tNew\tHold it\nrecorder\tshortcut\tClick\tPress\twide\tAny\nscene\tcalendar\tCalendar\tFRI\x1fMove it\nscene\tcalculator\tCalculator\t1\nscene\tcompletion\n${close}`;
const passed = [], TIMES = 5;
for (let i = 0; i <= TIMES; i++) {
    if (i) for (const piece of all(settings.drawn.get('all').widget, Gtk.Widget)) passed.push(new WeakRef(piece));
    draw(everything(i), 'all');
}
words.length = 0;
for (let i = 0; i < 5; i++) {
    await new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, 20, () => {
        done();
        return GLib.SOURCE_REMOVE;
    }));
    System.gc();
}
const now = new Set(all(settings.drawn.get('all').widget, Gtk.Widget)), left = passed.map(ref => ref.deref()).filter(piece => piece && !now.has(piece));
check(passed.length > 100 * TIMES && !left.length, `Pieces of the old pages are still here: ${left.map(piece => piece.constructor.name).join()}`);

// What is missing is said in one line where there is room, and the button of them all is right under them.
draw(`window\tExample\npage\tpermissions\tPermissions\nrow\tMicrophone\tOptional\t\tline\nstatus\tplain\tNo microphone was found here\nbutton\topen\tOpen\nrow\tScreen\tNeeded\tcheck\tline\nstatus\tok\tAllowed\ngroup\t\nbutton\tagain\tCheck again\n${close}`, 'permissions');
const missing = words.find(w => w.label === 'No microphone was found here'), lastRow = place(named('open').get_ancestor(Rows)), again = place(named('again'));
check(missing.get_layout().get_line_count() === 1, 'What is missing is in one line');
check(again.get_x() === 24 && again.get_y() - lastRow.get_y() - lastRow.get_height() === 10, 'The button of all the rows is right under them');

