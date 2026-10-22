// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <ApplicationServices/ApplicationServices.h>
#include <functional>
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
std::string application_under_pointer();

// User-session only. Input and tick run on one serial run loop. Smooth scrolling
// advances in the display callback under its own state lock; tick services
// link shutdown and delayed restoration. Modifier changes follow delivered
// wheel/flagsChanged events; display callbacks do not sample global key state.
// Construction/capability queries do not post events or request TCC.
class MacEffects {
public:
    // The session supplies its periodically refreshed atomic permission state;
    // input/display callbacks must not query TCC for every update. Standalone
    // callers may use the direct check, or provide their own thread-safe state.
    using PermissionSource = std::function<bool()>;
    explicit MacEffects(const Config &config, PermissionSource permissions = accessibility_allowed);
    ~MacEffects();
    MacEffects(const MacEffects &) = delete;
    MacEffects &operator=(const MacEffects &) = delete;
    void configure(const Config &config);
    std::vector<Capability> capabilities() const;
    std::string action_problem(const Action &action) const;
    bool execute(const Effect &effect);
    bool scroll_event(CGEventRef event, double time);
    bool modifiers_changed(uint32_t modifiers);
    bool tick(double time);
    void cancel();
    bool idle() const;
    const std::string &error() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
