const std = @import("std");
const rl = @import("raylib");
const game = @import("game.zig");
const arena = @import("arena.zig");
const hero_model = @import("hero.zig");
const paper = @import("paper.zig");
const pib = @import("pib.zig");
const slime = @import("slime.zig");
const bloat_model = @import("bloat.zig");
const melee = @import("melee.zig");
const Stroke = melee.Stroke;
const wardrobe = @import("wardrobe.zig");
const Part = wardrobe.Part;
const V = game.V;
const v = game.v;
const Color = rl.Color;
const tau: f32 = std.math.tau;

fn rgb(hex: u24) Color {
    return wardrobe.hexColor(hex, 255);
}
fn tint(color: Color, factor: f32) Color {
    return .{ .r = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.r)) * factor)), .g = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.g)) * factor)), .b = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.b)) * factor)), .a = color.a };
}
fn f(i: anytype) f32 {
    return @floatFromInt(i);
}
fn ring(c: V, radius: f32, angle: f32) V {
    return v(c.x + @cos(angle) * radius, c.y, c.z + @sin(angle) * radius);
}
fn height(p: V, y: f32) V {
    return v(p.x, y, p.z);
}
fn tri(a: V, b: V, c: V, color: Color) void {
    rl.drawTriangle3D(a, b, c, color);
}
fn quad(a: V, b: V, c: V, d: V, color: Color) void {
    tri(a, b, c, color);
    tri(a, c, d, color);
}

// Bottom and top run counterclockwise when seen from below.
fn band(low: V, high: V, bottom: f32, top: f32, sides: usize, phase: f32, color: Color) void {
    for (0..sides) |i| {
        const a = phase + tau * f(i) / f(sides);
        const b = phase + tau * f(i + 1) / f(sides);
        const p = ring(low, bottom, a);
        const q = ring(low, bottom, b);
        const r = ring(high, top, b);
        const s = ring(high, top, a);
        quad(p, s, r, q, color);
        tri(high, r, s, color);
    }
}

// The six lamp views look along unit world axes with a square 90-degree lens.
pub const LampFace = struct {
    origin: V,
    direction: V,
    near: f32,
    far: f32,

    pub fn sees(face: LampFace, center: V, radius: f32) bool {
        const delta = rl.math.vector3Subtract(center, face.origin);
        const depth = rl.math.vector3DotProduct(delta, face.direction);
        if (depth + radius < face.near or depth - radius > face.far) return false;
        const side = rl.math.vector3Subtract(delta, rl.math.vector3Scale(face.direction, depth));
        return @max(@abs(side.x), @abs(side.y), @abs(side.z)) <= depth + std.math.sqrt2 * radius;
    }
};

// Negative U tags stone. Keep its fog sample one cell inside the masonry face.
fn stoneUV(x: f32, z: f32, box: arena.Block) rl.Vector2 {
    const fog = @import("vision.zig");
    const w = @max(0, box.w - fog.cell_size);
    const d = @max(0, box.d - fog.cell_size);
    return rl.Vector2.init((box.x + std.math.clamp(x - box.x, -w, w)) / fog.span - 0.5,
        (box.z + std.math.clamp(z - box.z, -d, d)) / fog.span + 0.5);
}

fn gateBlock(face: ?LampFace, center: V, size: V, color: Color, preview: bool) void {
    if (face) |view| if (!view.sees(center, 0.5 * rl.math.vector3Length(size))) return;
    const footprint = arena.Block{
        .x = center.x, .z = center.z, .w = size.x * 0.5, .d = size.z * 0.5, .top = center.y + size.y * 0.5,
    };
    const corners = [_][3]f32{ .{ -1,-1,-1 }, .{ 1,-1,-1 }, .{ 1,1,-1 }, .{ -1,1,-1 },
        .{ -1,-1,1 }, .{ 1,-1,1 }, .{ 1,1,1 }, .{ -1,1,1 } };
    const faces = [_][4]usize{ .{ 0,3,2,1 }, .{ 4,5,6,7 }, .{ 0,4,7,3 }, .{ 1,2,6,5 }, .{ 3,7,6,2 }, .{ 0,1,5,4 } };
    rl.gl.rlBegin(rl.gl.rl_quads);
    rl.gl.rlColor4ub(color.r, color.g, color.b, color.a);
    for (faces) |indices| {
        for (indices) |i| {
            const sign = corners[i];
            const x = center.x + sign[0] * size.x * 0.5;
            const z = center.z + sign[2] * size.z * 0.5;
            const uv = if (preview) rl.Vector2.init(Part.stone.texCoord(), 0) else stoneUV(x, z, footprint);
            rl.gl.rlTexCoord2f(uv.x, uv.y);
            rl.gl.rlVertex3f(x, center.y + sign[1] * size.y * 0.5, z);
        }
    }
    rl.gl.rlTexCoord2f(0, 0);
    rl.gl.rlEnd();
}

