#version 330
in vec3 position;
in vec4 pigment;
in vec4 shadowClip;
in float clipY;
uniform sampler2D sunlightDepth;
uniform sampler2D lanternDepth;
uniform vec3 lightDirection;
uniform vec3 directColor;
uniform vec3 ambientColor;
uniform vec3 fogColor;
uniform vec3 lantern;
uniform sampler2D visionMask;
uniform vec3 sightCircle;
uniform bool solidFoe;
uniform bool premultiply;
uniform vec3 eye;
uniform vec4 viewSource;
uniform bool terrainPass;
uniform bool figureMask;
uniform sampler2D figureDepth;
out vec4 finalColor;

float fogOcclusion(float depth, float feather, float radius, float midOffset, float extent) {
    float behind = max(0.0, radius + midOffset - extent);
    float inFront = max(0.0, radius - midOffset - extent);
    float spread = min(sightSourceRadius, inFront) * min(1.0, behind / (2.0 * radius));
    return (depth + spread) / (min(groundFeather, feather) + 2.0 * spread);
}

// Evaluate the same segment/box overlap as arena.SightLine at the floor pixel.
float groundTransmission(vec2 origin, vec2 at) {
    vec2 halfRay = 0.5 * (at - origin);
    float radius = length(halfRay);
    if (radius < 0.0001) return 1.0;
    vec2 mid = origin + halfRay;
    vec2 axis = halfRay / radius;
    float blocked = 0.0;
    for (int i = 0; i < groundBlockCount; ++i) {
        vec2 offset = mid - stoneFootprints[i].xy;
        vec2 extent = stoneFootprints[i].zw;
        vec2 gap = abs(offset) - abs(halfRay) - extent;
        if (max(gap.x, gap.y) >= sightSourceRadius) continue;
        float crossGap = (abs(halfRay.y * offset.x - halfRay.x * offset.y)
                        - dot(extent, abs(halfRay.yx))) / radius;
        float depth = -max(max(gap.x, gap.y), crossGap);
        blocked = max(blocked, fogOcclusion(depth, min(featherCap, featherRatio * min(extent.x, extent.y)),
                                            radius, dot(offset, axis), dot(extent, abs(axis))));
    }
    // Basal flares are octagons. Match the support distances in SightLine.considerTree.
    vec2 h = abs(halfRay);
    vec2 diagonalHalf = abs(vec2(halfRay.x + halfRay.y, halfRay.x - halfRay.y)) * 0.70710678;
    for (int i = 0; i < trunks.length(); ++i) {
        vec2 offset = mid - trunks[i].xy;
        float r = trunks[i].z;
        vec2 gap = abs(offset) - h - r;
        if (max(gap.x, gap.y) >= sightSourceRadius) continue;
        vec2 diagonals = abs(vec2(offset.x + offset.y, offset.x - offset.y)) * 0.70710678 - diagonalHalf - r;
        float support = r * (max(h.x, h.y) + 0.41421356 * min(h.x, h.y));
        float normalGap = (abs(halfRay.y * offset.x - halfRay.x * offset.y) - support) / radius;
        float depth = -max(max(gap.x, gap.y), max(normalGap, max(diagonals.x, diagonals.y)));
        blocked = max(blocked, fogOcclusion(depth, min(featherCap, featherRatio * r),
                                            radius, dot(offset, axis), support / radius));
    }
    return 1.0 - smoothstep(0.0, 1.0, blocked);
}

float sightPower(float d, float reach) {
    return smoothstep(0.0, falloffFraction * reach, reach - d);
}

float sightRange(vec2 at, bool testFireObstacles) {
    float d = distance(at, sightCircle.xy);
    float power = sightPower(d, sightCircle.z);
#if BRAZIER_COUNT > 0
    if (power < 1.0 && sightCircle.z < dayReach) {
        for (int i = 0; i < BRAZIER_COUNT; ++i) {
            vec2 fire = braziers[i].xz;
            float lamp = sightPower(d, dayReach) * sightPower(distance(at, fire), fireReach);
            if (lamp > power) power = max(power, lamp * (testFireObstacles ? groundTransmission(fire, at) : 1.0));
        }
    }
#endif
    return power;
}

float floorSight(vec2 at) {
    return sightRange(at, true) * groundTransmission(sightCircle.xy, at);
}

