// How the pill moves: the Mac's `DobraMotion` (`DobraLayout.swift`), with its curves and its times. All of it is worked out from the
// moment asked for, so what interrupts a movement goes on from what is on the screen. In seconds and points.

/** The capsule's own height, and its width as it lands. */
export const CAPSULE = 56;
/** How far under the edge the capsule stops. */
export const FALL = 36;
export const MOST_WIDE = 640;

export const BAR_WIDTH = 420;
/** Where the person types: its width with its outline, and what is around the words. */
export const FIELD = {width: 392, padding: 12, above: 10};

/** As high as its words, from one line to where it scrolls instead. */
export const fieldHeight = words => Math.min(132, Math.max(46, words));

/** How much lower what hangs from `edge`, around `middle`, has to be for a notice of the system to be read and clicked above it. */
export function below(notice, middle, edge) {
    const bottom = notice.top + notice.height, half = MOST_WIDE / 2;
    const isBeside = notice.left >= middle + half || notice.left + notice.width <= middle - half;
    // Of a screen above this one, or below it.
    const isElsewhere = bottom <= edge || notice.top > edge + FALL + CAPSULE;
    return !notice.height || isBeside || isElsewhere ? 0 : Math.max(0, bottom + 12 - edge - FALL);
}

const within = (value, least, most) => Math.min(most, Math.max(least, value));

export function ease(value) {
    const t = within(value, 0, 1);
    return t * t * (3 - 2 * t);
}

export function spring(seconds, response, damping) {
    const t = Math.max(0, seconds) * 2 * Math.PI / response, f = Math.sqrt(1 - damping * damping);
    return 1 - Math.exp(-damping * t) * (Math.cos(f * t) + damping / f * Math.sin(f * t));
}

export class Motion {
    /**
     * `asked`: when it was asked for. `start` is earlier when it goes on from a drop already on the screen.
     * `inPlace`: fades where the capsule is, without the drop. `faceWidth`: what the words were laid out for.
     */
    constructor({start, fromWidth, toWidth, opening = false, closing = false, reduced = false, fromHeight = CAPSULE, toHeight = CAPSULE,
        asked = start, fromOpacity = null, fromContent = 1, inPlace = false, faceWidth = null}) {
        Object.assign(this, {start, fromWidth, toWidth, opening, closing, reduced, fromHeight, toHeight, asked, fromOpacity, fromContent, inPlace, faceWidth});
    }

    /** From what is on the screen now, which may be a movement half done, or nothing. */
    static to(previous, now, width, {height = CAPSULE, closing = false, reduced = false, inPlace = false} = {}) {
        const frame = previous?.at(now), drop = reduced ? null : frame?.drop ?? null, opening = !closing && (!previous || drop !== null);
        const elapsed = drop === null ? 0 : closing ? 0.265 + (0.49 - drop) / 1.25 : drop;
        return new Motion({
            start: now - elapsed, asked: now, opening, closing, reduced,
            fromWidth: opening ? CAPSULE : frame?.width ?? CAPSULE, toWidth: closing ? CAPSULE : width,
            fromHeight: frame?.height ?? height, toHeight: closing ? CAPSULE : height,
            fromOpacity: drop === null ? frame?.opacity ?? null : null, fromContent: frame?.content ?? 1,
            // A drop on the screen is never swapped for a fade.
            inPlace: inPlace && !reduced && drop === null && (opening || closing),
            faceWidth: closing ? previous?.contentWidth ?? null : null,
        });
    }

    get contentWidth() { return this.faceWidth ?? (this.closing ? this.fromWidth : this.toWidth); }

    get duration() { return this.reduced ? 0.16 : this.closing ? 0.657 : this.opening ? 0.85 : 0.38; }

    /** From `start` until the words can be read. */
    get readableDelay() { return this.closing ? 0 : this.reduced || this.inPlace ? 0.16 : this.opening ? 0.62 : 0.16; }

