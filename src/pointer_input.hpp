// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#import <ApplicationServices/ApplicationServices.h>
#include <functional>
#include <memory>
#include <string>
#include <string_view>

namespace mc203se::input {
// Complete receiver frames own button/gesture recognition. The CG tap only
// routes source-verified private markers, fallback holds and wheel events.
// The receiver carries consuming physical sources 3..5 as HID buttons 6..8.
class PointerInput {
public:
    enum class Family { buttons, movement, dragged, vertical_wheel, horizontal_wheel, count };
    enum class Observation { unobserved, observed, fault };
    using EffectSink = std::function<bool(const Effect &)>;
    using WheelSink = std::function<bool(CGEventRef, double)>;
    using ModifierSink = std::function<bool(uint32_t)>;
    using Clock = double (*)();
    PointerInput(EffectSink effects, WheelSink wheel, ModifierSink modifiers, Clock clock);
    ~PointerInput();
    PointerInput(const PointerInput &) = delete;
    PointerInput &operator=(const PointerInput &) = delete;
    // Readiness can install the tap for a proposed configuration without
    // changing the active recognizer. Configuration changes require idle().
    bool ready(const Config &candidate);
    void configure(const Config &config);
    // Only the session's UID-0 authenticated receiver connection supplies frames.
    void target_report(std::string_view payload);
    bool tick(double time);
    void stop();
    bool idle() const;
    const std::string &error() const;
    const std::string &diagnostic() const;
    // Observed input is evidence for that family, not a guarantee of future
    // delivery. Operational readiness does not certify every family.
    std::array<Observation, unsigned(Family::count)> observations() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
