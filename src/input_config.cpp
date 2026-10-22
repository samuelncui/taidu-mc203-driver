// SPDX-License-Identifier: MIT
#include "input_config.hpp"

#include <yaml.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <locale>
#include <set>
#include <sstream>
#include <utility>

namespace mc203se::input {
namespace {

constexpr size_t max_depth = 16;
constexpr size_t max_nodes = 8192;

struct Node {
    enum Kind { scalar, sequence, mapping } kind = scalar;
    std::string value;
    std::vector<Node> children; // Mappings alternate scalar keys and values.
    size_t line = 1;
};

[[noreturn]] void fail(const Node &node, const std::string &path, const std::string &message) {
    throw ConfigError("line " + std::to_string(node.line) + " " + path + ": " + message);
}

class Parser {
public:
    explicit Parser(std::string_view text) {
        if (text.size() > config_max_bytes) throw ConfigError("$: configuration exceeds 131072 bytes");
        if (!yaml_parser_initialize(&parser_)) throw ConfigError("$: cannot allocate YAML parser");
        initialized_ = true;
        const auto *bytes = reinterpret_cast<const unsigned char *>(text.empty() ? "" : text.data());
        yaml_parser_set_input_string(&parser_, bytes, text.size());
    }
    ~Parser() {
        yaml_event_delete(&event_);
        if (initialized_) yaml_parser_delete(&parser_);
    }
    Node document() {
        next();
        expect(YAML_STREAM_START_EVENT);
        next();
        expect(YAML_DOCUMENT_START_EVENT);
        if (event_.data.document_start.tag_directives.start != event_.data.document_start.tag_directives.end)
            error("tag directives are not supported");
        next();
        Node root = node(0);
        expect(YAML_DOCUMENT_END_EVENT);
        next();
        expect(YAML_STREAM_END_EVENT);
        return root;
    }

private:
    yaml_parser_t parser_{};
    yaml_event_t event_{};
    bool initialized_ = false;
    size_t count_ = 0;

