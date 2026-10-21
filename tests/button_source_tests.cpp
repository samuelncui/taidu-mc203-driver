// SPDX-License-Identifier: MIT
#include "../src/button_source.hpp"

#include <cassert>
#include <cstdio>
#include <limits>

using mc203se::input::ButtonSource;

int main() {
    constexpr uintptr_t target = 101, foreign = 202;
    ButtonSource sources;

    // Every supported button and both directions retain their actual source.
    for (unsigned button = 0; button < 8; ++button) {
        sources.observe(100, target, button, true);
        sources.observe(100, foreign, button, false);
    }
    for (unsigned button = 0; button < 8; ++button) {
        assert(sources.take(100, button, true) == target);
        assert(sources.take(100, button, false) == foreign);
        assert(sources.take(100, button, true) == 0);
        assert(sources.take(100, button, false) == 0);
    }

    // No nearest-time fallback, button substitution, or down/up substitution.
    sources.observe(1000, target, 5, true);
    assert(sources.take(999, 5, true) == 0);
    assert(sources.take(1001, 5, true) == 0);
    assert(sources.take(1000, 4, true) == 0);
    assert(sources.take(1000, 5, false) == 0);
    assert(sources.take(1000, 5, true) == target);
    constexpr uint64_t last = std::numeric_limits<uint64_t>::max();
    sources.observe(last, foreign, 7, false);
    assert(sources.take(last - 1, 7, false) == 0);
    assert(sources.take(last, 7, false) == foreign);

    // Duplicate callbacks consume once, without creating false ambiguity.
    for (unsigned i = 0; i < 100; ++i) sources.observe(2000, target, 5, true);
    assert(sources.take(2000, 5, true) == target);
    assert(sources.take(2000, 5, true) == 0);

    // A collision remains ambiguous even after more callbacks from either side.
    sources.observe(3000, target, 5, true);
    sources.observe(3000, foreign, 5, true);
    sources.observe(3000, target, 5, true);
    sources.observe(3000, foreign, 5, true);
    assert(sources.take(3000, 5, true) == 0);
    assert(sources.take(3000, 5, true) == 0);
    sources.observe(3000, foreign, 5, true);
    assert(sources.take(3000, 5, true) == foreign);

    // Interleaved mice and out-of-order consumption do not affect other keys.
    sources.observe(4000, target, 5, true);
    sources.observe(4001, foreign, 5, true);
    sources.observe(4002, target, 5, false);
    sources.observe(4003, foreign, 5, false);
    assert(sources.take(4002, 5, false) == target);
    assert(sources.take(4000, 5, true) == target);
    assert(sources.take(4003, 5, false) == foreign);
    assert(sources.take(4001, 5, true) == foreign);

    // Invalid observations neither create records nor poison a valid key.
    sources.observe(0, target, 5, true);
    sources.observe(5000, 0, 5, true);
    sources.observe(5000, target, 8, true);
    sources.observe(5000, target, std::numeric_limits<unsigned>::max(), true);
    assert(sources.take(0, 5, true) == 0);
    assert(sources.take(5000, 5, true) == 0);
    assert(sources.take(5000, 8, true) == 0);
    sources.observe(5000, target, 5, true);
    sources.observe(5000, 0, 5, true);
    assert(sources.take(0, 5, true) == 0);
    assert(sources.take(5000, 8, true) == 0);
    assert(sources.take(5000, 5, true) == target);

    // At capacity, duplicates and collisions stay in their original slot.
    for (uint64_t timestamp = 1; timestamp <= 64; ++timestamp)
        sources.observe(timestamp, target, 5, true);
    sources.observe(1, target, 5, true);
    sources.observe(2, foreign, 5, true);
    sources.observe(65, foreign, 5, true);
    assert(sources.take(1, 5, true) == 0); // Oldest key alone was evicted.
    assert(sources.take(2, 5, true) == 0); // Collision was retained atomically.
    for (uint64_t timestamp = 3; timestamp <= 64; ++timestamp)
        assert(sources.take(timestamp, 5, true) == target);
    assert(sources.take(65, 5, true) == foreign);

    // Evicting an ambiguous key never exposes one of its original sources.
    sources.observe(1, target, 5, true);
    sources.observe(1, foreign, 5, true);
    for (uint64_t timestamp = 2; timestamp <= 65; ++timestamp)
        sources.observe(timestamp, target, 5, true);
    assert(sources.take(1, 5, true) == 0);
    for (uint64_t timestamp = 2; timestamp <= 65; ++timestamp)
        assert(sources.take(timestamp, 5, true) == target);

    // Lifecycle reset drops unique and ambiguous records and restores capacity.
    sources.observe(6000, target, 0, true);
    sources.observe(6001, target, 0, false);
    sources.observe(6001, foreign, 0, false);
    sources.clear();
    assert(sources.take(6000, 0, true) == 0);
    assert(sources.take(6001, 0, false) == 0);
    for (uint64_t timestamp = 1; timestamp <= 64; ++timestamp)
        sources.observe(timestamp, foreign, 7, false);
    for (uint64_t timestamp = 1; timestamp <= 64; ++timestamp)
        assert(sources.take(timestamp, 7, false) == foreign);

    std::puts("button source tests passed");
}
