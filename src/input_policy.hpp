// SPDX-License-Identifier: MIT
#pragma once
#include "input_types.hpp"

namespace mc203se::input {
inline bool needs_scroll_output(const Config &config) {
    if (config.scroll.smooth || config.scroll.reverse || config.scroll.horizontal_modifier || config.scroll.zoom_modifier)
        return true;
    for (const auto &app : config.applications)
        if (app.smooth.value_or(false) || app.horizontal_modifier.value_or(false) || app.zoom_modifier.value_or(false))
            return true;
    return false;
}
inline bool needs_event_output(const Config &config) {
    return !config.bindings.empty() || needs_scroll_output(config);
}
} // namespace mc203se::input
