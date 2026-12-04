in vec3 position;
in vec4 pigment;
in vec4 shadowClip;
in float clipY;
uniform sampler2D sunlightDepth;
uniform sampler2D lanternDepth;
uniform vec3 lightDirection;
uniform vec3 directColor;
uniform int itemCount;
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
uniform bool playView;
uniform bool figureMask;
uniform sampler2D figureDepth;
out vec4 finalColor;

float fogOcclusion(float depth, float feather, float radius, float midOffset, float extent) {
    float behind = max(0.0, radius + midOffset - extent);
    float inFront = max(0.0, radius - midOffset - extent);
    float spread = min(sightSourceRadius, inFront) * min(1.0, behind / (2.0 * radius));
    return (depth + spread) / (min(groundFeather, feather) + 2.0 * spread);
}

// Evaluate the same segment/box overlap as arena_sight.SightLine at the floor pixel.
float groundTransmission(vec2 origin, vec2 at) {
    vec2 halfRay = 0.5 * (at - origin);
    float radius = length(halfRay);
    if (radius < 0.0001) return 1.0;
    vec2 mid = origin + halfRay;
    vec2 axis = halfRay / radius;
    float blocked = 0.0;
    for (int i = 0; i < groundBlockCount; ++i) {
        vec2 span = stoneSpan(i);
        if (flatSightEye < span.y || flatSightEye >= span.x) continue;
        vec4 footprint = stoneFootprint(i);
        mat2 frame = stoneFrame(i);
        vec2 offset = frame * (mid - footprint.xy);
        vec2 ray = frame * halfRay;
        vec2 dir = frame * axis;
        vec2 extent = footprint.zw;
        vec2 gap = abs(offset) - abs(ray) - extent;
        if (max(gap.x, gap.y) >= sightSourceRadius) continue;
        float crossGap = (abs(ray.y * offset.x - ray.x * offset.y)
                        - dot(extent, abs(ray.yx))) / radius;
        float depth = -max(max(gap.x, gap.y), crossGap);
        blocked = max(blocked, fogOcclusion(depth, min(featherCap, featherRatio * min(extent.x, extent.y)),
                                            radius, dot(offset, dir), dot(extent, abs(dir))));
    }
    // Basal flares are octagons. Match the support distances in SightLine.considerTree.
    vec2 h = abs(halfRay);
    vec2 diagonalHalf = abs(vec2(halfRay.x + halfRay.y, halfRay.x - halfRay.y)) * diagonalScale;
    for (int i = 0; i < trunkCount; ++i) {
        vec3 trunk = trunkAt(i);
        vec2 offset = mid - trunk.xy;
        float r = trunk.z;
        vec2 gap = abs(offset) - h - r;
        if (max(gap.x, gap.y) >= sightSourceRadius) continue;
        vec2 diagonals = abs(vec2(offset.x + offset.y, offset.x - offset.y)) * diagonalScale - diagonalHalf - r;
        float support = r * (max(h.x, h.y) + trunkCorner * min(h.x, h.y));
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
    if (power < 1.0 && sightCircle.z < dayReach) {
        for (int i = 0; i < brazierCount; ++i) {
            vec2 fire = brazierAt(i).xz;
            float lamp = sightPower(d, dayReach) * sightPower(distance(at, fire), fireReach);
            if (lamp > power) power = max(power, lamp * (testFireObstacles ? groundTransmission(fire, at) : 1.0));
        }
    }
    return power;
}

ivec2 groundCellOf(vec2 p) {
    vec2 q = p / groundCell;
    return ivec2(mix(floor(q), ceil(q) - 1.0, equal(p, groundExtent))) + ivec2(groundSide / 2);
}

bool groundCellInside(ivec2 c) {
    return all(greaterThanEqual(c, ivec2(0))) && all(lessThan(c, ivec2(groundSide)));
}

const float groundHalfCell = 0.5 * groundCell;

vec2 groundCellCentre(ivec2 c) {
    return (vec2(c) + 0.5) * groundCell - groundHalf;
}

bool wetCell(vec4 k) {
    return k.w > dryWater;
}

vec4 groundCellData(ivec2 c) {
    if (!groundCellInside(c)) return vec4(0.0, 0.0, 0.0, dryWater);
    return texelFetch(groundData, c, 0);
}

int groundCoverOf(ivec2 c) {
    if (!groundCellInside(c)) return baseCover;
    return int(texelFetch(groundData, c + ivec2(0, coverPlane), 0).x);
}

bool clippedCorner(vec4 bank, vec2 q) {
    vec2 a = vec2(bank.x, 0), b = bank.zw, c = vec2(0, bank.y);
    return dot(q - a, vec2(a.y - b.y, b.x - a.x)) > 0.0 ||
           dot(q - b, vec2(b.y - c.y, c.x - b.x)) > 0.0;
}

float edgeDistance(vec2 p, vec2 a, vec2 b) {
    vec2 d = b - a;
    return length((p - a) - d * clamp(dot(p - a, d) / dot(d,d), 0.0, 1.0));
}

// The cell whose ground lies under p: a bend's clipped corner belongs to the cell beside it.
ivec2 groundSurfaceCell(vec2 p) {
    ivec2 c = groundCellOf(p);
    vec4 k = groundCellData(c);
    if (hasCorners(k)) {
        vec2 local = p - groundCellCentre(c);
        for (int n = 0; n < turns.length(); ++n) {
            int profile = cornerProfile(k, n);
            vec2 q = groundHalfCell - local * vec2(turns[n]);
            if (profile >= 0 && clippedCorner(bankProfiles[profile], q)) return c + ivec2(turns[n].x, 0);
        }
    }
    return c;
}

vec4 groundSurface(vec2 p) {
    ivec2 c = groundSurfaceCell(p);
    vec4 k = groundCellData(c);
    if (!hasCorners(k)) k.x += dot(k.yz, p - groundCellCentre(c));
    return k;
}

vec3 groundCoverAt(vec3 at) {
    vec2 p = at.xz;
    vec2 q = (p + groundHalf) / groundCell - 0.5;
    ivec2 home = ivec2(floor(q + 0.5));
    if (groundCellInside(home) && all(notEqual(p, groundExtent))) {
        vec4 paint = texelFetch(groundData, home + ivec2(0, coverPlane), 0);
        if (paint.z > 0.5) return groundCover(int(paint.x), p);
    }
    int materials[9];
    int style = border_inherit;
    float nearest = 8.0;
    int first = -1;
    bool mixed = false;
    float height = at.y - floorY;
    float share[coverCount];
    for (int t = 0; t < coverCount; ++t) share[t] = 0.0;
    float total = 0.0;
    for (int j = 0; j < 3; ++j) for (int i = 0; i < 3; ++i) {
        ivec2 c = home + ivec2(i - 1, j - 1);
        materials[j * 3 + i] = -1;
        if (!groundCellInside(c)) continue;
        if (!groundFlat) {
            vec4 k = groundCellData(c);
            float rise = hasCorners(k) ? k.x : k.x + dot(k.yz, p - groundCellCentre(c));
            if (abs(rise - height) > groundStride) continue;
        }
        ivec2 paint = ivec2(texelFetch(groundData, c + ivec2(0, coverPlane), 0).xy);
        materials[j * 3 + i] = paint.x;
        if (first < 0) first = paint.x;
        mixed = mixed || paint.x != first;
        vec2 d = q - vec2(c);
        float dist = dot(d, d);
        if (paint.y != border_inherit && dist < nearest) {
            nearest = dist;
            style = paint.y;
        }
    }
    if (!mixed && first >= 0) return groundCover(first, p);
    vec2 bend = vec2(smoothNoise(p * 0.91 + vec2(11, 3)), smoothNoise(p * 0.91 + vec2(-7, 23))) - 0.5;
    vec2 offset = 0.44 * bend;
    float sharpness = 2.0;
    if (style == border_blend) { offset *= 0.35; sharpness = 1.0; }
    if (style == border_natural) sharpness = 5.0;
    if (style == border_straight) { offset = vec2(0); sharpness = 18.0; }
    if (style == border_tiled && materials[4] >= 0) return groundCover(materials[4], p);
    if (style == border_frayed) {
        offset += 0.7 * (smoothNoise(p * vec2(13, 3)) - 0.5) * vec2(0.4, 1);
        sharpness = 9.0;
    }
    if (style == border_jagged) {
        offset += 0.65 * (abs(fract(p.yx * 2.7 + bend) * 2.0 - 1.0) - 0.5);
        sharpness = 14.0;
    }
    if (style == border_scallop) {
        offset += 0.36 * cos(p.yx * 11.0 + bend * 3.0);
        sharpness = 10.0;
    }
    if (style == border_speckle) {
        offset += (vec2(smoothNoise(p * 18.0), smoothNoise(p * 18.0 + 37.0)) - 0.5) * 1.05;
        sharpness = 16.0;
    }
    for (int j = 0; j < 3; ++j) for (int i = 0; i < 3; ++i) {
        int material = materials[j * 3 + i];
        if (material < 0) continue;
        vec2 d = abs(q - vec2(home + ivec2(i-1, j-1)) + offset);
        vec2 tail = max(1.5 - d, vec2(0));
        vec2 w = mix(0.75 - d*d, 0.5*tail*tail, step(vec2(0.5), d));
        float weight = w.x * w.y;
        share[material] += weight;
        total += weight;
    }
    if (total == 0.0) return groundCover(groundCoverOf(groundSurfaceCell(at.xz)), at.xz);
    vec3 color = vec3(0);
    float sum = 0.0;
    for (int t = 0; t < coverCount; ++t) {
        if (share[t] <= 0.0) continue;
        if (share[t] >= total) return groundCover(t, p);
        vec2 edge = mat2(0.8, 0.6, -0.6, 0.8) * p * coverEdgeScale[t] + vec2(17, 31) * float(t);
        float grain = style == border_natural ? 0.55 + 0.9 * smoothNoise(edge) : 1.0;
        float weight = pow(share[t] / total * grain, sharpness);
        color += weight * groundCover(t, p);
        sum += weight;
    }
    return color / sum;
}

float groundRise(vec2 p) {
    return groundFlat ? 0.0 : groundSurface(p).x;
}

float floorSight(vec2 at) {
    float range = sightRange(at, true);
    return range > 0.0 ? range * groundTransmission(sightCircle.xy, at) : 0.0;
}

const float sunShadowDepth = 0.70;

float sunReference(vec3 p, vec2 gradient, ivec2 tap, ivec2 size, float bias) {
    vec2 delta = (vec2(tap) + 0.5) / vec2(size) - p.xy;
    return p.z + clamp(dot(gradient, delta), -0.012, 0.012) - bias;
}

// Compare before interpolating so a moving receiver never snaps to a shadow texel.
float sunCoverage(vec2 pixel, vec3 p, vec2 gradient, float bias, ivec2 size) {
    ivec2 lo = ivec2(floor(pixel));
    vec2 weight = fract(pixel);
    float coverage = 0.0;
    for (int y = 0; y <= 1; ++y) for (int x = 0; x <= 1; ++x) {
        ivec2 tap = clamp(lo + ivec2(x,y), ivec2(0), size - 1);
        if (sunReference(p, gradient, tap, size, bias) > texelFetch(sunlightDepth, tap, 0).r)
            coverage += (x == 0 ? 1.0 - weight.x : weight.x) * (y == 0 ? 1.0 - weight.y : weight.y);
    }
    return coverage;
}

float spiralTap(int i, int count, out float weight) {
    float t = (float(i) + 0.5) / float(count);
    weight = 2.0 * (1.0 - t) / float(count);
    return sqrt(t);
}

float sunlightVisibility(float cosine, vec3 p, vec3 dx, vec3 dy, bool relief) {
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
        float gap = sunReference(p, gradient, tap, size, bias) - texelFetch(sunlightDepth, tap, 0).r;
        if (gap > 0.0) {
            separation += gap * sunDepthSpan;
            blockers += 1.0;
        }
        spoke = goldenTurn * spoke;
    }
    float contact = sunCoverage(pixel, p, gradient, bias, size);
    if (blockers == 0.0) return 1.0 - sunShadowDepth * contact;
    float gapTexels = separation / blockers * float(size.x) / sunExtent;
    float radius = relief ? clamp(1.8 + 0.23 * gapTexels, 1.8, 22.0)
                          : clamp(1.2 + 0.15 * gapTexels, 1.2, 14.0);
    float coverage = 0.0;
    const int samples = 24;
    for (int i = 0; i < samples; ++i) {
        float weight;
        float reach = spiralTap(i, samples, weight);
        coverage += weight * sunCoverage(pixel + radius * reach * spoke, p, gradient, bias, size);
        spoke = goldenTurn * spoke;
    }
    if (relief) coverage = mix(contact, coverage, smoothstep(0.0, 3.0, blockers));
    return 1.0 - sunShadowDepth * coverage;
}