const mat2 goldenTurn = mat2(-0.7373689, 0.6754903, -0.6754903, -0.7373689);

// Compare before interpolating so a moving receiver never snaps to a shadow texel.
float sunCoverage(vec2 pixel, vec3 p, vec2 gradient, float bias, ivec2 size) {
    ivec2 lo = ivec2(floor(pixel));
    vec2 weight = fract(pixel);
    float coverage = 0.0;
    for (int y = 0; y <= 1; ++y) for (int x = 0; x <= 1; ++x) {
        ivec2 tap = clamp(lo + ivec2(x,y), ivec2(0), size - 1);
        vec2 delta = (vec2(tap) + 0.5) / vec2(size) - p.xy;
        float ref = p.z + clamp(dot(gradient, delta), -0.012, 0.012) - bias;
        if (ref > texelFetch(sunlightDepth, tap, 0).r)
            coverage += (x == 0 ? 1.0 - weight.x : weight.x) * (y == 0 ? 1.0 - weight.y : weight.y);
    }
    return coverage;
}

float sunlightVisibility(float cosine, vec3 p, vec3 dx, vec3 dy) {
    float det = dx.x*dy.y - dx.y*dy.x;
    vec2 gradient = abs(det) > 1e-12
        ? vec2(dx.z*dy.y - dy.z*dx.y, dx.x*dy.z - dy.x*dx.z) / det
        : vec2(0);
    if (any(lessThan(p, vec3(0.0))) || any(greaterThan(p, vec3(1.0)))) return 1.0;
    ivec2 size = textureSize(sunlightDepth, 0);
    vec2 pixel = p.xy * vec2(size) - 0.5;
    float bias = mix(0.00010, 0.000035, cosine);
    float separation = 0.0;
    float blockers = 0.0;
    vec2 spoke = vec2(1, 0);
    for (int i = 0; i < 9; ++i) {
        ivec2 tap = clamp(ivec2(floor(pixel + 0.5 + spoke * (4.5 * sqrt(float(i))))), ivec2(0), size - 1);
        vec2 delta = (vec2(tap) + 0.5) / vec2(size) - p.xy;
        float gap = p.z + clamp(dot(gradient, delta), -0.012, 0.012) - bias - texelFetch(sunlightDepth, tap, 0).r;
        if (gap > 0.0) {
            separation += gap * sunDepthSpan;
            blockers += 1.0;
        }
        spoke = goldenTurn * spoke;
    }
    float radius = clamp(1.2 + 0.15 * separation / max(blockers, 1.0) * float(size.x) / sunExtent, 1.2, 14.0);
    if (blockers == 0.0) return 1.0 - 0.55 * sunCoverage(pixel, p, gradient, bias, size);
    float coverage = 0.0;
    const int samples = 24;
    for (int i = 0; i < samples; ++i) {
        float t = (float(i) + 0.5) / float(samples);
        coverage += (1.0 - t) * sunCoverage(pixel + radius * sqrt(t) * spoke, p, gradient, bias, size);
        spoke = goldenTurn * spoke;
    }
    return 1.0 - 0.55 * coverage * (2.0 / float(samples));
}

