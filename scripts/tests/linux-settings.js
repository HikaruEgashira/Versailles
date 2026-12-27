// Measure the real controls without presenting a window or starting the assistant.
import Adw from 'gi://Adw?version=1';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import System from 'system';
import {Settings, installStyle} from '../../Resources/linux/settings-view.js';
import {gleam, guideGlass, keysIn} from '../../Resources/linux/settings-art.js';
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
for (const id of ['welcome.back', 'welcome.next']) {
    const drawn = [...all(window.content, Gtk.Button)].find(b => b.name === id);
    check(Gtk.test_accessible_has_property(drawn, Gtk.AccessibleProperty.LABEL) && !Gtk.test_accessible_has_relation(drawn, Gtk.AccessibleRelation.LABELLED_BY), `The drawn button ${id} has a name of its own`);
}
check(Math.abs(middle(place(key)) - middle(switchName)) <= 1, 'A switch is level with its name');

// The test by voice: what to say, large, and the way without speaking under it. The card of what was heard keeps its place whatever it says.
const tested = (title, detail, sign, surface) => draw('window\tSetup\nsetup\t6\t7\tStep\t316\tLast\tHold it and say:\nrequest\t“Open it”\ncolumn\tleft\nrow\t\t\t\tbare\nbutton\twelcome.demo\tWithout speaking\tquiet\t\nrow\tHistory\t\t\tbare\nswitch\thistory\t0\t\t\tleft\nnote\tOnly here\tswitch\n'
    + `column\tright\nkeys\tCtrl\tAlt\tSpace\nrow\t${title}\t${detail}\t${sign}\t${surface}`, null);
tested('Hold the keys', 'Let go at the end.', 'microphone', 'said');
const wordsOf = label => words.find(w => w.label === label), heardCard = label => place(wordsOf(label).get_ancestor(Gtk.ListBox));
check(['Last', 'Hold it and say:', '“Open it”', 'Without speaking', 'History'].every((label, i, all) => !i || bounds(all[i - 1]).get_y() < bounds(label).get_y()), 'What to say is over the way without speaking');
check(wordsOf('“Open it”').has_css_class('to-say') && wordsOf('Hold it and say:').has_css_class('hold'), 'What to say is large');
check(['Hold the keys', 'Let go at the end.'].every(label => wordsOf(label).accessible_role === Gtk.AccessibleRole.STATUS), 'Each change of the card is said');
const waits = heardCard('Hold the keys');
tested('Listening…', 'Keep holding.', 'microphone', 'heard');
check(['Listening…', 'Keep holding.'].every(label => wordsOf(label).accessible_role === Gtk.AccessibleRole.LABEL), 'Nothing is said over who is speaking');
tested('Working it out…', '', 'voice', 'heard');
const works = heardCard('Working it out…');
check(works.get_y() === waits.get_y() && works.get_height() === waits.get_height(), 'The card stays where it was');
// What a switch does is said with it.
const history = [...all(window.content, Gtk.Switch)][0];
check(Gtk.test_accessible_has_property(history, Gtk.AccessibleProperty.DESCRIPTION) && bounds('Only here').get_y() > bounds('History').get_y(), 'What it does is under the switch, and said with it');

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
// Three keys are as large as the two of the Mac, and in the column of a step as large as it lets them be.
const three = ['Ctrl', 'Alt', 'Espaço'], inStep = keysIn(424, three);
check(keysIn(drawnKeys.get_width(), three).scale === 1, `The keys have the whole page: ${drawnKeys.get_width()}`);
check(inStep.widths.join() === '88,88,210' && inStep.whole * inStep.scale === 400, 'The keys fill the column of a step');