// Resolve each sample's own cube face so a soft edge can cross an atlas seam.
float lanternSample(vec3 direction, float bias, out float separationRatio) {
    separationRatio = 0.0;
    vec3 a = abs(direction);
    float z = max(max(a.x, a.y), a.z);
    if (z <= lanternClip.x || z >= lanternClip.y) return 1.0;
    int face;
    if (z == a.x) face = direction.x > 0.0 ? positiveFace.x : negativeFace.x;
    else if (z == a.y) face = direction.y > 0.0 ? positiveFace.y : negativeFace.y;
    else face = direction.z > 0.0 ? positiveFace.z : negativeFace.z;
    vec2 p = vec2(dot(direction, faceRight[face]), dot(direction, faceUp[face]));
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
        float weight;
        vec3 offset = (tangent * spoke.x + bitangent * spoke.y) * (spiralTap(i, count, weight) * radius);
        float ratio;
        sum += weight * lanternSample(direction + offset, bias, ratio);
        spoke = goldenTurn * spoke;
    }
    return clamp(sum, 0.0, 1.0);
}

const vec3 fireColor = vec3(1.0, 0.42, 0.115);
const float lanternPower = 6.4, brazierPower = 10.0;

float fireStrength(vec3 delta, float power) {
    float d2 = dot(delta, delta);
    float cutoff = max(1.0 - d2/(fireRange*fireRange), 0.0);
    return power * cutoff*cutoff / (fireSoftening + d2);
}

