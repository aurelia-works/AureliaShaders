#version 330 compatibility

// Half-resolution filter pass; see composite2.fsh.

out vec2 texcoord;

void main() {
    gl_Position = ftransform();
    texcoord = gl_MultiTexCoord0.xy;
}
