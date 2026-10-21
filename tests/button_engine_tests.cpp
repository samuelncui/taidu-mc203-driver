// SPDX-License-Identifier: MIT
#include "../src/button_engine.hpp"
#include <array>
#include <cassert>
#include <chrono>
#include <string_view>
#include <iostream>
#include <stdexcept>
using namespace mc203se::input;

static Binding rule(Button button, Trigger trigger, unsigned clicks, ActionType action,
                    uint32_t mods = 0, std::vector<HeldButton> held = {}) {
    return {button, trigger, clicks, mods, std::move(held), {action, {}, 0}};
}
static Config mapped(std::vector<Binding> bindings) {
    Config c;
    c.buttons[2] = c.buttons[3] = c.buttons[4] = ButtonMode::remap;
    c.bindings = std::move(bindings);
    return c;
}
static void effect(const EngineResult &r, ActionType action, Phase phase = Phase::once) {
    if (r.effects.size() != 1) std::cerr << "expected one effect for " << int(action) << " phase " << int(phase) << ", got " << r.effects.size() << "\n";
    assert(r.effects.size() == 1);
    assert(r.effects[0].action.type == action);
    assert(r.effects[0].phase == phase);
}
static void native_paths() {
    ButtonEngine e(Config{});
    for (unsigned mask = 0; mask < 32; ++mask) {
        auto r = e.process({uint8_t(mask), 30000, -32000, -2, 3}, 0, mask * 1.0);
        assert(r.emit_pointer && r.pointer.buttons == mask);
        assert(r.pointer.x == 30000 && r.pointer.y == -32000);
        assert(r.pointer.wheel == -2 && r.pointer.pan == 3 && r.effects.empty());
    }
    auto held = e.process({31, 1, 2}, 0, 35);
    assert(held.pointer.buttons == 31 && held.effects.empty());
    auto cancelled = e.cancel(36);
    assert(cancelled.emit_pointer && cancelled.pointer.buttons == 0 && e.idle());
    assert(e.process({31}, 0, 37).pointer.buttons == 0); // Do not re-press cancelled holds.
    e.process({0}, 0, 38);
    assert(e.process({31}, 0, 39).pointer.buttons == 31);
    assert(e.process({0}, 0, 40).pointer.buttons == 0 && e.idle());

    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back)});
    c.buttons[2] = ButtonMode::passthrough;
    e.configure(c);
    assert(e.process({4, 42, -31}, 0, 41).pointer.buttons == 4);
    assert(e.tick(44).effects.empty());
    auto r = e.process({0, 5, 6}, 0, 45);
    assert(r.pointer.buttons == 0 && r.effects.empty() && e.idle());
}
static void immediate_and_fallback() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::middle, Trigger::click, 1, ActionType::forward, command)});
    ButtonEngine e(c);
    effect(e.process({4}, 0, 0), ActionType::back);
    assert(e.process({4, 70, -90}, 0, 0.1).effects.empty());
    assert(e.process({0}, 0, 0.2).effects.empty() && e.idle());
    effect(e.process({4}, command | 0x10000, 0.3), ActionType::forward);
    e.process({0}, command, 0.4);
    effect(e.process({4}, shift, 0.5), ActionType::back);
    e.process({0}, shift, 0.6);
    c.bindings.erase(c.bindings.begin());
    e.configure(c);
    auto r = e.process({4}, shift, 0.7);
    assert(r.pointer.buttons == 4 && r.effects.empty());
    r = e.process({4, 400, -500}, command, 1.0);
    assert(r.pointer.buttons == 4 && r.effects.empty()); // Never steal an already native hold.
    assert(e.process({0}, command, 1.1).effects.empty());
}
static void click_sequences() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::middle, Trigger::click, 2, ActionType::forward),
                     rule(Button::middle, Trigger::click, 3, ActionType::look_up)});
    ButtonEngine e(c);
    assert(e.process({4}, 0, 0).effects.empty());
    assert(e.process({0}, 0, .02).effects.empty());
    assert(e.tick(.249).effects.empty());
    effect(e.tick(.25), ActionType::back);
    assert(e.idle());
    assert(e.process({4}, 0, 1).effects.empty());
    e.process({0}, 0, 1.02);
    assert(e.process({4}, 0, 1.10).effects.empty());
    e.process({0}, 0, 1.12);
    effect(e.tick(1.35), ActionType::forward);
    e.process({4}, 0, 2);
    e.process({0}, 0, 2.01);
    e.process({4}, 0, 2.08);
    e.process({0}, 0, 2.09);
    effect(e.process({4}, 0, 2.16), ActionType::look_up);
    assert(e.tick(2.5).effects.empty());
    assert(e.process({0}, 0, 2.6).effects.empty() && e.idle());
    // A highest-level click with no down-state competitor runs on down.
    c.bindings.erase(c.bindings.begin() + 2);
    e.configure(c);
    e.process({4}, 0, 3);
    e.process({0}, 0, 3.01);
    effect(e.process({4}, 0, 3.08), ActionType::forward);
    e.process({0}, 0, 3.09);
    // Independent later sequences reset instead of overflowing levels.
    e.process({4}, 0, 4);
    e.process({0}, 0, 4.01);
    effect(e.tick(4.25), ActionType::back);
}
static void holds_and_arbitration() {
    for (unsigned level = 1; level <= 3; ++level) {
        auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                         rule(Button::middle, Trigger::hold, level, ActionType::show_desktop)});
        ButtonEngine e(c);
        for (unsigned n = 0; n < level; ++n) {
            assert(e.process({4}, 0, n * .05).effects.empty());
            if (n + 1 < level) assert(e.process({0}, 0, n * .05 + .01).effects.empty());
        }
        assert(e.tick((level - 1) * .05 + .249).effects.empty());
        effect(e.tick((level - 1) * .05 + .25), ActionType::show_desktop);
        assert(e.process({0}, 0, .5).effects.empty() && e.idle());
    }
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::middle, Trigger::hold, 1, ActionType::show_desktop),
                     rule(Button::middle, Trigger::drag, 1, ActionType::mission_control_spaces)});
    ButtonEngine e(c);
    e.process({4}, 0, 0);
    effect(e.process({0}, 0, .1), ActionType::back);
    e.process({4}, 0, 1);
    effect(e.tick(1.25), ActionType::show_desktop);
    assert(e.process({4, 100, 100}, 0, 1.3).effects.empty());
    assert(e.process({0}, 0, 1.4).effects.empty());
    e.process({4}, 0, 2);
    effect(e.process({4, 8, 0}, 0, 2.05), ActionType::mission_control_spaces, Phase::begin);
    assert(e.tick(2.5).effects.empty());
    effect(e.process({0}, 0, 2.6), ActionType::mission_control_spaces, Phase::end);
}
static void drags() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::middle, Trigger::drag, 1, ActionType::mission_control_spaces)});
    ButtonEngine e(c);
    e.process({4}, 0, 0);
    assert(e.process({4, 4, -3}, 0, .02).effects.empty());
    assert(e.process({4, 3, -4}, 0, .03).effects.empty());
    auto r = e.process({4, 1, 0}, 0, .04);
    effect(r, ActionType::mission_control_spaces, Phase::begin);
    assert(r.effects[0].x == 8 && r.effects[0].y == -7);
    r = e.process({4, 30000, -32000, 1, 2}, 0, .05);
    effect(r, ActionType::mission_control_spaces, Phase::change);
    assert(r.effects[0].x == 30000 && r.effects[0].y == -32000);
    assert(r.pointer.buttons == 0 && r.pointer.wheel == 1 && r.pointer.pan == 2);
    assert(r.pointer.x == 30000 && r.pointer.y == -32000); // 2.2.5 drag keeps pointer unlocked.
    effect(e.process({0}, 0, .06), ActionType::mission_control_spaces, Phase::end);
    assert(e.tick(.5).effects.empty() && e.idle());
    e.process({4}, 0, 1);
    e.process({4, -100, 0}, 0, 1.01);
    effect(e.cancel(1.02), ActionType::mission_control_spaces, Phase::cancel);
    assert(e.idle() && e.tick(2).effects.empty());
    e.process({0}, 0, 2.1);
    // Changing a contextual drag mapping cancels exactly once, never clicks.
    c.bindings.push_back(rule(Button::middle, Trigger::drag, 1, ActionType::mission_control_spaces, command));
    e.configure(c);
    e.process({4}, command, 3);
    e.process({4, 20, 0}, command, 3.01);
    effect(e.process({4, 20, 0}, 0, 3.02), ActionType::mission_control_spaces, Phase::cancel);
    assert(e.process({0}, 0, 3.03).effects.empty());
}
static void ordered_modifiers() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::rear_side, Trigger::click, 1, ActionType::forward),
                     rule(Button::front_side, Trigger::click, 1, ActionType::look_up, 0,
                          {{Button::middle, 1}, {Button::rear_side, 1}})});
    ButtonEngine e(c);
    assert(e.process({4}, 0, 0).effects.empty());
    assert(e.process({12}, 0, .02).effects.empty());
    effect(e.process({28}, 0, .04), ActionType::look_up);
    assert(e.process({12}, 0, .05).effects.empty());
    assert(e.process({4}, 0, .06).effects.empty());
    assert(e.process({0}, 0, .07).effects.empty() && e.idle());
    // Reversed order does not satisfy the chord.
    effect(e.process({8}, 0, 1), ActionType::forward);
    assert(e.process({12}, 0, 1.01).effects.empty());
    auto unmatched = e.process({28}, 0, 1.02);
    assert(unmatched.effects.empty() && (unmatched.pointer.buttons & 16));
    e.cancel(1.1);
    e.process({0}, 0, 1.2);
    // Two clicks on a held modifier remain distinguishable.
    c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                rule(Button::rear_side, Trigger::click, 1, ActionType::forward, 0, {{Button::middle, 2}})});
    e.configure(c);
    e.process({4}, 0, 2);
    e.process({0}, 0, 2.01);
    e.process({4}, 0, 2.08);
    effect(e.process({12}, 0, 2.09), ActionType::forward);
    assert(e.process({4}, 0, 2.10).effects.empty());
    assert(e.process({0}, 0, 2.11).effects.empty() && e.idle());
}
static void simultaneous_and_context_transitions() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::rear_side, Trigger::click, 1, ActionType::forward),
                     rule(Button::front_side, Trigger::click, 1, ActionType::look_up)});
    ButtonEngine e(c);
    auto r = e.process({31, 12000, -13000}, 0, 0);
    assert(r.effects.size() == 3 && r.pointer.buttons == 3);
    assert(r.pointer.x == 12000 && r.pointer.y == -13000);
    assert(e.process({0}, 0, .1).effects.empty() && e.idle());
    c.bindings.push_back(rule(Button::rear_side, Trigger::click, 1, ActionType::launchpad,
                              command, {{Button::middle, 1}}));
    e.configure(c);
    effect(e.process({4}, 0, 1), ActionType::back);
    // A completed direct action cannot later be reused as a mouse modifier.
    effect(e.process({12}, command, 1.01), ActionType::forward);
    e.process({0}, 0, 1.1);

    c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                rule(Button::rear_side, Trigger::drag, 1, ActionType::mission_control_spaces,
                     0, {{Button::middle, 1}})});
    e.configure(c);
    e.process({4}, 0, 2);
    e.process({12}, 0, 2.01);
    effect(e.process({12, 20, 0}, 0, 2.02), ActionType::mission_control_spaces, Phase::begin);
    // Releasing a required mouse modifier cancels within the same frame.
    effect(e.process({8}, 0, 2.03), ActionType::mission_control_spaces, Phase::cancel);
    assert(e.process({0}, 0, 2.04).effects.empty() && e.idle());
}
static void drag_owner_handoff() {
    auto c = mapped({rule(Button::middle, Trigger::drag, 1, ActionType::mission_control_spaces),
                     rule(Button::rear_side, Trigger::drag, 1, ActionType::mission_control_spaces)});
    ButtonEngine e(c);
    e.process({4}, 0, 0);
    effect(e.process({4, 20, 0}, 0, .01), ActionType::mission_control_spaces, Phase::begin);
    e.process({12}, 0, .02);
    auto r = e.process({12, 20, 0}, 0, .03);
    assert(r.effects.size() == 2);
    assert(r.effects[0].button == Button::middle && r.effects[0].phase == Phase::cancel);
    assert(r.effects[1].button == Button::rear_side && r.effects[1].phase == Phase::begin);
    effect(e.process({4}, 0, .04), ActionType::mission_control_spaces, Phase::end);
    assert(e.process({0}, 0, .05).effects.empty() && e.idle());
}
static void native_button_targets() {
    for (unsigned source = 0; source < 5; ++source) {
        for (unsigned target = 0; target < 5; ++target) {
            Config c;
            c.buttons[source] = ButtonMode::button;
            c.targets[source] = static_cast<Button>(target + 1);
            // Native mode wins even if a caller supplies an invalid conflicting
            // binding. Configuration validation rejects that combination.
            c.bindings.push_back(rule(static_cast<Button>(source + 1), Trigger::click,
                                      1, ActionType::back));
            ButtonEngine e(c);
            auto r = e.process({uint8_t(1u << source), 10, -20, 1, -2}, 0, 0);
            assert(r.emit_pointer && r.pointer.buttons == (1u << target) && r.effects.empty());
            assert(e.native_buttons() == (1u << source));
            assert(r.pointer.x == 10 && r.pointer.y == -20 && r.pointer.wheel == 1 && r.pointer.pan == -2);
            assert(e.tick(10).effects.empty());
            r = e.process({uint8_t(1u << source), 30000, -32000}, command | shift, 11);
            assert(r.pointer.buttons == (1u << target) && r.effects.empty());
            assert(r.pointer.x == 30000 && r.pointer.y == -32000);
            assert(e.process({0}, 0, 12).pointer.buttons == 0 && e.idle());
        }
    }
    Config c;
    c.buttons[2] = c.buttons[4] = ButtonMode::button;
    c.targets[2] = Button::front_side;
    c.targets[4] = Button::middle;
    ButtonEngine swap(c);
    for (unsigned mask = 0; mask < 32; ++mask) {
        uint8_t expected = uint8_t((mask & ~(4u | 16u)) | ((mask & 4u) << 2) | ((mask & 16u) >> 2));
        auto r = swap.process({uint8_t(mask), 100, -100}, option, mask);
        assert(r.pointer.buttons == expected && r.effects.empty());
        assert(swap.native_buttons() == mask);
    }
    auto cancelled = swap.cancel(32);
    assert(cancelled.emit_pointer && cancelled.pointer.buttons == 0 && swap.idle());
    assert(swap.native_buttons() == 0);
    assert(swap.process({31}, 0, 33).pointer.buttons == 0);
    swap.process({0}, 0, 34);
    assert(swap.process({4}, 0, 35).pointer.buttons == 16);
    assert(swap.process({0}, 0, 36).pointer.buttons == 0);

    c = Config{};
    c.buttons[3] = c.buttons[4] = ButtonMode::button;
    c.targets[3] = c.targets[4] = Button::middle;
    ButtonEngine collision(c);
    assert(collision.process({8}, 0, 0).pointer.buttons == 4);
    assert(collision.process({24}, 0, .01).pointer.buttons == 4);
    assert(collision.native_buttons() == 24);
    assert(collision.process({16}, 0, .02).pointer.buttons == 4);
    assert(collision.native_buttons() == 16);
    assert(collision.process({20}, command, .03).pointer.buttons == 4);
    assert(collision.process({4}, 0, .04).pointer.buttons == 4);
    assert(collision.process({0}, 0, .05).pointer.buttons == 0);
    assert(collision.idle() && collision.native_buttons() == 0);
}
static void mmf_unbound_modifier_semantics() {
    auto chord = rule(Button::rear_side, Trigger::click, 1, ActionType::forward,
                      0, {{Button::middle, 1}});
    ButtonEngine e(mapped({chord}));
    assert(e.process({4}, 0, 0).pointer.buttons == 0);
    assert(e.tick(1).effects.empty());
    assert(e.process({0}, 0, 1.1).effects.empty() && e.idle());
    // Users choose the standalone original click explicitly. It is generated
    // after recognition, and cannot reconstruct the withheld physical hold.
    auto c = mapped({chord, rule(Button::middle, Trigger::click, 1, ActionType::original_click)});
    e.configure(c);
    assert(e.process({4}, 0, 2).effects.empty());
    effect(e.process({0}, 0, 2.1), ActionType::original_click);
    e.process({4}, 0, 3);
    effect(e.process({12}, 0, 3.01), ActionType::forward);
    assert(e.process({4}, 0, 3.02).effects.empty());
    assert(e.process({0}, 0, 3.03).effects.empty() && e.idle());
    // A configured higher click level also follows MMF's no-action behavior
    // when a lower level has no mapping.
    e.configure(mapped({rule(Button::middle, Trigger::click, 2, ActionType::back)}));
    e.process({4}, 0, 4);
    e.process({0}, 0, 4.01);
    assert(e.tick(4.25).effects.empty() && e.idle());
}
static void supported_binding_matrix() {
    constexpr std::array discrete = {
        ActionType::mission_control, ActionType::application_windows, ActionType::show_desktop,
        ActionType::launchpad, ActionType::look_up, ActionType::smart_zoom, ActionType::back,
        ActionType::forward, ActionType::space_left, ActionType::space_right, ActionType::middle_click,
        ActionType::original_click, ActionType::keyboard_shortcut, ActionType::brightness_down,
        ActionType::brightness_up, ActionType::previous_track, ActionType::play_pause,
        ActionType::next_track, ActionType::mute, ActionType::volume_down, ActionType::volume_up};
    unsigned cases = 0;
    for (const auto button : {Button::middle, Button::rear_side, Button::front_side}) {
        const auto mask = button_mask(button);
        for (const auto type : discrete) {
            for (const auto trigger : {Trigger::click, Trigger::hold}) {
                for (unsigned level = 1; level <= 3; ++level) {
                    auto binding = rule(button, trigger, level, type);
                    if (type == ActionType::keyboard_shortcut)
                        binding.action = {type, "a", command | shift};
                    ButtonEngine engine(mapped({binding}));
                    // Lower click levels have no binding and must not leak a
                    // native click or an action while the sequence is pending.
                    for (unsigned click = 1; click < level; ++click) {
                        auto down = engine.process({mask}, 0, (click - 1) * .05);
                        assert(down.effects.empty() && down.pointer.buttons == 0);
                        auto up = engine.process({0}, 0, (click - 1) * .05 + .01);
                        assert(up.effects.empty() && up.pointer.buttons == 0);
                    }
                    const double time = (level - 1) * .05;
                    auto result = engine.process({mask}, 0, time);
                    assert(result.pointer.buttons == 0);
                    if (trigger == Trigger::hold) {
                        assert(result.effects.empty());
                        assert(engine.tick(time + .249).effects.empty());
                        result = engine.tick(time + .25);
                    }
                    effect(result, type);
                    assert(result.effects[0].button == button);
                    assert(result.effects[0].action == binding.action);
                    assert(engine.process({mask}, 0, time + .26).effects.empty());
                    assert(engine.process({0}, 0, time + .27).effects.empty());
                    assert(engine.tick(time + 1).effects.empty() && engine.idle());
                    ++cases;
                }
            }
        }
        for (unsigned level = 1; level <= 3; ++level) {
            ButtonEngine engine(mapped({rule(button, Trigger::drag, level, ActionType::mission_control_spaces)}));
            // Exercise both normal completion and cancellation for each owner
            // and click level, including the exact movement threshold.
            for (bool cancel : {false, true}) {
                const double start = cancel ? 2 : 0;
                for (unsigned click = 1; click <= level; ++click) {
                    assert(engine.process({mask}, 0, start + (click - 1) * .05).effects.empty());
                    if (click < level)
                        assert(engine.process({0}, 0, start + (click - 1) * .05 + .01).effects.empty());
                }
                const double time = start + (level - 1) * .05;
                assert(engine.process({mask, 7, -7}, 0, time + .01).effects.empty());
                auto result = engine.process({mask, 1, 0}, 0, time + .02);
                effect(result, ActionType::mission_control_spaces, Phase::begin);
                assert(result.effects[0].button == button && result.effects[0].x == 8 && result.effects[0].y == -7);
                result = engine.process({mask, -3, 4}, 0, time + .03);
                effect(result, ActionType::mission_control_spaces, Phase::change);
                assert(result.effects[0].button == button && result.effects[0].x == -3 && result.effects[0].y == 4);
                result = cancel ? engine.cancel(time + .04) : engine.process({0}, 0, time + .04);
                effect(result, ActionType::mission_control_spaces, cancel ? Phase::cancel : Phase::end);
                assert(result.effects[0].button == button);
                assert(engine.process({0}, 0, time + .05).effects.empty());
                assert(engine.tick(time + 1).effects.empty() && engine.idle());
            }
            ++cases;
        }
    }
    assert(cases == 387);
    std::cout << "supported binding matrix: " << cases << " combinations, 9 additional drag cancellation checks\n";
}
static void benchmark() {
    constexpr unsigned reports = 600000;
    uint64_t checksum = 0;
    auto run = [&](std::string_view name, const Config &config, auto frame) {
        ButtonEngine engine(config);
        auto begin = std::chrono::steady_clock::now();
        for (unsigned i = 0; i < reports; ++i) {
            auto r = engine.process(frame(i), (i & 64) ? command : 0, i * .001);
            checksum += r.pointer.buttons + uint64_t(r.pointer.x + 32000) + r.effects.size();
        }
        auto elapsed = std::chrono::steady_clock::now() - begin;
        double ns = std::chrono::duration<double, std::nano>(elapsed).count();
        std::cout << name << ": " << reports << " reports, " << ns / 1e6
                  << " ms total, " << ns / reports << " ns/report\n";
    };
    run("ordinary", Config{}, [](unsigned i) {
        return Frame{uint8_t((i / 32) & 3), int(i % 31) - 15, 2, i % 29 == 0 ? 1 : 0, 0};
    });
    auto pass = mapped({rule(Button::rear_side, Trigger::click, 1, ActionType::back),
                        rule(Button::front_side, Trigger::click, 1, ActionType::forward)});
    pass.buttons[2] = ButtonMode::passthrough;
    run("middle passthrough", pass, [](unsigned i) {
        return Frame{uint8_t((i / 32) & 1 ? 4 : 0), 30000, -32000, 0, 0};
    });
    auto drag = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                        rule(Button::middle, Trigger::drag, 1, ActionType::mission_control_spaces)});
    run("mixed drag", drag, [](unsigned i) {
        constexpr std::array<Frame, 6> sequence = {{{4}, {4, 4, -3}, {4, 8, 0},
                                                   {4, 30000, -32000}, {0}, {0, 5, 2, 1}}};
        return sequence[i % sequence.size()];
    });
    std::cout << "benchmark checksum: " << checksum << "\n";
}
static void config_and_validation() {
    auto c = mapped({rule(Button::middle, Trigger::click, 1, ActionType::back),
                     rule(Button::middle, Trigger::click, 2, ActionType::forward)});
    ButtonEngine e(c);
    e.process({4}, 0, 0);
    bool threw = false;
    try { e.configure(Config{}); } catch (const std::logic_error &) { threw = true; }
    assert(threw);
    e.process({0}, 0, .01);
    threw = false;
    try { e.configure(Config{}); } catch (const std::logic_error &) { threw = true; }
    assert(threw);
    e.cancel(.02);
    e.configure(Config{});
    assert(e.idle());
    threw = false;
    try { e.process({32}, 0, 1); } catch (const std::invalid_argument &) { threw = true; }
    assert(threw);
    threw = false;
    try { e.tick(-1); } catch (const std::invalid_argument &) { threw = true; }
    assert(threw);
}
int main(int argc, char **argv) {
    if (argc == 2 && std::string_view(argv[1]) == "--benchmark") { benchmark(); return 0; }
    native_paths(); immediate_and_fallback(); click_sequences(); holds_and_arbitration();
    drags(); ordered_modifiers(); simultaneous_and_context_transitions(); drag_owner_handoff(); config_and_validation();
    native_button_targets(); mmf_unbound_modifier_semantics();
    supported_binding_matrix();
    std::cout << "button engine tests passed\n";
}