fn gateway(face: ?LampFace) void {
    const stone = rgb(0x979d95);
    const pillar_height = arena.pillar_top - arena.floor_y;
    for (arena.pillar_xs) |x| gateBlock(face, v(x, arena.floor_y + pillar_height * 0.5, arena.gate_z), v(arena.pillar_width, pillar_height, arena.pillar_depth), stone, false);
    gateBlock(face, arena.lintel_center, arena.lintel_size, stone, false);
    for (arena.braziers) |p| {
        if (face) |view| {
            const half = (p.y - arena.brazier_lip_drop - arena.floor_y) * 0.5;
            const radius = @max(arena.brazier_base_radius, arena.brazier_radius);
            if (!view.sees(height(p, arena.floor_y + half), @sqrt(radius * radius + half * half))) continue;
        }
        brazier(p);
    }
}

const StoneVertex = @import("grove.zig").Vertex;
const Ashlar = struct {
    buffer: ?*std.ArrayListUnmanaged(StoneVertex),
    foot: arena.Block,

    fn vertex(s: Ashlar, a: V, c: Color) void {
        if (s.buffer) |buffer| {
            buffer.appendAssumeCapacity(.{ .p = a, .c = c, .uv = stoneUV(a.x, a.z, s.foot) });
            return;
        }
        rl.gl.rlColor4ub(c.r, c.g, c.b, 255);
        rl.gl.rlTexCoord2f(Part.stone.texCoord(), 0);
        rl.gl.rlVertex3f(a.x, a.y, a.z);
    }

    fn triangle(s: Ashlar, a: V, b: V, c: V, pigment: Color) void {
        s.vertex(a, pigment);
        s.vertex(b, pigment);
        s.vertex(c, pigment);
    }

    // Split a face around a hairline fracture so it stays flush with the stone at any distance.
    fn fissure(s: Ashlar, tip: V, left: V, right: V, pigment: Color) void {
        const mix = rl.math.vector3Lerp;
        const mouth = mix(left, right, 0.37);
        const shoulder = mix(left, right, 0.405);
        const bend = mix(tip, mix(left, right, 0.62), 0.48);
        const lip = mix(bend, right, 0.022);
        const dark = tint(pigment, 0.60);
        s.triangle(tip, left, bend, pigment);
        s.triangle(left, mouth, bend, pigment);
        s.triangle(tip, bend, lip, dark);
        s.triangle(bend, mouth, shoulder, dark);
        s.triangle(bend, shoulder, lip, dark);
        s.triangle(tip, lip, right, pigment);
        s.triangle(lip, shoulder, right, pigment);
    }

    fn face(s: Ashlar, corners: [4]V, pigment: Color, seed: usize) void {
        const mix = rl.math.vector3Lerp;
        const center = mix(mix(corners[0], corners[2], 0.5), mix(corners[1], corners[3], 0.5), 0.5);
        var rim: [8]V = undefined;
        for (corners, 0..) |a, i| {
            const next = corners[(i + 1) % 4];
            const chip = if ((seed + i) % 5 == 0) @as(f32, 0.18) else 0.052;
            rim[2 * i] = mix(mix(a, next, chip), center, 0.030);
            rim[2 * i + 1] = mix(mix(next, a, 0.06), center, 0.030);
        }
        for (corners, 0..) |a, i| {
            const next = corners[(i + 1) % 4];
            const left = rim[2 * i];
            const right = rim[2 * i + 1];
            const after = rim[(2 * i + 2) % 8];
            const lip = tint(pigment, if (a.y + next.y > 2 * center.y) 1.10 else 0.67);
            s.triangle(a, next, right, lip);
            s.triangle(a, right, left, lip);
            s.triangle(next, after, right, tint(pigment, 0.79));
            if (i == seed % 4 and seed % 3 == 1)
                s.fissure(center, left, right, pigment)
            else
                s.triangle(center, left, right, pigment);
            s.triangle(center, right, after, pigment);
        }
    }
};

// Six faces, four corners with five triangles each, plus a six-triangle fracture per face.
pub const max_stone_vertices = 6 * (4 * 5 + 6) * 3;

pub fn ruin(fabric: *const arena.masonry.Fabric, buffer: ?*std.ArrayListUnmanaged(StoneVertex)) void {
    for (fabric.stones[0..fabric.count], 0..) |stone, index| {
        const s = Ashlar{ .buffer = buffer, .foot = stone.footprint(std.math.inf(f32)).? };
        const pigment = rgb(arena.masonry.tones[stone.tone]);
        var front: [4]V = undefined;
        var back: [4]V = undefined;
        for (stone.profile, 0..) |q, i| {
            const sign: f32 = if (stone.turned) -1 else 1;
            front[i] = stone.vertex(q, sign);
            back[3 - i] = stone.vertex(q, -sign);
        }
        s.face(front, pigment, index);
        s.face(back, pigment, index + 1);
        for (0..4) |i| {
            const j = (i + 1) % 4;
            s.face(.{ front[j], front[i], back[3 - i], back[3 - j] }, pigment, index + i);
        }
    }
}

