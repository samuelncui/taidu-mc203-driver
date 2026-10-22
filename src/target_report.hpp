// SPDX-License-Identifier: MIT
#pragma once
#include <cstddef>
#include <cstdint>

namespace mc203se::input {
struct TargetReport {
    uint8_t markers = 0, native = 0;
    int x = 0, y = 0;
};

// Mapped, pre-split receiver frame from the authenticated root connection.
// Unlike the Karabiner device's report, X/Y are signed 16-bit here.
inline bool decode_target_report(const uint8_t *bytes, size_t length, TargetReport &out) {
    if (!bytes || length != 8 || bytes[1]) return false;
    const auto signed16 = [](const uint8_t *p) {
        const int value = p[0] | (int(p[1]) << 8);
        return value < 32768 ? value : value - 65536;
    };
    out = {uint8_t((bytes[0] & 0xe0u) >> 3),uint8_t(bytes[0] & 31u),
           signed16(bytes + 2),signed16(bytes + 4)};
    return true;
}
} // namespace mc203se::input
