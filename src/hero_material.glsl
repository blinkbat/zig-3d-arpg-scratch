// Editable parts and steel use dedicated UV bands. Ordinary scene UVs occupy band zero.
int materialBand(vec2 uv) {
    return int(floor(uv.x / float(bandStride) + 0.5));
}

vec2 bandLocal(vec2 uv, int band) {
    return uv - vec2(float(band * bandStride), 0.0);
}

// Parts lead the material table; each object's own cuts follow them (wardrobe.Cuts).
uniform sampler2D materialData;
vec4 materialTexel(int material, int row) {
    return texelFetch(materialData, ivec2(material, row), 0);
}

int bandMaterial(int band) {
    if (band >= clothStart && band < clothStart + heroParts) return band - clothStart;
    if (band >= propBandStart && band < propBandStart + partCount - heroParts) return band - propBandStart + heroParts;
    if (band >= cutBandStart && band < cutBandStart + maxCuts) return partCount + band - cutBandStart;
    return -1;
}

int materialPart(int material) {
    if (material < partCount) return material;
    return int(materialTexel(material, dyeRow).w + 0.5);
}

int bandPart(int band) {
    int material = bandMaterial(band);
    return material < 0 ? -1 : materialPart(material);
}

int stoneMaterial(float alpha) {
    int cut = int(alpha * 255.0 + 0.5);
    return cut < maxCuts ? partCount + cut : stonePart;
}

const float paperScale = 0.75;
vec2 grainUV(vec2 uv, int band) {
    if (band < propBandStart) return uv * paperScale;
    int part = bandPart(band);
    if (part < 0 || !partTraits[part].paper) return vec2(0.0);
    return bandLocal(uv, band) * paperScale;
}

void discardSacBack(int part) {
    if (part == sacPart && !gl_FrontFacing) discard;
}

uint patchHash(ivec2 cell) {
    uvec2 q = uvec2(cell) *uvec2(1597334677u, 3812015801u);
    uint h = (q.x ^ q.y) * 2246822519u;
    return h ^ (h >> 16);
}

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

// Smoothly blends the corner hashes of each lattice cell, each masked to `levels`.
float latticeNoise(vec2 at, uint levels) {
    ivec2 cell = ivec2(floor(at));
    vec2 f = fract(at);
    f = f*f*(3.0-2.0*f);
    vec4 grit = vec4(patchHash(cell)&levels, patchHash(cell+ivec2(1,0))&levels,
                     patchHash(cell+ivec2(0,1))&levels, patchHash(cell+ivec2(1))&levels) / float(levels);
    return mix(mix(grit.x,grit.y,f.x),mix(grit.z,grit.w,f.x),f.y);
}

float mineralNoise(vec2 at) {
    return latticeNoise(at, 255u);
}

vec3 weatheredStone(vec3 dye, vec3 p, vec3 n) {
    vec2 at = vec2(0.89*p.x-0.61*p.z, p.y+0.45*p.z+0.21*p.x);
    float beds = mineralNoise(at*vec2(2.8,5.1));
    float pockets = mineralNoise(at*1.45 + vec2(3.7,1.2));
    float damp = (1.0-smoothstep(0.01,0.88,p.y)) * (0.40+0.60*beds);
    float lichen = smoothstep(0.63,0.79,pockets+0.08*max(0.0,n.y)+0.13*damp);
    vec3 rock = dye*(0.90+0.18*beds)*(1.0-0.28*damp);
    vec3 crust = dot(dye,vec3(0.30,0.58,0.12))*vec3(0.68,0.76,0.49);
    return mix(rock,crust,0.64*lichen);
}

float mossTone(ivec2 p) {
    return float(patchHash(p)) / 4294967295.0;
}

// Band spacing, band contrast, waviness and grit, each 1 at the authored look (wardrobe.Strata).
uniform vec4 cliffStrata;

vec3 layeredSoil(vec3 dye, vec3 p) {
    vec3 grain = floor(p * 18.0) / 18.0;
    float drift = cliffStrata.z * (sin(dot(grain.xz, vec2(0.81, 0.47))) + 0.55 * sin(dot(grain.xz, vec2(-0.53, 1.17))));
    float bed = grain.y * (2.1 + 0.3 * drift) / cliffStrata.x + 0.45 * drift;
    float clay = smoothstep(-0.75, 0.85, sin(bed) + 0.36 * sin(2.3 * bed + grain.z * 0.4));
    float grit = mossTone(ivec2(floor(grain.xz * (7.0 + drift))) + ivec2(53, 17) * int(floor(grain.y * 13.0)));
    vec3 band = mix(vec3(1.0), mix(vec3(0.77, 0.70, 0.65), vec3(1.12, 1.06, 0.92), clay), cliffStrata.y);
    return dye * band * (1.0 + cliffStrata.w * (0.16 * grit - 0.09));
}