    /** `drop`: how far the drop is, in its own time, or null once it is a capsule. `offset`: how much higher than its place. */
    at(now) {
        const {closing, opening, fromWidth, toWidth} = this, t = Math.max(0, now - this.start), fade = ease(t / 0.16);
        const frame = {height: this._height(now), drop: null, offset: 0};
        if (this.reduced) return {...frame, width: closing ? fromWidth : toWidth, opacity: closing ? 1 - fade : fade, content: 1};
        if (this.inPlace) return {...frame, width: closing ? fromWidth : toWidth, opacity: closing ? (this.fromOpacity ?? 1) * (1 - fade) : fade, content: closing ? this.fromContent : 1};
        const drop = closing ? 0.49 - Math.max(0, t - 0.265) * 1.25 : opening ? t : 0.49;
        const age = opening ? t - 0.42 : closing ? this._shrinking(now) : t;
        // It spreads before it lands. What is left of the spring ends with no speed before the movement does.
        const sprung = spring(age, opening ? 0.41281 : closing ? 0.28 : 0.32, opening ? 0.96 : closing ? 0.9 : 0.84);
        const settle = opening ? ease((t - 0.64) / (this.duration - 0.64)) : t >= this.duration ? 1 : 0;
        const width = Math.max(CAPSULE, fromWidth + (toWidth - fromWidth) * (sprung + (1 - sprung) * settle));
        // A capsule caught half faded in goes on to whole from there.
        const shown = opening || closing ? 1 : (this.fromOpacity ?? 1) + (1 - (this.fromOpacity ?? 1)) * fade;
        const inDrop = drop < 0.49 ? Math.max(0, drop) : null;
        return {
            ...frame, width, drop: inDrop, offset: inDrop === null ? 0 : 64 * (ease(inDrop / 0.46) - 1),
            opacity: shown * ease((drop - 0.305) / 0.185),
            content: closing ? this.fromContent * (1 - ease((now - this.asked) / 0.1)) : ease(age / (opening ? this.readableDelay - 0.42 : 0.16)),
        };
    }

    /** It goes back to the capsule's together with the width, before the drop goes up. */
    _height(now) {
        const {fromHeight, toHeight, reduced, closing} = this;
        if (fromHeight === toHeight || (reduced && closing)) return fromHeight;
        if (reduced) return toHeight;
        return toHeight + (fromHeight - toHeight) * (1 - (closing ? ease(this._shrinking(now) / 0.2) : ease((now - this.start) / 0.24)));
    }

    /** Closing, the capsule keeps its size until its words are nearly gone. */
    _shrinking(now) { return Math.max(0, now - this.asked - 0.05 * this.fromContent); }
}

/** One length on the spring of an answer (`DobraSpring`): a new target goes on from where the length is and from how fast it goes. */
export class Spring {
    static LASTS = 0.6;

    constructor(value, start = 0) { Object.assign(this, {target: value, start, away: 0, speed: 0}); }

    move(target, now) {
        if (target === this.target) return;
        const {value, speed} = this._state(now);
        Object.assign(this, {target, start: now, away: value - target, speed});
    }

    at(now) { return this._state(now).value; }

    _state(now) {
        const t = Math.max(0, now - this.start), {target, away, speed} = this;
        if (t >= Spring.LASTS || (!away && !speed)) return {value: target, speed: 0};
        const omega = 2 * Math.PI / 0.34, decay = 0.9 * omega, wave = omega * Math.sqrt(1 - 0.9 * 0.9), b = (speed + decay * away) / wave;
        const envelope = Math.exp(-decay * t), c = Math.cos(wave * t), s = Math.sin(wave * t);
        // The last of it is gone before the movement ends, as in `Motion`.
        const rest = 1 - ease((t - 0.4) / (Spring.LASTS - 0.4));
        return {
            value: target + envelope * (away * c + b * s) * rest,
            speed: envelope * ((b * wave - decay * away) * c - (away * wave + decay * b) * s) * rest,
        };
    }
}

/** How high the bar `i` of the voice is. `level`: 0 to 1. */
export function barHeight(i, level, time, reduced) {
    if (reduced) return i % 2 ? 7 : 16;
    return 28 * (0.12 + 0.88 * level * (0.55 + 0.26 * Math.sin(i * 0.85 + time * 10) + 0.19 * Math.cos(i * 2.2 - time * 15.4)));
}