vec3 firelight(vec3 source, vec3 n, float power, bool shadowed) {
    vec3 delta = source - position;
    float d2 = dot(delta,delta);
    if (d2 >= fireRange*fireRange) return vec3(0);
    float incidence = max(dot(n, delta * inversesqrt(max(d2, 0.001))), 0.0);
    if (incidence == 0.0) return vec3(0);
    float visibility = shadowed ? lanternVisibility(-delta, n, incidence) : 1.0;
    return fireColor * incidence * fireStrength(delta, power) * visibility;
}

uniform float time;

float brazierIntensity(vec3 source) {
    float phase = dot(source.xz, vec2(1.73, 2.41));
    return brazierPower * (0.81 + 0.052 * sin(5.1*time + phase) + 0.032 * sin(8.7*time - phase));
}

const float standardGravity = 9.81;
const float rippleTimeScale = 0.125;
const int waveTrains = 5;
// Direction (xy), wavenumber (z) and steepness (w); trains alternate between two drifting fields of chop.
const vec4 waveTrain[waveTrains] = vec4[](
    vec4(0.94, 0.34, 1.1, 0.12), vec4(0.72, -0.69, 1.7, 0.11), vec4(0.98, 0.17, 2.6, 0.10), vec4(0.50, 0.87, 4.0, 0.08),
    vec4(-0.31, 0.95, 5.8, 0.05));
