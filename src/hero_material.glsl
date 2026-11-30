// Editable parts and steel use dedicated UV bands. Ordinary scene UVs occupy band zero.
int materialBand(vec2 uv) {
    return int(floor(uv.x / float(bandStride) + 0.5));
}

vec2 bandLocal(vec2 uv, int band) {
    return uv - vec2(float(band * bandStride), 0.0);
}

int bandPart(int band) {
    if (band >= clothStart && band < clothStart + heroParts) return band - clothStart;
    if (band >= propBandStart && band < propBandStart + partCount - heroParts) return band - propBandStart + heroParts;
    return -1;
}

vec2 grainUV(vec2 uv, int band) {
    if (band < propBandStart) return uv;
    int part = bandPart(band);
    if (part < 0 || !partTraits[part].paper) return vec2(0.0);
    return bandLocal(uv, band);
}

uniform vec4 materialSettings[partCount];
uniform vec3 materialDyes[partCount];
uniform vec4 variationRanges[partCount];
uniform vec4 gradeRows[3 * partCount];

uint patchHash(ivec2 cell) {
    uvec2 q = uvec2(cell) *uvec2(1597334677u, 3812015801u);
    uint h = (q.x ^ q.y) * 2246822519u;
    return h ^ (h >> 16);
}

const float paperScale = 0.75;
vec3 sacSheen(vec3 n, vec3 view, vec3 light, vec3 lightColor) {
    float h = max(dot(n, normalize(view + light)), 0.0);
    float rim = pow(1.0 - clamp(dot(n, view), 0.0, 1.0), 3.0);
    return lightColor * (0.24 * pow(h, 8.0) + 0.92 * pow(h, 56.0)) + vec3(0.13, 0.075, 0.12) * rim;
}

float paperGrain(sampler2D paper, vec2 p, vec2 dx, vec2 dy) {
    uint seed = patchHash(ivec2(floor(p)));
    vec2 flip = vec2((seed & 1u) != 0u ? -1.0 : 1.0, (seed & 2u) != 0u ? -1.0 : 1.0);
    vec2 shift = vec2(float((seed >> 4) & 7u), float((seed >> 7) & 7u)) / 8.0;
    return textureGrad(paper, p * flip + shift, dx * flip, dy * flip).r;
}

vec3 tileInk(ivec2 cell, int pattern) {
    // Change orientation and phase by patch, keeping every painted texel intact.
    uint seed = patchHash(ivec2(floor(vec2(cell) / float(2 * tileSide))));
    if ((seed & 1u) != 0u) cell = cell.yx;
    if ((seed & 2u) != 0u) cell.x = -cell.x;
    cell += ivec2(int((seed >> 3) & 7u), int((seed >> 6) & 7u));
    cell &= ivec2(tileSide - 1);
    int ink = (clothRows[pattern * tileSide + cell.y] >> (2 * cell.x)) & 3;
    return stains[ink];
}

vec2 materialCoords(int part, int band, vec2 uv, vec3 position, vec3 n) {
    if (partTraits[part].localUV) return bandLocal(uv, band);
    vec3 face = abs(n);
    return face.y > 0.9 ? position.xz : (face.x > face.z ? position.zy : position.xy);
}

float mineralNoise(vec2 at) {
    ivec2 cell = ivec2(floor(at));
    vec2 f = fract(at);
    f = f*f*(3.0-2.0*f);
    vec4 grit = vec4(patchHash(cell)&255u, patchHash(cell+ivec2(1,0))&255u,
                     patchHash(cell+ivec2(0,1))&255u, patchHash(cell+ivec2(1))&255u) / 255.0;
    return mix(mix(grit.x,grit.y,f.x),mix(grit.z,grit.w,f.x),f.y);
}

vec3 weatheredStone(vec3 dye, vec3 p, vec3 n) {
    vec2 at = vec2(0.89*p.x-0.61*p.z, p.y+0.45*p.z+0.21*p.x);
    float beds = mineralNoise(at*vec2(2.8,5.1));
    float grit = mineralNoise(at*29.0);
    float pockets = 0.57*mineralNoise(at*2.1) + 0.29*mineralNoise(at*8.4) + 0.14*grit;
    float damp = (1.0-smoothstep(0.01,0.88,p.y)) * (0.40+0.60*beds);
    float lichen = smoothstep(0.57,0.72,pockets+0.10*max(0.0,n.y)+0.18*damp);
    vec3 rock = dye*(0.82+0.22*beds+0.12*grit)*(1.0-0.28*damp);
    vec3 crust = dot(dye,vec3(0.30,0.58,0.12))*vec3(0.70,0.78,0.47)*(0.72+0.42*grit);
    return mix(rock,crust,0.72*lichen);
}