// Resolve each sample's own cube face so a soft edge can cross an atlas seam.
float lanternSample(vec3 direction, float bias, out float separationRatio) {
    separationRatio = 0.0;
    vec3 a = abs(direction);
    float z = max(max(a.x, a.y), a.z);
    if (z <= lanternClip.x || z >= lanternClip.y) return 1.0;
    int face;
    vec2 p;
    if (z == a.x) {
        face = direction.x > 0.0 ? 0 : 1;
        p = vec2(face == 0 ? -direction.z : direction.z, -direction.y);
    } else if (z == a.y) {
        face = direction.y > 0.0 ? 2 : 3;
        p = vec2(direction.x, face == 2 ? direction.z : -direction.z);
    } else {
        face = direction.z > 0.0 ? 4 : 5;
        p = vec2(face == 4 ? direction.x : -direction.x, -direction.y);
    }
    vec2 uv = 0.5 * (p / z + 1.0);
    ivec2 tile = ivec2(face % ATLAS_COLUMNS, face / ATLAS_COLUMNS);
    int faceWidth = textureSize(lanternDepth, 0).x / ATLAS_COLUMNS;
    float n = lanternClip.x;
    float f = lanternClip.y;
    float receiver = max(z - bias, n);
    float reference = f / (f - n) * (1.0 - n / receiver);
    // Interpolate light coverage after the depth test. Keep all four taps on this face.
    vec2 pixel = clamp(uv * float(faceWidth) - 0.5, vec2(0), vec2(faceWidth - 1));
    ivec2 lo = ivec2(floor(pixel));
    ivec2 hi = min(lo + 1, ivec2(faceWidth - 1));
    ivec2 origin = tile * faceWidth;
    vec4 depths = vec4(texelFetch(lanternDepth, origin + lo, 0).r,
                       texelFetch(lanternDepth, origin + ivec2(hi.x, lo.y), 0).r,
                       texelFetch(lanternDepth, origin + ivec2(lo.x, hi.y), 0).r,
                       texelFetch(lanternDepth, origin + hi, 0).r);
    float nearest = min(min(depths.x, depths.y), min(depths.z, depths.w));
    if (nearest < reference) {
        float blocker = f * n / (f - nearest * (f - n));
        separationRatio = max(0.0, receiver / blocker - 1.0);
    }
    vec4 lit = step(vec4(reference), depths);
    vec2 fxy = fract(pixel);
    return mix(mix(lit.x, lit.y, fxy.x), mix(lit.z, lit.w, fxy.x), fxy.y);
}

float lanternVisibility(vec3 direction, vec3 normal, float cosine) {
    vec3 axis = abs(normal.y) < 0.9 ? vec3(0,1,0) : vec3(1,0,0);
    vec3 tangent = normalize(cross(normal, axis));
    vec3 bitangent = cross(normal, tangent);
    float bias = mix(0.011, 0.0035, cosine);
    const float emitterRadius = 0.23;
    float separation = 0.0;
    float blockers = 0.0;
    vec2 spoke = vec2(1, 0);
    for (int i = 0; i < 5; ++i) {
        float ratio;
        lanternSample(direction + (tangent * spoke.x + bitangent * spoke.y) * (0.14 * sqrt(float(i))), bias, ratio);
        if (ratio > 0.0) {
            separation += ratio;
            blockers += 1.0;
        }
        spoke = goldenTurn * spoke;
    }
    if (blockers == 0.0) return 1.0;
    float radius = clamp(0.025 + emitterRadius * separation / blockers, 0.025, 0.55);
    const int count = 28;
    float sum = 0.0;
    for (int i = 0; i < count; i++) {
        float t = (float(i) + 0.5) / float(count);
        vec3 offset = (tangent * spoke.x + bitangent * spoke.y) * (sqrt(t) * radius);
        float ratio;
        sum += (1.0 - t) * lanternSample(direction + offset, bias, ratio);
        spoke = goldenTurn * spoke;
    }
    float visibility = clamp(sum * (2.0 / float(count)), 0.0, 1.0);
    return visibility;
}

vec3 firelight(vec3 source, vec3 n, float power, bool shadowed) {
    vec3 delta = source - position;
    float d2 = dot(delta,delta);
    if (d2 >= fireRange*fireRange) return vec3(0);
    float incidence = max(dot(n, delta * inversesqrt(max(d2, 0.001))), 0.0);
    if (incidence == 0.0) return vec3(0);
    float cutoff = max(1.0 - d2/(fireRange*fireRange), 0.0);
    float strength = power * cutoff*cutoff / (0.40 + d2);
    float visibility = shadowed ? lanternVisibility(-delta, n, incidence) : 1.0;
    return vec3(1.0, 0.42, 0.115) * incidence * strength * visibility;
}

in vec2 paperUV;
uniform sampler2D texture0;

// Bright cover darkens over a hidden figure; dark cover lightens.
vec3 veil(vec3 c) {
    float luma = dot(c, vec3(0.299, 0.587, 0.114));
    return mix(c + (1.0 - c) * 0.3, c * 0.45, smoothstep(0.1, 0.25, luma));
}

