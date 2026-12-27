// What the pill, the answer and the open microphone are made of: the surface with its two shadows, and words that fade out where it ends.
import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import GObject from 'gi://GObject';
import Pango from 'gi://Pango';
import Shell from 'gi://Shell';
import St from 'gi://St';
import {css, surface} from './look.js';

/** How far the shadows go. */
const SPREAD = 64;

// GNOME spreads and paints a `box-shadow` otherwise than SwiftUI does a shadow of the same numbers. With these, the shadow drawn from the
// numbers of the Mac (`look.js`) measures as on the pictures of its screen: a radius of 16 is drawn as a blur of 20, at this much of its strength.
const SPREADS = 20 / 32, paints = ({isLight, isGlass}) => isLight ? 0.69 : isGlass ? 0.94 : 0.82;
/** Of the bar and of its list, whose shadow is this much stronger on the Mac than the one of the pill. */
export const DEEP = 1.64;

/** While the surface is narrower than its words, they fade out before its edge instead of being cut by it. */
const Reach = GObject.registerClass(class VersaillesReach extends Shell.GLSLEffect {
    vfunc_build_pipeline() {
        this.add_glsl_snippet(Cogl.SnippetHook.FRAGMENT, 'uniform float whole; uniform float edge; uniform float missing;',
            'cogl_color_out *= 1.0 - missing * clamp((cogl_tex_coord_in[0].x * whole - edge + 44.0) / 34.0, 0.0, 1.0);', false);
    }

    set(whole, edge) {
        this._names ??= ['whole', 'edge', 'missing'].map(name => this.get_uniform_location(name));
        [whole, edge, Math.min(1, Math.max(0, (whole - edge) / 24))].forEach((value, i) => this.set_uniform_float(this._names[i], 1, [value]));
        this.queue_repaint();
    }
});

/** Shows as much of `actor` as fits in `edge`, when it was laid out for `whole`. */
export function reach(actor, whole, edge, height) {
    const isCut = edge < whole - 0.5;
    let effect = actor.get_effect('reach');
    if (!effect) {
        actor.add_effect_with_name('reach', effect = new Reach({enabled: false}));
        // The effect is as wide as the whole of it, and not as what is cut.
        actor.clip_to_allocation = true;
    }
    actor.set_clip(0, 0, edge, height);
    effect.enabled = isCut;
    if (isCut) effect.set(whole, edge);
}

/**
 * `text` in the letters of the screen, and how wide and high it is here. Each letter takes whole pixels of the screen: at 200% a line is
 * narrower than the same letters measured at 100%, and what was as wide as those came out wider than on the Mac.
 */
export function typeset(actor, text, size, weight, width = -1) {
    const scale = actor.get_resource_scale(), layout = actor.create_pango_layout(text), font = actor.get_theme_node().get_font().copy();
    font.set_absolute_size(size * scale * Pango.SCALE);
    font.set_weight(weight);
    layout.set_font_description(font);
    layout.set_wrap(Pango.WrapMode.WORD_CHAR);
    layout.set_width(width < 0 ? -1 : width * scale * Pango.SCALE);
    return {layout, size: layout.get_pixel_size().map(one => Math.ceil(one / scale))};
}

// How light the material under the veil is over black and over white: as on the pictures of the Mac's screen for 0.3.0, where the light one
// is 239 over white, and the dark one 56 over a page of 30. The light one over black is of `DobraTheme.swift`.
// The dark one stops short of the Mac's 189: over white, the small words of a question would fall under 4.5:1 here.
// The fragment program samples only the part of the window group clipped to the capsule.
const Refraction = GObject.registerClass(class VersaillesRefraction extends Shell.GLSLEffect {
    vfunc_build_pipeline() {
        this.add_glsl_snippet(Cogl.SnippetHook.FRAGMENT, 'uniform vec2 size; uniform float radius; uniform vec2 range;', `
            vec2 uv = cogl_tex_coord_in[0].xy;
            // The shell takes two more points before what it paints, and one after it. Without them the glass came out of the corners.
            vec2 whole = size + 3.0;
            vec2 point = uv * whole - 2.0 - size * 0.5;
            vec2 corner = max(abs(point) - (size * 0.5 - radius), 0.0);
            float rim = length(corner);
            float cover = 1.0 - smoothstep(radius - 1.0, radius, rim);
            vec2 normal = sign(point) * corner / max(rim, 1.0);
            vec2 center = uv - normal * (4.0 * smoothstep(radius - 6.0, radius, rim)) / whole;
            vec3 colour = vec3(0.0);
            for (int i = -2; i <= 2; i++) {
                for (int j = -2; j <= 2; j++) {
                    // A slanted grid gives 25 distinct samples across a horizontal or vertical window edge.
                    vec2 tap = vec2(float(i), float(j));
                    vec2 offset = (tap * 6.0 + vec2(tap.y, -tap.x) * 1.2) / whole;
                    colour += texture2D(cogl_sampler0, clamp(center + offset, 2.0 / whole, (size + 2.0) / whole)).rgb;
                }
            }
            colour /= 25.0;
            // Only the brightness goes into the range: the colour of what is behind stays alive, as through the Mac's glass.
            float light = dot(colour, vec3(0.2126, 0.7152, 0.0722));
            vec3 material = clamp(vec3(mix(range.x, range.y, light * light)) + 0.87 * (colour - vec3(light)), 0.0, 1.0);
            cogl_color_out = vec4(material, 1.0) * cover * cogl_color_in.a;
        `, false);
    }

    place(width, height, radius, light, isShaded) {
        this._names ??= ['size', 'radius', 'range'].map(name => this.get_uniform_location(name));
        this.set_uniform_float(this._names[0], 2, [width, height]);
        this.set_uniform_float(this._names[1], 1, [Math.min(radius, width / 2, height / 2)]);
        this.set_uniform_float(this._names[2], 2, light ? [116 / 255, (isShaded ? 197 : 239) / 255] : [54 / 255, 182 / 255]);
        this.queue_repaint();
    }
});

