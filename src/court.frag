#version 330
in vec3 position;
in vec4 pigment;
in vec4 shadowClip;
uniform sampler2D sunlightDepth;
uniform sampler2D lanternDepth;
uniform vec3 lightDirection;
uniform vec3 directColor;
uniform vec3 ambientColor;
uniform vec3 fogColor;
uniform vec3 lantern;
#if BRAZIER_COUNT > 0
uniform vec3 braziers[BRAZIER_COUNT];
#endif
uniform vec3 eye;
uniform vec4 viewSource;
uniform vec2 lanternClip;
uniform sampler2D visionMask;
uniform float visionSpan;
uniform vec3 sightCircle;
uniform bool terrainPass;
uniform bool solidWarden;
uniform vec4 cutaway;
out vec4 finalColor;

// Evaluate the same segment/box overlap as arena.SightLine at the floor pixel.
float groundTransmission(vec2 origin, vec2 at) {
    vec2 halfRay = 0.5 * (at - origin);
    float radius = length(halfRay);
    if (radius < 0.0001) return 1.0;
    vec2 mid = origin + halfRay;
    float blocked = 0.0;
    for (int i = 0; i < sightBoxes.length(); ++i) {
        vec2 offset = mid - sightBoxes[i].xy;
        vec2 extent = sightBoxes[i].zw;
        vec2 gap = abs(offset) - abs(halfRay) - extent;
        float crossGap = (abs(halfRay.y * offset.x - halfRay.x * offset.y)
                        - dot(extent, abs(halfRay.yx))) / radius;
        float depth = -max(max(gap.x, gap.y), crossGap);
        blocked = max(blocked, depth / min(groundFeather, 0.65 * min(extent.x, extent.y)));
    }
    return 1.0 - smoothstep(0.0, 1.0, blocked);
}

float sightPower(float d, float reach) {
    return smoothstep(0.0, falloffFraction * reach, reach - d);
}

float floorSight(vec2 at) {
    float d = distance(at, sightCircle.xy);
    float power = sightPower(d, sightCircle.z);
#if BRAZIER_COUNT > 0
    if (power < 1.0 && sightCircle.z < dayReach) {
        for (int i = 0; i < BRAZIER_COUNT; ++i) {
            vec2 fire = braziers[i].xz;
            float lamp = sightPower(d, dayReach) * sightPower(distance(at, fire), fireReach);
            if (lamp > power) power = max(power, lamp * groundTransmission(fire, at));
        }
    }
#endif
    return power * groundTransmission(sightCircle.xy, at);
}

float sunlightVisibility(float cosine, vec3 p, vec3 dx, vec3 dy) {
    float det = dx.x*dy.y - dx.y*dy.x;
    vec2 gradient = abs(det) > 1e-12
        ? vec2(dx.z*dy.y - dy.z*dx.y, dx.x*dy.z - dy.x*dx.z) / det
        : vec2(0);
    if (any(lessThan(p, vec3(0.0))) || any(greaterThan(p, vec3(1.0)))) return 1.0;
    ivec2 size = textureSize(sunlightDepth, 0);
    vec2 pixel = p.xy * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(pixel));
    vec2 fraction = fract(pixel);
    float bias = mix(0.00010, 0.000035, cosine);
    float occlusion = 0.0;
    // Close blockers cast a tight contact shadow. Distant blockers spread their
    // coverage over a wider tent. Both kernels track the fractional texel center.
    for (int y = -3; y <= 4; y++) {
        for (int x = -3; x <= 4; x++) {
            ivec2 offset = ivec2(x,y);
            ivec2 tap = clamp(base + offset, ivec2(0), size-1);
            vec2 delta = (vec2(tap)+0.5)/vec2(size) - p.xy;
            float receiver = p.z + clamp(dot(gradient,delta),-0.012,0.012);
            float gap = receiver - bias - texelFetch(sunlightDepth, tap, 0).r;
            if (gap > 0.0) {
                vec2 d = abs(vec2(offset) - fraction);
                vec2 contact = max(vec2(3.0) - d, vec2(0.0)) / 9.0;
                vec2 soft = (4.0 - d) / 16.0;
                occlusion += mix(contact.x * contact.y, soft.x * soft.y,
                                 smoothstep(0.025, 0.85, gap * sunDepthSpan));
            }
        }
    }
    return 1.0 - clamp(occlusion, 0.0, 1.0);
}

// Resolve each sample's own cube face so a soft edge can cross an atlas seam.
float lanternSample(vec3 direction, float bias) {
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
    vec4 lit = step(vec4(reference), depths);
    vec2 fxy = fract(pixel);
    return mix(mix(lit.x, lit.y, fxy.x), mix(lit.z, lit.w, fxy.x), fxy.y);
}