float waveLeanMax() {
    float sum = 0.0;
    for (int i = 0; i < waveTrains; ++i) sum += waveTrain[i].w;
    return sum;
}
const float chopScale = 0.21, chopDrift = 0.011, chopCalm = 0.65, chopRough = 1.3;
const float waterIndex = 1.33;
const float waterF0 = (waterIndex - 1.0) * (waterIndex - 1.0) / ((waterIndex + 1.0) * (waterIndex + 1.0));
// The overhead camera sees the surface near normal incidence, where Fresnel alone leaves it nearly matte.
const float waterSheen = 0.35, skyGlow = 0.45, skyHorizon = 1.45, skyZenith = 0.3;
const vec3 waterSky = vec3(0.62, 0.78, 0.92);
const float glintLean = 0.35, glintGain = 1.1, sparkleLean = 0.4, sparkleGain = 9.0;
const int shoreRidges = 3;
const float ridgeSpacing = 0.3, ridgeSpeed = 0.05, ridgeWidth = 0.045, ridgeFoam = 0.3;
const float waterAbsorption = 0.55;
const vec3 shallowWater = vec3(0.37, 0.55, 0.52);
const vec3 foamColor = vec3(0.49, 0.59, 0.55);
// Below this a focusing surface has already crossed its focal depth; it caps how bright a caustic gets.
const float causticFloor = 0.3;

// The surface's slope (xy) and its Laplacian (z); `swell` is the longest train's crest, 0 to 1.
vec3 waterWaves(vec2 p, out float swell) {
    vec3 w = vec3(0.0);
    swell = 0.0;
    vec2 drift = vec2(1.0, -0.7) * (time * chopDrift);
    vec2 chop = vec2(smoothNoise(p * chopScale + drift), smoothNoise(p.yx * (chopScale * 1.37) - drift + 17.0));
    chop = mix(vec2(chopCalm), vec2(chopRough), chop);
    for (int i = 0; i < waveTrains; ++i) {
        vec2 d = normalize(waveTrain[i].xy);
        float k = waveTrain[i].z;
        float a = waveTrain[i].w * ((i & 1) == 0 ? chop.x : chop.y);
        float phase = k * dot(d, p) - sqrt(standardGravity * k) * (time * rippleTimeScale) + 2.4 * float(i);
        w.xy += d * (a * cos(phase));
        w.z -= a * k * sin(phase);
        if (i == 0) swell = 0.5 + 0.5 * sin(phase);
    }
    return w;
}

float shoreRipples(vec2 p, float shore, float swell) {
    float s = (shore + time * ridgeSpeed) / ridgeSpacing;
    float ridge = floor(s);
    float fromCrest = min(fract(s), 1.0 - fract(s)) * ridgeSpacing;
    float width = max(fwidth(shore), ridgeWidth);
    float line = 1.0 - smoothstep(ridgeWidth * 0.5, width + ridgeWidth * 0.5, fromCrest);
    float reach = 1.0 - smoothstep(0.0, ridgeSpacing * float(shoreRidges), shore);
    float strength = mix(0.35, 1.0, smoothNoise(p * 1.7 + vec2(ridge * 3.1, ridge * 1.3)));
    return ridgeFoam * line * reach * strength * (0.5 + 0.5 * swell);
}