// On GNOME 50 the window group itself has size zero. Clone its visible layers in stacking order,
// never the shell UI (which contains the pill itself).
function windows() {
    const group = new Clutter.Actor();
    const stack = () => {
        group.destroy_all_children();
        for (const source of global.window_group.get_children()) {
            const layer = new Clutter.Clone({source});
            layer.add_constraint(new Clutter.BindConstraint({source, coordinate: Clutter.BindCoordinate.POSITION}));
            group.add_child(layer);
            for (const name of ['visible', 'opacity']) source.bind_property(name, layer, name, GObject.BindingFlags.SYNC_CREATE);
        }
    };
    global.window_group.connectObject('child-added', stack, 'child-removed', stack, group);
    global.display.connectObject('restacked', stack, group);
    stack();
    return group;
}

export class Glass {
    /** Under everything of `actor`. `most`: how wide and how high it gets. `shadows`: how far each one spreads and falls, when not as the pill's.
     *  `shape`: how its corners turn (`look.js`). `depth`: how strong its shadow is. */
    constructor(actor, most, radius, {shadows = null, shape = undefined, depth = 1} = {}) {
        this._depth = depth;
        [this._widest, this._highest] = most;
        this._radius = radius;
        this._distances = shadows;
        this._falls = [0, 0];
        this._body = new St.DrawingArea();
        this._body.connect('repaint', () => {
            const context = this._body.get_context();
            if (this._colours) surface(context, this._body.width, this._body.height, this._colours, radius, shape);
            context.$dispose();
        });
        // The shell blurs a shadow again for each new size, which takes longer than a frame. This one always is of the largest surface, and
        // what is seen are its four corners, each in its place.
        this._shadows = [0, 1].map(() => new St.Widget({width: this._widest, height: this._highest}));
        this._corners = this._shadows.map(shadow => [0, 1, 2, 3].map(i => {
            const corner = new Clutter.Actor();
            corner.add_child(i ? new Clutter.Clone({source: shadow}) : shadow);
            actor.add_child(corner);
            return corner;
        }));
        actor.add_child(this._body);
        this._actor = actor;
        actor.connect('notify::visible', () => this._syncBackdrop());
    }

    paint(colours) {
        this._colours = colours;
        this._syncBackdrop();
        this._shadows.forEach((shadow, i) => {
            const [blur, down, colour] = colours.shadows[i], [wide, low] = this._distances?.[i] ?? [blur, down];
            this._falls[i] = low;
            const [r, g, b, a] = colour;
            shadow.style = `border-radius: ${this._radius}px; box-shadow: 0 ${low}px ${wide * SPREADS}px ${css([r, g, b, a * paints(colours) * this._depth])};`;
        });
        this._body.queue_repaint();
        if (this._body.width) this._placeShadows(this._body.width, this._body.height);
    }

    setSize(width, height) {
        if (this._body.width === width && this._body.height === height) {
            this._backdrop?.get_child_at_index(0).set_position(-this._actor.x, -this._actor.y);
            return;
        }
        this._body.set_size(width, height);
        this._syncBackdrop();
        this._body.queue_repaint();
        this._placeShadows(width, height);
    }

    _syncBackdrop() {
        const {visible, x, y} = this._actor;
        const {width, height} = this._body;
        if (!visible || !this._colours?.translucent || !width || !height) {
            this._backdrop?.destroy();
            this._backdrop = null;
            return;
        }
        if (!this._backdrop) {
            this._backdrop = new Clutter.Actor({clip_to_allocation: true});
            this._backdrop.add_child(this.wall ? new Clutter.Clone({source: this.wall}) : windows());
            this._backdrop.add_effect_with_name('glass', new Refraction());
            this._actor.insert_child_below(this._backdrop, this._body);
        }
        this._backdrop.set_size(width, height);
        this._backdrop.get_child_at_index(0).set_position(-x, -y);
        // By day the shadow of the bar is seen through its own glass.
        this._backdrop.get_effect('glass').place(width, height, this._radius, this._colours.isLight, this._depth > 1 && !this._colours.isGlass);
    }

    _placeShadows(width, height) {
        const right = width - this._widest, bottom = height - this._highest;
        this._corners.forEach((corners, i) => corners.forEach((corner, at) => {
            // They meet in the middle of the shadow, which is lower than the middle of what throws it.
            const isRight = at % 2, isLow = at > 1, middle = height / 2 + this._falls[i];
            corner.set_position(isRight ? right : 0, isLow ? bottom : 0);
            corner.set_clip(isRight ? this._widest - width / 2 : -SPREAD, isLow ? middle - bottom : -SPREAD,
                SPREAD + width / 2, SPREAD + (isLow ? height - middle : middle));
        }));
    }
}
