// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace mc203se::input {

enum class Button : uint8_t { left = 1, right, middle, rear_side, front_side, dpi };
constexpr uint8_t button_mask(Button button) { return uint8_t(1u << (unsigned(button) - 1)); }
enum Modifier : uint32_t { shift = 1, control = 2, option = 4, command = 8, fn = 16 };
enum class ButtonMode { passthrough, button, remap, hardware };
enum class Trigger { click, hold, drag };
enum class Direction { none, up, down, left, right };
enum class ActionType {
    mission_control, application_windows, show_desktop, launchpad, look_up,
    smart_zoom, back, forward, space_left, space_right, middle_click, original_click,
    keyboard_shortcut, brightness_down, brightness_up, previous_track, play_pause,
    next_track, mute, volume_down, volume_up, mission_control_spaces
};
inline const char *action_name(ActionType type) {
    constexpr const char *names[] = {"mission_control", "application_windows", "show_desktop", "launchpad", "look_up",
        "smart_zoom", "back", "forward", "space_left", "space_right", "middle_click", "original_click",
        "keyboard_shortcut", "brightness_down", "brightness_up", "previous_track", "play_pause",
        "next_track", "mute", "volume_down", "volume_up", "mission_control_spaces"};
    const auto index = unsigned(type);
    return index < std::size(names) ? names[index] : "unknown";
}
struct Action {
    ActionType type = ActionType::middle_click;
    std::string key;
    uint32_t modifiers = 0;
    bool operator==(const Action &) const = default;
};
struct HeldButton {
    Button button = Button::middle;
    unsigned clicks = 1;
    bool operator==(const HeldButton &) const = default;
};
struct Binding {
    Button button = Button::middle;
    Trigger trigger = Trigger::click;
    unsigned clicks = 1;
    uint32_t modifiers = 0;
    std::vector<HeldButton> held;
    Action action;
    Direction direction = Direction::none; // Drag only; none selects continuous tracking.
};
struct ScrollConfig {
    bool smooth = true;
    bool reverse = true; // MMF direction -1: invert the system wheel event.
    unsigned pixels_per_step = 40; // Base pixels per detent; MMF default, range 20..80.
    bool horizontal_modifier = true;
    bool zoom_modifier = true;
};
enum class GestureMotion { receiver, system_pointer };
struct GestureConfig {
    GestureMotion motion_source = GestureMotion::receiver;
    // Receiver raw X/Y counts, before macOS pointer processing.
    unsigned activation_counts = 50;
    unsigned full_swipe_counts = 1200;
    // Opt-in system pointer pixels; global motion while a TAIDU modifier is held.
    unsigned activation_pixels = 7;
    double pointer_scale = .95;
};
struct AppOverride {
    std::string bundle_id;
    std::optional<bool> smooth;
    std::optional<bool> horizontal_modifier;
    std::optional<bool> zoom_modifier;
};
struct Config {
    unsigned version = 1;
    std::array<ButtonMode, 6> buttons = {
        ButtonMode::passthrough, ButtonMode::passthrough, ButtonMode::passthrough,
        ButtonMode::remap, ButtonMode::remap, ButtonMode::hardware};
    // Direct physical-to-native output. Never recursively resolve a target;
    // swaps and multiple physical sources for one output are intentional.
    std::array<Button, 5> targets = {Button::left, Button::right, Button::middle,
                                   Button::rear_side, Button::front_side};
    std::vector<Binding> bindings;
    GestureConfig gestures;
    ScrollConfig scroll;
    std::vector<AppOverride> applications;
};

// Decoded once, before the existing signed16-to-signed8 virtual-HID splitting.
struct Frame { uint8_t buttons = 0; int x = 0, y = 0, wheel = 0, pan = 0; };
enum class Phase { once, begin, change, end, cancel };
struct Effect {
    Action action;
    Phase phase = Phase::once;
    Button button = Button::middle;
    double x = 0, y = 0;
};
struct EngineResult {
    std::vector<Effect> effects;
};

} // namespace mc203se::input
