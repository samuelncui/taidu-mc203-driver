// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"
#include <ApplicationServices/ApplicationServices.h>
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
// link shutdown, batched Dock movement and delayed restoration. Dock deltas are
// combined per input-loop tick; release flushes before completion. Recognition
// still processes every sample in the selected input stream. Modifier changes follow delivered
// wheel/flagsChanged events; display callbacks do not sample global key state.
// Construction/capability queries do not post events or request TCC.
// macOS enforces event-posting permission; only capabilities() queries access.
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