    [[noreturn]] void error(const std::string &message) {
        throw ConfigError("line " + std::to_string(event_.start_mark.line + 1) + " $: " + message);
    }
    void next() {
        yaml_event_delete(&event_);
        event_ = {};
        if (!yaml_parser_parse(&parser_, &event_))
            throw ConfigError("line " + std::to_string(parser_.problem_mark.line + 1) +
                              " $: " + (parser_.problem ? parser_.problem : "invalid YAML"));
    }
    void expect(yaml_event_type_t type) {
        if (event_.type != type) error("expected one YAML document");
    }
    Node node(size_t depth) {
        if (depth > max_depth) error("nesting exceeds 16 levels");
        if (++count_ > max_nodes) error("configuration exceeds 8192 nodes");
        Node result;
        result.line = event_.start_mark.line + 1;
        if (event_.type == YAML_ALIAS_EVENT) error("aliases are not supported");
        if (event_.type == YAML_SCALAR_EVENT) {
            if (event_.data.scalar.anchor || event_.data.scalar.tag) error("anchors and explicit tags are not supported");
            result.value.assign(reinterpret_cast<const char *>(event_.data.scalar.value), event_.data.scalar.length);
            next();
            return result;
        }
        const bool map = event_.type == YAML_MAPPING_START_EVENT;
        if (!map && event_.type != YAML_SEQUENCE_START_EVENT) error("expected a scalar, sequence or mapping");
        if (map ? (event_.data.mapping_start.anchor || event_.data.mapping_start.tag) :
                  (event_.data.sequence_start.anchor || event_.data.sequence_start.tag))
            error("anchors and explicit tags are not supported");
        result.kind = map ? Node::mapping : Node::sequence;
        const auto end = map ? YAML_MAPPING_END_EVENT : YAML_SEQUENCE_END_EVENT;
        next();
        std::set<std::string> keys;
        while (event_.type != end) {
            Node child = node(depth + 1);
            if (map && result.children.size() % 2 == 0) {
                if (child.kind != Node::scalar) fail(child, "$", "mapping keys must be scalars");
                if (child.value == "<<") fail(child, "$", "merge keys are not supported");
                if (!keys.insert(child.value).second) fail(child, "$", "duplicate key '" + child.value + "'");
            }
            result.children.push_back(std::move(child));
        }
        next();
        return result;
    }
};

void mapping(const Node &node, const std::string &path, std::initializer_list<std::string_view> allowed) {
    if (node.kind != Node::mapping) fail(node, path, "expected a mapping");
    for (size_t i = 0; i < node.children.size(); i += 2) {
        const Node &key = node.children[i];
        if (std::find(allowed.begin(), allowed.end(), key.value) == allowed.end())
            fail(key, path, "unknown field '" + key.value + "'");
    }
}

const Node *field(const Node &node, std::string_view name) {
    for (size_t i = 0; i < node.children.size(); i += 2)
        if (node.children[i].value == name) return &node.children[i + 1];
    return nullptr;
}

const Node &required(const Node &node, std::string_view name, const std::string &path) {
    if (const Node *value = field(node, name)) return *value;
    fail(node, path, "missing field '" + std::string(name) + "'");
}

const std::string &scalar(const Node &node, const std::string &path) {
    if (node.kind != Node::scalar) fail(node, path, "expected a scalar");
    return node.value;
}

void sequence(const Node &node, const std::string &path, size_t limit) {
    if (node.kind != Node::sequence) fail(node, path, "expected a sequence");
    if (node.children.size() > limit) fail(node, path, "too many entries (maximum " + std::to_string(limit) + ")");
}

bool boolean(const Node &node, const std::string &path) {
    const auto &value = scalar(node, path);
    if (value == "true") return true;
    if (value == "false") return false;
    fail(node, path, "expected true or false");
}

unsigned number(const Node &node, const std::string &path, unsigned min, unsigned max) {
    const auto &value = scalar(node, path);
    unsigned result = 0;
    if (value.empty()) fail(node, path, "expected a decimal integer");
    for (char c : value) {
        if (c < '0' || c > '9') fail(node, path, "expected a decimal integer");
        const unsigned digit = unsigned(c - '0');
        if (result > max / 10 || (result == max / 10 && digit > max % 10))
            fail(node, path, "integer outside " + std::to_string(min) + ".." + std::to_string(max));
        result = result * 10 + digit;
    }
    if (result < min || result > max) fail(node, path, "integer outside " + std::to_string(min) + ".." + std::to_string(max));
    return result;
}

double pointer_scale(const Node &node, const std::string &path) {
    const auto &value = scalar(node, path);
    double result = 0;
    std::istringstream input(value);
    input.imbue(std::locale::classic());
    input >> std::noskipws >> result;
    if (value.find_first_not_of("0123456789.eE+-") != std::string::npos || !input || !input.eof() ||
        !std::isfinite(result) || result <= 0 || result > 10)
        fail(node, path, "expected a finite decimal in 0 < pointer_scale <= 10");
    return result;
}

Button button(const Node &node, const std::string &path) {
    const auto &value = scalar(node, path);
    const std::array<std::string_view, 6> names = {"left", "right", "middle", "rear_side", "front_side", "dpi"};
    for (size_t i = 0; i < names.size(); ++i) if (names[i] == value) return Button(i + 1);
    fail(node, path, "unknown physical button '" + value + "'");
}

size_t index(Button value) { return size_t(value) - 1; }

void remappable(Button value, const Node &node, const std::string &path) {
    if (value == Button::dpi) fail(node, path, "DPI remapping is unverified; only hardware mode is supported");
    if (value == Button::left || value == Button::right)
        fail(node, path, "main left/right input must retain native passthrough");
}

uint32_t modifiers(const Node &node, const std::string &path) {
    sequence(node, path, 5);
    uint32_t result = 0;
    const std::array<std::pair<std::string_view, uint32_t>, 5> names = {{{"shift", shift}, {"control", control},
        {"option", option}, {"command", command}, {"fn", fn}}};
    for (const Node &item : node.children) {
        const auto &value = scalar(item, path);
        auto found = std::find_if(names.begin(), names.end(), [&](const auto &entry) { return entry.first == value; });
        if (found == names.end()) fail(item, path, "unknown modifier '" + value + "'");
        if (result & found->second) fail(item, path, "duplicate modifier '" + value + "'");
        result |= found->second;
    }
    return result;
}

constexpr std::array<std::pair<std::string_view, ActionType>, 22> actions = {{
    {"mission_control", ActionType::mission_control}, {"application_windows", ActionType::application_windows},
    {"show_desktop", ActionType::show_desktop}, {"launchpad", ActionType::launchpad}, {"look_up", ActionType::look_up},
    {"smart_zoom", ActionType::smart_zoom}, {"back", ActionType::back}, {"forward", ActionType::forward},
    {"space_left", ActionType::space_left}, {"space_right", ActionType::space_right},
    {"middle_click", ActionType::middle_click}, {"original_click", ActionType::original_click},
    {"keyboard_shortcut", ActionType::keyboard_shortcut}, {"brightness_down", ActionType::brightness_down},
    {"brightness_up", ActionType::brightness_up}, {"previous_track", ActionType::previous_track},
    {"play_pause", ActionType::play_pause}, {"next_track", ActionType::next_track}, {"mute", ActionType::mute},
    {"volume_down", ActionType::volume_down}, {"volume_up", ActionType::volume_up},
    {"mission_control_spaces", ActionType::mission_control_spaces}
}};

bool shortcut_key(const std::string &key) {
    // Named keys are layout independent; printable characters are resolved
    // against the current keyboard layout by the action executor.
    const std::array<std::string_view, 14> named = {"return", "tab", "space", "delete", "escape", "left", "right",
        "up", "down", "home", "end", "page_up", "page_down", "forward_delete"};
    if (std::find(named.begin(), named.end(), key) != named.end()) return true;
    if (key.size() >= 2 && key[0] == 'f') {
        unsigned n = 0;
        for (size_t i = 1; i < key.size(); ++i) {
            if (key[i] < '0' || key[i] > '9' || i > 2) return false;
            n = 10 * n + unsigned(key[i] - '0');
        }
        if (n >= 1 && n <= 20 && key[1] != '0') return true;
    }
    if (key.empty()) return false;
    const auto first = static_cast<unsigned char>(key[0]);
    if (first >= 0x21 && first <= 0x7e) return key.size() == 1;
    size_t bytes = first >= 0xc2 && first <= 0xdf ? 2 : first >= 0xe0 && first <= 0xef ? 3 :
                   first >= 0xf0 && first <= 0xf4 ? 4 : 0;
    // libyaml already validates UTF-8, including overlong forms and surrogates.
    if (!bytes || key.size() != bytes) return false;
    uint32_t codepoint = first & (bytes == 2 ? 0x1f : bytes == 3 ? 0x0f : 0x07);
    for (size_t i = 1; i < bytes; ++i) codepoint = (codepoint << 6) | (static_cast<unsigned char>(key[i]) & 0x3f);
    return codepoint >= 0xa0 && codepoint != 0x2028 && codepoint != 0x2029;
}

Action action(const Node &node, const std::string &path) {
    const Node *type = &node;
    if (node.kind == Node::mapping) {
        mapping(node, path, {"type", "key", "modifiers"});
        type = &required(node, "type", path);
    }
    const auto &name = scalar(*type, path + ".type");
    auto found = std::find_if(actions.begin(), actions.end(), [&](const auto &entry) { return entry.first == name; });
    if (found == actions.end()) fail(*type, path, "unknown action '" + name + "'");
    Action result;
    result.type = found->second;
    if (result.type == ActionType::keyboard_shortcut) {
        if (node.kind != Node::mapping) fail(node, path, "keyboard_shortcut requires type, key and optional modifiers");
        const Node &key = required(node, "key", path);
        result.key = scalar(key, path + ".key");
        if (!shortcut_key(result.key)) fail(key, path + ".key", "expected one printable character or a supported named key");
        if (const Node *mods = field(node, "modifiers")) result.modifiers = modifiers(*mods, path + ".modifiers");
    } else if (node.kind == Node::mapping && (field(node, "key") || field(node, "modifiers"))) {
        fail(node, path, "key/modifiers are only valid for keyboard_shortcut");
    }
    return result;
}

Binding binding(const Node &node, const std::string &path) {
    mapping(node, path, {"button", "trigger", "clicks", "modifiers", "held", "action", "direction"});
    Binding result;
    result.button = button(required(node, "button", path), path + ".button");
    remappable(result.button, node, path);
    const Node &trigger = required(node, "trigger", path);
    const auto &name = scalar(trigger, path + ".trigger");
    if (name == "click") result.trigger = Trigger::click;
    else if (name == "hold") result.trigger = Trigger::hold;
    else if (name == "drag") result.trigger = Trigger::drag;
    else fail(trigger, path + ".trigger", "expected click, hold or drag");
    if (const Node *direction = field(node, "direction")) {
        const auto &value = scalar(*direction, path + ".direction");
        const std::array<std::string_view, 4> names = {"up", "down", "left", "right"};
        const auto found = std::find(names.begin(), names.end(), value);
        if (found == names.end()) fail(*direction, path + ".direction", "expected up, down, left or right");
        if (result.trigger != Trigger::drag) fail(*direction, path + ".direction", "direction is only valid for drag");
        result.direction = Direction(1 + (found - names.begin()));
    }
    if (const Node *clicks = field(node, "clicks")) result.clicks = number(*clicks, path + ".clicks", 1, 3);
    if (const Node *mods = field(node, "modifiers")) result.modifiers = modifiers(*mods, path + ".modifiers");
    if (const Node *held = field(node, "held")) {
        sequence(*held, path + ".held", 2);
        for (size_t i = 0; i < held->children.size(); ++i) {
            const Node &item = held->children[i];
            const auto item_path = path + ".held[" + std::to_string(i) + "]";
            mapping(item, item_path, {"button", "clicks"});
            HeldButton value;
            value.button = button(required(item, "button", item_path), item_path + ".button");
            remappable(value.button, item, item_path);
            if (value.button == result.button || std::any_of(result.held.begin(), result.held.end(),
                [&](const auto &other) { return other.button == value.button; }))
                fail(item, item_path, "held buttons must be distinct from each other and the trigger");
            if (const Node *clicks = field(item, "clicks")) value.clicks = number(*clicks, item_path + ".clicks", 1, 3);
            result.held.push_back(value);
        }
    }
    result.action = action(required(node, "action", path), path + ".action");
    if (result.direction != Direction::none && result.action.type == ActionType::mission_control_spaces)
        fail(node, path + ".action", "directional drag requires a discrete action; remove direction for mission_control_spaces");
    if (result.direction == Direction::none &&
        ((result.trigger == Trigger::drag) != (result.action.type == ActionType::mission_control_spaces)))
        fail(node, path, "drag requires mission_control_spaces, which is only valid for drag");
    return result;
}

void scroll(const Node &node, ScrollConfig &result) {
    const std::string path = "$.scroll";
    mapping(node, path, {"smooth", "reverse", "pixels_per_step", "horizontal_modifier", "zoom_modifier"});
    if (const Node *v = field(node, "smooth")) result.smooth = boolean(*v, path + ".smooth");
    if (const Node *v = field(node, "reverse")) result.reverse = boolean(*v, path + ".reverse");
    if (const Node *v = field(node, "pixels_per_step")) result.pixels_per_step = number(*v, path + ".pixels_per_step", 20, 80);
    if (const Node *v = field(node, "horizontal_modifier")) result.horizontal_modifier = boolean(*v, path + ".horizontal_modifier");
    if (const Node *v = field(node, "zoom_modifier")) result.zoom_modifier = boolean(*v, path + ".zoom_modifier");
}

void gestures(const Node &node, GestureConfig &result) {
    const std::string path = "$.gestures";
    mapping(node, path, {"motion_source", "activation_counts", "full_swipe_counts", "activation_pixels", "pointer_scale"});
    if (const Node *v = field(node, "motion_source")) {
        const auto &name = scalar(*v, path + ".motion_source");
        if (name == "receiver") result.motion_source = GestureMotion::receiver;
        else if (name == "system_pointer") result.motion_source = GestureMotion::system_pointer;
        else fail(*v, path + ".motion_source", "expected receiver or system_pointer");
    }
    if (const Node *v = field(node, "activation_counts")) result.activation_counts = number(*v, path + ".activation_counts", 1, 10000);
    if (const Node *v = field(node, "full_swipe_counts")) result.full_swipe_counts = number(*v, path + ".full_swipe_counts", 50, 1000000);
    if (const Node *v = field(node, "activation_pixels")) result.activation_pixels = number(*v, path + ".activation_pixels", 1, 10000);
    if (const Node *v = field(node, "pointer_scale")) result.pointer_scale = pointer_scale(*v, path + ".pointer_scale");
    if (result.activation_counts >= result.full_swipe_counts)
        fail(node, path, "activation_counts must be less than full_swipe_counts");
}

} // namespace

Config default_config() {
    Config result;
    // Effective application defaults in MMF 2.2.5. Its inert "uuu" bundle-ID
    // placeholders are intentionally not turned into overrides for real apps.
    result.applications = {
        {"com.adobe.Photoshop", false, false, false},
        {"com.adobe.PhotoshopElements", false, false, false},
        {"com.adobe.Reader", false, false, false},
        {"com.apple.Preview", false, true, true}};
    for (auto [physical, effect] : {std::pair{Button::rear_side, ActionType::back},
                                   std::pair{Button::front_side, ActionType::forward}}) {
        Binding entry;
        entry.button = physical;
        entry.action.type = effect;
        result.bindings.push_back(std::move(entry));
    }
    return result;
}

Config parse_config(std::string_view yaml) {
    const Node root = Parser(yaml).document();
    mapping(root, "$", {"version", "buttons", "bindings", "gestures", "scroll", "applications"});
    Config result = default_config();
    result.version = number(required(root, "version", "$"), "$.version", 1, 1);
    std::array<bool, 6> explicit_mode{};
    if (const Node *buttons = field(root, "buttons")) {
        mapping(*buttons, "$.buttons", {"left", "right", "middle", "rear_side", "front_side", "dpi"});
        for (size_t i = 0; i < buttons->children.size(); i += 2) {
            const Node &key = buttons->children[i];
            const Node &value = buttons->children[i + 1];
            const auto physical = button(key, "$.buttons");
            const auto path = "$.buttons." + key.value;
            mapping(value, path, {"mode", "target"});
            const Node &mode = required(value, "mode", path);
            const auto &name = scalar(mode, path + ".mode");
            ButtonMode selected;
            if (name == "passthrough") selected = ButtonMode::passthrough;
            else if (name == "button") selected = ButtonMode::button;
            else if (name == "remap") selected = ButtonMode::remap;
            else if (name == "hardware") selected = ButtonMode::hardware;
            else fail(mode, path + ".mode", "expected passthrough, button, remap or hardware");
            if (physical == Button::dpi && selected != ButtonMode::hardware) remappable(physical, mode, path);
            if ((physical == Button::left || physical == Button::right) && selected != ButtonMode::passthrough && selected != ButtonMode::button)
                remappable(physical, mode, path);
            if (physical != Button::dpi && selected == ButtonMode::hardware)
                fail(mode, path, "hardware mode is only valid for DPI");
            if (selected == ButtonMode::button) {
                const Node &target_node = required(value, "target", path);
                const auto target = button(target_node, path + ".target");
                if (target == Button::dpi) fail(target_node, path + ".target", "DPI is not a verified native button output");
                result.targets[index(physical)] = target;
            } else if (field(value, "target")) fail(value, path, "target is only valid for button mode");
            explicit_mode[index(physical)] = true;
            result.buttons[index(physical)] = selected;
        }
    }
    if (const Node *bindings = field(root, "bindings")) {
        sequence(*bindings, "$.bindings", config_max_bindings);
        result.bindings.clear();
        for (size_t i = 0; i < bindings->children.size(); ++i) {
            const auto path = "$.bindings[" + std::to_string(i) + "]";
            Binding entry = binding(bindings->children[i], path);
            auto consume = [&](Button physical) {
                if (explicit_mode[index(physical)] && result.buttons[index(physical)] != ButtonMode::remap)
                    fail(bindings->children[i], path, "binding conflicts with explicit native mode (trigger or held button)");
                result.buttons[index(physical)] = ButtonMode::remap;
            };
            consume(entry.button);
            for (const auto &held : entry.held) consume(held.button);
            for (size_t j = 0; j < result.bindings.size(); ++j) {
                const Binding &other = result.bindings[j];
                if (entry.button != other.button || entry.trigger != other.trigger || entry.clicks != other.clicks ||
                    entry.modifiers != other.modifiers || entry.held != other.held) continue;
                const auto previous = "$.bindings[" + std::to_string(j) + "] (line " +
                    std::to_string(bindings->children[j].line) + ")";
                if (entry.trigger == Trigger::drag && entry.direction != other.direction) {
                    if (entry.direction == Direction::none || other.direction == Direction::none)
                        fail(bindings->children[i], path, "continuous drag conflicts with directional drag in " + previous +
                            "; choose continuous mission_control_spaces or directional actions for these preconditions");
                    continue;
                }
                fail(bindings->children[i], path, "ambiguous duplicate binding preconditions with " + previous +
                    "; remove the duplicate or use distinct preconditions or drag directions");
            }
            result.bindings.push_back(std::move(entry));
        }
    } else {
        // An explicit native mode replaces its built-in side-button action.
        std::erase_if(result.bindings, [&](const Binding &entry) {
            return result.buttons[index(entry.button)] != ButtonMode::remap;
        });
    }
    if (const Node *v = field(root, "gestures")) gestures(*v, result.gestures);
    if (const Node *v = field(root, "scroll")) scroll(*v, result.scroll);
    if (const Node *apps = field(root, "applications")) {
        result.applications.clear();
        sequence(*apps, "$.applications", config_max_applications);
        std::set<std::string> bundles;
        for (size_t i = 0; i < apps->children.size(); ++i) {
            const Node &item = apps->children[i];
            const auto path = "$.applications[" + std::to_string(i) + "]";
            mapping(item, path, {"bundle_id", "smooth", "horizontal_modifier", "zoom_modifier"});
            AppOverride app;
            const Node &bundle = required(item, "bundle_id", path);
            app.bundle_id = scalar(bundle, path + ".bundle_id");
            if (app.bundle_id.empty() || app.bundle_id.size() > 255 ||
                !std::all_of(app.bundle_id.begin(), app.bundle_id.end(), [](unsigned char c) {
                    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                        (c >= '0' && c <= '9') || c == '.' || c == '-';
                })) fail(bundle, path + ".bundle_id", "expected an exact bundle identifier (letters, digits, dot and hyphen)");
            if (!bundles.insert(app.bundle_id).second) fail(bundle, path, "duplicate bundle identifier");
            if (const Node *v = field(item, "smooth")) app.smooth = boolean(*v, path + ".smooth");
            if (const Node *v = field(item, "horizontal_modifier")) app.horizontal_modifier = boolean(*v, path + ".horizontal_modifier");
            if (const Node *v = field(item, "zoom_modifier")) app.zoom_modifier = boolean(*v, path + ".zoom_modifier");
            if (!app.smooth && !app.horizontal_modifier && !app.zoom_modifier) fail(item, path, "override must set at least one option");
            result.applications.push_back(std::move(app));
        }
    }
    return result;
}

} // namespace mc203se::input
