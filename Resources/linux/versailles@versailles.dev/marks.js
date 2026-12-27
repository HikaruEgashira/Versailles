// Where the programs tagged with `@` stand in what is written, worked out without a desktop. The field takes nothing but letters, so
// each one stands in it as blank room as wide as its drawing, between two letters that are not seen. An attribute of the text would not
// do: the field drops them all while an accent waits for its letter. The program counts each tag as a single mark (`AppMentionComposer`).
const EDGE = '\u2063', BLANK = '\u00a0', MARK = '\ufffc';

/** The room of a tag, `count` blanks wide. */
export const room = count => EDGE + BLANK.repeat(count) + EDGE;

/** The field counts letters, and JavaScript halves of them. */
export const letters = (text, at) => [...text.slice(0, at)].length;
export const units = (text, count) => count < 0 ? text.length : [...text].slice(0, count).join('').length;

/**
 * What an edit left. A tag that was touched leaves whole, and `cuts` is what is still in the field of it.
 * @param {string} before
 * @param {string} after
 * @param {number} caret where it is now: the same letter twice in a row does not tell which one left
 * @param {{at: number, size: number}[]} tags in the order they stand
 */
export function follow(before, after, caret, tags) {
    const shorter = Math.min(before.length, after.length), moved = after.length - before.length;
    let start = 0, end = 0;
    while (start < Math.min(shorter, caret) && before[start] === after[start]) start++;
    while (end < shorter - start && before.at(-1 - end) === after.at(-1 - end)) end++;
    const from = before.length - end, isWhole = tag => tag.at + tag.size <= start || tag.at >= from, torn = tags.filter(tag => !isWhole(tag));
    const leaves = i => i < start ? torn.some(tag => i >= tag.at)
        : i >= from + moved ? torn.some(tag => i - moved < tag.at + tag.size)
        // Pasted, they would be a tag of nothing.
        : after[i] === EDGE || after[i] === MARK;
    const cuts = [];
    let text = '';
    for (let i = 0; i < after.length; i++) {
        if (!leaves(i)) text += after[i];
        else if (cuts.at(-1)?.[1] === i) cuts.at(-1)[1]++;
        else cuts.push([i, i + 1]);
    }
    const now = at => at - cuts.reduce((all, [a, b]) => all + Math.max(0, Math.min(at, b) - a), 0);
    return {text, cuts, caret: now(caret), tags: tags.filter(isWhole).map(tag => ({...tag, at: now(tag.at >= from ? tag.at + moved : tag.at)}))};
}

/** A tag is one thing: the caret goes over it, and never into it. */
export function outside(caret, last, tags) {
    const tag = tags.find(({at, size}) => caret > at && caret < at + size);
    if (!tag) return caret;
    const end = tag.at + tag.size;
    if (last <= tag.at) return end;
    return last >= end || caret - tag.at < end - caret ? tag.at : end;
}

/** As the program reads it, with one mark for each tag. */
export function marked(text, caret, tags) {
    let read = '', last = 0, moved = caret;
    for (const {at, size} of tags) {
        read += text.slice(last, at) + MARK;
        last = at + size;
        if (caret >= last) moved -= size - 1;
    }
    return {text: read + text.slice(last), caret: moved};
}

/** From a place in what the program reads to the one in the field. */
export const inField = (at, tags) => tags.reduce((all, tag) => all > tag.at ? all + tag.size - 1 : all, at);

/** As a person reads it. */
export const spoken = (text, from, to, tags) => tags.filter(({at, size}) => at >= from && at + size <= to).reverse()
    .reduce((all, {at, size, name}) => `${all.slice(0, at - from)}@${name}${all.slice(at + size - from)}`, text.slice(from, to));