// The word of what is asked before is of a middle weight, and the words of a theme start where the Mac's do.
draw(`window\tExample\npage\task\tAsk\nrow\tSend\tA message\nswitch\task\t1\t\tFirst ask me\noption\ttheme\tdark\t1\tNight\tAlways\t\tdark\tHearing\n${close}`, 'ask');
const askBefore = words.find(one => one.label === 'First ask me');
check(askBefore.get_pango_context().get_font_description().get_weight() === 500, 'What is asked before has the weight of the Mac');
const pick = place(named('themedark')), card = place(named('themedark').get_ancestor(Gtk.ListBox));
check(pick.get_x() - card.get_x() === 14 && bounds('Night').get_x() - pick.get_x() - pick.get_width() === 16, 'The circle of a theme and its words stand where the Mac has them');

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
draw(secretPage(0, 'made before the program heard it'), 'keys');
check(named('key').text === 'invented-key', 'A page made before the key was heard does not take it');
draw(secretPage(1, 'b'), 'keys');
check(named('key').text === 'invented-key', 'A key that was typed stays in its field');
draw(secretPage(0, 'c'), 'keys');
draw(secretPage(1, 'd'), 'keys');
check(named('key').text === '', 'A key does not come back after the program let it go');
const noField = detail => `window\tExample\npage\tkeys\tKeys\t${detail}\nrow\tNo field\n${close}`;
named('key').text = 'invented-key';
named('key').emit('activate');
draw(noField('made before the program heard it'), 'keys');
draw(secretPage(1, 'e'), 'keys');
check(named('key').text === 'invented-key', 'A key just said is still there when its field comes back');
draw(noField('f'), 'keys');
draw(secretPage(1, 'g'), 'keys');
check(named('key').text === '' && !named('key').placeholder_text.includes('Paste'), 'One that was heard does not stay after its field is gone, and the field says that there is one');
draw(secretPage(0, 'h'), 'keys');
check(named('key').placeholder_text === 'Paste it', 'With none typed the field asks for one');
named('key').text = 'invented-key';
named('key').emit('activate');
draw(noField('i'), 'keys');
draw(secretPage(0, 'j').replace('row\tKey', 'group\tAnother provider\nrow\tKey'), 'keys');
check(named('key').text === '', 'The field of another provider does not get it');
draw(secretPage(1, 'k'), 'keys');
check(named('key').text === '', 'Nor does it come back after that');

// The window goes down to its widest row and no further.
const least = () => window.content.measure(Gtk.Orientation.HORIZONTAL, -1)[0];
draw(`window\tExample\npage\tkeys\tKeys\npage\tvoices\tVoices\ngroup\tOffline\tNo internet\twords\nrow\tModel\tFast.\tvoice\nstatus\taccent\trecommended for this computer\nbutton\tget\tDownload\n${close}`, 'voices');
check(words.find(w => w.label === 'recommended for this computer').get_layout().get_line_count() === 1, 'What is recommended is in one line where there is room');
settings.drawn.get('voices').layout(true);
check(least() <= 320, `What is recommended goes to another line before it is cut, not ${least()}`);
settings.drawn.get('voices').layout(false);
draw(`window\tExample\npage\tkeys\tKeys\npage\tvoices\tVoices\nrow\tTest\nbutton\tpaid\tA real call, which may cost a few cents more\n${close}`, 'voices');
check(least() > 320 && window.width_request === least(), 'The window is as wide as its widest row at least');
draw(noField('l'), 'keys');
// The toolkit ends the program when it lays the buttons at the bottom in less than they take.
const complaints = [];
GLib.log_set_writer_func((_level, fields) => {
    const message = new TextDecoder().decode(fields.MESSAGE);
    if (message.includes('size_allocate')) complaints.push(message);
    return GLib.LogWriterOutput.HANDLED;
});
window.content.allocate(1, 554, -1, null);
GLib.log_set_writer_default();
check(!complaints.length, `Nothing is laid in less than no room: ${complaints}`);
window.content.allocate(864, 554, -1, null);

// The glass can be asked to draw before its window is on the screen, or with no window at all.
for (const isInside of [false, true]) {
    const all = guideGlass(new Gtk.Label({label: 'Inside'})), glass = all.get_child(), around = isInside ? new Gtk.Window({child: all}) : null;
    all.allocate(400, 300, -1, null);
    const snapshot = new Gtk.Snapshot();
    glass.vfunc_snapshot(snapshot);
    check(glass.get_width() === 400 && !snapshot.to_node(), 'It waits for the window');
    around?.destroy();
}

// The rim of the guide shines most where its edge looks at the light, and what is inside it does not.
check(gleam(516, 1, 0, -1, 1) > 0.8 && gleam(60, 1, 0, -1, 1) < 0.4 && gleam(516, 24, 0, -1, 24) < 0.001, 'The rim shines over its light');

