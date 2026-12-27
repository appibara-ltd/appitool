#ifndef APPITOOL_PIXELS_H
#define APPITOOL_PIXELS_H

// One RGBA pixel as four floats and back, in single vector instructions: Swift's own SIMD
// conversions go through each channel on its own, which is most of the time of a pixel loop.

#include <stdint.h>
#include <string.h>

typedef float pixels_float4 __attribute__((ext_vector_type(4)));
typedef int32_t pixels_int4 __attribute__((ext_vector_type(4)));
typedef uint8_t pixels_byte4 __attribute__((ext_vector_type(4)));

/// The four bytes at `pixel` as 0...255 values.
static inline __attribute__((always_inline)) pixels_float4 pixels_load(const uint8_t *_Nonnull pixel) {
    pixels_byte4 bytes;
    memcpy(&bytes, pixel, 4);
    return __builtin_convertvector(__builtin_convertvector(bytes, pixels_int4), pixels_float4);
}

/// Writes `color` as four bytes: fractions are cut off, and the values must be 0..<256.
static inline __attribute__((always_inline)) void pixels_store(uint8_t *_Nonnull pixel, pixels_float4 color) {
    pixels_byte4 bytes = __builtin_convertvector(__builtin_convertvector(color, pixels_int4), pixels_byte4);
    memcpy(pixel, &bytes, 4);
}

/// Every channel limited to 0...`upper`.
static inline __attribute__((always_inline)) pixels_float4 pixels_clamp(pixels_float4 color, float upper) {
    pixels_float4 low = 0, high = upper;
    pixels_int4 above = color > high;
    color = (pixels_float4)((above & (pixels_int4)high) | (~above & (pixels_int4)color));
    pixels_int4 below = color < low;
    return (pixels_float4)(~below & (pixels_int4)color);
}

#endif
