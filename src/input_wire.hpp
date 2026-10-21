// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <cmath>
#include <cstring>
#include <string_view>
#include <type_traits>

namespace mc203se::input {
inline constexpr const char *receiver_socket = "/Library/Application Support/MC203SE/control.sock";
enum MessageType : uint32_t {
    configure = 1, context = 2, prepared = 3, prepare = 4, activated = 5,
    rejected = 6, effect = 7, scroll = 8, status = 9,
    client_apply = 10, client_status = 11, client_result = 12,
    client_capabilities = 13, client_permissions = 14
};
struct ContextWire { uint32_t modifiers = 0; uint32_t ready = 0; };
struct EffectWire {
    uint32_t type = 0, phase = 0, button = 0, modifiers = 0;
    double x = 0, y = 0;
    char key[24] = {};
};
struct ScrollWire { int32_t vertical = 0, horizontal = 0; uint32_t modifiers = 0; };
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
inline EffectWire pack_effect(const Effect &value) {
    EffectWire wire{uint32_t(value.action.type), uint32_t(value.phase), uint32_t(value.button),
                    value.action.modifiers, value.x, value.y, {}};
    if (value.action.key.size() < sizeof(wire.key))
        std::memcpy(wire.key, value.action.key.data(), value.action.key.size());
    return wire;
}
inline bool unpack_effect(std::string_view payload, Effect &value) {
    EffectWire wire{};
    if (!unpack(payload, wire) || wire.type > uint32_t(ActionType::mission_control_spaces) ||
        wire.phase > uint32_t(Phase::cancel) || wire.button < 1 || wire.button > 5 ||
        (wire.modifiers & ~31u) || !std::isfinite(wire.x) || !std::isfinite(wire.y) ||
        !std::memchr(wire.key, 0, sizeof(wire.key))) return false;
    value = {{ActionType(wire.type), wire.key, wire.modifiers}, Phase(wire.phase),
             Button(wire.button), wire.x, wire.y};
    return true;
}
} // namespace mc203se::input
