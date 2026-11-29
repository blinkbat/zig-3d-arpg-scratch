#version 330
uniform float opacity;
out vec4 color;
void main() {
    // Every triangle of a caster uses the same coverage at a light-space texel.
    // The existing soft-shadow filter integrates coverage, including overlapping casters.
    if (opacity < 1.0) {
        vec2 p = floor(gl_FragCoord.xy);
        float sampleValue = fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
        if (sampleValue >= opacity) discard;
    }
    color = vec4(1.0);
}
