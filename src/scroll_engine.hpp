// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <string_view>
#include <vector>

namespace mc203se::input {
enum class ScrollKind { wheel, pinch };
struct ScrollOutput {
    ScrollKind kind = ScrollKind::wheel;
    double vertical = 0, horizontal = 0;
    // MMF 2.2.5 wheel events have no scroll/momentum phases. Only pinch uses
    // begin/change/end/cancel; every ordinary wheel output is Phase::once.
    Phase phase = Phase::once;
    bool smooth = false;
    uint32_t consumed_modifiers = 0;
    bool reversed = false;
};

// Pure wheel transformation. Inputs are line deltas of a system wheel event,
// after the system applies natural scrolling and acceleration. Smooth mode
// uses only their signs, as MMF does. Timestamps/frame periods are seconds.
// Horizontal input and its combination with Shift are project extensions.
// Unrepresentable integer buffer/output arithmetic throws std::overflow_error;
// the caller must cancel() to close any previously emitted pinch gesture.
class ScrollEngine {
public:
    explicit ScrollEngine(const Config &config = {});
    void configure(const Config &config);
    std::vector<ScrollOutput> scroll(int vertical, int horizontal, uint32_t modifiers,
                                     double time, std::string_view bundle = {});
    std::vector<ScrollOutput> modifiers_changed(uint32_t modifiers);
    // Advance exactly one display frame, not one arbitrary session-loop poll.
    std::vector<ScrollOutput> tick(double time, uint32_t modifiers, double frame_period_seconds);
    std::vector<ScrollOutput> cancel();
    // True when a wheel tick at this time continues the current tick sequence.
    bool continues(double time) const { return last_input_ >= 0 && time - last_input_ <= .13; }
    bool idle() const { return !active_ && !pinch_begun_; }
    bool animating() const { return active_; }
private:
    Config config_;
    ScrollConfig settings_;
    bool active_ = false, momentum_ = false, pinch_begun_ = false;
    uint32_t mode_ = 0;
    double last_time_ = -1, last_input_ = -1, ms_left_ = 0;
    int pending_v_ = 0, pending_h_ = 0;
    int direction_v_ = 0, direction_h_ = 0;
    double velocity_v_ = 0, velocity_h_ = 0; // Pixels per millisecond.
    unsigned tick_count_ = 0, swipe_count_ = 0, one_pixel_frames_ = 0;
    ScrollConfig settings(std::string_view bundle) const;
    uint32_t mode(uint32_t modifiers) const;
    void reset_animation();
    void reset_history();
    void append(double vertical, double horizontal, std::vector<ScrollOutput> &result);
};
}
