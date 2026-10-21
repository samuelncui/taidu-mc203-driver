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
    gate.end(65);
    assert(!gate.pending(65));
    gate.begin(66);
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
    gate.end(1);
    gate.begin(2);
    assert(!gate.pending(1)); // Completed epochs cannot donate raw evidence.
    gate.confirm(2);
    gate.end(2);
    gate.begin(3); gate.observe(3);
    assert(gate.pending(3)); // Completed confirmation cannot cover later input.
    gate.clear();
    assert(!gate.pending(2));
    gate.observe(2); gate.confirm(2); gate.begin(2);
    assert(!gate.pending(2));
    constexpr uint64_t last = std::numeric_limits<uint64_t>::max();
    gate.end(2); gate.begin(last); gate.observe(last);
    assert(!gate.pending(last - 1) && gate.pending(last));
    gate.confirm(last);
    assert(!gate.pending(last));
}

static void release_preserves_future_evidence() {
    MotionContinuity gate;
    gate.begin(100);
    gate.observe(140);
    gate.observe(150);
    gate.observe(210); // Next press HID arrived before this press CG up.
    gate.confirm(220); // Preserve future confirmation too.
    gate.end(150);
    assert(!gate.pending(250));
    gate.begin(200);
    assert(!gate.pending(209) && gate.pending(210));
    gate.confirm(210);
    gate.observe(220);
    assert(!gate.pending(220));
    // Late aliases from a retired press must not create new evidence or loss.
    for (uint64_t stamp = 1; stamp <= 150; ++stamp) gate.observe(stamp);
    assert(!gate.pending(220));
    gate.end(220);
    gate.begin(221);
    assert(!gate.pending(250));

    // The precise inclusive cutoff does not turn end into a lifecycle reset.
    gate.clear();
    gate.observe(149); gate.observe(150); gate.observe(151);
    gate.end(150);
    gate.begin(150);
    assert(!gate.pending(150) && gate.pending(151));
    gate.confirm(151);
    assert(!gate.pending(151));
}

static void overflow_survives_release_and_inactive_epochs() {
    for (bool active : {false, true}) {
        MotionContinuity gate;
        if (active) gate.begin(100);
        gate.observe(250); // Future, unresolved evidence will be evicted.
        for (uint64_t stamp = 300; stamp < 364; ++stamp) gate.confirm(stamp);
        if (!active) gate.begin(100);
        assert(!gate.pending(150)); // Future loss cannot reject an earlier click.
        gate.end(150);
        gate.begin(200);
        assert(!gate.pending(249) && gate.pending(250));
        gate.confirm(250); // Eviction loss cannot be reconstructed reliably.
        assert(gate.pending(250));
        gate.end(250);
        gate.begin(251);
        assert(!gate.pending(364)); // Retired loss does not poison later presses.
    }

    MotionContinuity gate;
    gate.begin(100);
    gate.observe(120);
    gate.observe(250);
    for (uint64_t stamp = 300; stamp < 364; ++stamp) gate.confirm(stamp);
    assert(!gate.pending(119) && gate.pending(120));
    gate.end(150); // Retire the past portion, keep future loss conservatively.
    gate.begin(200);
    assert(gate.pending(250));
    gate.end(250);
    gate.begin(251);
    assert(!gate.pending(364));

    // Pre-press overflow from earlier timestamps cannot poison this press.
    gate.clear();
    for (uint64_t stamp = 1; stamp <= 65; ++stamp) gate.observe(stamp);
    gate.end(65);
    gate.begin(100);
    for (uint64_t stamp = 1; stamp <= 65; ++stamp) gate.observe(stamp);
    assert(!gate.pending(150));
}

static void release_timestamp_extremes() {
    constexpr uint64_t last = std::numeric_limits<uint64_t>::max();
    MotionContinuity gate;
    gate.observe(1);
    gate.confirm(last);
    gate.end(0);
    gate.begin(1);
    assert(gate.pending(1)); // Zero release cannot retire positive evidence.
    gate.confirm(1); gate.observe(last);
    assert(!gate.pending(last)); // Future MAX confirmation survived end(0).
    gate.end(last);
    gate.begin(last);
    gate.observe(last);
    assert(!gate.pending(last)); // Retired boundary ignores late aliases.
    gate.clear();
    gate.observe(last);
    gate.begin(last);
    assert(gate.pending(last)); // True lifecycle reset accepts a fresh stream.

    // Trimming a loss that reaches MAX must not overflow the boundary.
    gate.clear();
    gate.observe(last - 1); gate.observe(last);
    for (uint64_t stamp = 1; stamp <= 64; ++stamp) gate.confirm(stamp);
    gate.end(last - 1);
    gate.begin(last);
    assert(gate.pending(last));
    gate.end(last);
    gate.begin(last);
    assert(!gate.pending(last));
}

int main() {
    exact_evidence_and_decision_boundaries();
    before_click_and_hold();
    overflow_is_conservative();
    lifecycle_and_invalid_timestamps();
    release_preserves_future_evidence();
    overflow_survives_release_and_inactive_epochs();
    release_timestamp_extremes();
    std::puts("motion continuity tests passed");
}
