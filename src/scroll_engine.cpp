// SPDX-License-Identifier: MIT
// Integer buffer, acceleration and friction follow MMF 2.2.5 (c434007);
// See .agents/mmf-provenance.md and compat/mac-mouse-fix/effects-MIT.txt.
#include "scroll_engine.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <stdexcept>

namespace mc203se::input {
namespace {
int checked_int(double value) {
    // MMF truncates each buffer operation to int. Preserve that arithmetic
    // while rejecting values for which the C++ conversion is undefined.
    const double truncated = std::trunc(value);
    if (!std::isfinite(truncated) || truncated < std::numeric_limits<int>::min() ||
        truncated > std::numeric_limits<int>::max())
        throw std::overflow_error("scroll value exceeds integer representation");
    return int(truncated);
}
}
ScrollEngine::ScrollEngine(const Config &config) { configure(config); }
void ScrollEngine::configure(const Config &config) {
    config_ = config;
    settings_ = config.scroll;
}
ScrollConfig ScrollEngine::settings(std::string_view bundle) const {
    auto result = config_.scroll;
    for (const auto &app : config_.applications) {
        if (app.bundle_id != bundle) continue;
        if (app.smooth) result.smooth = *app.smooth;
        if (app.horizontal_modifier) result.horizontal_modifier = *app.horizontal_modifier;
        if (app.zoom_modifier) result.zoom_modifier = *app.zoom_modifier;
        break;
    }
    return result;
}
uint32_t ScrollEngine::mode(uint32_t modifiers) const {
    if (settings_.zoom_modifier && (modifiers & command)) return command;
    if (settings_.horizontal_modifier && (modifiers & shift)) return shift;
    return 0;
}
void ScrollEngine::reset_animation() {
    active_ = momentum_ = false;
    pending_v_ = pending_h_ = 0;
    velocity_v_ = velocity_h_ = ms_left_ = 0;
    one_pixel_frames_ = 0;
}
void ScrollEngine::reset_history() {
    last_input_ = -1;
    tick_count_ = swipe_count_ = 0;
    direction_v_ = direction_h_ = 0;
}
void ScrollEngine::append(double v, double h, std::vector<ScrollOutput> &result) {
    if (mode_ == command) {
        if (!pinch_begun_) {
            result.push_back({ScrollKind::pinch, 0, 0, Phase::begin, settings_.smooth, command, settings_.reverse});
            pinch_begun_ = true;
        }
        result.push_back({ScrollKind::pinch, v / (settings_.smooth ? 800.0 : 50.0), 0,
                          Phase::change, settings_.smooth, command, settings_.reverse});
        return;
    }
    if (mode_ == shift) { h += v; v = 0; }
    result.push_back({ScrollKind::wheel, v, h, Phase::once, settings_.smooth, mode_, settings_.reverse});
}
std::vector<ScrollOutput> ScrollEngine::modifiers_changed(uint32_t modifiers) {
    const auto next_mode = mode(modifiers);
    std::vector<ScrollOutput> result;
    // ScrollModifiers.m:43-54: pressing Command discards existing scroll, but
    // releasing it ends pinch and lets the remaining animation scroll normally.
    if (next_mode == command && mode_ != command) reset_animation();
    if (next_mode != command && pinch_begun_) {
        result.push_back({ScrollKind::pinch, 0, 0, Phase::end, settings_.smooth, command, settings_.reverse});
        pinch_begun_ = false;
    }
    mode_ = next_mode;
    return result;
}
std::vector<ScrollOutput> ScrollEngine::cancel() {
    std::vector<ScrollOutput> result;
    if (pinch_begun_)
        result.push_back({ScrollKind::pinch, 0, 0, Phase::cancel, settings_.smooth, command, settings_.reverse});
    pinch_begun_ = false;
    reset_animation();
    reset_history();
    last_time_ = -1;
    mode_ = 0;
    return result;
}
std::vector<ScrollOutput> ScrollEngine::scroll(int vertical, int horizontal,
        uint32_t modifiers, double time, std::string_view bundle) {
    if ((!vertical && !horizontal) || !std::isfinite(time)) return {};
    const auto next = settings(bundle);
    if (next.smooth != settings_.smooth || next.horizontal_modifier != settings_.horizontal_modifier ||
        next.zoom_modifier != settings_.zoom_modifier) {
        reset_animation();
        reset_history();
    }
    settings_ = next;
    int v = vertical, h = horizontal;
    if (settings_.reverse) { v = checked_int(-double(v)); h = checked_int(-double(h)); }
    // Entering Command intentionally discards existing motion. Defer other
    // modifier transitions until arithmetic succeeds, so an overflow leaves
    // an open pinch available for the caller's cancellation.
    if (mode(modifiers) == command && mode_ != command) modifiers_changed(modifiers);
    // ScrollControl.m:204-208 and SmoothScroll.m:138-141 reset direction
    // history and buffered motion without ending an existing magnification.
    if ((v && direction_v_ && (v > 0) != (direction_v_ > 0)) ||
        (h && direction_h_ && (h > 0) != (direction_h_ > 0))) {
        reset_history();
        pending_v_ = pending_h_ = 0;
        velocity_v_ = velocity_h_ = 0;
    }
    if (v) direction_v_ = v > 0 ? 1 : -1;
    if (h) direction_h_ = h > 0 ? 1 : -1;
    // ScrollUtility.m:202-233. Counters start at zero, so a qualifying swipe
    // needs three input ticks. They outlive the display animation.
    const double interval = time - last_input_;
    if (last_input_ < 0 || interval > .13) {
        if (last_input_ >= 0 && interval <= .35 && tick_count_ >= 2) ++swipe_count_;
        else swipe_count_ = 0;
        tick_count_ = 0;
    } else {
        ++tick_count_;
    }
    last_input_ = last_time_ = time;
    if (!settings_.smooth) {
        auto result = modifiers_changed(modifiers);
        append(v, h, result);
        return result;
    }
    // SmoothScroll.m:160-164 ignores the line magnitude, which already
    // includes system acceleration. One incoming event adds one step.
    v = (v > 0) - (v < 0);
    h = (h > 0) - (h < 0);
    const double pixels = settings_.pixels_per_step;
    pending_v_ = checked_int(pending_v_ + v * pixels);
    pending_h_ = checked_int(pending_h_ + h * pixels);
    // Upstream loads acceleration as float and assigns each multiplication
    // back to its integer buffer, truncating toward zero each time.
    if (tick_count_) {
        pending_v_ = checked_int(pending_v_ * double(1.11f));
        pending_h_ = checked_int(pending_h_ * double(1.11f));
    }
    if (swipe_count_ >= 3) {
        const double power = std::pow(1.1, swipe_count_ - 3);
        pending_v_ = checked_int(pending_v_ * 1.1 * power);
        pending_h_ = checked_int(pending_h_ * 1.1 * power);
    }
    ms_left_ = 90;
    active_ = true;
    momentum_ = false;
    return modifiers_changed(modifiers);
}
std::vector<ScrollOutput> ScrollEngine::tick(double time, uint32_t modifiers, double frame_period_seconds) {
    if (!std::isfinite(time)) return {};
    if (time < last_time_) return cancel();
    if (mode(modifiers) == command && mode_ != command) return modifiers_changed(modifiers);
    if (!active_ || time == last_time_ || !std::isfinite(frame_period_seconds) || frame_period_seconds <= 0)
        return modifiers_changed(modifiers);
    last_time_ = time;
    const double frame_ms = frame_period_seconds * 1000;
    int v, h;
    bool ended = false;
    if (!momentum_) {
        // SmoothScroll.m:244-260 deliberately rounds before subtracting and
        // uses the final full display frame to seed momentum, even if it goes
        // beyond the remaining 90ms. Do not clamp that frame to the remainder.
        v = ms_left_ == 0 ? pending_v_ : checked_int(std::round(pending_v_ / ms_left_ * frame_ms));
        h = ms_left_ == 0 ? pending_h_ : checked_int(std::round(pending_h_ / ms_left_ * frame_ms));
        pending_v_ = checked_int(double(pending_v_) - v);
        pending_h_ = checked_int(double(pending_h_) - h);
        ms_left_ -= frame_ms;
        if (ms_left_ <= 0 || (!pending_v_ && !pending_h_)) {
            ms_left_ = 0;
            pending_v_ = pending_h_ = 0;
            momentum_ = true;
            velocity_v_ = v / frame_ms;
            velocity_h_ = h / frame_ms;
        }
    } else {
        v = checked_int(std::round(velocity_v_ * frame_ms));
        h = checked_int(std::round(velocity_h_ * frame_ms));
        // SmoothScroll.m:268-281, frictionDepth=1, friction=float(2.3).
        const auto slow = [frame_ms](double old) {
            const double next = old - old * (double(2.3f) / 100) * frame_ms;
            return (old < 0 && next > 0) || (old > 0 && next < 0) ? 0.0 : next;
        };
        velocity_v_ = slow(velocity_v_);
        velocity_h_ = slow(velocity_h_);
        const double distance = std::max(std::abs(double(v)), std::abs(double(h)));
        if (distance == 1) ++one_pixel_frames_;
        ended = !distance || (!velocity_v_ && !velocity_h_) || one_pixel_frames_ > 2;
    }
    // Upstream emits even the final one-pixel/zero frame, then resets only the
    // smooth state. A pinch stays open until Command is released.
    auto result = modifiers_changed(modifiers);
    append(v, h, result);
    if (ended) reset_animation();
    return result;
}
}