pub fn previewRuin() void {
    rl.gl.rlBegin(rl.gl.rl_triangles);
    for ([_]usize{ 3, 6 }, [_]f32{ -0.81, 1.83 }) |i, x| {
        var site = arena.ruins[i];
        site.x = x;
        site.z = 0;
        const fabric = arena.masonry.Fabric.build(site);
        ruin(&fabric, null);
    }
    rl.gl.rlTexCoord2f(0, 0);
    rl.gl.rlEnd();
}

pub fn brazier(p: V) void {
    rl.gl.rlTexCoord2f(Part.bowl.texCoord(), 0);
    band(height(p, arena.floor_y), height(p, p.y - arena.brazier_lip_drop), arena.brazier_base_radius, arena.brazier_radius, arena.brazier_sides, 0, rgb(Part.bowl.pigment()));
    rl.gl.rlTexCoord2f(0, 0);
}

pub fn previewFloor() void {
    rl.gl.rlTexCoord2f(Part.moss.texCoord(), 0);
    quad(v(-1.5, 0, -1.5), v(-1.5, 0, 1.5), v(1.5, 0, 1.5), v(1.5, 0, -1.5), rgb(Part.moss.pigment()));
    rl.gl.rlTexCoord2f(0, 0);
}

pub const Pass = enum { view, sun };

pub fn world(grove: *const @import("grove.zig").Mesh, focus: V, pass: Pass, shader: rl.Shader) void {
    // Raylib's untextured triangles inherit the last UV, including during shadow passes.
    rl.gl.rlTexCoord2f(0, 0);
    band(v(0, arena.base_y, 0), v(0, arena.floor_y, 0), arena.base_radius, arena.top_radius, arena.sides, arena.phase, rgb(0xa5a99c));
    gateway(null);
    grove.draw(shader, .{ .circle = .{ .focus = focus, .reach = if (pass == .sun) 34 else 24 } }, pass == .view);
}

const Body = struct {
    pos: V,
    face: V,
    tilt: f32 = 0,
    bob: f32 = 0,

    fn pt(b: Body, local: V) V {
        return melee.worldPoint(b.pos, b.face, b.bob, melee.posePoint(v(-local.x, local.y, local.z), b.tilt));
    }
};

fn rollLanding(t: f32) f32 {
    return melee.ease(t, game.roll_turn_start, game.roll_exit_end);
}

fn heroBody(g: *const game.Game, t: f32, stroke: Stroke) Body {
    var b: Body = .{ .pos = g.pos, .face = g.face };
    if (g.state == .dead) {
        b.tilt = 0.384 * g.slump() + 0.349 * melee.ease(g.fallProgress(), 0.5, 0.85);
        b.bob = -0.51 * g.slump();
    } else if (g.action == .roll) {
        const landing = rollLanding(t);
        const shoulder_contact = melee.ease(t, 0.10, 0.20) * (1 - melee.ease(t, 0.24, 0.34));
        b.tilt = hero_model.rollPitch(t) + landing * g.motion.runLean();
        b.bob = 0.28 * @sin(t * tau / 2) * (1 - landing) + 0.034 * shoulder_contact + landing * g.motion.bob();
    } else if (g.action == .stagger) {
        const recoil = g.staggerArc();
        b.tilt = -0.21 * recoil;
        b.bob = -0.09 * recoil;
    } else if (g.action == .idle) {
        b.tilt = g.motion.runLean() + 0.10 * g.motion.guard;
        b.bob = g.motion.bob();
    } else {
        b.tilt = stroke.tilt;
        b.bob = -stroke.dip;
    }
    return b;
}

pub const Bounds = struct {
    center: V,
    radius: f32,

    fn inView(b: Bounds, face: LampFace) bool {
        return face.sees(b.center, b.radius);
    }
};

const Pose = struct {
    body: Body,
    stroke: Stroke,

    pub fn bounds(p: Pose) Bounds {
        // Center beside the pitch pivot. The entire hand is within 0.8 m of
        // it; hilt plus blade add 0.17 m plus reach under any pitch or roll.
        const b = p.body;
        return .{ .center = height(b.pos, b.pos.y + b.bob + 0.80), .radius = 1.02 + p.stroke.reach };
    }

    fn inView(p: Pose, face: LampFace) bool {
        return p.bounds().inView(face);
    }
};

