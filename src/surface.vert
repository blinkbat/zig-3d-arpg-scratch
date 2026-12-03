#version 330
in vec3 vertexPosition;
in vec4 vertexColor;
in vec2 vertexTexCoord;
out vec2 paperUV;
uniform mat4 mvp;
uniform mat4 sunlightVP;
out vec3 position;
out vec4 pigment;
out vec4 shadowClip;
out float clipY;

void main() {
    position = vertexPosition;
    paperUV = vertexTexCoord;
    pigment = vertexColor;
    shadowClip = sunlightVP * vec4(position, 1.0);
    gl_Position = mvp * vec4(position, 1.0);
    clipY = gl_Position.y;
}
