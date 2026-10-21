// SPDX-License-Identifier: MIT
#include "button_engine.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace mc203se::input {
namespace {
constexpr uint32_t recognized_modifiers = shift | control | option | command | fn;
Button button_at(size_t index) { return static_cast<Button>(index + 1); }
}

// Independently implemented from the behavior of Mac Mouse Fix 2.2.5
// (Noah Nuebling, MIT): ButtonTriggerGenerator, ButtonTriggerHandler,
// ButtonLandscapeAssessor and ModifiedDrag. The fixed 0.25-second recognition
// window and >7 movement threshold deliberately match that reference.
ButtonEngine::ButtonEngine(const Config &config) : config_(config) {}

bool ButtonEngine::idle() const {
    if (physical_) return false;
    return std::none_of(states_.begin(), states_.end(), [](const State &state) {
        return state.clicks != 0;
    });
}

uint8_t ButtonEngine::native_buttons() const {
    uint8_t buttons = 0;
    for (size_t i = 0; i < states_.size(); ++i) {
        if (states_[i].down && states_[i].native) buttons |= uint8_t(1u << i);
    }
    return buttons;
}

void ButtonEngine::configure(const Config &config) {
    if (!idle()) throw std::logic_error("button configuration requires idle input");
    config_ = config;
}

bool ButtonEngine::exact_context(const Binding &rule, size_t button) const {
    if (rule.modifiers != modifiers_) return false;
    std::array<HeldButton, 4> held{};
    std::array<uint64_t, 4> orders{};
    size_t count = 0;
    for (size_t i = 0; i < states_.size(); ++i) {
        const auto &state = states_[i];
        if (i == button || !state.down || !state.clicks || state.native ||
            (state.fired && state.drag == missing)) continue;
        size_t at = count;
        while (at && orders[at - 1] > state.order) {
            held[at] = held[at - 1];
            orders[at] = orders[at - 1];
            --at;
        }
        held[at] = {button_at(i), state.clicks};
        orders[at] = state.order;
        ++count;
    }
    if (count != rule.held.size()) return false;
    return std::equal(rule.held.begin(), rule.held.end(), held.begin());
}

size_t ButtonEngine::binding(size_t button, Trigger trigger, unsigned clicks) const {
    size_t fallback = missing;
    for (size_t i = 0; i < config_.bindings.size(); ++i) {
        const auto &rule = config_.bindings[i];
        if (rule.button != button_at(button) || rule.trigger != trigger || rule.clicks != clicks) continue;
        if (exact_context(rule, button)) return i;
        if (fallback == missing && !rule.modifiers && rule.held.empty()) fallback = i;
    }
    return fallback;
}

size_t ButtonEngine::directional_binding(size_t group, Direction direction) const {
    const auto &context = config_.bindings[group];
    for (size_t i = 0; i < config_.bindings.size(); ++i) {
        const auto &rule = config_.bindings[i];
        if (rule.button == context.button && rule.trigger == Trigger::drag &&
            rule.clicks == context.clicks && rule.modifiers == context.modifiers &&
            rule.held == context.held && rule.direction == direction) return i;
    }
    return missing;
}

// A button can wait for its use as a modifier only when the already-held
// buttons form the beginning of a reachable ordered precondition.
bool ButtonEngine::modifier_candidate(size_t button, unsigned clicks, bool greater) const {
    std::array<HeldButton, 5> held{};
    std::array<uint64_t, 5> orders{};
    size_t count = 0;
    for (size_t i = 0; i < states_.size(); ++i) {
        if (i != button && (!states_[i].down || states_[i].native ||
            (states_[i].fired && states_[i].drag == missing))) continue;
        unsigned level = i == button ? clicks : states_[i].clicks;
        if (!level) continue;
        uint64_t order = states_[i].order;
        size_t at = count;
        while (at && orders[at - 1] > order) {
            held[at] = held[at - 1];
            orders[at] = orders[at - 1];
            --at;
        }
        held[at] = {button_at(i), level};
        orders[at] = order;
        ++count;
    }
    for (const auto &rule : config_.bindings) {
        if (rule.modifiers != modifiers_) continue;
        if (rule.held.size() < count) continue;
        bool found = false, matches = true;
        for (size_t i = 0; i < count; ++i) {
            if (held[i].button != rule.held[i].button) { matches = false; break; }
            if (held[i].button == button_at(button)) {
                found = true;
                if (greater ? rule.held[i].clicks <= clicks : rule.held[i].clicks != clicks) matches = false;
            } else if (held[i].clicks != rule.held[i].clicks) matches = false;
        }
        if (matches && found) return true;
    }
    return false;
}

bool ButtonEngine::greater_mapping(size_t button, unsigned clicks) const {
    for (unsigned level = clicks + 1; level <= 3; ++level) {
        for (auto trigger : {Trigger::click, Trigger::hold, Trigger::drag}) {
            if (binding(button, trigger, level) != missing) return true;
        }
    }
    return modifier_candidate(button, clicks, true);
}

