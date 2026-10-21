// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#import <ApplicationServices/ApplicationServices.h>
#include <functional>
#include <memory>
#include <string>

namespace mc203se::input {
// Ordered, device-scoped CG input. The receiver preserves native HID buttons
// and carries consuming physical sources 3..5 as virtual buttons 6..8.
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