fn heroStroke(g: *const game.Game, t: f32) Stroke {
    const swing = g.motion.armSwing();
    const run = g.motion.run();
    var carry = melee.carry;
    carry.hand = rl.math.vector3Add(carry.grip(), v(0, 0.055 * run, (0.048 + 0.085 * run) * swing));
    carry.pitch += (0.085 + 0.16 * run) * swing + (0.36 + 0.45 * run) * g.motion.moving;
    if (g.state == .dead) return melee.blend(carry, melee.heroPose(v(0.45, 0.82, 0.16), 1.65, -0.08, 0.28), g.slump());
    if (g.action == .stagger) return melee.blend(carry, melee.heroPose(v(0.57, 0.91, 0.24), 1.07, 0.32, 0.19), g.staggerArc());
    if (g.action == .roll) {
        const sweep = melee.ease(t, 0, 0.11) * (1 - rollLanding(t));
        return melee.blend(carry, melee.heroPose(v(0.46, 0.96, 0.16), 1.92, -0.13, 0.30), sweep);
    }
    const ready = melee.blend(carry, melee.heroPose(v(0.41, 0.75, -0.10), 1.76, -0.34, 0.18), g.motion.guard);
    const attack = switch (g.action) {
        .heavy => melee.heavy(t),
        .swing => melee.light(t),
        else => return ready,
    };
    var posed = attack;
    const entry = 1 - melee.ease(t, 0, 0.12);
    posed.hand = rl.math.vector3Add(attack.grip(), rl.math.vector3Scale(rl.math.vector3Subtract(ready.grip(), melee.carry.grip()), entry));
    posed.pitch += (ready.pitch - melee.carry.pitch) * entry;
    posed.yaw += (ready.yaw - melee.carry.yaw) * entry;
    posed.roll += (ready.roll - melee.carry.roll) * entry;
    return posed;
}

fn slimePose(foe: game.Foe, time: f32) slime.Pose {
    var pose = slime.Pose{ .pos = foe.pos, .face = foe.face, .size = foe.tune().size, .clock = time };
    const t = foe.attackProgress();
    switch (foe.state) {
        // Each hop bunches up, springs tall in the air, and squashes on landing.
        .chase => {
            pose.hop = foe.hop();
            pose.stretch = 1 + 0.2 * @sin(foe.stride);
            pose.lean = 0.14 * pose.hop;
        },
        .idle => pose.stretch = 1 + 0.045 * @sin(time * 2.6 + foe.pos.x),
        // Swell and rear back, then throw the whole mass forward.
        .windup => {
            const swell = melee.ease(t, 0, 0.8);
            const throw = melee.ease(t, 0.85, 1);
            pose.stretch = 1 + 0.3 * swell - 0.62 * throw;
            pose.lean = -0.2 * swell + 0.55 * throw;
            pose.reach = 1 - 0.1 * swell + 0.55 * throw;
        },
        .recover => {
            const k = foe.recoverProgress();
            const settle = k * k;
            pose.stretch = 1 - 0.32 * settle;
            pose.lean = 0.35 * settle;
            pose.reach = 1 + 0.45 * settle;
            pose.jiggle = 0.4 * k;
        },
        .stagger, .parried => {
            pose.stretch = 0.88;
            pose.jiggle = 1;
        },
        .crouch, .dash, .fallen => {},
    }
    pose.jiggle = @max(pose.jiggle, std.math.clamp(foe.flash * 7, 0, 1));
    return pose;
}

pub fn previewSlime(texture: u32) void {
    slime.draw(.{ .pos = game.zero, .face = v(0, 0, 1) }, texture);
}

fn pibPose(foe: game.Foe) pib.Pose {
    var pose = pib.Pose{ .pos = foe.pos, .face = foe.face, .stride = foe.stride };
    const t = foe.attackProgress();
    switch (foe.state) {
        // Heave the blade overhead, hang at the top, then let the weight drag it down.
        .windup => {
            const heave = melee.ease(t, 0, 0.55);
            const cock = melee.ease(t, 0.55, 0.84);
            const fall = std.math.clamp((t - 0.84) / 0.16, 0, 1);
            const slam = fall * fall;
            pose.raise = (heave + 0.12 * cock) * (1 - slam);
            pose.chop = slam;
            pose.tilt = -0.2 * heave - 0.06 * cock + 0.32 * slam;
            pose.drop = 0.03 * heave * (1 - slam) + 0.08 * slam;
        },
        .recover => {
            const lift = melee.ease(1 - foe.recoverProgress(), 0.35, 1);
            pose.chop = 1 - lift;
            pose.tilt = 0.06 * (1 - lift);
            pose.drop = 0.08 * (1 - lift);
        },
        .crouch => {
            const set = melee.ease(t, 0, 0.6);
            pose.lunge = set;
            pose.tilt = 0.3 * set;
            pose.drop = 0.08 * set;
        },
        .dash => {
            pose.lunge = 1;
            pose.tilt = 0.38;
            pose.drop = 0.05;
        },
        .fallen => {
            pose.lunge = 1;
            pose.fall = foe.fallProgress();
        },
        .stagger, .parried => {
            pose.tilt = -0.32;
            pose.raise = 0.35;
        },
        .idle, .chase => {},
    }
    return pose;
}

pub fn previewPib(texture: u32) void {
    pib.draw(.{ .pos = game.zero, .face = v(0, 0, 1) }, texture, false, false);
}

pub const FoePose = union(enum) {
    pib: pib.Pose,
    slime: slime.Pose,
    bloat: bloat_model.Pose,

    pub fn bounds(p: FoePose) Bounds {
        return switch (p) {
            .slime => |q| .{ .center = q.center(), .radius = q.radius() },
            .pib => |q| .{ .center = q.center(), .radius = pib.Pose.radius },
            .bloat => |q| .{ .center = q.center(), .radius = bloat_model.Pose.radius },
        };
    }

    fn inView(p: FoePose, face: LampFace) bool {
        return p.bounds().inView(face);
    }

    fn hasMembrane(p: FoePose) bool {
        return p == .slime or p == .bloat;
    }
};