float lanternVisibility(vec3 direction, vec3 normal, float cosine) {
    vec3 axis = abs(normal.y) < 0.9 ? vec3(0,1,0) : vec3(1,0,0);
    vec3 tangent = normalize(cross(normal, axis));
    vec3 bitangent = cross(normal, tangent);
    float radius = 0.013 + 0.016 * length(direction);
    float bias = mix(0.011, 0.0035, cosine);
    const int count = 24;
    // Golden-angle disk on the receiving plane. Outer taps contribute less at the edge.
    const mat2 turn = mat2(-0.7373689, 0.6754903, -0.6754903, -0.7373689);
    vec2 spoke = vec2(1,0);
    float sum = 0.0;
    for (int i = 0; i < count; i++) {
        float t = (float(i) + 0.5) / float(count);
        vec3 offset = (tangent * spoke.x + bitangent * spoke.y) * (sqrt(t) * radius);
        sum += (1.0 - t) * lanternSample(direction + offset, bias);
        spoke = turn * spoke;
    }
    return sum * (2.0 / float(count));
}

vec3 firelight(vec3 source, vec3 n, float power, bool shadowed) {
    vec3 delta = source - position;
    float d2 = dot(delta,delta);
    const float range = 7.5;
    if (d2 >= range*range) return vec3(0);
    float incidence = max(dot(n, delta * inversesqrt(max(d2, 0.001))), 0.0);
    if (incidence == 0.0) return vec3(0);
    float cutoff = max(1.0 - d2/(range*range), 0.0);
    float strength = power * cutoff*cutoff / (0.40 + d2);
    float visibility = shadowed ? lanternVisibility(-delta, n, incidence) : 1.0;
    return vec3(1.0, 0.42, 0.115) * incidence * strength * visibility;
}

in vec2 paperUV;
uniform sampler2D texture0;
void main() {
    vec3 n = normalize(cross(dFdx(position), dFdy(position)));
    // Evaluate quad derivatives before visibility and material branches.
    vec3 shadow = shadowClip.xyz / shadowClip.w * 0.5 + 0.5;
    vec3 shadowDx = dFdx(shadow), shadowDy = dFdy(shadow);
    int band = materialBand(paperUV);
    vec2 grain = (band >= propBandStart ? vec2(0.0) : paperUV) * paperScale;
    vec2 grainDx = dFdx(grain), grainDy = dFdy(grain);
    bool stone = terrainPass && paperUV.x < 0.0;
    int taggedPart = bandPart(band);
    bool plant = terrainPass && taggedPart >= firstPlant && taggedPart <= lastPlant;
    vec2 fogAt = position.xz;
    if (plant) {
        // A raised canopy covers a different floor point in the tilted camera.
        vec3 towardEye = viewSource.xyz - position * viewSource.w;
        fogAt -= towardEye.xz * ((position.y - floorY) / max(towardEye.y, 0.0001));
    }
    vec2 mapUV = stone ? vec2(1.0 + paperUV.x, paperUV.y) : fogAt / visionSpan + 0.5;
    vec4 coverage = texture(visionMask, mapUV);
    if (!solidWarden && (any(lessThan(mapUV, vec2(0))) || any(greaterThan(mapUV, vec2(1))))) discard;
    bool ground = terrainPass && n.y > 0.99 && abs(position.y - floorY) < 0.001;
    if (terrainPass && cutaway.w > 0.0 && position.y > floorY + 0.8) {
        // Open a dithered window through anything standing between the eye and the hero.
        vec3 toEye = normalize(viewSource.xyz - cutaway.xyz * viewSource.w);
        vec3 rel = position - cutaway.xyz;
        float along = dot(rel, toEye);
        float edge = smoothstep(0.65 * cutaway.w, cutaway.w, length(rel - toEye * along));
        float dither = fract(52.9829189 * fract(dot(floor(gl_FragCoord.xy), vec2(0.06711056, 0.00583715))));
        if (along > 0.35 && edge < dither) discard;
    }
    bool floorFog = ground || plant;
    vec2 filtered = solidWarden ? vec2(1.0) : (floorFog ? coverage.rg : coverage.ba);
    if (floorFog && filtered.g > 0.0 && filtered.g < 1.0) {
        float live = floorSight(fogAt);
        // Where exploration and current sight coincide, both follow the exact edge.
        filtered = vec2(filtered.r == filtered.g ? live : max(live, filtered.r), live);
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
    int part = stone ? stonePart : (ground ? -1 : taggedPart);
    if (part >= 0) base = dyedMaterial(base, materialCoords(part, band, paperUV, position, n), part, paperUV - vec2(float(band * bandStride), 0));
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
        vec3 lighting = ambientColor * mix(0.48, 1.0, overhead) + directColor * incidence * visibility;
        lighting += firelight(lantern, n, 4.6, true);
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
        float hot = smoothstep(0.84, 0.98, pigment.r) * smoothstep(0.18, 0.45, pigment.g-pigment.b);
        lit = mix(lit, max(lit, pigment.rgb), hot);
    }
    float below = max(-position.y - 0.7, 0.0);
    float density = below*0.22 + max(distance(position,eye)-30.0,0.0)*0.04;
    vec3 live = mix(fogColor, lit, exp(-density));
    finalColor = terrainPass ? vec4(mix(murk, mix(memory, live, sight), known), pigment.a)
                             : vec4(live, pigment.a * sight);
}
