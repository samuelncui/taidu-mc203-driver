// SPDX-License-Identifier: MIT
#include "../src/motion_continuity.hpp"

#include <cassert>
#include <cstdio>
#include <limits>

using mc203se::input::MotionContinuity;

static void exact_evidence_and_decision_boundaries() {
    MotionContinuity gate;
    assert(!gate.pending(100));
    gate.observe(99);
    gate.observe(100); // Raw callback may precede the owned CG down.
    assert(!gate.pending(100));
    gate.begin(100);
    assert(!gate.pending(99) && gate.pending(100));
    gate.confirm(99);
    gate.confirm(101); // Neither nearest timestamp covers the gap at 100.
    assert(gate.pending(100));
    gate.confirm(100);
    assert(!gate.pending(100));
    gate.observe(101); // Confirmation may precede raw observation.
    assert(!gate.pending(101));
    for (unsigned i = 0; i < 100; ++i) gate.observe(101);
    assert(!gate.pending(101)); // Late aliases cannot revive a confirmed gap.
    gate.observe(103);
    assert(!gate.pending(102) && gate.pending(103));
    gate.begin(104); // A second owned down does not reset the epoch.
    assert(gate.pending(103));
    gate.confirm(103);
    assert(!gate.pending(104));
    gate.observe(98); // Late evidence before this press is unrelated.
    assert(!gate.pending(104));
}

static void before_click_and_hold() {
    // These are gate decisions only, not platform callback ordering claims.
    for (uint64_t decision : {120, 350}) {
        MotionContinuity gate;
        gate.begin(100);
        gate.observe(110);
        assert(gate.pending(decision)); // Withhold either click or hold.
        gate.confirm(111);
        assert(gate.pending(decision)); // No coalescing/watermark inference.
        gate.confirm(110);
        assert(!gate.pending(decision));
        gate.observe(decision + 1);
        assert(!gate.pending(decision)); // Future evidence is outside decision.
        assert(gate.pending(decision + 1));
    }
}

static void overflow_is_conservative() {
    MotionContinuity gate;
    gate.begin(1);
    for (uint64_t stamp = 1; stamp <= 64; ++stamp) gate.observe(stamp);
    for (unsigned i = 0; i < 100; ++i) gate.observe(1);
    for (uint64_t stamp = 2; stamp <= 64; ++stamp) gate.confirm(stamp);
    assert(gate.pending(64));
    gate.confirm(65); // Evicts active, unconfirmed raw evidence at 1.
    gate.confirm(1); // A later confirmation cannot repair an unknown eviction.
    assert(gate.pending(65));
    gate.end();
    assert(!gate.pending(65));
    gate.begin(1);
    assert(!gate.pending(65));

    // Evicting confirmed or unrelated earlier raw records does not lose proof.
    gate.clear();
    gate.observe(1);
    gate.begin(2);
    for (uint64_t stamp = 2; stamp <= 64; ++stamp) {
        gate.observe(stamp);
        gate.confirm(stamp);
    }
    gate.confirm(65); // Unrelated raw timestamp 1.
    gate.observe(66); gate.confirm(66); // Confirmed timestamp 2.
    assert(!gate.pending(66));

    // Confirm-only entries can also be evicted without fabricating a gap.
    gate.clear();
    gate.begin(1);
    for (uint64_t stamp = 1; stamp <= 65; ++stamp) gate.confirm(stamp);
    assert(!gate.pending(65));
    gate.observe(1); // Its confirmation was evicted: conservatively unresolved.
    assert(gate.pending(65));
    gate.confirm(1);
    assert(!gate.pending(65));
}

static void lifecycle_and_invalid_timestamps() {
    MotionContinuity gate;
    gate.begin(0); gate.observe(0); gate.confirm(0);
    assert(!gate.pending(1));
    gate.observe(1);
    gate.end();
    gate.begin(1);
    assert(!gate.pending(1)); // Completed epochs cannot donate raw evidence.
    gate.confirm(2);
    gate.end();
    gate.begin(2); gate.observe(2);
    assert(gate.pending(2)); // Nor can they donate confirmation.
    gate.clear();
    assert(!gate.pending(2));
    gate.observe(2); gate.confirm(2); gate.begin(2);
    assert(!gate.pending(2));
    constexpr uint64_t last = std::numeric_limits<uint64_t>::max();
    gate.end(); gate.begin(last); gate.observe(last);
    assert(!gate.pending(last - 1) && gate.pending(last));
    gate.confirm(last);
    assert(!gate.pending(last));
}

int main() {
    exact_evidence_and_decision_boundaries();
    before_click_and_hold();
    overflow_is_conservative();
    lifecycle_and_invalid_timestamps();
    std::puts("motion continuity tests passed");
}
