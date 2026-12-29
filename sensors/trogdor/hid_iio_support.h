/*
 * Copyright 2026 gbos-x86 contributors
 * SPDX-License-Identifier: Apache-2.0
 */
#pragma once

#include <cstdint>
#include <limits>
#include <string_view>

namespace android::hardware::sensors::V2_1::subhal::implementation {

struct ProvisionalAxisMapping {
    int64_t xMap;
    int64_t yMap;
    int64_t zMap;
    bool xNegate;
    bool yNegate;
    bool zNegate;
};

inline bool isHidMotionSensor(std::string_view name) {
    return name == "accel_3d" || name == "gyro_3d";
}

/*
 * Axis mappings of the machines with a profile (Latitude 7320, Surface Pro 5). Derived from
 * Windows pose captures of the Latitude and confirmed there by auto-rotation: HID (like Windows)
 * reports gravity with the opposite sign to Android (-1 g on the axis facing up) on the same axes,
 * so all three are negated. Angular velocity has no such sign convention difference, so the
 * gyroscope keeps the axes unchanged.
 * rotation corrects a sensor that is mounted turned against the screen (SENSOR_ROTATION in
 * gbos.cfg): how many degrees clockwise the picture is wrongly turned; other values mean 0.
 */
inline ProvisionalAxisMapping hidProfileAxisMapping(std::string_view name = "accel_3d",
                                                    int rotation = 0) {
    const bool negate = name != "gyro_3d";
    switch (rotation) {
        case 90: return {1, 0, 2, !negate, negate, negate};
        case 180: return {0, 1, 2, !negate, !negate, negate};
        case 270: return {1, 0, 2, negate, !negate, negate};
        default: return {0, 1, 2, negate, negate, negate};
    }
}

/*
 * The rate used on machines with a profile, whose sensors list none: the one the sensor hub is set
 * to, but at least the 10 Hz that auto-rotation is known to work with (the Latitude's own setting).
 * 0 means that the hub has not been given a rate yet.
 */
inline double hidProfileFrequency(double current) {
    return current > 10.0 ? current : 10.0;
}

inline const char* hidSamplingFrequencyAttribute(std::string_view name) {
    return name == "gyro_3d" ? "in_anglvel_sampling_frequency" : "in_accel_sampling_frequency";
}

/* Provisional gyroscope full scale when the device exposes none: +-2000 deg/s in rad/s. */
constexpr double kProvisionalGyroFullScaleRadPerSec = 34.906585;

/* Ambient light: lux from the IIO raw value, never negative. */
inline double illuminanceLux(double raw, double scale, double offset) {
    const double lux = (raw + offset) * scale;
    return lux > 0 ? lux : 0;
}

/*
 * Report a new light value when it moved by more than 1 lux and more than 2% (the larger
 * threshold wins): no event per 1-lux flicker in bright light, none for noise near dark.
 */
inline bool illuminanceChanged(double last, double now) {
    const double delta = now > last ? now - last : last - now;
    const double relative = (last > now ? last : now) * 0.02;
    return delta > 1.0 && delta > relative;
}

inline bool validHidAxisMapping(bool rotate, int64_t x, int64_t y, int64_t z) {
    return rotate && x >= 0 && x < 3 && y >= 0 && y < 3 && z >= 0 && z < 3 &&
           x != y && y != z && x != z;
}

inline bool convertIioTimestampToBoottime(int64_t timestampNs, int64_t realtimeNs,
                                          int64_t boottimeNs, int64_t* convertedNs) {
    if (!convertedNs || timestampNs < 0 || realtimeNs < 0 || boottimeNs < 0) return false;

    if (boottimeNs >= realtimeNs) {
        const int64_t offset = boottimeNs - realtimeNs;
        if (timestampNs > std::numeric_limits<int64_t>::max() - offset) return false;
        *convertedNs = timestampNs + offset;
    } else {
        const int64_t offset = realtimeNs - boottimeNs;
        if (timestampNs < offset) return false;
        *convertedNs = timestampNs - offset;
    }
    return true;
}

}  // namespace android::hardware::sensors::V2_1::subhal::implementation
