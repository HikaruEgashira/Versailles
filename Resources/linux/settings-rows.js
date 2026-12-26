// Rows that touch each other, and that change places when they are dragged by the handle: `ProviderReorderCoordinator` on the Mac.
import Adw from 'gi://Adw?version=1';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Graphene from 'gi://Graphene';
import Gsk from 'gi://Gsk?version=4.0';
import Gtk from 'gi://Gtk?version=4.0';

/** How far the one in the hand goes past the others at each side, and how much larger it is. Its words stay where they were. */
const LIFTED = {side: 8, scale: .015};

/** One under the other, each away from its place as much as `away` says. */
const Places = GObject.registerClass(class VersaillesPlaces extends Gtk.LayoutManager {
    vfunc_get_request_mode() { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

    vfunc_measure(rows, orientation, forSize) {
        let least = 0, natural = 0;
        for (const row of rows.all) {
            const [min, nat] = row.measure(orientation, forSize);
            if (orientation === Gtk.Orientation.VERTICAL) {
                least += min;
                natural += nat;
            } else {
                least = Math.max(least, min);
                natural = Math.max(natural, nat);
            }
        }
        return [least, natural, -1, -1];
    }

    vfunc_allocate(rows, width) {
        let y = 0;
        for (const row of rows.all) {
            const side = row === rows.lifted ? LIFTED.side : 0, whole = width + 2 * side, [height] = row.measure(Gtk.Orientation.VERTICAL, whole);
            const scale = side ? 1 + LIFTED.scale * rows.lift : 1, middle = new Graphene.Point({x: width / 2, y: y + (rows.away.get(row) ?? 0) + height / 2});
            row.allocate(whole, height, -1, new Gsk.Transform().translate(middle).scale(scale, scale).translate(new Graphene.Point({x: -whole / 2, y: -height / 2})));
            y += height;
        }
    }
});

/** How many places a row moved, for those as high as `heights`, when it is `by` away from its own: one for each whose middle its edge passed. */
export function placesMoved(heights, from, by) {
    let to = 0, y = 0;
    const top = heights.slice(0, from).reduce((sum, height) => sum + height, 0) + by, bottom = top + heights[from];
    heights.forEach((height, i) => {
        if (i !== from && y + height / 2 < (i < from ? top : bottom)) to++;
        y += height;
    });
    return to - from;
}

function handleOf(widget) {
    if (widget.versaillesMove) return widget;
    for (let child = widget.get_first_child(); child; child = child.get_next_sibling()) {
        const handle = handleOf(child);
        if (handle) return handle;
    }
    return null;
}

export const Rows = GObject.registerClass(class VersaillesRows extends Gtk.Box {
    start() {
        this.away = new Map();
        this.lifted = null;
        /** From 0, in its place, to 1, in the hand. */
        this.lift = 0;
        this.layout_manager = new Places();
        // On what does not move, or the row would run away from the hand that takes it.
        const drag = new Gtk.GestureDrag();
        // Each one asks the gesture for its rows. With a `this` in any function of this scope, they would stay after they leave the window.
        drag.connect('drag-begin', (gesture, x, y) => {
            gesture.set_state(gesture.widget.take(x, y) ? Gtk.EventSequenceState.CLAIMED : Gtk.EventSequenceState.DENIED);
        });
        drag.connect('drag-update', (gesture, _x, y) => { if (gesture.widget === Rows.held) gesture.widget.follow(y); });
        drag.connect('drag-end', gesture => { if (gesture.widget === Rows.held) gesture.widget.drop(); });
        drag.connect('cancel', gesture => {
            const rows = gesture.widget;
            if (rows !== Rows.held) return;
            rows.moved = 0;
            rows.drop();
        });
        this.add_controller(drag);
        this.connect('unmap', rows => {
            rows.motion?.skip();
            rows.forget();
        });
        return this;
    }

    /** Takes the row whose handle is there. */
    take(x, y) {
        const row = this.all.find(one => handleOf(one)?.compute_bounds(this)[1].contains_point(new Graphene.Point({x, y})));
        if (!row) return false;
        this.motion?.skip();
        this.forget();
        this.lifted = row;
        Rows.held = this;
        this.handle = handleOf(row);
        this.moved = 0;
        row.add_css_class('lifted');
        this.handle.set_cursor_from_name('grabbing');
        this.settle(new Map());
        return true;
    }

    get all() {
        const all = [];
        for (let row = this.get_first_child(); row; row = row.get_next_sibling()) all.push(row);
        return all;
    }

    /** The one in the hand is over the others. */
    vfunc_snapshot(snapshot) {
        for (const row of this.all) if (row !== this.lifted) this.snapshot_child(row, snapshot);
        if (this.lifted) this.snapshot_child(this.lifted, snapshot);
    }

    follow(y) {
        const {all, lifted} = this, at = all.indexOf(lifted), heights = all.map(row => row.get_height());
        const above = heights.slice(0, at).reduce((sum, height) => sum + height, 0), whole = heights.reduce((sum, height) => sum + height, 0);
        // It stays inside its list.
        const by = Math.min(whole - above - heights[at], Math.max(-above, y));
        this.away.set(lifted, by);
        const moved = placesMoved(heights, at, by);
        if (moved !== this.moved) {
            this.moved = moved;
            this.settle(this.wanted(all, at, heights, moved), lifted);
        }
        this.queue_allocate();
    }

    /** Where the others go when the one at `at` has moved so many places. */
    wanted(all, at, heights, moved) {
        const wanted = new Map();
        all.forEach((row, i) => wanted.set(row, i > at && i <= at + moved ? -heights[at] : i < at && i >= at + moved ? heights[at] : 0));
        const passed = moved > 0 ? heights.slice(at + 1, at + moved + 1) : heights.slice(at + moved, at);
        wanted.set(all[at], Math.sign(moved) * passed.reduce((sum, height) => sum + height, 0));
        return wanted;
    }

    settle(wanted, except = null, done = () => {}) {
        this.motion?.pause();
        const from = new Map(this.away), low = this.lift, high = Rows.held === this && this.get_settings().gtk_enable_animations ? 1 : 0;
        const motion = this.motion = new Adw.TimedAnimation({widget: this, value_from: 0, value_to: 1, duration: 220, easing: Adw.Easing.EASE_OUT_CUBIC,
            target: Adw.CallbackAnimationTarget.new(part => {
                for (const [row, to] of wanted) if (row !== except) this.away.set(row, (from.get(row) ?? 0) + (to - (from.get(row) ?? 0)) * part);
                this.lift = low + (high - low) * part;
                this.queue_allocate();
            })});
        motion.connect('done', () => {
            // It holds the rows, and would keep them.
            if (this.motion === motion) this.motion = null;
            done();
        });
        motion.play();
    }

    drop() {
        const {all, lifted, handle, moved} = this, at = all.indexOf(lifted), heights = all.map(row => row.get_height());
        Rows.held = null;
        handle.set_cursor_from_name('grab');
        this.settle(this.wanted(all, at, heights, moved), null, () => {
            lifted.remove_css_class('lifted');
            if (this.lifted === lifted) this.lifted = null;
        });
        if (!moved) {
            this.whenFree?.();
            return;
        }
        handle.versaillesMove(moved);
        // The program says the page again in the new order. When it does not, the row was not moved.
        this.waiting = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1500, () => {
            this.waiting = 0;
            if (this.get_mapped()) this.settle(new Map(all.map(row => [row, 0])));
            this.whenFree?.();
            return GLib.SOURCE_REMOVE;
        });
    }

    forget() {
        if (this.waiting) GLib.source_remove(this.waiting);
        this.waiting = 0;
        this.lifted?.remove_css_class('lifted');
        this.lifted = this.handle = null;
        this.lift = 0;
        if (Rows.held === this) Rows.held = null;
        this.away.clear();
    }
});
/** The ones with a row in the hand of the person. After it is let go it is still `lifted`, until it is in its place. */
Rows.held = null;