// What is said on the page has its links after it, and its note near.
draw(`window\tExample\npage\tkeys\tKeys\nrow\tIt needs a key.\t\t\tbare\nrow\t\tGet a key:\t\tbare\nbutton\tget\tExample\tlink\nnote\tOne is free.\nrow\tAlpha\tOne\t\tline\nbutton\tprovider.edit:a\tEdit\n${close}`, 'keys');
const before = bounds('Get a key:'), link = place(named('get')), needs = bounds('It needs a key.');
check(Math.abs(link.get_x() - before.get_x() - before.get_width() - 14) <= 1 && Math.abs(middle(link) - middle(before)) <= 2, 'A link follows its words');
check(before.get_y() - needs.get_y() - needs.get_height() <= 8 && bounds('One is free.').get_y() - before.get_y() - before.get_height() <= 8, 'What is said of the key stays together');

// Every row of the step of the voice keeps its name, and only the wave has none.
draw('window\tSetup\nsetup\t3\t7\tStep\t268\tVoice\tChoose one.\nrow\t\t\t\tbare\nlevel\nbutton\ttest\tTest\nrow\tModel\tFast\tvoice\nbutton\tget\tDownload\nrow\t\tSilent\t\tbare\nswitch\tsilent\t1\t\t\tleft', null);
check(bounds('Model').get_x() > 48 + 268 && place(named('silent')).get_x() < bounds('Silent').get_x(), 'The models and the switch are there');

// All of a provider is in one card, with what goes for all of them after it.
draw(`window\tExample\npage\tproviders\tProviders\nrow\t\tWho decides\t\tbare\ngroup\tOmega\nbutton\tprovider.back\tList\tlink\nrow\tActive\tNot saved\nstatus\tkey\tKey saved\nswitch\tprovider.edit.enabled\t1\nrow\tAddress\thttps://example.test/v1\nrow\tKey\tKept here\nsecret\tprovider.edit.key\t0\tNew key\nrow\tWhere\thttps://example.test/keys\nbutton\tprovider.keyPage:a\tGet a key\tlink\n`
    + `row\tModel\t\ntext\tprovider.edit.model\talpha-1\t260\tName\nbutton\tprovider.edit.models\tList models\nrow\t\tTesting saves\nbutton\tprovider.edit.test\tTest\nbutton\tprovider.edit.save\tSave\tmain\nrow\tReal call\tIt is paid\nbutton\tprovider.edit.paidTest\tTest with money\nrow\t\tThey hear you\t\tbare\n${close}`, 'providers', 900);
const inCard = name => named(name).get_ancestor(Gtk.ListBoxRow), theCard = inCard('provider.back'), keyField = place(named('provider.edit.key')), nameField = place(named('provider.edit.model'));
check(['provider.edit.enabled', 'provider.edit.key', 'provider.keyPage:a', 'provider.edit.model', 'provider.edit.save', 'provider.edit.paidTest'].every(name => inCard(name) === theCard), 'The editor is one card');
check(!words.find(w => w.label === 'They hear you').get_ancestor(Gtk.ListBox) && bounds('They hear you').get_y() > place(named('provider.edit.paidTest')).get_y(), 'What goes for all of them is after the card');
check(place(named('provider.back')).get_x() < bounds('Omega').get_x() && place(named('provider.edit.enabled')).get_x() < bounds('Active').get_x() && Math.abs(middle(bounds('Active')) - middle(bounds('Omega'))) < 2, 'The way back, the name and the switch are in one line');
check(keyField.get_width() > 760 && bounds('Kept here').get_y() > keyField.get_y() && place(named('provider.edit.models')).get_x() > nameField.get_x() + nameField.get_width(), 'The key takes the width, and the model leaves room for its button');
check(place(named('provider.edit.save')).get_x() < place(named('provider.edit.test')).get_x() && bounds('Testing saves').get_x() > place(named('provider.edit.test')).get_x(), 'Whoever saves comes first, and what the test does last');
check(!words.some(w => ['Address', 'Where', 'Real call', 'Not saved'].includes(w.label)), 'The buttons and the address say it by themselves');

