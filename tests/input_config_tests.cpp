// SPDX-License-Identifier: MIT
#include "../src/input_config.hpp"
#include "../src/button_engine.hpp"

#include <algorithm>
#include <cassert>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <set>
#include <string>
#include <utility>

using namespace mc203se::input;

static std::string read(const char *path) {
    std::ifstream file(path);
    assert(file.good());
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

static std::string rejects(const std::string &yaml, const char *part) {
    try {
        (void)parse_config(yaml);
        std::fprintf(stderr, "unexpectedly accepted config: %.200s\n", yaml.c_str());
        assert(false);
    } catch (const ConfigError &error) {
        if (std::string(error.what()).find(part) == std::string::npos) {
            std::fprintf(stderr, "expected error containing '%s', got '%s'\n", part, error.what());
            assert(false);
        }
        return error.what();
    }
    return {};
}

static void gesture_configuration() {
    const Config defaults = default_config();
    assert(defaults.gestures.activation_counts == 50 && defaults.gestures.full_swipe_counts == 1200);
    assert(defaults.gestures.motion_source == GestureMotion::receiver);
    assert(defaults.gestures.activation_pixels == 7 && defaults.gestures.pointer_scale == .95);
    const Config omitted = parse_config("version: 1\n");
    const Config empty = parse_config("version: 1\ngestures: {}\n");
    for (const Config *config : {&omitted, &empty}) {
        assert(config->gestures.activation_counts == 50 && config->gestures.full_swipe_counts == 1200);
        assert(config->gestures.motion_source == GestureMotion::receiver);
        assert(config->gestures.activation_pixels == 7 && config->gestures.pointer_scale == .95);
    }
    const auto activation_only = parse_config("version: 1\ngestures: {activation_counts: 1}\n");
    assert(activation_only.gestures.activation_counts == 1 && activation_only.gestures.full_swipe_counts == 1200);
    const auto swipe_only = parse_config("version: 1\ngestures: {full_swipe_counts: 1000000}\n");
    assert(swipe_only.gestures.activation_counts == 50 && swipe_only.gestures.full_swipe_counts == 1000000);
    for (const auto &[activation, swipe] : {std::pair{1u, 50u}, std::pair{49u, 50u},
                                           std::pair{10000u, 1000000u}, std::pair{50u, 1200u}}) {
        const auto config = parse_config("version: 1\ngestures: {activation_counts: " + std::to_string(activation) +
            ", full_swipe_counts: " + std::to_string(swipe) + "}\n");
        assert(config.gestures.activation_counts == activation && config.gestures.full_swipe_counts == swipe);
        assert(config.scroll.pixels_per_step == defaults.scroll.pixels_per_step);
        assert(config.scroll.smooth == defaults.scroll.smooth && config.scroll.reverse == defaults.scroll.reverse);
    }
    for (const char *value : {"0", "10001", "4294967296", "999999999999999999999999999999999999"})
        rejects(std::string("version: 1\ngestures: {activation_counts: ") + value + "}\n", "$.gestures.activation_counts: integer outside 1..10000");
    for (const char *value : {"49", "1000001", "4294967296", "999999999999999999999999999999999999"})
        rejects(std::string("version: 1\ngestures: {full_swipe_counts: ") + value + "}\n", "$.gestures.full_swipe_counts: integer outside 50..1000000");
    for (const char *fields : {"activation_counts: 50, full_swipe_counts: 50", "activation_counts: 51, full_swipe_counts: 50",
                               "activation_counts: 1200", "full_swipe_counts: 50"})
        rejects(std::string("version: 1\ngestures: {") + fields + "}\n", "activation_counts must be less than full_swipe_counts");
    for (const char *field : {"activation_counts", "full_swipe_counts", "activation_pixels"}) {
        for (const char *value : {"-1", "+50", "1.5", "1e3", "0x32", "true", "null", "''"})
            rejects(std::string("version: 1\ngestures: {") + field + ": " + value + "}\n", "expected a decimal integer");
        for (const char *value : {"[]", "{}"})
            rejects(std::string("version: 1\ngestures: {") + field + ": " + value + "}\n", "expected a scalar");
    }
    for (const char *value : {"[]", "true", "null"})
        rejects(std::string("version: 1\ngestures: ") + value + "\n", "$.gestures: expected a mapping");
    for (const auto &[name, source] : {std::pair{"receiver", GestureMotion::receiver},
                                      std::pair{"system_pointer", GestureMotion::system_pointer}}) {
        const auto config = parse_config(std::string("version: 1\ngestures: {motion_source: ") + name + "}\n");
        assert(config.gestures.motion_source == source);
    }
    for (const char *value : {"raw", "pointer", "System_Pointer", "true", "null", "''"})
        rejects(std::string("version: 1\ngestures: {motion_source: ") + value + "}\n", "expected receiver or system_pointer");
    for (const char *value : {"[]", "{}"})
        rejects(std::string("version: 1\ngestures: {motion_source: ") + value + "}\n", "expected a scalar");
    for (unsigned pixels : {1u, 7u, 10000u})
        assert(parse_config("version: 1\ngestures: {activation_pixels: " + std::to_string(pixels) + "}\n").gestures.activation_pixels == pixels);
    for (const char *value : {"0", "10001", "4294967296"})
        rejects(std::string("version: 1\ngestures: {activation_pixels: ") + value + "}\n", "integer outside 1..10000");
    for (const auto &[text, expected] : {std::pair{"0.01", .01}, std::pair{"0.95", .95},
                                       std::pair{"1", 1.0}, std::pair{"2.5", 2.5},
                                       std::pair{"10", 10.0}, std::pair{"1e-2", .01}})
        assert(parse_config(std::string("version: 1\ngestures: {pointer_scale: ") + text + "}\n").gestures.pointer_scale == expected);
    for (const char *value : {"0", "-0", "-0.95", "10.01", "nan", ".nan", "NaN", "inf", ".inf",
                               "-inf", "infinity", "1e309", "1e-9999", "0.95x", "0x1p0", "'0.95 '", "true", "null", "''"})
        rejects(std::string("version: 1\ngestures: {pointer_scale: ") + value + "}\n", "expected a finite decimal in 0 < pointer_scale <= 10");
    for (const char *value : {"[]", "{}"})
        rejects(std::string("version: 1\ngestures: {pointer_scale: ") + value + "}\n", "expected a scalar");
    const auto system = parse_config(read("config/examples/system-pointer.yaml"));
    assert(system.gestures.motion_source == GestureMotion::system_pointer);
    assert(system.gestures.activation_pixels == 7 && system.gestures.pointer_scale == .95);
    assert(system.bindings.size() == 3 && system.buttons[2] == ButtonMode::passthrough);
    assert(system.bindings[0].button == Button::rear_side && system.bindings[0].trigger == Trigger::click &&
           system.bindings[0].action.type == ActionType::mission_control);
    assert(system.bindings[1].button == Button::rear_side && system.bindings[1].trigger == Trigger::drag &&
           system.bindings[1].action.type == ActionType::mission_control_spaces);
    assert(std::none_of(system.bindings.begin(), system.bindings.end(), [](const Binding &rule) { return rule.trigger == Trigger::hold; }));
    ButtonEngine system_engine(system);
    assert(system_engine.process({button_mask(Button::rear_side)}, 0, 0).effects.empty());
    assert(system_engine.tick(1).effects.empty()); // Holding still must not invoke Mission Control.
    const auto click = system_engine.process({0}, 0, 1.1);
    assert(click.effects.size() == 1 && click.effects[0].action.type == ActionType::mission_control);
    assert(click.effects[0].phase == Phase::once && system_engine.idle());
    assert(system_engine.process({button_mask(Button::rear_side)}, 0, 2).effects.empty());
    const auto drag = system_engine.process({button_mask(Button::rear_side),0,-8}, 0, 2.01);
    assert(drag.effects.size() == 1 && drag.effects[0].action.type == ActionType::mission_control_spaces &&
           drag.effects[0].phase == Phase::begin);
    const auto end = system_engine.process({0}, 0, 2.02);
    assert(end.effects.size() == 1 && end.effects[0].phase == Phase::end && system_engine.idle());
    for (const char *alias : {"activation_threshold", "full_swipe_pixels", "pointer_units"})
        rejects(std::string("version: 1\ngestures: {") + alias + ": 50}\n", "unknown field");
    rejects("version: 1\ngesture: {activation_counts: 50}\n", "unknown field");
    rejects("version: 1\ngestures: {activation_counts: 50, activation_counts: 100}\n", "duplicate key");
    rejects("version: 1\ngestures: {}\ngestures: {}\n", "duplicate key");
    rejects("version: 1\ngestures: {activation_counts: &count 50}\n", "anchors");
    unsigned examples = 0;
    for (const auto &file : std::filesystem::directory_iterator("config/examples")) {
        if (file.path().extension() != ".yaml") continue;
        (void)parse_config(read(file.path().c_str()));
        ++examples;
    }
    assert(examples > 0);
}

static void directional_bindings() {
    const auto config = parse_config("version: 1\nbindings:\n"
        "  - {button: middle, trigger: drag, direction: up, action: mission_control}\n"
        "  - {button: middle, trigger: drag, direction: down, action: show_desktop}\n"
        "  - {button: middle, trigger: drag, direction: left, action: {type: keyboard_shortcut, key: a, modifiers: [command]}}\n"
        "  - {button: middle, trigger: drag, direction: right, action: original_click}\n");
    assert(config.bindings.size() == 4 && config.buttons[2] == ButtonMode::remap);
    assert(config.bindings[0].direction == Direction::up && config.bindings[0].action.type == ActionType::mission_control);
    assert(config.bindings[1].direction == Direction::down && config.bindings[1].action.type == ActionType::show_desktop);
    assert(config.bindings[2].direction == Direction::left && config.bindings[2].action.type == ActionType::keyboard_shortcut);
    assert(config.bindings[2].action.key == "a" && config.bindings[2].action.modifiers == command);
    assert(config.bindings[3].direction == Direction::right && config.bindings[3].action.type == ActionType::original_click);
    for (unsigned type = 0; type < unsigned(ActionType::mission_control_spaces); ++type) {
        const auto action = ActionType(type);
        const std::string value = action == ActionType::keyboard_shortcut ?
            "{type: keyboard_shortcut, key: tab}" : action_name(action);
        const auto discrete = parse_config("version: 1\nbindings: [{button: rear_side, trigger: drag, direction: up, action: " + value + "}]\n");
        assert(discrete.bindings[0].action.type == action && discrete.bindings[0].direction == Direction::up);
    }
    for (const char *value : {"none", "diagonal", "Up", "null", "''"})
        rejects(std::string("version: 1\nbindings: [{button: middle, trigger: drag, direction: ") + value + ", action: back}]", "expected up, down, left or right");
    for (const char *value : {"[up]", "{up: true}"})
        rejects(std::string("version: 1\nbindings: [{button: middle, trigger: drag, direction: ") + value + ", action: back}]", "direction: expected a scalar");
    for (const char *trigger : {"click", "hold"})
        rejects(std::string("version: 1\nbindings: [{button: middle, trigger: ") + trigger + ", direction: up, action: back}]", "direction is only valid for drag");
    rejects("version: 1\nbindings: [{button: middle, trigger: drag, direction: up, action: mission_control_spaces}]", "directional drag requires a discrete action");
    rejects("version: 1\nbuttons: {middle: {mode: passthrough}}\nbindings: [{button: middle, trigger: drag, direction: up, action: back}]", "conflicts with explicit native mode");
    rejects("version: 1\nbuttons: {rear_side: {mode: button, target: middle}}\nbindings: [{button: middle, trigger: drag, direction: up, held: [{button: rear_side}], action: back}]", "conflicts with explicit native mode");

    const std::string continuous = "  - {button: middle, trigger: drag, action: mission_control_spaces}\n";
    const std::string up = "  - {button: middle, trigger: drag, direction: up, action: back}\n";
    for (const auto &rules : {continuous + up, up + continuous, up + up}) {
        const auto message = rejects("version: 1\nbindings:\n" + rules,
            rules == up + up ? "ambiguous duplicate" : "continuous drag conflicts with directional drag");
        assert(message.find("line 4 $.bindings[1]") != std::string::npos);
        assert(message.find("$.bindings[0] (line 3)") != std::string::npos);
        assert(message.find(rules == up + up ? "remove the duplicate" : "choose continuous") != std::string::npos);
    }
    // Contexts and click levels are independent groups, including ordered held buttons.
    const auto contexts = parse_config("version: 1\nbindings:\n" + continuous +
        "  - {button: middle, trigger: drag, direction: up, clicks: 2, action: back}\n"
        "  - {button: rear_side, trigger: drag, direction: up, action: back}\n"
        "  - {button: middle, trigger: drag, direction: up, modifiers: [shift], action: back}\n"
        "  - {button: middle, trigger: drag, direction: up, held: [{button: rear_side}], action: back}\n"
        "  - {button: middle, trigger: drag, action: mission_control_spaces, held: [{button: rear_side, clicks: 2}]}\n"
        "  - {button: middle, trigger: drag, direction: up, held: [{button: rear_side}, {button: front_side}], action: back}\n"
        "  - {button: middle, trigger: drag, action: mission_control_spaces, held: [{button: front_side}, {button: rear_side}]}\n");
    assert(contexts.bindings.size() == 8 && contexts.bindings[0].direction == Direction::none);
    rejects("version: 1\nbindings:\n"
        "  - {button: middle, trigger: drag, direction: up, modifiers: [shift, command], action: back}\n"
        "  - {button: middle, trigger: drag, direction: up, modifiers: [command, shift], action: forward}\n", "ambiguous duplicate");
}

static void supported_binding_matrix() {
    constexpr std::pair<const char *, Button> buttons[] = {
        {"middle", Button::middle}, {"rear_side", Button::rear_side}, {"front_side", Button::front_side}};
    constexpr std::pair<const char *, ActionType> actions[] = {
        {"mission_control", ActionType::mission_control}, {"application_windows", ActionType::application_windows},
        {"show_desktop", ActionType::show_desktop}, {"launchpad", ActionType::launchpad},
        {"look_up", ActionType::look_up}, {"smart_zoom", ActionType::smart_zoom},
        {"back", ActionType::back}, {"forward", ActionType::forward},
        {"space_left", ActionType::space_left}, {"space_right", ActionType::space_right},
        {"middle_click", ActionType::middle_click}, {"original_click", ActionType::original_click},
        {"keyboard_shortcut", ActionType::keyboard_shortcut}, {"brightness_down", ActionType::brightness_down},
        {"brightness_up", ActionType::brightness_up}, {"previous_track", ActionType::previous_track},
        {"play_pause", ActionType::play_pause}, {"next_track", ActionType::next_track},
        {"mute", ActionType::mute}, {"volume_down", ActionType::volume_down},
        {"volume_up", ActionType::volume_up}, {"mission_control_spaces", ActionType::mission_control_spaces}};
    constexpr std::pair<const char *, Trigger> triggers[] = {
        {"click", Trigger::click}, {"hold", Trigger::hold}, {"drag", Trigger::drag}};
    unsigned accepted = 0, rejected = 0;
    for (const auto &[button_name, button] : buttons) {
        for (const auto &[action_name, type] : actions) {
            for (const auto &[trigger_name, trigger] : triggers) {
                for (unsigned level = 1; level <= 3; ++level) {
                    const std::string action = type == ActionType::keyboard_shortcut ?
                        "{type: keyboard_shortcut, key: a, modifiers: [command, shift]}" : action_name;
                    const auto yaml = std::string("version: 1\nbindings: [{button: ") + button_name +
                        ", trigger: " + trigger_name + ", clicks: " + std::to_string(level) + ", action: " + action + "}]\n";
                    if ((trigger == Trigger::drag) != (type == ActionType::mission_control_spaces)) {
                        rejects(yaml, "drag requires mission_control_spaces");
                        ++rejected;
                        continue;
                    }
                    const auto config = parse_config(yaml);
                    assert(config.bindings.size() == 1);
                    const auto &binding = config.bindings[0];
                    assert(binding.button == button && binding.trigger == trigger && binding.clicks == level);
                    assert(binding.action.type == type && binding.modifiers == 0 && binding.held.empty());
                    assert(binding.direction == Direction::none);
                    assert(config.buttons[unsigned(button) - 1] == ButtonMode::remap);
                    if (type == ActionType::keyboard_shortcut)
                        assert(binding.action.key == "a" && binding.action.modifiers == (command | shift));
                    ++accepted;
                }
            }
        }
    }
    assert(accepted == 387 && rejected == 207);
    std::printf("binding config matrix: %u supported combinations, %u invalid trigger/action combinations rejected\n", accepted, rejected);
}

static void shipped_gesture_middle_click(const Config &config) {
    // Parse and execute the shipped configuration that failed on the real
    // Chrome link. This proves recognition only; macOS delivery is a separate boundary.
    ButtonEngine engine(config);
    const auto down = engine.process({button_mask(Button::middle)}, 0, 0);
    assert(down.effects.empty() && engine.native_buttons() == 0);
    const auto up = engine.process({0}, 0, .1);
    assert(engine.native_buttons() == 0 && up.effects.size() == 1);
    assert(up.effects[0].action.type == ActionType::middle_click);
    assert(up.effects[0].button == Button::middle && up.effects[0].phase == Phase::once);
    assert(engine.tick(.5).effects.empty() && engine.idle());
    std::puts("shipped gestures.yaml short middle click: exactly one middle_click effect on release");
}

int main() {
    const Config defaults = default_config();
    const Config loaded = parse_config(read("config/default.yaml"));
    assert(loaded.version == 1 && loaded.buttons == defaults.buttons);
    assert(loaded.bindings.size() == 2);
    assert(loaded.bindings[0].button == Button::rear_side && loaded.bindings[0].action.type == ActionType::back);
    assert(loaded.bindings[1].button == Button::front_side && loaded.bindings[1].action.type == ActionType::forward);
    assert(loaded.scroll.pixels_per_step == 40 && loaded.scroll.smooth && loaded.scroll.reverse);
    assert(loaded.gestures.activation_counts == 50 && loaded.gestures.full_swipe_counts == 1200);
    assert(loaded.gestures.motion_source == GestureMotion::receiver && loaded.buttons[2] == ButtonMode::passthrough);
    assert(loaded.gestures.activation_pixels == 7 && loaded.gestures.pointer_scale == .95);
    gesture_configuration();
    for (unsigned pixels = 20; pixels <= 80; ++pixels)
        assert(parse_config("version: 1\nscroll: {pixels_per_step: " + std::to_string(pixels) + "}").scroll.pixels_per_step == pixels);
    assert(loaded.applications.size() == 4 && defaults.applications.size() == 4);
    assert(parse_config("version: 1\napplications: []\n").applications.empty());
    const auto rough = parse_config("version: 1\nscroll: {smooth: false, reverse: false, pixels_per_step: 50}\n");
    assert(!rough.scroll.smooth && !rough.scroll.reverse && rough.scroll.pixels_per_step == 50);
    assert(parse_config("version: 1\n").bindings.size() == 2);
    assert(parse_config("version: 1\nbindings: []\n").bindings.empty());
    assert(parse_config("version: 1\nbuttons: {rear_side: {mode: passthrough}}\n").bindings.size() == 1);
    assert(parse_config(read("config/examples/native-middle.yaml")).buttons[2] == ButtonMode::passthrough);
    const Config swapped = parse_config(read("config/examples/native-button-swap.yaml"));
    assert(swapped.buttons[2] == ButtonMode::button && swapped.buttons[4] == ButtonMode::button);
    assert(swapped.targets[2] == Button::front_side && swapped.targets[4] == Button::middle);
    assert(swapped.bindings.size() == 1 && swapped.bindings[0].button == Button::rear_side);
    const Config main_swap = parse_config("version: 1\nbuttons: {left: {mode: button, target: right}, right: {mode: button, target: left}}\nbindings: []");
    assert(main_swap.targets[0] == Button::right && main_swap.targets[1] == Button::left);
    const Config shared = parse_config("version: 1\nbuttons: {rear_side: {mode: button, target: middle}, front_side: {mode: button, target: middle}}");
    assert(shared.bindings.empty() && shared.targets[3] == Button::middle && shared.targets[4] == Button::middle);

    const Config gestures = parse_config(read("config/examples/gestures.yaml"));
    assert(gestures.buttons[2] == ButtonMode::remap);
    const Binding &combo = gestures.bindings.back();
    assert(combo.modifiers == (command | shift));
    assert(combo.held.size() == 2 && combo.held[0].button == Button::middle && combo.held[1].button == Button::rear_side);
    assert(combo.held[0].clicks == 1 && combo.held[1].clicks == 2);
    assert(combo.action.type == ActionType::keyboard_shortcut && combo.action.key == "a" && combo.action.modifiers == command);
    shipped_gesture_middle_click(gestures);
    supported_binding_matrix();
    directional_bindings();
    const Config full = parse_config(read("config/examples/full-coverage.yaml"));
    std::set<ActionType> effects;
    std::set<unsigned> clicks, holds, drags;
    for (const auto &entry : full.bindings) {
        effects.insert(entry.action.type);
        (entry.trigger == Trigger::click ? clicks : entry.trigger == Trigger::hold ? holds : drags).insert(entry.clicks);
    }
    assert(effects.size() == 22 && clicks.size() == 3 && holds.size() == 3 && drags.size() == 3);
    assert(full.scroll.smooth && full.scroll.reverse && full.scroll.pixels_per_step == 80);
    assert(full.applications.size() == 1 && full.applications[0].smooth == false);
    assert(full.applications[0].horizontal_modifier == false && full.applications[0].zoom_modifier == false);

    rejects("", "expected one YAML document");
    try { (void)parse_config(std::string_view{}); assert(false); } catch (const ConfigError &) {}
    rejects("{}", "missing field 'version'");
    rejects("version: 2", "outside 1..1");
    rejects("version: 1\nversion: 1", "duplicate key");
    rejects("version: 1\nunknown: true", "unknown field");
    rejects("version: 1\nscroll: {pixels_per_step: 50, pixels_per_step: 60}", "duplicate key");
    rejects("version: 1\nscroll: {smooth: yes}", "true or false");
    rejects("version: 1\nscroll: {smooth: True}", "true or false");
    rejects("version: 1\nscroll: {pixels_per_step: 19}", "outside 20..80");
    rejects("version: 1\nscroll: {pixels_per_step: 81}", "outside 20..80");
    rejects("version: 1\nscroll: {pixels_per_step: 40.5}", "integer");
    rejects("version: 1\nscroll: {pixels_per_step: [40]}", "scalar");
    rejects("version: 1\nscroll: {speed: 3}", "unknown field");
    rejects("version: 1\nscroll: {momentum: true}", "unknown field");
    rejects("version: 1\nbuttons: {dpi: {mode: remap}}", "unverified");
    rejects("version: 1\nbuttons: {dpi: {mode: passthrough}}", "unverified");
    rejects("version: 1\nbuttons: {left: {mode: remap}}", "native passthrough");
    rejects("version: 1\nbuttons: {middle: {mode: hardware}}", "only valid for DPI");
    rejects("version: 1\nbuttons: {side: {mode: remap}}", "unknown field");
    rejects("version: 1\nbuttons: {middle: {mode: button}}", "missing field 'target'");
    rejects("version: 1\nbuttons: {middle: {mode: passthrough, target: front_side}}", "target is only valid");
    rejects("version: 1\nbuttons: {front_side: {mode: remap, target: middle}}", "target is only valid");
    rejects("version: 1\nbuttons: {dpi: {mode: hardware, target: middle}}", "target is only valid");
    rejects("version: 1\nbuttons: {dpi: {mode: button, target: middle}}", "unverified");
    rejects("version: 1\nbuttons: {middle: {mode: button, target: dpi}}", "not a verified native");
    rejects("version: 1\nbuttons: {middle: {mode: button, target: back}}", "unknown physical button");
    rejects("version: 1\nbuttons: {middle: {mode: button, target: front_side}}\nbindings: [{button: middle, trigger: click, action: back}]", "conflicts");
    rejects("version: 1\nbuttons: {middle: {mode: button, target: front_side}}\nbindings: [{button: rear_side, trigger: click, held: [{button: middle}], action: back}]", "conflicts");
    rejects("version: 1\nbuttons: {middle: {mode: passthrough}}\nbindings: [{button: middle, trigger: click, action: back}]", "conflicts");
    rejects("version: 1\nbuttons: {middle: {mode: passthrough}}\nbindings: [{button: rear_side, trigger: click, held: [{button: middle}], action: back}]", "conflicts");
    rejects("version: 1\nbindings: [{button: dpi, trigger: click, action: back}]", "unverified");
    rejects("version: 1\nbindings: [{button: left, trigger: click, action: back}]", "native passthrough");
    rejects("version: 1\nbindings: [{button: middle, trigger: scroll, action: back}]", "click, hold or drag");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, clicks: 4, action: back}]", "outside 1..3");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: shell}]", "unknown action");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: {type: back, command: 'touch /tmp/unsafe'}}]", "unknown field");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: {type: back, key: a}}]", "only valid");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: keyboard_shortcut}]", "requires");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: 'a; touch /tmp/unsafe'}}]", "printable character");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: \"\\0\"}}]", "printable character");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: \"\\u0085\"}}]", "printable character");
    rejects("version: 1\nbindings: [{button: middle, trigger: drag, action: back}]", "drag requires");
    rejects("version: 1\nbindings: [{button: middle, trigger: hold, action: mission_control_spaces}]", "only valid for drag");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, modifiers: [shift, shift], action: back}]", "duplicate modifier");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, modifiers: [caps_lock], action: back}]", "unknown modifier");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, held: [{button: middle}], action: back}]", "distinct");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, held: [{button: left}], action: back}]", "native passthrough");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, held: [{button: rear_side}, {button: rear_side}], action: back}]", "distinct");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, action: back}, {button: middle, trigger: click, action: forward}]", "ambiguous");
    rejects("version: 1\nbindings: [{button: middle, trigger: click, modifiers: [shift, command], action: back}, {button: middle, trigger: click, modifiers: [command, shift], action: forward}]", "ambiguous");
    rejects("version: 1\napplications: [{bundle_id: com.apple.Terminal}]", "at least one");
    rejects("version: 1\napplications: [{bundle_id: '*', smooth: false}]", "exact bundle");
    rejects("version: 1\napplications: [{bundle_id: com.apple.Terminal, smooth: false}, {bundle_id: com.apple.Terminal, smooth: true}]", "duplicate bundle");
    rejects("version: 1\napplications: [{bundle_id: com.apple.Terminal, reverse: true}]", "unknown field");
    rejects("version: &v 1", "anchors");
    rejects("version: *v", "alias");
    rejects("version: !!int 1", "explicit tags");
    rejects("version: !unsafe 1", "explicit tags");
    rejects("%TAG !x! tag:example.com,2026:\n---\nversion: 1", "tag directives");
    rejects("version: 1\n<<: {}", "merge keys");
    rejects("version: 1\n---\nversion: 1", "one YAML document");
    rejects("version: 1\nscroll: [", "line");
    rejects("version: 1\n? [complex, key]\n: value", "keys must be scalars");
    rejects(std::string(config_max_bytes + 1, '#'), "exceeds 131072 bytes");
    rejects("version: 1\nunknown: " + std::string(18, '[') + "0" + std::string(18, ']'), "nesting exceeds");
    std::string many_nodes = "version: 1\nunknown: [";
    for (unsigned i = 0; i < 8200; ++i) many_nodes += "0,";
    rejects(many_nodes + "]", "exceeds 8192 nodes");
    std::string many_rules = "version: 1\nbindings:\n";
    for (unsigned i = 0; i < 257; ++i) many_rules += "  - {button: middle, trigger: click, action: back}\n";
    rejects(many_rules, "maximum 256");
    std::string many_apps = "version: 1\napplications:\n";
    for (unsigned i = 0; i < 129; ++i) many_apps += "  - {bundle_id: com.test.app" + std::to_string(i) + ", smooth: true}\n";
    rejects(many_apps, "maximum 128");

    for (const std::string &key : {"a", "é", "return", "tab", "space", "delete", "escape", "left", "right", "up", "down", "home", "end", "page_up", "page_down", "forward_delete", "f1", "f20"}) {
        const Config config = parse_config("version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: '" + key + "'}}]");
        assert(config.bindings[0].action.key == key);
    }
    // Ordered held-button combinations are distinct; modifier list order is not.
    const Config ordered = parse_config("version: 1\nbindings:\n"
        "  - {button: front_side, trigger: click, held: [{button: middle}, {button: rear_side}], action: back}\n"
        "  - {button: front_side, trigger: click, held: [{button: rear_side}, {button: middle}], action: forward}\n");
    assert(ordered.bindings.size() == 2);
    std::puts("input config tests passed");
}