pub const Actors = struct {
    hero: Pose,
    rig: hero_model.Rig,
    foes: [game.foe_slots]?FoePose,
    visibility: [game.foe_slots]f32,

    pub fn init(g: *const game.Game) Actors {
        const stroke = heroStroke(g, g.actionProgress());
        const body = heroBody(g, g.actionProgress(), stroke);
        var result = Actors{ .hero = .{ .body = body, .stroke = stroke }, .rig = hero_model.Rig.init(g, body.tilt, body.bob, stroke), .foes = undefined, .visibility = undefined };
        for (&result.foes, &result.visibility, g.foes) |*pose, *opacity, foe| {
            opacity.* = if (foe.hp > 0) g.vision.visibility(g.pos, foe.pos) else 0;
            pose.* = if (opacity.* == 0) null else switch (foe.kind) {
                .slime, .slime_half, .slime_quarter => .{ .slime = slimePose(foe, g.time) },
                .pib => .{ .pib = pibPose(foe) },
                .bloat => .{ .bloat = .{ .pos = foe.pos, .face = foe.face, .phase = 2.6 * g.time + 0.4 * foe.stride, .swell = foe.attackProgress() } },
            };
        }
        return result;
    }

    pub fn lantern(a: *const Actors) V {
        return a.rig.lampCenter();
    }

    pub fn castShadows(a: *const Actors, figures: *const Figures, face: ?LampFace, shader: rl.Shader, opacity: i32) void {
        const full: f32 = 1;
        rl.setShaderValue(shader, opacity, &full, .float);
        if (face == null or a.hero.inView(face.?)) figures.hero.draw(shader, rl.gl.rlGetTextureIdDefault());
        for (a.foes, 0..) |optional, i| {
            const pose = optional orelse continue;
            if (face) |view| if (!pose.inView(view)) continue;
            rl.gl.rlDrawRenderBatchActive();
            rl.setShaderValue(shader, opacity, &a.visibility[i], .float);
            a.drawFoe(i, figures, shader, rl.gl.rlGetTextureIdDefault());
            if (pose.hasMembrane()) {
                // The gel casts a thinner, dithered shadow than the eye and veins inside it.
                const thin = 0.5 * a.visibility[i];
                rl.gl.rlDrawRenderBatchActive();
                rl.setShaderValue(shader, opacity, &thin, .float);
                figures.membranes[i].draw(shader, rl.gl.rlGetTextureIdDefault());
                rl.gl.rlDrawRenderBatchActive();
                rl.setShaderValue(shader, opacity, &full, .float);
            }
        }
        rl.gl.rlDrawRenderBatchActive();
        rl.setShaderValue(shader, opacity, &full, .float);
    }

    fn look(g: *const game.Game, i: usize) struct { flash: bool, tell: bool } {
        const foe = g.foes[i];
        return .{ .flash = foe.flash > 0.08, .tell = foe.state == .crouch or (foe.state == .windup and foe.attackProgress() > 0.26) };
    }

    pub fn drawFoe(a: *const Actors, i: usize, figures: *const Figures, shader: rl.Shader, texture: u32) void {
        std.debug.assert(a.foes[i] != null);
        figures.foes[i].draw(shader, texture);
    }

    // Translucent gel goes after every opaque surface, without writing depth.
    pub fn drawMembrane(a: *const Actors, i: usize, figures: *const Figures, shader: rl.Shader, texture: u32) void {
        if (a.foes[i]) |pose| if (pose.hasMembrane()) figures.membranes[i].draw(shader, texture);
    }

    pub fn castLamp(a: *const Actors, grove: *const @import("grove.zig").Mesh, figures: *const Figures, face: LampFace, shader: rl.Shader, opacity: i32) void {
        gateway(face);
        grove.draw(shader, .{ .lamp = face }, false);
        a.castShadows(figures, face, shader, opacity);
    }
};

// Paper figures are posed once per frame, then every shadow and view pass replays the same buffers.
pub const Figures = struct {
    hero: paper.Mesh = .{},
    foes: [game.foe_slots]paper.Mesh = @splat(.{}),
    membranes: [game.foe_slots]paper.Mesh = @splat(.{}),

    pub fn build(figures: *Figures, a: *const Actors, g: *const game.Game) !void {
        try hero_model.build(&a.rig, g.flash > 0.26, &figures.hero);
        for (a.foes, &figures.foes, 0..) |optional, *mesh, i| {
            const pose = optional orelse continue;
            switch (pose) {
                .bloat => |p| try bloat_model.build(p, mesh, &figures.membranes[i]),
                .pib => |p| {
                    const l = Actors.look(g, i);
                    try pib.build(p, l.flash, l.tell, mesh);
                },
                .slime => |p| {
                    const l = Actors.look(g, i);
                    try slime.buildCore(p, l.flash, l.tell, mesh);
                    try slime.buildMembrane(p, l.flash, &figures.membranes[i]);
                },
            }
        }
    }

    pub fn deinit(figures: *Figures) void {
        figures.hero.deinit();
        for (&figures.foes) |*mesh| mesh.deinit();
        for (&figures.membranes) |*mesh| mesh.deinit();
    }
};

