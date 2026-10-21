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
    Phase phase = Phase::once;
    bool momentum = false;
    bool smooth = false;
    uint32_t consumed_modifiers = 0;
};

// Pure wheel transformation. Input units are receiver detents, time is monotonic
// seconds. This never observes or modifies another device's events.
class ScrollEngine {
public:
    explicit ScrollEngine(const Config &config = {});
    void configure(const Config &config);
    std::vector<ScrollOutput> scroll(int vertical, int horizontal, uint32_t modifiers,
                                     double time, std::string_view bundle = {});
    std::vector<ScrollOutput> tick(double time, uint32_t modifiers);
    std::vector<ScrollOutput> cancel();
    bool idle() const { return !active_; }
private:
    Config config_;
    ScrollConfig settings_;
    bool active_ = false, momentum_ = false, begun_ = false;
    ScrollKind kind_ = ScrollKind::wheel;
    uint32_t mode_ = 0;
    double last_time_ = 0, last_input_ = -1, remaining_time_ = 0;
    double pending_v_ = 0, pending_h_ = 0, velocity_v_ = 0, velocity_h_ = 0;
    unsigned one_pixel_frames_ = 0;
    ScrollConfig settings(std::string_view bundle) const;
    uint32_t mode(uint32_t modifiers) const;
    ScrollOutput output(double vertical, double horizontal, Phase phase) const;
};
}