// What no choice changes is written on the page, with no card, under its lock.
draw(`window\tExample\npage\tasking\tAsking\ngroup\tAsk before\nrow\tSend\tA message\nswitch\tsend\t1\t\tAsk\nnote\tFor what you asked\ngroup\tAlways blocked\t\tlock\nrow\t\tPasswords\t\tbare\nnote\tNobody turns it off\n${close}`, 'asking');
const heading = words.find(w => w.label === 'Always blocked'), blocked = words.find(w => w.label === 'Passwords');
check(heading.get_prev_sibling() instanceof Gtk.DrawingArea && !heading.get_prev_sibling().has_css_class('mark'), 'The lock is before the title, with no circle');
check(!blocked.get_ancestor(Gtk.ListBox) && blocked.has_css_class('strong') && words.find(w => w.label === 'Nobody turns it off').has_css_class('caption'), 'What is blocked is in no card, and the smaller words come after it');

// The words of the person and the name are each one card, and what comes after has its own.
draw(`window\tExample\npage\tvoice\tVoice\ngroup\tWords\t\twords\nrow\t\tNames it mishears\nrow\t\t\t\tjoined\ntext\twords\t\t200\tType\nbutton\twords.add\tAdd\t\ttyped\nrow\t\t\t\tjoined\nbutton\twords.remove:Figma\tRemove Figma\tchip\t\tFigma\t\nbutton\twords.remove:Linear\tRemove Linear\tchip\t\tLinear\t1\n`
    + `group\tBy voice\t\tvoice\nrow\tListen\tIt waits for its name\nswitch\twake.enabled\t0\t\t\tleft\nrow\tPhrases\tOnly at the start\t\tparted\nbutton\twake.phrase.add\tMore\tadd\nbutton\twake.phrase.restore\tSuggested\nrow\t\t\t\tjoined\ntext\twake.phrase:1\tVersailles\t260\tName\tPhrase 1\nbutton\twake.phrase.remove:1\tRemove\ticon\t\t\uE738\nrow\tHow easily\t\t\tjoined\ntabs\twake.sensitivity\ta\ta\tHard\tb\tEasy\nrow\tGo on\tWith no name\t\tparted\nswitch\tfollowUp.enabled\t0\t\t\tleft\nrow\tTime (seconds)\t5–300\t\tinline\ntext\tfollowUp.seconds\t60\t66\t\t\toff\nrow\tLevel\tOf the sound\nbutton\tvoice.micTest\tTest\n${close}`, 'voice', 900);
const cardOf = name => named(name).get_ancestor(Gtk.ListBoxRow), typed = place(named('words'));
check(cardOf('words') === cardOf('words.remove:Linear') && cardOf('wake.enabled') === cardOf('wake.phrase:1') && cardOf('voice.micTest') !== cardOf('wake.enabled'), 'What goes together is in one card');
check(typed.get_y() > bounds('Names it mishears').get_y() && typed.get_width() > 600 && place(named('wake.phrase:1')).get_width() > 600, 'The fields are under their words and take the width');
const minus = place(named('wake.phrase.remove:1').child);
const softness = named('wake.phrase.remove:1').child.get_color().alpha;
check(Math.abs(softness - .51) < .01 || Math.abs(softness - .55) < .01, `The minus is as soft as on the Mac, not ${softness}`);
check(minus.get_width() === 16 && minus.get_height() === 16, 'What takes a phrase away is in a circle, as large as on the Mac');
check(place(named('wake.phrase:1')).get_height() === 34 && typed.get_height() === 34, `A field is as high as on the Mac, not ${typed.get_height()}`);
check(place(named('words.remove:Figma')).get_y() === place(named('words.remove:Linear')).get_y(), 'The words are side by side');
check(!words.some(w => w.label === 'Phrase 1'), 'A phrase is not numbered');
check(cardOf('words.remove:Linear') && named('words.remove:Linear').get_parent().has_css_class('lit') && !named('words.remove:Figma').get_parent().has_css_class('lit'), 'Only the word written again is lit');
check(Gtk.test_accessible_has_property(named('words.remove:Figma'), Gtk.AccessibleProperty.LABEL), 'What takes a word away has a name');
const seconds = place(named('followUp.seconds')), called = bounds('Time (seconds)'), range = bounds('5–300');
check(cardOf('followUp.seconds') === cardOf('wake.enabled') && !named('followUp.seconds').sensitive && seconds.get_width() <= 80, `The seconds are a narrow field, off with their switch, and not ${seconds.get_width()} wide`);
check(called.get_x() < seconds.get_x() && seconds.get_x() < range.get_x() && Math.abs(middle(called) - middle(seconds)) <= 2 && Math.abs(middle(range) - middle(seconds)) <= 2, 'Their name, the field and the range share a line');
check(words.find(w => w.label === 'Time (seconds)').get_layout().get_line_count() === 1, 'Their name is in one line');
const parts = [...all(cardOf('wake.enabled'), Gtk.Separator)].map(one => middle(place(one)));
check(parts.length === 2 && parts[0] < bounds('Phrases').get_y() && parts[1] > bounds('How easily').get_y() && parts[1] < bounds('Go on').get_y(), 'Only what the program parts has a line before it');
check(!named('words.add').sensitive, 'There is nothing to add yet');
named('words').text = 'Notion';
check(named('words.add').sensitive, 'What was written can be added');
named('words').emit('activate');
named('words').text = 'GitHub, Figma,';
check(!named('words').text && !named('words.add').sensitive, 'A comma ends the word, and the field is ready for the next one');

