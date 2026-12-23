// Edge smoothing without history (AURELIA_EDGE_AA), read by final.fsh.
//
// Rails, wires, fences and roof ribs are thinner than a pixel a short way off,
// and stair-step as the camera moves. This finds the pixels that sit on a
// brightness edge, walks along the edge to its two ends, and from where the
// pixel lies between them works out how much of the neighbour across the edge
// covers it. Pixels off an edge cost five reads; nothing is blurred there and
// nothing is carried over from earlier frames.
//
// The scene is still HDR here, so brightness is compared, and colours are
// mixed, on a compressed scale: a lamp next to the night would otherwise
// swallow every blend it took part in.

float aureliaEdgeLuma(vec3 color, float exposure) {
    float y = dot(color, vec3(0.2126, 0.7152, 0.0722)) * exposure;
    return sqrt(y / (1.0 + y));
}

float aureliaEdgeLumaAt(vec2 uv, float exposure) {
    return aureliaEdgeLuma(textureLod(colortex0, uv, 0.0).rgb, exposure);
}

vec3 aureliaSmoothEdges(vec3 color, vec2 uv, float exposure) {
    vec2 texel = 1.0 / vec2(viewWidth, viewHeight);
    float m = aureliaEdgeLuma(color, exposure);
    float n = aureliaEdgeLumaAt(uv + vec2(0.0, texel.y), exposure);
    float s = aureliaEdgeLumaAt(uv - vec2(0.0, texel.y), exposure);
    float e = aureliaEdgeLumaAt(uv + vec2(texel.x, 0.0), exposure);
    float w = aureliaEdgeLumaAt(uv - vec2(texel.x, 0.0), exposure);
    float high = max(m, max(max(n, s), max(e, w)));
    float low = min(m, min(min(n, s), min(e, w)));
    float range = high - low;
    if (range < max(0.045, 0.14 * high)) return color;

    float ne = aureliaEdgeLumaAt(uv + texel, exposure);
    float sw = aureliaEdgeLumaAt(uv - texel, exposure);
    float nw = aureliaEdgeLumaAt(uv + vec2(-texel.x, texel.y), exposure);
    float se = aureliaEdgeLumaAt(uv + vec2(texel.x, -texel.y), exposure);

    // Which way the edge runs: compare the bend across rows and columns.
    float rows = 2.0 * abs(n + s - 2.0 * m) + abs(ne + se - 2.0 * e) + abs(nw + sw - 2.0 * w);
    float columns = 2.0 * abs(e + w - 2.0 * m) + abs(ne + nw - 2.0 * n) + abs(se + sw - 2.0 * s);
    bool horizontal = rows >= columns;
    vec2 along = horizontal ? vec2(texel.x, 0.0) : vec2(0.0, texel.y);
    vec2 across = horizontal ? vec2(0.0, texel.y) : vec2(texel.x, 0.0);
    float ahead = horizontal ? n : e;
    float behind = horizontal ? s : w;
    float gradient = max(abs(ahead - m), abs(behind - m));
    float other = ahead;
    if (abs(behind - m) > abs(ahead - m)) {
        across = -across;
        other = behind;
    }

    // Walk the boundary between this row and the other in both directions
    // until the brightness on it stops being the average of the two.
    float middle = 0.5 * (m + other);
    vec2 boundary = uv + 0.5 * across;
    const float reach[7] = float[7](1.0, 2.0, 3.5, 5.5, 8.0, 12.0, 18.0);
    float ends[2] = float[2](reach[6], reach[6]);
    float bends[2] = float[2](0.0, 0.0);
    for (int side = 0; side < 2; ++side) {
        float direction = side == 0 ? 1.0 : -1.0;
        for (int i = 0; i < 7; ++i) {
            float bend = aureliaEdgeLumaAt(boundary + along * (direction * reach[i]), exposure) - middle;
            if (abs(bend) >= 0.25 * gradient) {
                ends[side] = reach[i];
                bends[side] = bend;
                break;
            }
        }
    }
    float nearest = min(ends[0], ends[1]);
    float bend = ends[0] < ends[1] ? bends[0] : bends[1];
    // The nearer end decides: only where the edge steps toward this pixel is
    // part of it covered by the other side.
    float cover = (bend < 0.0) != (m < middle) ? 0.5 - nearest / (ends[0] + ends[1]) : 0.0;

    // A line thinner than a pixel has no ends to find. Pull it toward its
    // surroundings by how much it stands out from them.
    float around = (2.0 * (n + s + e + w) + ne + nw + se + sw) / 12.0;
    float lone = smoothstep(0.0, 1.0, clamp(abs(around - m) / range, 0.0, 1.0));
    cover = max(cover, 0.6 * lone * lone);
    if (cover <= 0.0) return color;

    vec3 neighbour = textureLod(colortex0, uv + across, 0.0).rgb;
    float mine = (1.0 - cover) / (1.0 + dot(color, vec3(0.2126, 0.7152, 0.0722)) * exposure);
    float theirs = cover / (1.0 + dot(neighbour, vec3(0.2126, 0.7152, 0.0722)) * exposure);
    return (color * mine + neighbour * theirs) / (mine + theirs);
}