// Trace from the floor toward this plant. The highest stone hit is the surface
// behind the foliage on screen. Sample it at the same inset as art.gateBlock.
bool plantFogPoint(vec3 leaf, vec3 towardEye, out vec2 fogAt) {
    vec2 slope = towardEye.xz / max(towardEye.y, 0.0001);
    vec2 floorAt = leaf.xz - slope * (leaf.y - floorY);
    fogAt = floorAt;
    float nearest = floorY;
    vec2 invSlope = 1.0 / vec2(abs(slope.x) < 0.00001 ? 1.0 : slope.x,
                              abs(slope.y) < 0.00001 ? 1.0 : slope.y);
    for (int i = 0; i < stoneTops.length(); ++i) {
        bool beam = i == groundBlockCount;
        vec4 box = stoneFootprints[i];
        float low = max(nearest, beam ? lintelBottom : floorY);
        float high = min(leaf.y, stoneTops[i]);
        vec2 mid = floorAt + slope * (0.5 * (low + high) - floorY);
        if (high <= low || any(greaterThan(abs(mid - box.xy), box.zw + abs(slope) * (0.5 * (high-low))))) continue;
        vec2 a = (box.xy - box.zw - floorAt) * invSlope + floorY;
        vec2 b = (box.xy + box.zw - floorAt) * invSlope + floorY;
        if (abs(slope.x) >= 0.00001) { low = max(low, min(a.x,b.x)); high = min(high, max(a.x,b.x)); }
        if (abs(slope.y) >= 0.00001) { low = max(low, min(a.y,b.y)); high = min(high, max(a.y,b.y)); }
        if (high <= low) continue;
        nearest = high;
        vec2 hit = floorAt + slope * (high - floorY);
        fogAt = box.xy + (hit - box.xy) * max(vec2(0), 1.0 - visionCell / box.zw);
    }
    return nearest > floorY;
}

