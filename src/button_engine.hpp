// SPDX-License-Identifier: MIT
#pragma once

#include "input_types.hpp"
#include <array>
#include <cstddef>
#include <cstdint>

namespace mc203se::input {

// A clock-free recognizer: callers supply monotonic seconds and normalized
// Modifier bits. No USB, event posting, application queries or file access.
// As in MMF 2.2.5, a button used only as a potential mouse modifier is
// withheld and produces no standalone action without an explicit click binding
// (such as original_click). This cannot preserve a native hold; use passthrough
// or button mode when the actual physical lifecycle must be retained.
class ButtonEngine {
public:
    explicit ButtonEngine(const Config &config);
    EngineResult process(const Frame &frame, uint32_t modifiers, double now);
    EngineResult tick(double now);
    EngineResult cancel(double now);
    // Discard recognition without releasing native/fallback holds. Cancelled
    // recognition stays ignored until its physical sources are released.
    EngineResult cancel_recognition(double now);
    bool idle() const;
    uint8_t native_buttons() const; // Physical source bits, before native targets.
    void configure(const Config &config); // Requires idle(); otherwise throws.

private:
    static constexpr double interval = 0.25;
    static constexpr size_t missing = size_t(-1);
    struct State {
        bool down = false;
        bool native = false;
        bool consumed = false;
        bool fired = false;
        unsigned clicks = 0;
        uint64_t order = 0;
        double deadline = 0;
        int64_t x = 0, y = 0;
        size_t drag = missing; // First binding in the resolved drag context group.
        Direction direction = Direction::none; // Locked at recognition; none is continuous.
    };
    Config config_;
    std::array<State, 5> states_{};
    uint8_t physical_ = 0, ignored_ = 0, output_ = 0;
    uint32_t modifiers_ = 0;
    uint64_t order_ = 0;
    double now_ = 0;

    void advance(double now, EngineResult &result);
    size_t binding(size_t button, Trigger trigger, unsigned clicks) const;
    size_t directional_binding(size_t group, Direction direction) const;
    bool exact_context(const Binding &rule, size_t button) const;
    bool modifier_candidate(size_t button, unsigned clicks, bool greater) const;
    bool greater_mapping(size_t button, unsigned clicks) const;
    bool claimed(size_t button) const;
    bool down_competitor(size_t button) const;
    void fire(size_t button, size_t rule, Phase phase, EngineResult &result,
              double x = 0, double y = 0);
    void consume_modifiers(const Binding &rule);
    void press(size_t button, EngineResult &result);
    void release(size_t button, EngineResult &result);
    void move(int x, int y, EngineResult &result);
    void update_output();
    void cancel_drag(size_t button, EngineResult &result);
    void cancel_changed_drags(uint8_t buttons, EngineResult &result);
};

} // namespace mc203se::input