vec3 plantDye(int material, vec2 sampleUV) {
    vec4 range = materialTexel(material, rangeRow);
    vec3 hsv = materialTexel(material, dyeRow).xyz;
    float hue = hsv.x / 360.0 + mix(range.x, range.y, sampleUV.x);
    float value = hsv.z * (1.0 + mix(range.z, range.w, sampleUV.y));
    vec3 wheel = clamp(abs(fract(hue + vec3(0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return value * mix(vec3(1), wheel, hsv.y);
}

// Pattern cells per unit of the part's coordinates, after its Pixel size slider.
float patternScale(int part, int material) {
    return patternDensity[part] * exp2(-2.0 * materialTexel(material, settingsRow).w);
}

vec3 dyedMaterial(vec3 base, vec2 coords, int part, int material, vec2 sampleUV) {
    vec4 settings = materialTexel(material, settingsRow);
    int pattern = int(settings.x + 0.5);
    vec2 pos = coords * patternScale(part, material);
    vec3 stain = tileInk(ivec2(floor(pos)), pattern);
    if (settings.y > 0.0) {
        ivec2 lo = ivec2(floor(pos - 0.5));
        vec2 blend = smoothstep(vec2(0.5 - 0.5 * settings.y), vec2(0.5 + 0.5 * settings.y), fract(pos - 0.5));
        stain = mix(mix(tileInk(lo, pattern), tileInk(lo + ivec2(1,0), pattern), blend.x),
                    mix(tileInk(lo + ivec2(0,1), pattern), tileInk(lo + ivec2(1,1), pattern), blend.x), blend.y);
    }
    vec3 ink = mix(vec3(inkNeutral), stain, inkVariance * settings.z);
    if (part >= heroParts) ink /= inkNeutral;
    vec3 dye = partTraits[part].varied ? plantDye(material, sampleUV) : materialTexel(material, dyeRow).xyz;
    vec4 dyed = vec4(base * (255.0 / baseDye[part]) * dye * ink, 1.0);
    return max(vec3(0), vec3(dot(materialTexel(material, gradeRow), dyed), dot(materialTexel(material, gradeRow + 1), dyed),
                             dot(materialTexel(material, gradeRow + 2), dyed)));
}

vec3 partMaterial(vec3 base, int material, int band, vec2 uv, vec3 position, vec3 n, vec2 sampleUV) {
    if (material < 0) return base;
    int part = materialPart(material);
    vec3 dyed = dyedMaterial(base, materialCoords(part, band, uv, position, n), part, material, sampleUV);
    if (part == stonePart) return weatheredStone(dyed, position, n);
    return part == cliffPart ? layeredSoil(dyed, position) : dyed;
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

const float mossTexels = 4.5;

// Seeded clumps, `density` per meter: lit crowns and dark loam in the gaps between them.
float tuftShade(vec2 at, float density) {
    if (density <= 0.0) return 1.0;
    vec2 q = at * density;
    ivec2 home = ivec2(floor(q));
    float nearest = 4.0;
    for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
        ivec2 c = home + ivec2(i, j);
        uint h = patchHash(c);
        vec2 crown = vec2(c) + vec2(float(h & 255u), float((h >> 8) & 255u)) / 255.0;
        float reach = 0.45 + 0.3 * float((h >> 16) & 255u) / 255.0;
        nearest = min(nearest, distance(q, crown) / reach);
    }
    return mix(1.14, 0.68, smoothstep(0.3, 1.0, nearest));
}

vec3 groundCover(int cover, vec2 world) {
    int part = coverParts[cover];
    float scale = patternScale(part, part);
    vec2 texel = (floor(world * scale) + 0.5) / scale;
    float shade = latticeNoise(vec2(ivec2(floor(world * mossTexels))) / 23.0, 0xffffffffu);
    vec3 tone = baseDye[part] / 255.0 * mix(0.96, 1.045, shade) * tuftShade(texel, coverTufts[cover]);
    return dyedMaterial(tone, world, part, part, vec2(0));
}

struct PartLight {
    vec3 view;
    vec3 key;
    vec3 keyColor;
    vec3 sky;
    vec3 toLamp;
    vec3 sheen;
    // Zero leaves the lamp out of the sac's sheen.
    float lampReach;
    // Whether scene light can brighten the eye past its own glow.
    bool litEye;
};

const vec3 lampSheen = vec3(1.0, 0.80, 0.58);

// Steel, the gas sac and the bloat's eye finish differently from the lit material.
vec3 specialPart(vec3 lit, vec3 glow, int part, int band, vec3 tint, vec2 uv, vec3 n, PartLight light) {
    if (band == steelBand) return polishedSteel(tint, uv, n, light.view, light.key, light.keyColor, light.sky, light.toLamp);
    if (part == sacPart) {
        vec3 view = normalize(light.view);
        lit += sacSheen(n, view, normalize(light.key), light.sheen);
        if (light.lampReach > 0.0)
            lit += sacSheen(n, view, normalize(light.toLamp), lampSheen) * max(0.0, 1.0 - length(light.toLamp) / light.lampReach);
        return lit;
    }
    if (part == bloatEyePart) return light.litEye ? max(lit, glow) : glow;
    return lit;
}
