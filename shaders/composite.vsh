#version 330 compatibility

// Half-resolution air pass (colortex7); see composite.fsh.

#define AURELIA_FRAME_VERTEX
#include "/lib/color.glsl"
#include "/lib/look.glsl"

void main() {
    gl_Position = ftransform();
    aureliaWriteFrameConstants();
}
