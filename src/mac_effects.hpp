// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <memory>
#include <string>
#include <vector>

namespace mc203se::input {
struct Capability {
    ActionType action;
    bool available;
    std::string reason;
};
bool accessibility_allowed();
uint32_t current_modifiers();
std::string application_under_pointer();

// User-session only. Call from one serial loop, tick at ~120 Hz with monotonic
// seconds. Construction/capability queries do not post events or request TCC.
class MacEffects {
public:
    explicit MacEffects(const Config &config);
    ~MacEffects();
    MacEffects(const MacEffects &) = delete;
    MacEffects &operator=(const MacEffects &) = delete;
    void configure(const Config &config);
    std::vector<Capability> capabilities() const;
    std::string action_problem(const Action &action) const;
    bool execute(const Effect &effect);
    bool scroll(int vertical, int horizontal, uint32_t modifiers, double time);
    bool tick(double time);
    void cancel();
    bool idle() const;
    const std::string &error() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