float rimDistance(vec2 p) {
    ivec2 c = groundCellOf(p);
    float nearest = groundCell;
    for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
        ivec2 m = c + ivec2(i, j);
        vec4 k = groundCellData(m);
        bool wet = wetCell(k);
        vec2 local = p - groundCellCentre(m);
        float boxDist = length(max(abs(local) - groundHalfCell, 0.0));
        if (boxDist >= nearest) continue;
        float dist = wet ? groundCell : boxDist;
        if (wet && !hasCorners(k) && any(notEqual(k.yz, vec2(0.0)))) {
            float slope = k.y != 0.0 ? k.y : k.z;
            float cut = (k.w - k.x) / abs(slope);
            if (cut <= groundHalfCell) {
                vec2 q = k.y != 0.0 ? local : local.yx;
                q.x *= sign(slope);
                vec2 dryEdge = clamp(q, vec2(max(-groundHalfCell, cut), -groundHalfCell), vec2(groundHalfCell));
                dist = length(q - dryEdge);
            }
        }
        if (hasCorners(k)) for (int n = 0; n < turns.length(); ++n) {
            int profile = cornerProfile(k, n);
            if (profile < 0) continue;
            vec4 bank = bankProfiles[profile];
            vec2 q = groundHalfCell - local * vec2(turns[n]);
            bool clipped = clippedCorner(bank, clamp(q, 0.0, groundCell));
            if ((!wet && !clipped) || wetCell(groundCellData(m + ivec2(turns[n].x, 0))) == wet) continue;
            float d = min(edgeDistance(q, vec2(bank.x, 0), bank.zw), edgeDistance(q, bank.zw, vec2(0, bank.y)));
            dist = wet ? min(dist, clipped ? boxDist : d) : max(dist, d);
        }
        nearest = min(nearest, dist);
    }
    return nearest;
}

// Sunlight refracted through the rippled surface onto ground `depth` below it: the beam's cross-section
// shrinks by 1 + depth (1 - 1/n) times the surface's Laplacian, so light gathers under the troughs' curves.
float causticFocus(vec2 p, float depth) {
    float swell;
    float curvature = waterWaves(p, swell).z;
    return 1.0 / max(1.0 + depth * (1.0 - 1.0 / waterIndex) * curvature, causticFloor);
}

float waterReflectance(float cosine) {
    return waterF0 + (1.0 - waterF0) * pow(1.0 - cosine, 5.0);
}

// The ripples tilt too little for a mirror lobe to reach the overhead camera, so the facets leaning furthest
// toward the half vector, measured against the steepest lean the trains can sum to, catch the light.
vec3 waterGlint(vec3 toLight, vec3 n, vec3 view, vec3 color) {
    vec3 h = normalize(toLight + view);
    float across = length(h.xz);
    if (across < 0.0001) return vec3(0.0);
    float lean = dot(n.xz, h.xz / across) / (n.y * waveLeanMax());
    float sparkle = smoothstep(sparkleLean, 1.0, lean);
    return color * (glintGain * smoothstep(glintLean, 1.0, lean) + sparkleGain * sparkle * sparkle * sparkle) * max(dot(n, toLight), 0.0);
}

// Facets leaning toward the camera mirror the deep sky overhead, those leaning away the bright horizon behind it.
vec3 skyReflection(vec3 n, vec3 view) {
    vec2 toward = normalize(view.xz + vec2(0.0001, 0.0));
    float facing = dot(n.xz, toward) / (n.y * waveLeanMax());
    vec3 sky = ambientColor * waterSky * mix(skyHorizon, skyZenith, smoothstep(-0.9, 0.9, facing));
    return sky + directColor * skyGlow * pow(max(dot(reflect(-view, n), lightDirection), 0.0), 6.0);
}

in vec2 paperUV;
in vec3 anchor;
uniform sampler2D texture0;

const float displayGamma = 2.2;

bool landTagged(float tag) {
    return abs(paperUV.y - tag) < landTagTolerance;
}

vec3 veil(vec3 c) {
    return mix(c + (1.0 - c) * 0.3, c * 0.45, smoothstep(0.1, 0.25, luma(c)));
}

// Trace from the floor toward this plant. The highest stone hit is the surface
// behind the foliage on screen. Sample it at the same inset as art.stoneUV.
vec2 visionUV(vec2 world) {
    return world / visionSpan + 0.5;
}

bool plantFogPoint(vec3 leaf, vec3 towardEye, out vec2 fogAt) {
    float base = floorY + groundRise(leaf.xz);
    vec2 worldSlope = towardEye.xz / max(towardEye.y, 0.0001);
    vec2 worldFloorAt = leaf.xz - worldSlope * (leaf.y - base);
    fogAt = worldFloorAt;
    float nearest = base;
    for (int i = 0; i < stoneCount; ++i) {
        vec2 span = stoneSpan(i);
        float low = max(nearest, span.y);
        float high = min(leaf.y, span.x);
        if (high <= low) continue;
        vec4 box = stoneFootprint(i);
        mat2 frame = stoneFrame(i);
        vec2 slope = frame * worldSlope;
        vec2 floorAt = frame * (worldFloorAt - box.xy);
        vec2 mid = floorAt + slope * (0.5 * (low + high) - base);
        if (any(greaterThan(abs(mid), box.zw + abs(slope) * (0.5 * (high-low))))) continue;
        vec2 invSlope = 1.0 / vec2(abs(slope.x) < 0.00001 ? 1.0 : slope.x,
                                  abs(slope.y) < 0.00001 ? 1.0 : slope.y);
        vec2 a = (-box.zw - floorAt) * invSlope + base;
        vec2 b = (box.zw - floorAt) * invSlope + base;
        if (abs(slope.x) >= 0.00001) { low = max(low, min(a.x,b.x)); high = min(high, max(a.x,b.x)); }
        if (abs(slope.y) >= 0.00001) { low = max(low, min(a.y,b.y)); high = min(high, max(a.y,b.y)); }
        if (high <= low) continue;
        nearest = high;
        vec2 hit = floorAt + slope * (high - base);
        vec2 inset = max(vec2(0), box.zw - visionCell);
        fogAt = box.xy + clamp(hit, -inset, inset) * frame;
    }
    return nearest > base;
}

