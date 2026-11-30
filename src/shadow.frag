#version 330
uniform float opacity;
out vec4 color;
void main() {
    // Every triangle of a caster uses the same coverage at a light-space texel.
    // The existing soft-shadow filter integrates coverage, including overlapping casters.
    if (opacity < 1.0 && screenDither(gl_FragCoord.xy) >= opacity) discard;
    color = vec4(1.0);
}