bool ButtonEngine::claimed(size_t button) const {
    if (button < 2 || config_.buttons[button] != ButtonMode::remap) return false;
    for (unsigned clicks = 1; clicks <= 3; ++clicks) {
        for (auto trigger : {Trigger::click, Trigger::hold, Trigger::drag}) {
            if (binding(button, trigger, clicks) != missing) return true;
        }
        if (modifier_candidate(button, clicks, false)) return true;
    }
    return false;
}

bool ButtonEngine::down_competitor(size_t button) const {
    unsigned clicks = states_[button].clicks;
    return binding(button, Trigger::hold, clicks) != missing ||
           binding(button, Trigger::drag, clicks) != missing ||
           modifier_candidate(button, clicks, false);
}

void ButtonEngine::consume_modifiers(const Binding &rule) {
    for (const auto &held : rule.held) {
        auto &state = states_[unsigned(held.button) - 1];
        state.consumed = true;
        state.deadline = 0;
    }
}

void ButtonEngine::fire(size_t button, size_t rule, Phase phase, EngineResult &result,
                        double x, double y) {
    const auto &mapping = config_.bindings[rule];
    result.effects.push_back({mapping.action, phase, button_at(button), x, y});
    if (phase == Phase::once || phase == Phase::begin) {
        auto &state = states_[button];
        state.fired = true;
        state.deadline = 0;
        // Only the exact contextual override consumes mouse modifiers. A
        // fallback mapping may run while unrelated buttons remain held.
        if (exact_context(mapping, button)) consume_modifiers(mapping);
    }
}

void ButtonEngine::press(size_t button, EngineResult &result) {
    auto &state = states_[button];
    unsigned clicks = state.clicks + 1;
    state = {};
    state.down = true;
    state.order = ++order_;
    state.clicks = clicks;
    if (button < 2 || config_.buttons[button] != ButtonMode::remap) {
        state.native = true;
        return;
    }
    if (clicks > 3 || (binding(button, Trigger::click, clicks) == missing &&
                      binding(button, Trigger::hold, clicks) == missing &&
                      binding(button, Trigger::drag, clicks) == missing &&
                      !modifier_candidate(button, clicks, false) && !greater_mapping(button, clicks))) {
        state.clicks = 1;
    }
    state.native = !claimed(button);
    if (state.native) return;
    state.deadline = now_ + interval;
    if (!greater_mapping(button, state.clicks) && !down_competitor(button)) {
        size_t rule = binding(button, Trigger::click, state.clicks);
        if (rule != missing) fire(button, rule, Phase::once, result);
    }
}

void ButtonEngine::release(size_t button, EngineResult &result) {
    auto &state = states_[button];
    if (state.drag != missing) {
        if (state.consumed) {
            cancel_drag(button, result);
        } else if (state.direction == Direction::none) {
            fire(button, state.drag, Phase::end, result);
        } else {
            size_t rule = directional_binding(state.drag, state.direction);
            if (rule != missing) fire(button, rule, Phase::once, result);
        }
    }
    state.down = false;
    if (state.native || state.consumed || state.fired) { state = {}; return; }
    if (greater_mapping(button, state.clicks) && state.deadline > now_) return;
    size_t rule = binding(button, Trigger::click, state.clicks);
    if (rule != missing) fire(button, rule, Phase::once, result);
    state = {};
}

void ButtonEngine::advance(double now, EngineResult &result) {
    if (!std::isfinite(now) || now < now_) throw std::invalid_argument("button clock must be finite and monotonic");
    now_ = now;
    for (size_t i = 0; i < states_.size(); ++i) {
        auto &state = states_[i];
        if (!state.clicks || state.native || state.consumed || state.fired ||
            !state.deadline || now < state.deadline) continue;
        state.deadline = 0;
        size_t rule = state.down ? binding(i, Trigger::hold, state.clicks) : missing;
        if (rule != missing) {
            fire(i, rule, Phase::once, result);
        } else if (!state.down || greater_mapping(i, state.clicks)) {
            rule = binding(i, Trigger::click, state.clicks);
            if (rule != missing) fire(i, rule, Phase::once, result);
        }
        if (!state.down) state = {};
    }
}

