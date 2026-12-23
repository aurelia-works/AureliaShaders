// Surface relief (AURELIA_RELIEF): a normal and a little shade from the block
// texture itself. Bright texels stand proud and dark ones are grooves, which
// holds for mortar, plank gaps, cobbles and ore in vanilla-style textures.
// Four exact texel reads, kept inside the face's own sprite so a neighbour on
// the atlas never leaks in, and only within AURELIA_RELIEF_REACH blocks.

flat in vec4 aureliaSprite;

const float AURELIA_RELIEF_REACH = 40.0;

float aureliaReliefHeight(ivec2 texel, ivec2 low, ivec2 high) {
    vec3 c = texelFetch(gtexture, clamp(texel, low, high), 0).rgb;
    return dot(c, vec3(0.30, 0.59, 0.11));
}

void aureliaApplyRelief(inout vec3 normal, inout float ao, vec2 uv, vec3 playerPosition, int id, AureliaMaterial m) {
    // The face's own axes, from how position and texture change over the
    // screen. Taken before any branch, where derivatives are defined.
    vec3 px = dFdx(playerPosition), py = dFdy(playerPosition);
    vec2 tx = dFdx(uv), ty = dFdy(uv);

    float fade = 1.0 - smoothstep(0.5 * AURELIA_RELIEF_REACH, AURELIA_RELIEF_REACH, length(playerPosition));
    // Plants and leaves are already bent toward the sky; light sources, glass,
    // polish and puddles are smooth.
    fade *= (1.0 - smoothstep(0.55, 0.90, m.smoothness)) * (1.0 - step(0.01, m.emission)) * (1.0 - step(0.01, m.translucency));
    float area = tx.x * ty.y - tx.y * ty.x;
    if (fade <= 0.0 || abs(area) < 1e-14) return;

    vec2 atlas = vec2(textureSize(gtexture, 0));
    ivec2 low = ivec2((aureliaSprite.xy - aureliaSprite.zw) * atlas + 0.5);
    ivec2 high = max(ivec2((aureliaSprite.xy + aureliaSprite.zw) * atlas - 0.5), low);
    ivec2 at = ivec2(uv * atlas);
    float left = aureliaReliefHeight(at - ivec2(1, 0), low, high), right = aureliaReliefHeight(at + ivec2(1, 0), low, high);
    float down = aureliaReliefHeight(at - ivec2(0, 1), low, high), up = aureliaReliefHeight(at + ivec2(0, 1), low, high);
    float centre = aureliaReliefHeight(at, low, high);

    vec3 along = normalize((px * ty.y - py * tx.y) * sign(area));
    vec3 across = normalize((py * tx.x - px * ty.x) * sign(area));
    vec2 slope = vec2(right - left, up - down) * (1.5 * AURELIA_RELIEF_STRENGTH * fade);
    slope /= 1.0 + length(slope);
    normal = normalize(normal - along * slope.x - across * slope.y);
    float groove = max(0.25 * (left + right + up + down) - centre, 0.0);
    ao *= 1.0 - min(groove * 2.2 * AURELIA_RELIEF_STRENGTH, 0.5) * fade;
}