void shade() {
    if (figureMask) {
        finalColor = vec4(0.0);
        return;
    }
    vec3 n = normalize(cross(dFdx(position), dFdy(position)));
    // Evaluate quad derivatives before visibility and material branches.
    vec3 shadow = shadowClip.xyz / shadowClip.w * 0.5 + 0.5;
    vec3 shadowDx = dFdx(shadow), shadowDy = dFdy(shadow);
    int band = materialBand(paperUV);
    vec2 grain = grainUV(paperUV, band) * paperScale;
    vec2 grainDx = dFdx(grain), grainDy = dFdy(grain);
    bool stone = terrainPass && paperUV.x < 0.0;
    int taggedPart = bandPart(band);
    bool plant = terrainPass && taggedPart >= 0 && partTraits[taggedPart].plant;
    vec2 fogAt = position.xz;
    bool overStone = false;
    if (plant) overStone = plantFogPoint(position, viewSource.xyz - position * viewSource.w, fogAt);
    vec2 mapUV = stone ? vec2(1.0 + paperUV.x, paperUV.y) : fogAt / visionSpan + 0.5;
    vec4 coverage = texture(visionMask, mapUV);
    if (!solidFoe && (any(lessThan(mapUV, vec2(0))) || any(greaterThan(mapUV, vec2(1))))) discard;
    bool ground = terrainPass && n.y > 0.99 && abs(position.y - floorY) < 0.001;
    bool floorFog = ground || (plant && !overStone);
    vec2 filtered = solidFoe ? vec2(1.0) : (floorFog ? coverage.rg : coverage.ba);
    if (floorFog && filtered.g > 0.0 && filtered.g < 1.0) {
        float live = floorSight(fogAt);
        // Where exploration and current sight coincide, both follow the exact edge.
        filtered = vec2(filtered.r == filtered.g ? live : max(live, filtered.r), live);
    }
    if (plant && !overStone && filtered.g < 1.0) {
        // A wall also hides a wedge of floor beyond its footprint. A branch
        // on the visible side can project into that wedge from above.
        float physical = texture(visionMask, position.xz / visionSpan + 0.5).a;
        float branchSight = min(physical, sightRange(fogAt, false));
        if (branchSight > filtered.g && floorSight(fogAt) < branchSight)
            filtered = max(filtered, vec2(branchSight));
    }
    if ((!ground && filtered.r <= 0.001) || (!terrainPass && filtered.g <= 0.001)) discard;
    // Unexplored floor carries only the local fog color. Marks and objects require sight or memory.
    float range = distance(fogAt, sightCircle.xy) / sightCircle.z;
    vec3 murk = ambientColor * vec3(0.35, 0.32, 0.22) * (1.0 - smoothstep(0.75, 1.22, range));
    if (ground && filtered.r <= 0.001) {
        finalColor = vec4(murk, 1.0);
        return;
    }
    float known = smoothstep(0.0, 0.85, filtered.r);
    float sight = filtered.g;
    vec3 base = ground ? courtMoss(position.xz) : pigment.rgb;
    if (ground) {
        // Projected height tracks the camera across the floor, including offscreen rendering.
        float farAmount = smoothstep(-1.0, 1.0, clipY * gl_FragCoord.w);
        base *= mix(1.22, 0.78, farAmount);
    }
    int part = stone ? stonePart : (ground ? -1 : taggedPart);
    if (part == sacPart && !gl_FrontFacing) discard;
    if (part >= 0) base = dyedMaterial(base, materialCoords(part, band, paperUV, position, n), part, bandLocal(paperUV, band));
    if (part == stonePart) base = weatheredStone(base,position,n);
    vec3 memory = murk + base * (vec3(43,47,78) / 255.0) * (0.77 + 0.23 * n.y);
    if (sight == 0.0) {
        finalColor = vec4(mix(murk, memory, known), pigment.a);
        return;
    }
    vec3 lit;
    if (band == steelBand) {
        lit = polishedSteel(pigment.rgb, paperUV, n, normalize(viewSource.xyz - position * viewSource.w), lightDirection,
                            directColor, sqrt(ambientColor), lantern - position);
    } else {
        float overhead = n.y * 0.5 + 0.5;
        float incidence = max(dot(n, lightDirection), 0.0);
        float visibility = incidence > 0.0 && any(greaterThan(directColor, vec3(0.0)))
            ? sunlightVisibility(incidence, shadow, shadowDx, shadowDy) : 1.0;
        float shade = 1.0 - smoothstep(0.0, 0.55, incidence) * visibility;
        float fill = 1.0 - 0.40 * shade * smoothstep(0.0, 0.34, directColor.r);
        vec3 lighting = ambientColor * mix(0.48, 1.0, overhead) * fill + directColor * incidence * visibility;
        lighting += firelight(lantern, n, 6.4, true);
#if BRAZIER_COUNT > 0
        for (int i = 0; i < BRAZIER_COUNT; ++i)
            lighting += firelight(braziers[i], n, 7.5, false);
#endif
        vec3 albedo = pow(base *(0.50 + 0.50 * paperGrain(texture0, grain, grainDx, grainDy)), vec3(2.2));
        vec3 linear = albedo * max(lighting, 0.0);
        float peak = max(linear.r, max(linear.g,linear.b));
        float excess = max(peak - 0.58, 0.0);
        if (excess > 0.0) linear *= (0.58 + excess/(1.0 + excess/0.42)) / peak;
        lit = pow(linear, vec3(1.0/2.2));
        if (part == sacPart) {
            vec3 view = normalize(viewSource.xyz - position * viewSource.w);
            lit += sacSheen(n, view, lightDirection, directColor * visibility);
            vec3 lamp = lantern - position;
            lit += sacSheen(n, view, normalize(lamp), vec3(1.0, 0.80, 0.58)) * max(0.0, 1.0 - length(lamp) / 4.6);
        }
        if (part == bloatEyePart) lit = max(lit, base);
        float hot = smoothstep(0.84, 0.98, pigment.r) * smoothstep(0.18, 0.45, pigment.g-pigment.b);
        lit = mix(lit, max(lit, pigment.rgb), hot);
    }
    float below = max(-position.y - 0.7, 0.0);
    float density = below*0.22 + max(distance(position,eye)-30.0,0.0)*0.04;
    lit = mix(fogColor, lit, exp(-density));
    if (terrainPass) {
        float figure = texelFetch(figureDepth, ivec2(gl_FragCoord.xy), 0).r;
        if (figure < 1.0 && gl_FragCoord.z < figure - 0.00002) lit = veil(lit);
        lit = mix(murk, mix(memory, lit, sight), known);
    }
    finalColor = vec4(lit, terrainPass ? pigment.a : pigment.a * sight);
}

void main() {
    shade();
    if (premultiply) finalColor.rgb *= finalColor.a;
}