test "lamp face culling keeps straddling geometry, rolled swords and fallen figures" {
    const view = LampFace{ .origin = v(0, 0, 0), .direction = v(0, 0, 1), .near = 0.24, .far = 8 };
    try std.testing.expect(view.sees(v(4.6, 0, 4), 0.5));
    try std.testing.expect(!view.sees(v(4.8, 0, 4), 0.5));
    try std.testing.expect(view.sees(v(0, 0, 8.3), 0.31));
    try std.testing.expect(!view.sees(v(0, 0, -1), 0.30));
    var g = game.Game{};
    for ([_]game.Action{ .swing, .heavy, .roll, .stagger }) |action| {
        g.action = action;
        g.duration = 1;
        for (0..25) |i| {
            g.timer = 1 - f(i) / 24;
            // Put the cutting tip on a cube-face seam with the body outside.
            g.pos = v(0, 0, 0);
            var hero = Actors.init(&g).hero;
            const tip = hero.body.pt(hero.stroke.localEdge(1));
            g.pos = v(4 - tip.x, 0, 4 - tip.z);
            hero = Actors.init(&g).hero;
            try std.testing.expect(hero.inView(view));
        }
    }
    g.state = .dead;
    const fallen = Actors.init(&g).hero;
    const hand = fallen.body.pt(fallen.stroke.grip());
    const from_hand = LampFace{ .origin = height(hand, hand.y + 0.4), .direction = v(0, -1, 0), .near = 0.24, .far = 8 };
    try std.testing.expect(fallen.inView(from_hand));
}

fn fireClock(time: f32, index: usize) f32 {
    return time + f(index) * 1.8;
}

fn fire(center: V, time: f32, index: usize) void {
    const clock = fireClock(time, index);
    const flicker = @sin(clock * 6.1) * 0.06 + @sin(clock * 13.3) * 0.03;
    const low = height(center, center.y - 0.035);
    band(low, v(center.x + 0.10 + flicker, center.y + 0.62 + flicker, center.z + 0.07), 0.25, 0, 5, clock * 0.15, rgb(0xff7831));
    for (0..2) |j| {
        const t = @mod(clock * 0.69 + 0.5 * f(j), 1);
        const x = center.x + 0.22 * t + 0.12 * @sin(t * 6);
        const z = center.z + 0.12 * @cos(t * 6 + f(j));
        const y = center.y + 0.31 + 1.22 * t;
        const size = (1 - t) * 0.043 + 0.016;
        rl.drawCube(v(x, y, z), size, size * 1.7, size, rgb(0xffaa42));
    }
}

const Layer = struct {
    points: [4]V,
    color: Color,
    depth: f32,
    vapor: bool = false,

    fn init(points: [4]V, color: Color, forward: V) Layer {
        var depth: f32 = 0;
        for (points) |p| depth += rl.math.vector3DotProduct(p, forward);
        return .{ .points = points, .color = color, .depth = depth * 0.25 };
    }
    fn backFirst(_: void, a: Layer, b: Layer) bool {
        return a.depth > b.depth;
    }
};

const trail_segments = 8;

fn appendSwoosh(g: *const game.Game, forward: V, layers: *std.ArrayListUnmanaged(Layer), space: enum { world, preview }) void {
    if (g.action.strike() == null) return;
    const t = g.actionProgress();
    const start = if (g.action == .heavy) melee.heavy_start else melee.light_start;
    const end = if (g.action == .heavy) melee.heavy_end else melee.light_end;
    if (t > start and t < end) {
        var front = heroStroke(g, t);
        var body = heroBody(g, t, front);
        for (0..trail_segments) |i| {
            const age = f(i + 1) / trail_segments;
            const earlier = @max(start, t - age * game.trail_fraction);
            const back = heroStroke(g, earlier);
            var back_body = heroBody(g, earlier, back);
            if (space == .world) back_body.pos = g.attackRootAt(earlier);
            const tail = f(i) / trail_segments;
            const opacity = melee.ease(t, start, start + 0.025) * (1 - melee.ease(t, end - 0.038, end));
            var glint = rgb(0xf5e9ca);
            glint.a = @intFromFloat(145 * (1 - tail) * opacity);
            layers.appendAssumeCapacity(Layer.init(.{
                body.pt(front.localEdge(0.82 + 0.16 * tail)),  body.pt(front.localEdge(1)),
                back_body.pt(back.localEdge(1)), back_body.pt(back.localEdge(0.82 + 0.16 * age)),
            }, glint, forward));
            front = back;
            body = back_body;
        }
    }
}

