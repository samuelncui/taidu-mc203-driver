// SPDX-License-Identifier: MIT
#include "../src/pointer_source.hpp"

#include <cassert>
#include <cstdio>
#include <limits>

using mc203se::input::PointerSource;
using Key = PointerSource::Key;
using Axis = PointerSource::Axis;
using State = PointerSource::State;

namespace {
constexpr uint64_t target = 101, foreign = 202, another = 303;
void expect_match(PointerSource::Match match, State state, uint64_t source = 0,
                  bool target_seen = false) {
    assert(match.state == state && match.source == source && match.target_seen == target_seen);
}
void expect(PointerSource &sources, Key key, State state, uint64_t source = 0,
            bool target_seen = false) {
    expect_match(sources.take(key), state, source, target_seen);
}

void exact_keys_and_types() {
    PointerSource sources;
    expect(sources, Key::motion(1), State::missing);
    // One timestamp does not conflate button, movement, direction or wheel axis.
    const std::array keys = {Key::button(100, 5, true), Key::button(100, 5, false),
        Key::button(100, 6, true), Key::motion(100), Key::wheel(100, Axis::vertical),
        Key::wheel(100, Axis::horizontal)};
    for (std::size_t i = 0; i < keys.size(); ++i)
        sources.observe(keys[i], i % 2 ? foreign : target, target);
    expect(sources, Key::motion(99), State::missing);
    expect(sources, Key::motion(101), State::missing);
    expect(sources, Key::button(100, 4, true), State::missing);
    expect(sources, Key::button(100, 6, false), State::missing);
    for (std::size_t i = keys.size(); i-- > 0;)
        expect(sources, keys[i], State::unique, i % 2 ? foreign : target, i % 2 == 0);
    for (std::size_t i = 0; i < keys.size(); ++i)
        expect(sources, keys[i], State::consumed, i % 2 ? foreign : target, i % 2 == 0);
    constexpr uint64_t last = std::numeric_limits<uint64_t>::max();
    sources.observe(Key::motion(last), foreign, target);
    expect(sources, Key::motion(last - 1), State::missing);
    expect(sources, Key::motion(last), State::unique, foreign);
}

void duplicates_conflicts_and_late_aliases() {
    PointerSource sources;
    const auto motion = Key::motion(200);
    for (unsigned i = 0; i < 100; ++i)
        expect_match(sources.observe(motion, target, target), State::unique, target, true);
    expect(sources, motion, State::unique, target, true);
    for (unsigned i = 0; i < 100; ++i)
        expect_match(sources.observe(motion, target, target), State::consumed, target, true);
    expect(sources, motion, State::consumed, target, true);
    // A post-consumption conflict updates evidence but never reauthorizes input.
    expect_match(sources.observe(motion, foreign, target), State::consumed, 0, true);
    expect(sources, motion, State::consumed, 0, true);
    sources.observe(motion, target, target);
    expect(sources, motion, State::consumed, 0, true);

    for (bool target_first : {false, true}) {
        const auto key = Key::button(target_first ? 301 : 300, 5, true);
        sources.observe(key, target_first ? target : foreign, target);
        sources.observe(key, target_first ? foreign : target, target);
        sources.observe(key, target, target);
        sources.observe(key, foreign, target);
        expect(sources, key, State::ambiguous, 0, true);
        sources.observe(key, target, target);
        expect(sources, key, State::consumed, 0, true);
    }
    // Unknown foreign-device conflicts carry no positive target evidence.
    const auto wheel = Key::wheel(400, Axis::horizontal);
    sources.observe(wheel, foreign, target);
    expect_match(sources.observe(wheel, another, target), State::ambiguous);
    expect(sources, wheel, State::ambiguous);
    expect(sources, wheel, State::consumed);
    expect_match(sources.observe(wheel, target, target), State::consumed, 0, true);
    expect(sources, wheel, State::consumed, 0, true);

    // Even initially unique foreign evidence may gain a target conflict later.
    const auto late_target = Key::button(401, 5, false);
    sources.observe(late_target, foreign, target);
    expect(sources, late_target, State::unique, foreign);
    expect_match(sources.observe(late_target, target, target), State::consumed, 0, true);
    expect(sources, late_target, State::consumed, 0, true);
}

void invalid_input() {
    PointerSource sources;
    expect_match(sources.observe(Key::motion(0), target, target), State::missing);
    expect_match(sources.observe(Key::motion(500), 0, target), State::missing);
    expect_match(sources.observe(Key::motion(500), target, 0), State::missing);
    expect_match(sources.observe(Key::button(500, 8, true), target, target), State::missing);
    expect_match(sources.observe(Key::wheel(500, static_cast<Axis>(2)), target, target), State::missing);
    expect(sources, Key::motion(0), State::missing);
    expect(sources, Key::motion(500), State::missing);
    expect(sources, Key::button(500, 8, true), State::missing);
    expect(sources, Key::wheel(500, static_cast<Axis>(2)), State::missing);
    sources.observe(Key::motion(500), target, target);
    sources.observe(Key::motion(500), 0, target);
    expect(sources, Key::motion(500), State::unique, target, true);
}

void capacity_and_lifecycle() {
    PointerSource sources;
    for (uint64_t stamp = 1; stamp <= 64; ++stamp)
        sources.observe(Key::motion(stamp), target, target);
    sources.observe(Key::motion(1), target, target); // Does not refresh FIFO age.
    sources.observe(Key::motion(2), foreign, target);
    expect(sources, Key::motion(3), State::unique, target, true);
    // Duplicates, conflicts and invalid input do not consume another slot.
    sources.observe(Key::motion(0), target, target);
    expect(sources, Key::motion(1), State::unique, target, true);
    sources.observe(Key::wheel(65, Axis::vertical), foreign, target);
    expect(sources, Key::motion(1), State::missing);
    expect(sources, Key::motion(2), State::ambiguous, 0, true);
    sources.observe(Key::motion(3), target, target);
    expect(sources, Key::motion(3), State::consumed, target, true);
    sources.observe(Key::wheel(66, Axis::horizontal), foreign, target);
    expect(sources, Key::motion(2), State::missing); // Whole conflict evicted.
    for (uint64_t stamp = 4; stamp <= 64; ++stamp)
        expect(sources, Key::motion(stamp), State::unique, target, true);
    expect(sources, Key::wheel(65, Axis::vertical), State::unique, foreign);
    expect(sources, Key::wheel(66, Axis::horizontal), State::unique, foreign);
    assert(!sources.lost_button_evidence());

    sources.clear();
    expect(sources, Key::motion(3), State::missing);
    expect(sources, Key::wheel(65, Axis::vertical), State::missing);
    sources.observe(Key::motion(600), target, target); // Pending.
    sources.observe(Key::motion(601), foreign, target);
    sources.observe(Key::motion(601), target, target); // Ambiguous.
    sources.observe(Key::motion(602), target, target);
    expect(sources, Key::motion(602), State::unique, target, true); // Consumed.
    sources.clear();
    for (uint64_t stamp : {600, 601, 602}) expect(sources, Key::motion(stamp), State::missing);
    // A new lifecycle may change the designated target and reuse old keys.
    for (uint64_t stamp = 1; stamp <= 64; ++stamp)
        sources.observe(Key::motion(stamp), foreign, foreign);
    for (uint64_t stamp = 1; stamp <= 64; ++stamp)
        expect(sources, Key::motion(stamp), State::unique, foreign, true);
}

void axis_pressure_does_not_age_buttons() {
    PointerSource sources;
    const auto down = Key::button(1, 5, true), up = Key::button(2, 5, false);
    sources.observe(down, target, target);
    expect(sources, down, State::unique, target, true);
    sources.observe(up, target, target);
    for (uint64_t stamp = 3; stamp <= 1000; ++stamp) {
        sources.observe(Key::motion(stamp), stamp % 2 ? target : foreign, target);
        sources.observe(Key::wheel(stamp, Axis::vertical), foreign, target);
    }
    expect(sources, up, State::unique, target, true);
    // Late aliases cannot reauthorize a consumed button after an axis burst.
    sources.observe(down, target, target);
    expect(sources, down, State::consumed, target, true);
    assert(!sources.lost_button_evidence());
    sources.clear();
    expect(sources, up, State::missing);
}

void button_overflow_reports_only_unconsumed_target_loss() {
    struct Case { uint64_t first, second; bool consumed, lost; };
    for (const auto &value : {Case{target,0,false,true}, Case{target,0,true,false},
            Case{target,foreign,false,true}, Case{foreign,target,true,false},
            Case{foreign,0,false,false}, Case{foreign,another,false,false}}) {
        PointerSource sources;
        const auto key = Key::button(1, 5, false);
        sources.observe(key,value.first,target);
        if (value.second) sources.observe(key,value.second,target);
        if (value.consumed) (void)sources.take(key);
        for (uint64_t stamp = 2; stamp <= 64; ++stamp)
            sources.observe(Key::button(stamp,5,true),foreign,target);
        assert(!sources.lost_button_evidence()); // Full, no eviction yet.
        sources.observe(Key::button(65,5,true),foreign,target);
        expect(sources,key,State::missing);
        assert(sources.lost_button_evidence() == value.lost);
        // Neither late evidence nor consumption can undo a reported loss.
        sources.observe(key,target,target);
        expect(sources,key,State::unique,target,true);
        assert(sources.lost_button_evidence() == value.lost);
        sources.clear();
        assert(!sources.lost_button_evidence());
        expect(sources,key,State::missing);
    }
}
void native_cg_first_retains_delivery_without_authorizing_markers() {
    PointerSource sources;
    uint64_t prior_order=0;
    for (unsigned button=0;button<5;++button) {
        const auto down=Key::button(700+button*2,button,true);
        expect(sources,down,State::missing);
        auto late=sources.observe(down,target,target);
        expect_match(late,State::consumed,target,true);
        assert(late.cg_first && late.cg_order>prior_order);
        prior_order=late.cg_order;
        const auto up=Key::button(701+button*2,button,false);
        sources.observe(up,target,target);
        const auto matched=sources.take(up);
        expect_match(matched,State::unique,target,true);
        assert(!matched.cg_first && matched.cg_order>prior_order);
        prior_order=matched.cg_order;
        // Late identities remain conflicts, not new authorization.
        expect_match(sources.observe(down,foreign,target),State::consumed,0,true);
        const auto conflict=sources.take(down);
        assert(conflict.cg_first && conflict.cg_order<prior_order);
    }
    sources.clear();
    const auto next=Key::button(800,0,true);
    sources.observe(next,target,target);
    const auto matched=sources.take(next);
    assert(!matched.cg_first && matched.cg_order>prior_order);
    for (unsigned marker=5;marker<8;++marker) {
        const auto key=Key::button(900+marker,marker,true);
        expect(sources,key,State::missing);
        expect_match(sources.observe(key,target,target),State::unique,target,true);
        const auto value=sources.take(key);
        expect_match(value,State::unique,target,true);
        assert(!value.cg_first && !value.cg_order);
    }
}
}

int main() {
    exact_keys_and_types();
    duplicates_conflicts_and_late_aliases();
    invalid_input();
    capacity_and_lifecycle();
    axis_pressure_does_not_age_buttons();
    button_overflow_reports_only_unconsumed_target_loss();
    native_cg_first_retains_delivery_without_authorizing_markers();
    std::puts("pointer source tests passed");
}
