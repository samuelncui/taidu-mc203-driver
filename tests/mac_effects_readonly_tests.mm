// SPDX-License-Identifier: MIT
#include "../src/mac_effects.hpp"
#import <Foundation/Foundation.h>
#include <cassert>
#include <iostream>

using namespace mc203se::input;

int main() {
    @autoreleasepool {
        MacEffects effects(Config{});
        for (const auto *name : {"return", "tab", "space", "delete", "escape",
                "left", "right", "up", "down", "home", "end", "page_up", "page_down",
                "forward_delete", "f1", "f12", "f20"}) {
            Action action{ActionType::keyboard_shortcut, name, command};
            assert(effects.action_problem(action).empty());
        }
        Action unavailable{ActionType::keyboard_shortcut, "not-a-key", 0};
        assert(!effects.action_problem(unavailable).empty());
        assert(effects.action_problem(Action{ActionType::back, {}, 0}).empty());
        assert(effects.idle());
        std::cout << "macOS action preflight tests passed (read only; no TCC prompt or input injection)\n";
    }
}