pub fn previewSwoosh(g: *const game.Game, camera: rl.Camera3D) void {
    var buffer: [trail_segments]Layer = undefined;
    var layers = std.ArrayListUnmanaged(Layer).initBuffer(&buffer);
    const forward = rl.math.vector3Normalize(rl.math.vector3Subtract(camera.target, camera.position));
    appendSwoosh(g, forward, &layers, .preview);
    paintLayers(layers.items);
}

fn paintLayers(layers: []Layer) void {
    std.sort.insertion(Layer, layers, {}, Layer.backFirst);
    for (layers) |layer| {
        const p = layer.points;
        if (layer.vapor) {
            const gl = rl.gl;
            const center = rl.math.vector3Scale(rl.math.vector3Add(p[0], p[2]), 0.5);
            const up = rl.math.vector3Subtract(p[0], center);
            const right = rl.math.vector3Subtract(p[1], center);
            const c = layer.color;
            gl.rlBegin(gl.rl_triangles);
            for (0..8) |j| {
                gl.rlColor4ub(c.r, c.g, c.b, c.a);
                gl.rlVertex3f(center.x, center.y, center.z);
                gl.rlColor4ub(c.r, c.g, c.b, 0);
                for (j..j + 2) |k| {
                    const a = tau * f(k) / 8;
                    const at = rl.math.vector3Add(center, rl.math.vector3Add(rl.math.vector3Scale(right, @cos(a)), rl.math.vector3Scale(up, @sin(a))));
                    gl.rlVertex3f(at.x, at.y, at.z);
                }
            }
            gl.rlEnd();
            continue;
        }
        quad(p[0], p[1], p[2], p[3], layer.color);
    }
}

pub fn translucentEffects(g: *const game.Game, camera: rl.Camera3D) void {
    drawStains(g);
    const puffs_per_fire = 3;
    const wisps = 28;
    var buffer: [arena.braziers.len * puffs_per_fire + trail_segments + game.gas_slots * wisps]Layer = undefined;
    var layers = std.ArrayListUnmanaged(Layer).initBuffer(&buffer);
    const forward = rl.math.vector3Normalize(rl.math.vector3Subtract(camera.target, camera.position));
    const right = rl.math.vector3Normalize(rl.math.vector3CrossProduct(forward, camera.up));
    const up = rl.math.vector3CrossProduct(right, forward);
    for (g.gas) |cloud| {
        if (cloud.remaining == 0) continue;
        const age = cloud.age();
        const spread = cloud.radius();
        const fade = @min(1, f(cloud.remaining) * game.tick / 0.65);
        for (0..wisps) |i| {
            const a = f(i) * paper.golden_angle + 0.18 * age;
            const r = spread * 0.83 * @sqrt((f(i) + 0.5) / wisps);
            const cycle = 0.5 + 0.5 * @sin(2.1 * age + 1.4 * f(i));
            const p = v(cloud.pos.x + r * @cos(a), 0.27 + 0.54 * cycle, cloud.pos.z + r * @sin(a));
            const size = spread * (0.27 + 0.14 * cycle);
            const dx = rl.math.vector3Scale(right, size);
            const dy = rl.math.vector3Scale(up, size * 0.76);
            var color = rgb(if (i % 3 == 0) 0xedb8e8 else 0xc56cd4);
            color.a = @intFromFloat((164 + 52 * cycle) * fade);
            var puff = Layer.init(.{ rl.math.vector3Add(p, dy), rl.math.vector3Add(p, dx), rl.math.vector3Subtract(p, dy), rl.math.vector3Subtract(p, dx) }, color, forward);
            puff.vapor = true;
            layers.appendAssumeCapacity(puff);
        }
    }
    for (arena.braziers, 0..) |center, i| {
        const clock = fireClock(g.time, i);
        for (0..puffs_per_fire) |j| {
            const t = @mod(clock * 0.35 + f(j) / puffs_per_fire, 1);
            const p = v(center.x + 0.53 * t + 0.12 * @sin(t * 9 + f(j)), center.y + 0.43 + 1.92 * t, center.z - 0.23 * t + 0.10 * @cos(t * 6 + f(j)));
            const radius = 0.11 + 0.26 * t;
            const width = rl.math.vector3Scale(right, radius);
            const rise = rl.math.vector3Scale(up, radius * 0.67);
            var color = rgb(0x69675f);
            color.a = @intFromFloat(68 * @sin(t * std.math.pi));
            layers.appendAssumeCapacity(Layer.init(.{
                rl.math.vector3Add(p, rise),      rl.math.vector3Add(p, width),
                rl.math.vector3Subtract(p, rise), rl.math.vector3Subtract(p, width),
            }, color, forward));
        }
    }
    appendSwoosh(g, forward, &layers, .world);
    paintLayers(layers.items);
}

