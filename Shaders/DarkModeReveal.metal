// Dark Mode transition: the page wipes itself in the web view; this draws only the metallic rim that travels with the wipe,
// a thin brushed-metal ring with a moving specular highlight on a transparent background.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace darkmodereveal {

constant float kCoreWidth = 1.6;
constant float kHaloWidth = 9.0;
constant float kPi = 3.14159265;

float rimHash(float n) {
    return fract(sin(n * 127.1) * 43758.5453);
}

// smooth value noise along the angle, so the streaks of the brushing run radially
float streaks(float angle, float cells) {
    float x = angle * cells;
    float i = floor(x);
    float f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(rimHash(i), rimHash(i + 1.0), f);
}

}

// position is in the overlay's points. progress is already eased by the animation curve, and the ring sits at
// progress * reach, the same radius the page's circular clip has, so the two stay together.
[[ stitchable ]] half4 darkModeRim(float2 position, float2 size, float2 origin, float progress) {
    using namespace darkmodereveal;

    float p = clamp(progress, 0.0, 1.0);
    if (p <= 0.0) {
        return half4(0.0h);
    }

    float2 corner = float2(max(origin.x, size.x - origin.x), max(origin.y, size.y - origin.y));
    float radius = length(corner) * p;

    float2 delta = position - origin;
    float dist = length(delta);
    float offset = dist - radius;

    float core = 1.0 - smoothstep(0.0, kCoreWidth, abs(offset));
    // a soft glow that trails just inside the ring, where the new theme has already arrived
    float inner = offset / kHaloWidth;
    float outer = offset / 3.0;
    float halo = offset < 0.0 ? exp(-inner * inner) * 0.22 : exp(-outer * outer) * 0.08;
    float mask = clamp(core + halo, 0.0, 1.0);
    if (mask <= 0.001) {
        return half4(0.0h);
    }

    float angle = atan2(delta.y, delta.x);
    float brush = 0.55 * streaks(angle, 140.0) + 0.3 * streaks(angle, 520.0) + 0.15 * streaks(angle, 1900.0);
    float3 metal = float3(0.70, 0.74, 0.80) * (0.72 + 0.4 * brush);

    // one bright highlight travels round the ring while it grows, with a dimmer one opposite it
    float sweep = p * kPi * 2.4 + 0.7;
    float lobe = pow(max(cos(angle - sweep), 0.0), 18.0);
    float lobeFar = pow(max(cos(angle - sweep - kPi), 0.0), 40.0) * 0.4;
    float3 color = metal + float3(1.0, 0.98, 0.94) * (lobe + lobeFar) * 0.9;

    float fadeIn = smoothstep(0.0, 0.04, p);
    float fadeOut = 1.0 - smoothstep(0.86, 1.0, p);
    float alpha = mask * fadeIn * fadeOut;
    return half4(half3(color * alpha), half(alpha));
}
