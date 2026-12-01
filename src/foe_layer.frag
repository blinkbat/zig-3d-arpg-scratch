uniform sampler2D colors[MAX_LAYERS];
uniform sampler2D depths[MAX_LAYERS];
uniform ivec4 bounds[MAX_LAYERS];
uniform float opacity[MAX_LAYERS];
uniform int layerCount;
uniform int rank;
out vec4 color;

struct Sample { vec4 color; float depth; };
Sample layers[MAX_LAYERS];
int count = 0;

void readLayer(int i, sampler2D layerColor, sampler2D layerDepth) {
    if (i >= layerCount) return;
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    if (any(lessThan(pixel, bounds[i].xy)) || any(greaterThanEqual(pixel, bounds[i].zw))) return;
    vec4 surface = texelFetch(layerColor, pixel, 0);
    if (surface.a == 0.0) return;
    float depth = texelFetch(layerDepth, pixel, 0).r;
    int j = count;
    while (j > 0 && layers[j-1].depth < depth) {
        layers[j] = layers[j-1];
        j--;
    }
    layers[j] = Sample(vec4(surface.rgb / surface.a, opacity[i] * surface.a), depth);
    count++;
}

void writeRank() {
    if (rank >= count) discard;
    gl_FragDepth = layers[rank].depth;
    color = layers[rank].color;
}