uniform bool flamePass;

float flameLobe(vec2 p, float root, float height, float width, float phase, float drift) {
    float h = clamp((p.y - 0.14) / height, 0.0, 1.0);
    float curl = h * (0.12 * sin(phase - 7.0*h) + drift * h);
    float above = max(0.0, p.y - (0.14 + height));
    float below = min(0.0, p.y - 0.14) / 0.115;
    float breadth = width * (1.0 - h) * (0.86 + 0.18 * sin(5.8*h - phase));
    return breadth - length(vec2(p.x - root - curl, above * 2.0 + below * width));
}

vec4 flameColor(vec2 uv, float phase) {
    vec2 p = vec2(uv.x * 2.0 - 1.0, uv.y);
    vec2 flow = vec2(p.x * 3.0 + phase * 0.12, p.y * 4.0 - time * 3.2);
    float eddy = smoothNoise(flow) - 0.5;
    p.x += (0.05 + 0.30 * p.y) * eddy;
    p.y += 0.065 * (smoothNoise(flow + vec2(7, 3)) - 0.5);
    float t = time * 4.5 + phase;
    float left = flameLobe(p, -0.32, 0.43 + 0.10*sin(t), 0.30, t + 2.1, 0.12);
    float main = flameLobe(p, -0.03, 0.67 + 0.13*sin(t*0.76), 0.44, t, 0.13);
    float right = flameLobe(p, 0.34, 0.36 + 0.12*cos(t*1.17), 0.27, t + 4.7, -0.16);
    float base = 0.50 - length(vec2(p.x, (p.y - 0.20) * 2.65));
    float tongues = max(main, max(left, right));
    float body = max(base, min(tongues, base + 2.65 * max(p.y - 0.20, 0.0)));
    float heat = body + 0.12 * (1.0 - p.y) + 0.06 * eddy;
    vec3 color = mix(vec3(0.93, 0.22, 0.045), vec3(1.0, 0.62, 0.12), smoothstep(0.04, 0.23, heat));
    color = mix(color, vec3(1.0, 0.94, 0.66), smoothstep(0.23, 0.42, heat));
    float core = smoothstep(-0.045, 0.20, body);
    float halo = smoothstep(-0.32, 0.0, body);
    float alpha = 0.60 * core + 0.20 * halo;
    return vec4(mix(vec3(1.0, 0.35, 0.06), color, core), alpha);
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
    // Stone UVs carry the fog sample point; their integer parts carry the ruin's variation sample (art.stoneUV).
    bool stone = terrainPass && stoneTagged(paperUV);
    vec2 uv = paperUV;
    vec2 stoneSample = vec2(0.5);
    if (stone) {
        vec2 variant = stoneVariant(paperUV);
        uv = stoneFog(paperUV, variant);
        stoneSample = stoneSampleOf(variant);
    }
    bool landform = terrainPass && paperUV.x == 0.0 && paperUV.y < groundTag + landTagTolerance;
    bool cliff = landform && landTagged(cliffTag);
    bool water = landform && landTagged(waterTag);
    if (landform) uv = vec2(0.0);
    int band = materialBand(uv);
    vec2 grain = grainUV(uv, band);
    vec2 grainDx = dFdx(grain), grainDy = dFdy(grain);
    int taggedMaterial = bandMaterial(band);
    int taggedPart = materialPart(taggedMaterial);
    bool plant = terrainPass && taggedPart >= 0 && partTraits[taggedPart].plant;
    float footing = plant && playView ? clamp(anchor.z, 0.0, 1.0) : 0.0;
    vec2 fogAt = position.xz;
    bool overStone = false;
    vec3 towardEye = viewSource.xyz - position * viewSource.w;
    if (plant && playView) overStone = plantFogPoint(position, towardEye, fogAt);
    // A cliff face takes its visibility from just outside the bank.
    if (cliff) {
        vec3 outward = dot(n, towardEye) < 0.0 ? -n : n;
        if (dot(outward.xz, outward.xz) > 0.01) fogAt += normalize(outward.xz) * 0.03;
    }
    vec2 mapUV = stone ? stoneMapUV(uv) : visionUV(fogAt);
    vec4 coverage = playView ? texture(visionMask, mapUV) : vec4(1.0);
    if (playView && !solidFoe && (any(lessThan(mapUV, vec2(0))) || any(greaterThan(mapUV, vec2(1))))) discard;
    bool ground = landform && landTagged(groundTag);
    bool floorFog = landform || (plant && !overStone);
    vec2 filtered = solidFoe ? vec2(1.0) : (floorFog ? groundSight(coverage) : objectSight(coverage));
    // floorSight is never negative; -1 marks it not yet evaluated.
    float live = -1.0;
    if (groundFlat && floorFog && filtered.g > 0.0 && filtered.g < 1.0) {
        live = floorSight(fogAt);
        filtered = vec2(filtered.r == filtered.g ? live : max(live, filtered.r), live);
    }
    if (plant && !overStone && filtered.g < 1.0) {
        // A wall also hides a wedge of floor beyond its footprint. A branch
        // on the visible side can project into that wedge from above.
        float physical = objectSight(texture(visionMask, visionUV(position.xz))).y;
        float branchSight = min(physical, sightRange(fogAt, false));
        if (branchSight > filtered.g && (!groundFlat || (live >= 0.0 ? live : floorSight(fogAt)) < branchSight))
            filtered = max(filtered, vec2(branchSight));
    }
    if (footing > 0.0) {
        // Over floor better known than its plant, a footed part dissolves into that floor instead of darkening against it.
        vec2 foot = objectSight(texture(visionMask, visionUV(anchor.xy)));
        float held = mix(filtered.x, foot.x, footing);
        float shown = max(held, filtered.x);
        if (screenDither(gl_FragCoord.xy) * shown > held) discard;
        filtered = vec2(shown, mix(filtered.y, foot.y, footing));
        fogAt = mix(fogAt, anchor.xy, footing);
    }
    float itemLight = 0.0;
    for (int i = 0; i < itemCount; ++i) {
        vec3 delta = itemLights[i] - position;
        float d2 = dot(delta, delta);
        float falloff = max(0.0, 1.0 - d2 / 2.25);
        itemLight += falloff * falloff * max(dot(n, delta), 0.0) * inversesqrt(max(d2, 0.01));
    }
    if (landform && itemLight > filtered.g)
        filtered = max(filtered, vec2(min(1.0, itemLight) * groundTransmission(sightCircle.xy, fogAt)));
    if ((!landform && filtered.r <= 0.001) || (!terrainPass && filtered.g <= 0.001)) discard;
    // Unexplored floor carries only the local fog color. Marks and objects require sight or memory.
    float range = distance(fogAt, sightCircle.xy) / sightCircle.z;
    vec3 murk = ambientColor * vec3(0.35, 0.32, 0.22) * (1.0 - smoothstep(0.75, murkReach, range));
    if (landform && filtered.r <= 0.001) {
        finalColor = vec4(murk, 1.0);
        return;
    }
    float known = smoothstep(0.0, 0.85, filtered.r);
    float sight = filtered.g;
    if (flamePass) {
        finalColor = flameColor(paperUV, pigment.r * 37.0);
        finalColor.a *= sight;
        if (finalColor.a < 0.002) discard;
        return;
    }
    vec3 base = ground ? groundCoverAt(position) : pigment.rgb;
    if (ground) {
        float farAmount = smoothstep(-1.0, 1.0, clipY * gl_FragCoord.w);
        base *= mix(1.22, 0.78, farAmount);
        // Each level up reads a shade lighter, so a step seen over its lip still shows.
        base *= max(0.6, 1.0 + 0.08 * (position.y - floorY));
    }
    // A stone's alpha carries its cut (wardrobe.Fitting.stoneAlpha); stone is always opaque.
    int material = stone ? stoneMaterial(pigment.a) : (cliff ? cliffPart : (landform ? -1 : taggedMaterial));
    int part = materialPart(material);
    discardSacBack(part);
    base = partMaterial(base, material, band, uv, position, n, stone ? stoneSample : bandLocal(uv, band));
    float alpha = stone ? 1.0 : pigment.a;
    float foam = 0.0;
    if (water) {
        vec2 p = position.xz;
        float swell;
        vec3 waves = waterWaves(p, swell);
        n = normalize(vec3(-waves.x, 1.0, -waves.y));
        float depth = max(position.y - floorY - groundRise(p), 0.0);
        float shore = min(rimDistance(p), depth);
        float body = 1.0 - exp(-depth * waterAbsorption);
        float margin = smoothstep(0.0, 0.42, shore);
        base = mix(shallowWater, pigment.rgb, body * mix(0.62, 1.0, margin));
        float lap = 0.035 + 0.09 * swell;
        float crest = abs(shore - lap);
        float width = max(fwidth(shore), 0.012);
        foam = 0.38 * smoothstep(0.28, 0.84, swell) * (1.0 - smoothstep(0.008, 0.008 + width, crest));
        foam = max(foam, shoreRipples(p, shore, swell));
        alpha = body * mix(0.78, 1.0, margin);
    }
    vec3 memory = murk + base * (vec3(43,47,78) / 255.0) * (0.77 + 0.23 * n.y);
    if (sight == 0.0) {
        finalColor = vec4(mix(murk, memory, known), alpha);
        return;
    }
    vec3 view = normalize(towardEye);
    vec3 lamp = lantern - position;
    float overhead = n.y * 0.5 + 0.5;
    float incidence = max(dot(n, lightDirection), 0.0);
    float visibility = incidence > 0.0 && any(greaterThan(directColor, vec3(0.0)))
        ? sunlightVisibility(incidence, shadow, shadowDx, shadowDy, landform && !groundFlat) : 1.0;
    float shadowed = 1.0 - smoothstep(0.0, 0.55, incidence) * visibility;
    float fill = 1.0 - 0.40 * shadowed * smoothstep(0.0, 0.34, directColor.r);
    float submerged = (ground || cliff) && !groundFlat ? floorY + groundSurface(fogAt).w - position.y : 0.0;
    float focus = submerged > 0.0 ? causticFocus(fogAt, submerged) : 1.0;
    vec3 lighting = ambientColor * mix(0.48, 1.0, overhead) * fill + directColor * incidence * visibility * focus;
    lighting += vec3(0.67, 0.75, 0.84) * itemLight;
    lighting += firelight(lantern, n, lanternPower, true);
    for (int i = 0; i < brazierCount; ++i) {
        vec4 source = brazierAt(i);
        lighting += firelight(source.xyz, n, brazierIntensity(source.xyz) * source.w, false);
    }
    vec3 albedo = pow(base * (water ? 1.0 : 0.50 + 0.50 * paperGrain(texture0, grain, grainDx, grainDy)), vec3(displayGamma));
    vec3 linear = albedo * max(lighting, 0.0);
    // Glints skip the highlight knee below, so the brightest facets reach full white.
    vec3 glints = vec3(0.0);
    if (water) {
        float reflectance = max(waterReflectance(max(dot(n, view), 0.0)), waterSheen);
        linear = mix(linear, skyReflection(n, view), reflectance);
        alpha = mix(alpha, 1.0, reflectance);
        glints += waterGlint(lightDirection, n, view, directColor * visibility);
        glints += waterGlint(normalize(lamp), n, view, fireColor * fireStrength(lamp, lanternPower));
        for (int i = 0; i < brazierCount; ++i) {
            vec4 source = brazierAt(i);
            vec3 fire = source.xyz - position;
            glints += waterGlint(normalize(fire), n, view, fireColor * fireStrength(fire, brazierIntensity(source.xyz) * source.w));
        }
        glints *= 1.0 - foam;
        linear = mix(linear, pow(foamColor, vec3(displayGamma)) * max(lighting, 0.0), foam);
    }
    float peak = max(linear.r, max(linear.g,linear.b));
    float excess = max(peak - 0.58, 0.0);
    if (excess > 0.0) linear *= (0.58 + excess/(1.0 + excess/0.42)) / peak;
    linear += glints;
    const float lampSheenReach = 4.6;
    vec3 lit = specialPart(pow(linear, vec3(1.0 / displayGamma)), base, part, band, pigment.rgb, paperUV, n,
                           PartLight(view, lightDirection, directColor, sqrt(ambientColor), lamp, directColor * visibility, lampSheenReach, true));
    if (band != steelBand) {
        float hot = smoothstep(0.84, 0.98, pigment.r) * smoothstep(0.18, 0.45, pigment.g-pigment.b);
        lit = mix(lit, max(lit, pigment.rgb), hot);
    }
    if (!terrainPass && band == golemIrisBand)
        lit = max(lit, vec3(0.96, 0.51, 0.16) * (1.0 - smoothstep(0.081, 0.35, ambientColor.r)));
    // The haze fades the slab's skirt; it starts under the deepest ground, so sunken floors stay clear.
    float below = max(floorY + groundLowest - position.y - 0.7, 0.0);
    float density = below*0.22 + (playView ? max(distance(position,eye)-30.0,0.0)*0.04 : 0.0);
    lit = mix(fogColor, lit, exp(-density));
    if (terrainPass) {
        float figure = texelFetch(figureDepth, ivec2(gl_FragCoord.xy), 0).r;
        if (figure < 1.0 && gl_FragCoord.z < figure - 0.00002) lit = veil(lit);
        lit = mix(murk, mix(memory, lit, sight), known);
    }
    finalColor = vec4(lit, terrainPass ? alpha : alpha * sight);
}

void main() {
    shade();
    if (premultiply) finalColor.rgb *= finalColor.a;
}