vec3 plantDye(int part, vec2 sampleUV) {
    vec4 range = variationRanges[part];
    vec3 hsv = materialDyes[part];
    float hue = hsv.x / 360.0 + mix(range.x, range.y, sampleUV.x);
    float value = hsv.z * (1.0 + mix(range.z, range.w, sampleUV.y));
    vec3 wheel = clamp(abs(fract(hue + vec3(0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return value * mix(vec3(1), wheel, hsv.y);
}

vec3 dyedMaterial(vec3 base, vec2 coords, int part, vec2 sampleUV) {
    vec4 settings = materialSettings[part];
    int pattern = int(settings.x);
    vec2 pos = coords * (patternDensity[part] * exp2(-2.0 * settings.w));
    vec3 stain = tileInk(ivec2(floor(pos)), pattern);
    if (settings.y > 0.0) {
        ivec2 lo = ivec2(floor(pos - 0.5));
        vec2 blend = smoothstep(vec2(0.5 - 0.5 * settings.y), vec2(0.5 + 0.5 * settings.y), fract(pos - 0.5));
        stain = mix(mix(tileInk(lo, pattern), tileInk(lo + ivec2(1,0), pattern), blend.x),
                    mix(tileInk(lo + ivec2(0,1), pattern), tileInk(lo + ivec2(1,1), pattern), blend.x), blend.y);
    }
    vec3 ink = mix(vec3(inkNeutral), stain, inkVariance * settings.z);
    if (part >= heroParts) ink /= inkNeutral;
    vec3 dye = partTraits[part].plant ? plantDye(part, sampleUV) : materialDyes[part];
    vec4 dyed = vec4(base * (255.0 / baseDye[part]) * dye * ink, 1.0);
    int row = 3 * part;
    return max(vec3(0), vec3(dot(gradeRows[row], dyed), dot(gradeRows[row+1], dyed), dot(gradeRows[row+2], dyed)));
}

vec3 polishedSteel(vec3 tint, vec2 uv, vec3 n, vec3 viewDir, vec3 lightDir,
                   vec3 keyColor, vec3 skyColor, vec3 toLamp) {
    vec3 reflection = reflect(-viewDir, n);
    float sky = smoothstep(-0.35, 0.48, reflection.y);
    float horizon = exp(-9.0 * abs(reflection.y + 0.08));
    float sweep = reflection.x * 0.65 + reflection.y * 0.3 + uv.y + bandLocal(uv, steelBand).x * 0.7;
    float stripe = 1.0 - smoothstep(0.025, 0.115, abs(fract(sweep + 0.5) - 0.5));
    float spec = pow(max(dot(reflection, lightDir), 0.0), 32.0);
    float fire = pow(max(dot(reflection, normalize(toLamp)), 0.0), 10.0) / (0.4 + dot(toLamp, toLamp));
    float polish = float(patchHash(ivec2(floor(bandLocal(uv, steelBand) * 3.0))) & 255u) / 255.0;
    vec3 steelGlow = (0.98 + 0.04 * polish) * tint * vec3(0.38, 0.42, 0.46);
    return steelGlow + tint * skyColor * (0.40 + 0.95 * sky + 0.7 * horizon + 1.75 * stripe)
         + keyColor * spec * 2.5 + vec3(1.0, 0.55, 0.20) * fire;
}

float mossTone(ivec2 p) {
    return float(patchHash(p)) / 4294967295.0;
}

vec3 courtMoss(vec2 world) {
    ivec2 cell = ivec2(floor(world * 4.5));
    vec2 p = vec2(cell) / 23.0;
    ivec2 tile = ivec2(floor(p));
    vec2 t = smoothstep(vec2(0.0), vec2(1.0), fract(p));
    float shade = mix(mix(mossTone(tile), mossTone(tile + ivec2(1,0)), t.x),
                      mix(mossTone(tile + ivec2(0,1)), mossTone(tile + ivec2(1,1)), t.x), t.y);
    vec3 moss = mix(vec3(0.267,0.284,0.217), vec3(0.291,0.308,0.237), shade);
    return dyedMaterial(moss, world, mossPart, vec2(0));
}
