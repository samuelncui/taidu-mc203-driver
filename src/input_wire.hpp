// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <array>
#include <cstring>
#include <string_view>
#include <type_traits>

namespace mc203se::input {
inline constexpr const char *receiver_socket = "/Library/Application Support/MC203SE/control.sock";
enum MessageType : uint32_t {
    configure = 1, context = 2, prepared = 3, prepare = 4, activated = 5,
    rejected = 6, status = 7,
    client_apply = 8, client_status = 9, client_result = 10,
    client_capabilities = 11, client_permissions = 12, target_report = 13
};
// Readiness requires a live tap and unique virtual target. Per-family input
// observations are reported separately; one event cannot certify other paths.
struct ContextWire { uint32_t ready = 0; uint32_t version = 3; };
// Receiver-owned mapped HID frame, before native output splits motion/wheel.
using TargetReportWire = std::array<uint8_t, 8>;
inline uint8_t remap_sources(const Config &config) {
    uint8_t sources = 0;
    const auto include = [&](Button button) {
        const auto index = unsigned(button) - 1;
        if (index >= 2 && index < 5 && config.buttons[index] == ButtonMode::remap)
            sources |= button_mask(button);
    };
    for (const auto &binding : config.bindings) {
        include(binding.button);
        for (const auto &held : binding.held) include(held.button);
    }
    return sources;
}
template <class T> std::string_view bytes(const T &value) {
    static_assert(std::is_trivially_copyable_v<T>);
    return {reinterpret_cast<const char *>(&value), sizeof(value)};
}
template <class T> bool unpack(std::string_view payload, T &value) {
    static_assert(std::is_trivially_copyable_v<T>);
    if (payload.size() != sizeof(value)) return false;
    std::memcpy(&value, payload.data(), sizeof(value));
    return true;
}
} // namespace mc203se::input
