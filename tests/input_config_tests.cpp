// SPDX-License-Identifier: MIT
#include "../src/input_config.hpp"

#include <cassert>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <set>
#include <string>

using namespace mc203se::input;

static std::string read(const char *path) {
    std::ifstream file(path);
    assert(file.good());
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

static void rejects(const std::string &yaml, const char *part) {
    try {
        (void)parse_config(yaml);
        std::fprintf(stderr, "unexpectedly accepted config: %.200s\n", yaml.c_str());
        assert(false);
    } catch (const ConfigError &error) {
        if (std::string(error.what()).find(part) == std::string::npos) {
            std::fprintf(stderr, "expected error containing '%s', got '%s'\n", part, error.what());
            assert(false);
        }
    }
}

int main() {
    const Config defaults = default_config();
    const Config loaded = parse_config(read("config/default.yaml"));
    assert(loaded.version == 1 && loaded.buttons == defaults.buttons);
    assert(loaded.bindings.size() == 2);
    assert(loaded.bindings[0].button == Button::rear_side && loaded.bindings[0].action.type == ActionType::back);
    assert(loaded.bindings[1].button == Button::front_side && loaded.bindings[1].action.type == ActionType::forward);
    assert(loaded.scroll.pixels_per_step == 40 && loaded.scroll.smooth && loaded.scroll.reverse);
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
