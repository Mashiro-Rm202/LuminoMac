// SPDX-License-Identifier: MIT
// Adapted for Lumino from FidelityFX CAS.
// Copyright (c) 2017-2019 Advanced Micro Devices, Inc. All rights reserved.
// Copyright (c) 2020 Advanced Micro Devices, Inc. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

// Lumino Real-Video Contrast Adaptive Sharpening (based on AMD FidelityFX CAS algorithm, MIT License)
// Lightweight, halo-free post-scale sharpening tuned for 1080p live-action video on Retina/4K displays.

//!DESC Lumino-RealVideo-CAS
//!HOOK OUTPUT
//!BIND HOOKED

#define SHARPNESS 0.45

vec4 hook() {
    vec4 center = HOOKED_texOff(vec2(0.0, 0.0));
    vec3 e = center.rgb;
    // Preserve extended-linear Display P3 headroom and out-of-gamut components.
    // The SDR CAS weights below are only defined for a unit-range neighborhood.
    if (any(greaterThan(e, vec3(1.0))) || any(lessThan(e, vec3(0.0)))) return center;

    // 5-tap cross neighborhood
    vec3 b = HOOKED_texOff(vec2( 0.0, -1.0)).rgb;
    vec3 d = HOOKED_texOff(vec2(-1.0,  0.0)).rgb;
    vec3 f = HOOKED_texOff(vec2( 1.0,  0.0)).rgb;
    vec3 h = HOOKED_texOff(vec2( 0.0,  1.0)).rgb;

    // 4 diagonal corners for soft min/max envelope
    vec3 a = HOOKED_texOff(vec2(-1.0, -1.0)).rgb;
    vec3 c = HOOKED_texOff(vec2( 1.0, -1.0)).rgb;
    vec3 g = HOOKED_texOff(vec2(-1.0,  1.0)).rgb;
    vec3 i = HOOKED_texOff(vec2( 1.0,  1.0)).rgb;

    // Soft min and max (range [0, 2])
    vec3 mnRGB = min(min(min(d, e), min(f, b)), h);
    vec3 mnRGB2 = min(mnRGB, min(min(a, c), min(g, i)));
    mnRGB += mnRGB2;

    vec3 mxRGB = max(max(max(d, e), max(f, b)), h);
    vec3 mxRGB2 = max(mxRGB, max(max(a, c), max(g, i)));
    if (any(greaterThan(mxRGB2, vec3(1.0))) || any(lessThan(mnRGB2, vec3(0.0)))) return center;
    mxRGB += mxRGB2;

    // Contrast-adaptive gain: attenuates near already-sharp edges to eliminate halos/ringing
    vec3 rcpMRGB = 1.0 / max(mxRGB, vec3(1e-5));
    vec3 ampRGB = clamp(min(mnRGB, 2.0 - mxRGB) * rcpMRGB, 0.0, 1.0);
    ampRGB = sqrt(ampRGB);

    float peak = -1.0 / mix(8.0, 5.0, clamp(SHARPNESS, 0.0, 1.0));
    vec3 wRGB = ampRGB * peak;

    // Apply uniform Rec.709 luma-derived weight across RGB to prevent skin-tone chroma fringing
    float w = dot(wRGB, vec3(0.2126, 0.7152, 0.0722));
    float rcpWeight = 1.0 / (1.0 + 4.0 * w);

    vec3 outColor = clamp(((b + d + f + h) * w + e) * rcpWeight, 0.0, 1.0);
    return vec4(outColor, center.a);
}
