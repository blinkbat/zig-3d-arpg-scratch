uniform vec3 viewDir;
in vec3 surface;
in vec2 paperUV;
in vec3 pigment;
in float opacity;
uniform sampler2D texture0;
uniform vec3 keyLight;
uniform vec3 lanternPos;
out vec4 finalColor;
void main() {
    vec3 normal = normalize(cross(dFdx(surface), dFdy(surface)));
    float diffuse = dot(normal, keyLight);
    float shade = 0.88 + 0.16 * diffuse;
    int band = materialBand(paperUV);
    vec2 grain = grainUV(paperUV, band);
    float tooth = paperGrain(texture0, grain, dFdx(grain), dFdy(grain));
    vec3 color = pigment * shade * (0.68 + 0.36 * tooth);
    color += vec3(0.17, 0.14, 0.11) * (tooth - 0.84);
    vec3 delta = lanternPos - surface;
    float spill = max(0.0, 1.0 - length(delta) / 0.48);
    color += vec3(0.24, 0.106, 0.024) * spill * spill * max(0.0, dot(normal, delta * inversesqrt(max(0.0001, dot(delta,delta)))));
    int material = bandMaterial(band);
    int part = material < 0 ? -1 : materialPart(material);
    discardSacBack(part);
    if (part == bloatEyePart) color = pigment;
    int cover = part >= 0 ? partTraits[part].cover : -1;
    if (cover >= 0) color = groundCover(cover, surface.xz) * shade;
    else color = partMaterial(color, material, band, paperUV, surface, normal, bandLocal(paperUV, band));
    color = specialPart(color, color, part, band, pigment, paperUV, normal,
                        PartLight(viewDir, keyLight, vec3(1), vec3(0.85, 0.92, 1.0), delta, vec3(0.97, 0.89, 0.98), 0.0, false));
    finalColor = vec4(color, opacity);
}