void ButtonEngine::move(int x, int y, EngineResult &result) {
    if (!x && !y) return;
    // The newest eligible button owns movement, matching ordered modifiers.
    size_t owner = missing;
    for (size_t i = 0; i < states_.size(); ++i) {
        const auto &state = states_[i];
        if (!state.down || state.native || state.consumed || (state.fired && state.drag == missing)) continue;
        if (state.drag == missing && binding(i, Trigger::drag, state.clicks) == missing) continue;
        if (owner == missing || state.order > states_[owner].order) owner = i;
    }
    if (owner == missing) return;
    auto &state = states_[owner];
    if (state.drag != missing) {
        if (state.direction == Direction::none)
            fire(owner, state.drag, Phase::change, result, x, y);
    } else {
        state.x += x;
        state.y += y;
        if (std::max(std::abs(state.x), std::abs(state.y)) <= 7) return;
        for (size_t i = 0; i < states_.size(); ++i) {
            if (i == owner || states_[i].drag == missing) continue;
            cancel_drag(i, result);
        }
        state.drag = binding(owner, Trigger::drag, state.clicks);
        const auto &rule = config_.bindings[state.drag];
        if (rule.direction == Direction::none) {
            fire(owner, state.drag, Phase::begin, result, double(state.x), double(state.y));
        } else {
            state.direction = std::abs(state.x) >= std::abs(state.y)
                ? (state.x < 0 ? Direction::left : Direction::right)
                : (state.y < 0 ? Direction::up : Direction::down);
            state.fired = true;
            state.deadline = 0;
            if (exact_context(rule, owner)) consume_modifiers(rule);
        }
    }
}

void ButtonEngine::update_output() {
    output_ = 0;
    for (size_t i = 0; i < states_.size(); ++i) {
        if (!states_[i].down || !states_[i].native) continue;
        Button target = config_.buttons[i] == ButtonMode::button ? config_.targets[i] : button_at(i);
        // Resolve only the source once. OR keeps a shared target held until
        // every physical source for it has been released.
        output_ |= button_mask(target);
    }
}

void ButtonEngine::cancel_drag(size_t button, EngineResult &result) {
    auto &state = states_[button];
    if (state.direction == Direction::none) fire(button, state.drag, Phase::cancel, result);
    state.drag = missing;
    state.consumed = true;
}

void ButtonEngine::cancel_changed_drags(uint8_t buttons, EngineResult &result) {
    // An active gesture cannot silently move to another modifier context.
    for (size_t i = 0; i < states_.size(); ++i) {
        auto &state = states_[i];
        if (state.drag == missing) continue;
        const auto &rule = config_.bindings[state.drag];
        bool released_modifier = std::any_of(rule.held.begin(), rule.held.end(), [&](const HeldButton &held) {
            return !(buttons & button_mask(held.button));
        });
        if (state.consumed || released_modifier || binding(i, Trigger::drag, state.clicks) != state.drag)
            cancel_drag(i, result);
    }
}

EngineResult ButtonEngine::process(const Frame &frame, uint32_t modifiers, double now) {
    if (frame.buttons & ~uint8_t(0x1f)) throw std::invalid_argument("unsupported physical button bits");
    EngineResult result;
    modifiers_ = modifiers & recognized_modifiers; // Caps Lock and device flag bits are ignored.
    advance(now, result);
    ignored_ &= frame.buttons;
    uint8_t buttons = frame.buttons & ~ignored_;
    cancel_changed_drags(buttons, result);
    for (size_t i = 0; i < states_.size(); ++i) {
        if ((physical_ & (1u << i)) && !(buttons & (1u << i))) release(i, result);
    }
    for (size_t i = 0; i < states_.size(); ++i) {
        if (!(physical_ & (1u << i)) && (buttons & (1u << i))) press(i, result);
    }
    physical_ = buttons;
    cancel_changed_drags(buttons, result);
    move(frame.x, frame.y, result);
    update_output();
    // MMF 2.2.5's ModifiedDrag event tap returns a mouse-moved event with its
    // original location/deltas. Pointer locking is a later-version option.
    result.pointer = frame;
    result.pointer.buttons = output_;
    result.emit_pointer = true;
    return result;
}

EngineResult ButtonEngine::tick(double now) {
    EngineResult result;
    advance(now, result);
    cancel_changed_drags(physical_, result);
    return result;
}

EngineResult ButtonEngine::cancel(double now) {
    if (!std::isfinite(now) || now < now_) throw std::invalid_argument("button clock must be finite and monotonic");
    now_ = now;
    EngineResult result;
    for (size_t i = 0; i < states_.size(); ++i) {
        if (states_[i].drag != missing) cancel_drag(i, result);
    }
    result.emit_pointer = output_ != 0;
    result.pointer.buttons = 0;
    ignored_ |= physical_;
    physical_ = output_ = 0;
    states_ = {};
    return result;
}

EngineResult ButtonEngine::cancel_recognition(double now) {
    if (!std::isfinite(now) || now < now_) throw std::invalid_argument("button clock must be finite and monotonic");
    now_ = now; // Do not advance timers while cancelling unverified input.
    EngineResult result;
    for (size_t i = 0; i < states_.size(); ++i) {
        auto &state = states_[i];
        if (state.native) continue;
        if (state.drag != missing) cancel_drag(i, result);
        const auto bit = uint8_t(1u << i);
        ignored_ |= physical_ & bit;
        physical_ &= uint8_t(~bit);
        state = {};
    }
    result.pointer.buttons = output_;
    return result;
}

} // namespace mc203se::input
