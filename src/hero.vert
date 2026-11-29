#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec4 vertexColor;
uniform mat4 mvp;
out vec3 surface;
out vec2 paperUV;
out vec3 pigment;
void main() {
    surface = vertexPosition;
    paperUV = vertexTexCoord;
    pigment = vertexColor.rgb;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
