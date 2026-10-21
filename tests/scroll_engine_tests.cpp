// SPDX-License-Identifier: MIT
#include "../src/scroll_engine.hpp"
#include <cassert>
#include <cmath>
#include <iostream>
#include <limits>
using namespace mc203se::input;

static void rough() {
    Config config;
    ScrollEngine engine(config);
    auto out = engine.scroll(2, -1, 0, 1);
    assert(out.size() == 1 && out[0].phase == Phase::once);
    assert(out[0].vertical == 2 && out[0].horizontal == -1 && engine.idle());
    config.scroll.reverse = true; engine.configure(config);
    out = engine.scroll(2, -1, 0, 2);
    assert(out[0].vertical == -2 && out[0].horizontal == 1);
    out = engine.scroll(2, -1, shift, 3);
    assert(out[0].vertical == 0 && out[0].horizontal == -1);
    assert(engine.scroll(0, 0, 0, 3).empty());
    assert(engine.scroll(1, 0, 0, std::numeric_limits<double>::infinity()).empty());
}
static void pinch() {
    ScrollEngine engine;
    auto out = engine.scroll(1, 0, command | shift, 1);
    assert(out.size() == 2 && out[0].phase == Phase::begin);
    assert(out[1].kind == ScrollKind::pinch && out[1].vertical == .02);
    assert(engine.tick(1.01, command).empty());
    out = engine.tick(1.02, 0);
    assert(out.size() == 1 && out[0].phase == Phase::cancel && engine.idle());
    engine.scroll(1, 0, command, 2);
    out = engine.tick(2.2, command);
    assert(out[0].phase == Phase::end && engine.idle());
    assert(engine.cancel().empty());
}
static void smooth() {
    for (unsigned speed = 1; speed <= 7; ++speed) {
        Config config; config.scroll.smooth = true; config.scroll.speed = speed;
        ScrollEngine engine(config);
        auto out = engine.scroll(1, 0, 0, 0);
        assert(out.empty() && !engine.idle());
        double linear = 0;
        int begins = 0, ends = 0;
        bool saw_momentum = false;
        for (int i = 1; i <= 200 && !engine.idle(); ++i) {
            for (const auto &event : engine.tick(i * .01, 0)) {
                assert(std::isfinite(event.vertical));
                if (!event.momentum) linear += event.vertical;
                if (event.phase == Phase::begin) {
                    ++begins;
                    assert(event.vertical != 0 || event.horizontal != 0);
                }
                if (event.phase == Phase::end) ++ends;
                if (event.momentum) saw_momentum = true;
            }
        }
        assert(std::abs(linear - (speed + 1) * 10) < .00001);
        assert(engine.idle() && begins == ends && saw_momentum);
    }
    Config config; config.scroll.smooth = true;
    ScrollEngine engine(config);
    engine.scroll(1, 0, 0, 1);
    auto out = engine.tick(1.01, shift);
    assert(out.empty() && engine.idle()); // Queued input has emitted no begin.
    out = engine.scroll(1, 0, command, 2);
    assert(out.size() == 1 && out[0].phase == Phase::begin && out[0].vertical == 0);
    out = engine.tick(2.01, command);
    assert(out[0].kind == ScrollKind::pinch && out[0].vertical > 0 && out[0].vertical < .1);
    assert(engine.tick(3, command)[0].phase == Phase::cancel);
    engine.scroll(1, 0, 0, 4);
    out = engine.scroll(-1, 0, 0, 4.01);
    assert(out.empty()); // Replacing queued input needs no orphan cancellation.
    out = engine.tick(4.02, 0);
    assert(out[0].phase == Phase::begin && out[0].vertical < 0);
    out = engine.scroll(1, 0, 0, 4.03);
    assert(out.size() == 1 && out[0].phase == Phase::cancel);
    engine.cancel();
    engine.scroll(1, 0, 0, 5);
    engine.tick(5.1, 0);
    out = engine.tick(5.11, 0);
    assert(out.size() == 1 && out[0].momentum && out[0].phase == Phase::begin && out[0].vertical > 0);
    out = engine.scroll(1, 0, 0, 5.12);
    assert(out.size() == 1 && out[0].momentum && out[0].phase == Phase::cancel);
    engine.cancel();
    config.scroll.reverse = true; engine.configure(config);
    engine.scroll(1, 0, 0, 6);
    out = engine.scroll(1, 0, 0, 6.01);
    assert(out.empty()); // Same reversed direction keeps the same gesture.
    out = engine.tick(6.02, 0);
    assert(out[0].vertical < 0);
}
static void first_moving_frame_and_queued_cancellation() {
    Config config; config.scroll.smooth = true;
    ScrollEngine engine(config);
    assert(engine.scroll(1, 0, 0, 10).empty());
    assert(engine.cancel().empty() && engine.idle());
    assert(engine.cancel().empty());
    assert(engine.scroll(1, 0, shift, 11).empty());
    auto out = engine.tick(11.01, shift);
    assert(out.size() == 1 && out[0].phase == Phase::begin);
    assert(out[0].vertical == 0 && out[0].horizontal > 0);
    out = engine.cancel();
    assert(out.size() == 1 && out[0].phase == Phase::cancel && !out[0].momentum);
    assert(engine.cancel().empty());

    engine.scroll(1, 0, 0, 12);
    out = engine.tick(12.09, 0);
    assert(out.size() == 2 && out[0].phase == Phase::begin && out[0].vertical > 0);
    assert(out[1].phase == Phase::end && !out[1].momentum);
    assert(engine.cancel().empty()); // Momentum was queued but never began.

    engine.scroll(1, 0, 0, 13);
    out = engine.tick(13.2, 0);
    assert(out.size() == 2 && out[0].phase == Phase::begin && out[1].phase == Phase::end);
    out = engine.tick(13.201, 0); // Tail is already below the emission threshold.
    assert(out.empty() && engine.idle()); // No unmatched momentum end.

    engine.scroll(1, -1, shift, 14);
    assert(engine.idle()); // Converted axes cancel, so no zero-motion phase begins.
}
static void overrides() {
    Config config;
    config.applications.push_back({"example.target", true, false, false});
    ScrollEngine engine(config);
    auto out = engine.scroll(1, 0, shift | command, 0, "example.target");
    assert(out.empty());
    out = engine.tick(.01, command | shift);
    assert(out[0].phase == Phase::begin && out[0].smooth && out[0].kind == ScrollKind::wheel);
    assert(out[0].vertical > 0 && out[0].horizontal == 0 && out[0].consumed_modifiers == 0);
    out = engine.scroll(1, 0, command, .02, "other.bundle");
    assert(out.size() == 3 && out[0].phase == Phase::cancel);
    assert(out[1].kind == ScrollKind::pinch && !out[1].smooth);
    engine.cancel();
    out = engine.scroll(1, 0, shift, 1, "example.target.suffix");
    assert(out[0].horizontal == 1 && out[0].vertical == 0); // Exact bundle match.
}
int main() {
    rough(); pinch(); smooth(); first_moving_frame_and_queued_cancellation(); overrides();
    std::cout << "scroll engine tests passed (pure math; no macOS event injection)\n";
}