// The shortcut in use is said by the keys, and at the end of the title.
const taking = '\nkeys\tCtrl\tSpace\nrow\tHold it\nstatus\tcurrent\tCtrl+Space\nrecorder\tshortcut\tClick\tPress\twide\tAny';
draw(`window\tExample\npage\tshortcut\tShortcut${taking}\n${close}`, 'shortcut');
check(Math.abs(middle(bounds('Ctrl+Space')) - middle(bounds('Hold it'))) <= 2, 'The page of the shortcut says it beside the title');
draw(`window\tSetup\nsetup\t5\t7\tStep\t316\tShortcut\tHold it.${taking}`, null);
check(Math.abs(middle(bounds('Ctrl+Space')) - middle(bounds('Hold it'))) <= 2, 'The setup says it beside the title');

// Nothing of a page stays after it is drawn again.
const everything = i => `window\tExample\npage\tall\tAll\t${i}\ntabs\tpart\tb\ta\tFirst\tb\tSecond\nrow\tAlpha\tOne\t\tline\nhandle\tkeep:a\tUp\tDown\nstatus\tkey\tSaved\nring\t1\t2\tOne of two\n`
    + 'group\tTyped\nrow\tKey\nsecret\tkey\t0\tPaste it\nrow\tName\ntext\tname\tAna\t200\tName\nrow\tLong\nparagraph\tlong\tWords\t3\tWrite\n'
    + 'row\tModel\nsearch\tmodel\ta\tSearch\tof\tNone\t3\nitem\ta\tOne\nitem\tb\tTwo\nrow\tList\nlist\tlist\ta\t100\nitem\ta\tOne\n'
    + 'group\tChosen\noption\ttheme\tdark\t1\tDark\tAlways\t\tdark\tHearing\noption\tvoice\tcloud\t1\tCloud\tFar\t\t\t\tcloud\tbare\nrow\tAsk\tBefore\nswitch\task\t1\t\tAsk before\n'
    + 'group\tWords\t\twords\nrow\t\tNames\ntext\twords\t\t200\tType\nbutton\twords.add\tAdd\t\ttyped\nrow\t\t\t\tjoined\nbutton\twords.remove:Figma\tRemove\tchip\t\tFigma\t\ngroup\tBy voice\t\tvoice\nrow\tListen\tTo the name\nswitch\twake.enabled\t0\t\t\tleft\nrow\t\tGet a key:\t\tbare\nbutton\tget\tExample\tlink\n'
    + `group\tShortcut\nkeys\tCtrl\tAlt\tSpace\nrow\tNew\tHold it\nrecorder\tshortcut\tClick\tPress\twide\tAny\nscene\tcalendar\tCalendar\tFRI\x1fMove it\nscene\tcalculator\tCalculator\t1\nscene\tcompletion\n${close}`;
const passed = [], TIMES = 5;
for (let i = 0; i <= TIMES; i++) {
    if (i) for (const piece of all(settings.drawn.get('all').widget, Gtk.Widget)) passed.push(new WeakRef(piece));
    draw(everything(i), 'all');
    // A row that was in the hand goes too.
    const hold = named('keep:a').get_ancestor(Rows), at = named('keep:a').compute_bounds(hold)[1];
    check(hold.take(at.get_x() + 5, middle(at)), 'The row is taken');
    hold.drop();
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

