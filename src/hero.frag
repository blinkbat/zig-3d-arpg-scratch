uniform vec3 viewDir;
in vec3 surface;
in vec2 paperUV;
in vec3 pigment;
uniform sampler2D texture0;
uniform vec3 keyLight;
uniform vec3 lanternPos;
out vec4 finalColor;
void main() {
    vec3 normal = normalize(cross(dFdx(surface), dFdy(surface)));
    float diffuse = dot(normal, keyLight);
    float shade = 0.88 + 0.16 * diffuse;
    int band = materialBand(paperUV);
    vec2 grain = (band >= propBandStart ? vec2(0.0) : paperUV) * paperScale;
    float tooth = paperGrain(texture0, grain, dFdx(grain), dFdy(grain));
    vec3 color = pigment * shade * (0.68 + 0.36 * tooth);
    color += vec3(0.17, 0.14, 0.11) * (tooth - 0.84);
    vec3 delta = lanternPos - surface;
    float spill = max(0.0, 1.0 - length(delta) / 0.48);
    color += vec3(0.24, 0.106, 0.024) * spill * spill * max(0.0, dot(normal, delta * inversesqrt(max(0.0001, dot(delta,delta)))));
    int part = bandPart(band);
    if (part == mossPart) color = courtMoss(surface.xz) * shade;
    else if (part >= 0) color = dyedMaterial(color, materialCoords(part, band, paperUV, surface, normal), part, paperUV - vec2(float(band * bandStride), 0));
    if (band == steelBand) color = polishedSteel(pigment, paperUV, normal, viewDir, keyLight, vec3(1), vec3(0.85, 0.92, 1.0), delta);
    finalColor = vec4(color, 1.0);
}
