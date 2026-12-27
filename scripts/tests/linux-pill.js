// Where the pill hangs, how its corners turn and what the bar does with its words, worked out without a desktop.
import Gio from 'gi://Gio';
import {smooth} from '../../Resources/linux/versailles@versailles.dev/look.js';
import {follow, inField, letters, marked, outside, room, spoken, units} from '../../Resources/linux/versailles@versailles.dev/marks.js';
import {FIELD, below} from '../../Resources/linux/versailles@versailles.dev/motion.js';

const check = (is, said) => { if (!is) throw new Error(said); };
// A screen of 1280 under a panel of 32, with the notice of GNOME in the middle of it.
const notice = {left: 390, top: 32, width: 500, height: 110}, at = change => below({...notice, ...change}, 640, 32);
check(32 + 36 + at({}) === 32 + 110 + 12, 'The pill hangs right under the notice');
check(at({height: 180}) === at({}) + 70, 'It goes lower for a notice that opens');
check(at({height: 0}) === 0, 'It stays where it was with no notice');
check(at({height: 10}) === 0, 'It never goes up');
check(at({left: 970, width: 300}) === 0, 'A notice beside it is left alone');
check(at({left: 900, width: 370}) > 0, 'One that reaches it is not');
check(at({top: 1112}) === 0 && at({top: -900}) === 0, 'Nor is one on another screen in the way');

// The tags of the bar. What is written, with each tag in brackets: `[2]` stands on two blanks.
const written = said => {
    const tags = [];
    let text = '';
    for (const part of said.split(/(\[\d\])/)) {
        const stands = part.match(/^\[(\d)\]$/) ? room(Number(part[1])) : null;
        if (stands) tags.push({at: text.length, size: stands.length, name: `App${tags.length + 1}`});
        text += stands ?? part;
    }
    return {text, tags};
};
const {text, tags} = written('abre [2] e [3].'), [first, second] = tags;
const edit = (from, to, put, caret = from + put.length) => follow(text, text.slice(0, from) + put + text.slice(to), caret, tags);
const names = left => left.tags.map(({name}) => name).join();
const whole = left => left.tags.every(({at, size}) => left.text.slice(at, at + size) === room(size - 2));

let left = edit(0, 0, 'por favor ');
check(names(left) === 'App1,App2' && whole(left) && !left.cuts.length && left.caret === 10, 'Tags move with what is typed before them');
left = edit(first.at + first.size, first.at + first.size, '!');
check(names(left) === 'App1,App2' && whole(left) && left.text.includes('!'), 'What is typed against a tag leaves it whole');
left = edit(first.at + first.size - 1, first.at + first.size, '');
check(names(left) === 'App2' && whole(left) && left.text === written('abre  e [3].').text && left.caret === 5, 'Backspace takes the whole tag');
left = edit(first.at, first.at + 1, '');
check(names(left) === 'App2' && whole(left) && left.text === written('abre  e [3].').text && left.caret === 5, 'And so does Delete');
left = edit(first.at + 2, second.at + 2, 'x');
check(names(left) === '' && left.text === 'abre x.' && left.caret === 6, 'A selection takes every tag it touches');
left = edit(0, text.length, '');
check(names(left) === '' && left.text === '' && !left.cuts.length, 'Nothing is left of nothing');
left = edit(0, 0, `a${room(2)}\ufffc`);
check(names(left) === 'App1,App2' && whole(left) && left.text.startsWith('a\u00a0\u00a0abre') && left.caret === 3, 'A pasted tag is only letters');
const twins = written('[2][2]');
left = follow(twins.text, twins.text.slice(twins.tags[1].size), 0, twins.tags);
check(names(left) === 'App2' && whole(left), 'Of two tags that look the same, the one at the caret left');

check(outside(first.at + 1, first.at, tags) === first.at + first.size && outside(first.at + 3, first.at + first.size, tags) === first.at, 'The caret goes over a tag');
check(outside(first.at, 0, tags) === first.at && outside(2, 0, tags) === 2, 'And stays where there is none');

const read = marked(text, second.at + second.size, tags);
check(read.text === 'abre \ufffc e \ufffc.' && read.caret === 10, 'The program reads one mark for each');
check(marked(text, 3, tags).caret === 3 && inField(3, tags) === 3 && inField(9, tags) === second.at && inField(5, tags) === first.at, 'And its places are found in the field');
check(spoken(text, 0, text.length, tags) === 'abre @App1 e @App2.' && spoken(text, 0, first.at + 1, tags).startsWith('abre \u2063'), 'It is copied as a person reads it');
check(letters('a😀b', 3) === 2 && units('a😀b', 2) === 3 && units('a😀b', -1) === 4, 'A drawing is one letter for the field');

// The corners of the bar turn as those of the Mac: from further away than an arc, and through nearly the same middle.
const drawn = (width, height, radius) => {
    const points = [], put = (...all) => points.push(all.slice(-2)), arcs = [];
    smooth({newPath() {}, closePath() {}, moveTo: put, lineTo: put, curveTo: put, arc: (...all) => arcs.push(all)}, 0, 0, width, height, radius);
    return {points, arcs};
};
const bar = drawn(420, 116, 28);
check(!bar.arcs.length && bar.points.every(([x, y]) => x >= 0 && x <= 420 && y >= 0 && y <= 116), 'The path stays in its surface');
check([[420 - 42.8, 0], [420, 42.8], [420, 116 - 42.8], [420 - 42.8, 116], [42.8, 116], [0, 116 - 42.8], [0, 42.8], [42.8, 0]]
    .every(([x, y]) => bar.points.some(([a, b]) => Math.hypot(a - x, b - y) < 0.1)), 'It leaves each side where the Mac does');
check(bar.points.slice(0, -1).every(([x, y], i) => Math.hypot(bar.points[i + 1][0] - x, bar.points[i + 1][1] - y) < 420 - 85), 'It goes round without crossing itself');
check(drawn(350, 56, 28).arcs.length === 4, 'The pill has no room for them, and is two half circles');

// The Mac's editor is 368 wide, and leaves 2 at each side of the words (`lineFragmentPadding`).
const [, style] = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/versailles@versailles.dev/stylesheet.css').load_contents(null);
const side = Number(new TextDecoder().decode(style).match(/^\.versailles-entry[^{]*\{[^}]*padding: \d+px (\d+)px/m)[1]);
check(FIELD.width - 2 - 2 * side === 368 - 2 * 2, 'Long words go on in the next line where they do on the Mac');
