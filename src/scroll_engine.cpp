// SPDX-License-Identifier: MIT
// Smoothing constants and linear/friction behavior follow MMF 2.2.5; see
// compat/mac-mouse-fix/effects-provenance.md and effects-MIT.txt.
#include "scroll_engine.hpp"
#include <algorithm>
#include <cmath>

namespace mc203se::input {
ScrollEngine::ScrollEngine(const Config &config) { configure(config); }
void ScrollEngine::configure(const Config &config) { config_ = config; }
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
ScrollOutput ScrollEngine::output(double v, double h, Phase phase) const {
    return {kind_, v, h, phase, momentum_, settings_.smooth, mode_};
}
std::vector<ScrollOutput> ScrollEngine::cancel() {
    std::vector<ScrollOutput> result;
    if (active_ && begun_) result.push_back(output(0, 0, Phase::cancel));
    active_ = momentum_ = begun_ = false;
    pending_v_ = pending_h_ = velocity_v_ = velocity_h_ = remaining_time_ = 0;
    last_input_ = -1;
    one_pixel_frames_ = 0;
    return result;
}
std::vector<ScrollOutput> ScrollEngine::scroll(int vertical, int horizontal,
        uint32_t modifiers, double time, std::string_view bundle) {
    if ((!vertical && !horizontal) || !std::isfinite(time)) return {};
    std::vector<ScrollOutput> result;
    const auto next = settings(bundle);
    const auto old_mode = mode_;
    auto next_mode = next.zoom_modifier && (modifiers & command) ? uint32_t(command) :
        next.horizontal_modifier && (modifiers & shift) ? uint32_t(shift) : 0;
    double v = vertical, h = horizontal;
    if (next.reverse) { v = -v; h = -h; }
    if (next_mode == shift) { h += v; v = 0; }
    // Modifier/app changes and direction reversals must not redirect momentum.
    const bool reversed = (v * velocity_v_ < 0 || h * velocity_h_ < 0 ||
                           v * pending_v_ < 0 || h * pending_h_ < 0);
    if (active_ && (next_mode != old_mode || reversed || momentum_ ||
                   next.smooth != settings_.smooth)) result = cancel();
    settings_ = next;
    mode_ = next_mode;
    kind_ = mode_ == command ? ScrollKind::pinch : ScrollKind::wheel;
    if (!v && !h) return result;
    if (!settings_.smooth) {
        if (kind_ == ScrollKind::wheel) {
            result.push_back(output(v, h, Phase::once));
            return result;
        }
        if (!active_) {
            active_ = begun_ = true;
            result.push_back(output(0, 0, Phase::begin));
        }
        result.push_back(output(v / 50.0, 0, Phase::change));
        last_input_ = last_time_ = time;
        return result;
    }
    if (!active_) {
        active_ = true;
        last_time_ = time;
        // A wheel's first moving frame begins its phase. Pinch explicitly
        // starts with zero magnification, matching the native gesture protocol.
        if (kind_ == ScrollKind::pinch) {
            begun_ = true;
            result.push_back(output(0, 0, Phase::begin));
        }
    }
    const double pixels = 10.0 * (std::clamp(settings_.speed, 1u, 7u) + 1);
    pending_v_ += v * pixels;
    pending_h_ += h * pixels;
    // MMF's fixed internal acceleration applies only to consecutive detents.
    if (last_input_ >= 0 && time - last_input_ < .13) {
        pending_v_ *= 1.11;
        pending_h_ *= 1.11;
    }
    remaining_time_ = .09;
    last_input_ = time;
    return result;
}
std::vector<ScrollOutput> ScrollEngine::tick(double time, uint32_t modifiers) {
    if (!active_ || !std::isfinite(time)) return {};
    if (mode(modifiers) != mode_ || time < last_time_) return cancel();
    if (!settings_.smooth) {
        if (time - last_input_ < .15) return {};
        auto event = output(0, 0, Phase::end);
        cancel();
        return {event};
    }
    // Long pauses (sleep, stalled session loop) cancel instead of producing a burst.
    double dt = time - last_time_;
    last_time_ = time;
    if (dt > .25) return cancel();
    if (dt <= 0) return {};
    double v = 0, h = 0;
    std::vector<ScrollOutput> result;
    if (!momentum_) {
        // Treat sub-nanosecond residue as complete, preserving the final real
        // frame's exit velocity instead of emitting a near-zero extra frame.
        const double portion = dt + 1e-9 >= remaining_time_ ? 1.0 : dt / remaining_time_;
        v = pending_v_ * portion;
        h = pending_h_ * portion;
        pending_v_ -= v; pending_h_ -= h;
        remaining_time_ -= dt;
        velocity_v_ = v / dt; velocity_h_ = h / dt;
        result.push_back(output(kind_ == ScrollKind::pinch ? v / 800.0 : v,
                                kind_ == ScrollKind::pinch ? 0 : h,
                                begun_ ? Phase::change : Phase::begin));
        begun_ = true;
        if (remaining_time_ <= 0 || (!pending_v_ && !pending_h_)) {
            result.push_back(output(0, 0, Phase::end));
            momentum_ = true;
            begun_ = kind_ == ScrollKind::pinch;
            if (begun_) result.push_back(output(0, 0, Phase::begin));
        }
        return result;
    }
    v = velocity_v_ * dt; h = velocity_h_ * dt;
    // Exact exponential form of upstream's first-order friction (2.3% / ms).
    const double decay = std::exp(-23.0 * dt);
    velocity_v_ *= decay; velocity_h_ *= decay;
    const double distance = std::max(std::abs(v), std::abs(h));
    if (distance <= 1.0) ++one_pixel_frames_;
    if (distance < .5 || one_pixel_frames_ > 2) {
        if (begun_) result.push_back(output(0, 0, Phase::end));
        cancel();
        return result;
    }
    result.push_back(output(kind_ == ScrollKind::pinch ? v / 800.0 : v,
                            kind_ == ScrollKind::pinch ? 0 : h,
                            begun_ ? Phase::change : Phase::begin));
    begun_ = true;
    return result;
}
}