fn drawStains(g: *const game.Game) void {
    for (g.fx.stains) |s| {
        if (s.life <= 0) continue;
        const p = s.pos;
        var color = tint(rgb(switch (s.fluid) { .goo => 0x4f8f7a, .ichor => 0x865784, .blood => 0x73332f }), 0.77 + 0.23 * s.shade);
        color.a = @intFromFloat(255 * s.opacity());
        for (0..6) |i| {
            const a = tau * f(i) / 6;
            const e = tau * f(i + 1) / 6;
            const l = v(@cos(a) * s.size * s.stretch, 0, @sin(a) * s.size);
            const r = v(@cos(e) * s.size * s.stretch, 0, @sin(e) * s.size);
            const c = @cos(s.angle);
            const k = @sin(s.angle);
            tri(p, v(p.x + r.x * k - r.z * c, p.y, p.z + r.x * c + r.z * k), v(p.x + l.x * k - l.z * c, p.y, p.z + l.x * c + l.z * k), color);
        }
    }
}

pub fn opaqueEffects(g: *const game.Game) void {
    for (arena.braziers, 0..) |center, i| fire(center, g.time, i);
    for (g.fx.particles) |p| {
        if (p.life <= 0) continue;
        const color = switch (p.kind) {
            .blood => rgb(0xab3533),
            .spark => rgb(0xffc563),
            .dust => rgb(0xb3a18c),
            .ember => rgb(0xff8f3b),
            .heal => rgb(0xb7e2a8),
            .goo => rgb(0x7fcdb1),
            .ichor => rgb(0xd397c4),
            .spore => if (@mod(p.life * 9 + p.pos.x * 3, 2) < 1) rgb(0xd6a4c6) else rgb(0xc28cae),
            .bubble => rgb(0x9fe07a),
        };
        const age = p.life / p.max_life;
        const s = p.size * (0.60 + 0.40 * age);
        switch (p.kind) {
            .ichor => rl.drawCylinderEx(p.pos, height(p.pos, p.pos.y + 2.3 * s), s, 0, 6, color),
            .spark, .blood, .goo => {
                const end = rl.math.vector3Subtract(p.pos, rl.math.vector3Scale(p.velocity, if (p.kind == .goo) 0.04 else 0.025));
                rl.drawCylinderEx(p.pos, end, s * (if (p.kind == .goo) @as(f32, 0.8) else 0.55), 0, if (p.kind == .goo) 5 else 3, color);
            },
            // A bubble swells as it rises, then pops.
            .bubble => rl.drawCube(p.pos, p.size * (1.4 - age), p.size * (1.4 - age), p.size * (1.4 - age), color),
            else => rl.drawCube(p.pos, s, s * 1.23, s, color),
        }
    }
}

test "the swing trail follows actual travel including a lunge stopped by the rim" {
    for ([_]bool{ false, true }) |blocked| {
        const edge = arena.walk_apothem;
        var g = game.Game{ .pos = v(if (blocked) edge - 0.30 else 0, 0, 0), .face = v(1, 0, 0) };
        g.clearFoes();
        var samples: [64]V = undefined;
        samples[0] = g.pos;
        var i: usize = 0;
        while (i == 0 or g.actionProgress() < 0.57) {
            g.update(.{ .heavy = i == 0, .aim = g.face });
            i += 1;
            samples[i] = g.pos;
        }
        if (blocked) try std.testing.expectApproxEqAbs(edge, g.pos.x, 1e-4);
        const t = g.actionProgress() - game.trail_fraction;
        const tick_sample = @as(f32, @floatFromInt(i)) - game.trail_fraction * g.duration / game.tick;
        const index: usize = @intFromFloat(tick_sample);
        const expected = rl.math.vector3Lerp(samples[index], samples[index + 1], tick_sample - @floor(tick_sample));
        try std.testing.expect(game.distXZ(g.pos, expected) > 0.10);
        const blade = heroStroke(&g, t);
        var body = heroBody(&g, t, blade);
        var buffer: [trail_segments]Layer = undefined;
        var layers = std.ArrayListUnmanaged(Layer).initBuffer(&buffer);
        appendSwoosh(&g, g.face, &layers, .preview);
        try std.testing.expect(rl.math.vector3Distance(body.pt(blade.localEdge(1)), layers.items[trail_segments - 1].points[2]) < 1e-4);
        layers.clearRetainingCapacity();
        appendSwoosh(&g, g.face, &layers, .world);
        body.pos = expected;
        try std.testing.expect(rl.math.vector3Distance(body.pt(blade.localEdge(1)), layers.items[trail_segments - 1].points[2]) < 1e-4);
    }
}

test "the textured heavy blade agrees with gameplay contact geometry through impact" {
    var g = game.Game{ .face = v(0.6, 0, 0.8), .action = .heavy, .duration = 1 };
    for ([_]f32{ 0.47, 0.58, 0.72 }) |t| {
        g.timer = 1 - t;
        const actors = Actors.init(&g);
        const rig = actors.rig;
        const tip = rig.point(rig.bladePoint(1));
        const contact = melee.CuttingEdge.init(g.pos, g.face, t);
        try std.testing.expect(rl.math.vector3Distance(tip, contact.to) < 0.0001);
    }
}
