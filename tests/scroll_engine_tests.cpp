// SPDX-License-Identifier: MIT
#include "../src/scroll_engine.hpp"
#include <cassert>
#include <cmath>
#include <iostream>
#include <limits>
#include <stdexcept>
using namespace mc203se::input;

static Config configuration(bool smooth = true, unsigned pixels_per_step = 50) {
    Config config;
    config.scroll.smooth = smooth;
    config.scroll.reverse = false;
    config.scroll.pixels_per_step = pixels_per_step;
    config.scroll.horizontal_modifier = config.scroll.zoom_modifier = true;
    return config;
}
static void wheel(const std::vector<ScrollOutput> &out, int v, int h = 0, bool smooth = true) {
    assert(out.size() == 1);
    assert(out[0].kind == ScrollKind::wheel && out[0].phase == Phase::once);
    if (out[0].vertical != v || out[0].horizontal != h || out[0].smooth != smooth)
        std::cerr << "expected wheel (" << v << ',' << h << ", smooth=" << smooth
                  << "), actual (" << out[0].vertical << ',' << out[0].horizontal
                  << ", smooth=" << out[0].smooth << ")\n";
    assert(out[0].vertical == v && out[0].horizontal == h && out[0].smooth == smooth);
}
static void pinch_event(const ScrollOutput &out, Phase phase, double amount = 0) {
    assert(out.kind == ScrollKind::pinch && out.phase == phase);
    assert(std::abs(out.vertical - amount) < 1e-12 && out.horizontal == 0);
}

// Independent reference fixtures for c434007 SmoothScroll.m:244-281, using
// integer buffers, round-away-from-zero, 90ms and float(2.3) friction. The final
// zero/third-one-pixel frame is emitted before reset. These are full recorded
// pixel sequences, not expected values computed by the implementation's model.
static void reference_frames() {
    const std::vector<int> at60[] = {
        {4,4,4,3,4,3,3,2,1,1,0},
        {6,5,6,5,6,5,5,3,2,1,1,0},
        {7,8,7,8,7,8,8,5,3,2,1,1,0},
        {9,9,9,10,9,10,10,6,4,2,1,1,1},
        {11,11,11,11,11,13,13,8,5,3,2,1,1,0},
        {13,13,13,13,13,13,13,8,5,3,2,1,1,0},
        {15,15,15,15,14,15,15,9,6,4,2,1,1,1},
    };
    const std::vector<int> at120[] = {
        {2,2,2,2,2,2,2,2,1,2,1,1,1,1},
        {3,3,3,3,3,3,2,3,3,2,2,2,2,1,1,1},
        {4,4,4,4,4,3,4,3,4,3,4,4,3,3,2,2,1,1,1},
        {5,5,5,4,5,4,5,4,5,4,5,5,4,3,3,2,2,1,1,1},
        {6,6,5,6,5,6,5,6,5,6,5,5,4,3,3,2,2,1,1,1},
        {6,7,6,7,6,7,6,7,6,7,6,6,5,4,3,3,2,2,1,1,1},
        {7,7,8,7,7,8,7,8,8,7,7,7,6,5,4,3,2,2,2,1,1,1},
    };
    for (int hz : {60,120}) for (unsigned pixels = 20; pixels <= 80; pixels += 10)
        for (int sign : {-1,1}) {
            ScrollEngine engine(configuration(true, pixels));
            assert(engine.scroll(sign, 0, 0, 1).empty());
            const auto &trace = hz == 60 ? at60[pixels / 10 - 2] : at120[pixels / 10 - 2];
            for (size_t frame = 0; frame < trace.size(); ++frame) {
                assert(!engine.idle());
                wheel(engine.tick(1 + (frame + 1.0) / hz, 0, 1.0 / hz), trace[frame] * sign);
            }
            assert(engine.idle());
            assert(engine.tick(2, 0, 1.0 / hz).empty());
        }
    // Direct pixel values are not rounded to the seven MMF UI positions.
    ScrollEngine intermediate(configuration(true, 41));
    intermediate.scroll(1,0,0,1);
    wheel(intermediate.tick(1 + 1.0/60,0,1.0/60),8);
}
static void consecutive_ticks() {
    ScrollEngine engine(configuration());
    engine.scroll(1,0,0,1);
    for (int frame = 1; frame <= 6; ++frame) engine.tick(1 + frame / 60.0, 0, 1.0 / 60);
    // The first detent is already in momentum. Its animation must not erase
    // the <=130ms consecutive history: int(50 * float(1.11)) == 55.
    assert(engine.scroll(1,0,0,1.1).empty());
    const int trace[] = {10,10,10,10,11,10};
    for (size_t frame = 0; frame < std::size(trace); ++frame)
        wheel(engine.tick(1.1 + (frame + 1.0) / 60, 0, 1.0 / 60), trace[frame]);

    // Exactly 130ms is consecutive; above it is a new run.
    for (const auto [gap, first] : {std::pair{.13, 21}, std::pair{.130001, 19}}) {
        ScrollEngine boundary(configuration());
        boundary.scroll(1,0,0,0);
        boundary.scroll(1,0,0,gap);
        wheel(boundary.tick(gap + 1.0 / 60, 0, 1.0 / 60), first);
    }
    // Normal animation completion also preserves consecutive history.
    ScrollEngine completed(configuration(true, 20));
    completed.scroll(1,0,0,1);
    for (int frame = 1; frame <= 14; ++frame) completed.tick(1 + frame / 120.0,0,1.0/120);
    assert(completed.idle());
    completed.scroll(1,0,0,1.12);
    const int completed_trace[] = {4,4,4,4,4,5}; // int(20*1.11)=22, not 20.
    for (size_t frame = 0; frame < std::size(completed_trace); ++frame)
        wheel(completed.tick(1.12 + (frame + 1.0)/60,0,1.0/60),completed_trace[frame]);
}
static void fast_swipes() {
    ScrollEngine engine(configuration());
    engine.scroll(1,0,0,1);
    // Four runs of three ticks, 50ms between ticks and 200ms between runs.
    // The fourth run sees three completed qualifying swipes: 50*1.1 -> 55.
    for (int frame = 1; frame <= 108; ++frame) {
        if (frame == 6 || frame == 12 || frame == 36 || frame == 42 || frame == 48 ||
            frame == 72 || frame == 78 || frame == 84 || frame == 108)
            engine.scroll(1,0,0,1 + frame / 120.0);
        if (frame != 108) engine.tick(1 + frame / 120.0,0,1.0/120);
    }
    const int trace[] = {5,5,5,5,5,5,5,5,5,6,5};
    for (size_t frame = 0; frame < std::size(trace); ++frame)
        wheel(engine.tick(1.9 + (frame + 1.0) / 120,0,1.0/120),trace[frame]);
    // A fifth qualifying run applies factor*base: int(50*1.1*1.1)=60.
    engine.scroll(1,0,0,2.01);
    for (int frame = 1; frame <= 5; ++frame) engine.tick(2.01 + frame/120.0,0,1.0/120);
    engine.scroll(1,0,0,2.06);
    for (int frame = 1; frame <= 23; ++frame) engine.tick(2.06 + frame/120.0,0,1.0/120);
    engine.scroll(1,0,0,2.26);
    const int faster_trace[] = {11,11,11,11,11,13};
    for (size_t frame = 0; frame < std::size(faster_trace); ++frame)
        wheel(engine.tick(2.26 + (frame + 1.0)/60,0,1.0/60),faster_trace[frame]);
    // Reversal also resets a live fast-swipe chain and consecutive history.
    auto reversed = engine;
    reversed.scroll(-1,0,0,2.37);
    wheel(reversed.tick(2.37 + 1.0/60,0,1.0/60),-9);
    // A gap above 350ms resets the fast-swipe chain.
    engine.scroll(1,0,0,3);
    wheel(engine.tick(3 + 1.0/60,0,1.0/60),9);

    // Two-tick runs do not qualify as swipes (the counter starts at zero).
    ScrollEngine short_runs(configuration());
    short_runs.scroll(1,0,0,1);
    for (int frame = 1; frame <= 90; ++frame) {
        if (frame == 6 || frame == 30 || frame == 36 || frame == 60 || frame == 66 || frame == 90)
            short_runs.scroll(1,0,0,1 + frame/120.0);
        if (frame != 90) short_runs.tick(1 + frame/120.0,0,1.0/120);
    }
    wheel(short_runs.tick(1.75 + 1.0/60,0,1.0/60),9);
}
static void reversal_and_horizontal() {
    ScrollEngine engine(configuration());
    engine.scroll(7,-3,0,0);
    wheel(engine.tick(.01,0,1.0/60),9,-9); // OS line magnitude is not detent count.
    engine.cancel();
    engine.scroll(1,0,0,1);
    engine.scroll(-1,0,0,1.01);
    wheel(engine.tick(1.02,0,1.0/60),-9);
    assert(engine.modifiers_changed(shift).empty());
    auto out = engine.tick(1.03,shift,1.0/60);
    wheel(out,0,-9);
    assert(out[0].consumed_modifiers == shift);
    assert(engine.modifiers_changed(0).empty());
    wheel(engine.tick(1.04,0,1.0/60),-9);
    engine.cancel();
    engine.scroll(0,1,0,2);
    wheel(engine.tick(2.01,0,1.0/60),0,9);
    engine.cancel();
    engine.scroll(1,-1,shift,3);
    wheel(engine.tick(3.01,shift,1.0/60),0,0);
    engine.cancel();
    engine.scroll(1,0,0,3.1);
    for (int frame = 1; frame <= 6; ++frame) engine.tick(3.1 + frame/60.0,0,1.0/60);
    wheel(engine.tick(3.1 + 7.0/60,shift,1.0/60),0,10);
    wheel(engine.tick(3.1 + 8.0/60,0,1.0/60),6);
    auto config = configuration(); config.scroll.reverse = true;
    engine.cancel(); engine.configure(config);
    engine.scroll(1,-1,0,4);
    wheel(engine.tick(4.01,0,1.0/60),-9,9);
}
static void rough() {
    auto config = configuration(false);
    ScrollEngine engine(config);
    wheel(engine.scroll(2,-1,0,1),2,-1,false);
    assert(engine.idle());
    wheel(engine.scroll(2,-1,shift,2),0,1,false);
    config.scroll.reverse = true; engine.configure(config);
    auto reversed = engine.scroll(2,-1,0,3);
    wheel(reversed,-2,1,false);
    assert(reversed[0].reversed);
    config.scroll.reverse = false; engine.configure(config);
    auto out = engine.scroll(1,0,command|shift,4);
    assert(out.size() == 2 && !engine.idle());
    pinch_event(out[0],Phase::begin); pinch_event(out[1],Phase::change,.02);
    assert(engine.tick(10,command,1.0/60).empty() && !engine.idle());
    out = engine.scroll(2,0,command,11);
    assert(out.size() == 1); pinch_event(out[0],Phase::change,.04);
    out = engine.modifiers_changed(0);
    assert(out.size() == 1 && engine.idle()); pinch_event(out[0],Phase::end);
    assert(engine.modifiers_changed(0).empty());
}
static void smooth_pinch() {
    ScrollEngine engine(configuration());
    // Begin at first output, not when input is merely queued.
    assert(engine.scroll(1,0,command,1).empty());
    auto out = engine.tick(1 + 1.0/60,command,1.0/60);
    assert(out.size() == 2);
    pinch_event(out[0],Phase::begin); pinch_event(out[1],Phase::change,9.0/800);
    out = engine.modifiers_changed(0);
    assert(out.size() == 1 && !engine.idle()); pinch_event(out[0],Phase::end);
    wheel(engine.tick(1 + 2.0/60,0,1.0/60),9);
    // Pressing Command discards the old animation and does not invent zoom.
    assert(engine.modifiers_changed(command).empty() && engine.idle());
    assert(engine.tick(1.06,command,1.0/60).empty());
    assert(engine.scroll(1,0,command,1.1).empty());
    out = engine.tick(1.1 + 1.0/60,command,1.0/60);
    assert(out.size() == 2);
    pinch_event(out[0],Phase::begin); pinch_event(out[1],Phase::change,10.0/800);
    engine.cancel();

    engine.scroll(1,0,command,2);
    // Full 50px/60Hz reference has 13 outputs and no pinch boundary at 90ms.
    for (int frame = 1; frame <= 13; ++frame) {
        out = engine.tick(2 + frame / 60.0,command,1.0/60);
        assert(out.size() == (frame == 1 ? 2u : 1u));
        pinch_event(out.back(),Phase::change,out.back().vertical);
    }
    assert(!engine.idle() && !engine.animating()); // Animation ended, pinch remains open.
    assert(engine.tick(3,command,1.0/60).empty());
    engine.scroll(1,0,command,4);
    out = engine.tick(4 + 1.0/60,command,1.0/60);
    assert(out.size() == 1); pinch_event(out[0],Phase::change,9.0/800);
    out = engine.tick(4 + 2.0/60,shift,1.0/60);
    assert(out.size() == 2); pinch_event(out[0],Phase::end);
    wheel({out[1]},0,9);
    engine.cancel();
    engine.scroll(1,0,command,5);
    engine.tick(5.01,command,1.0/60);
    out = engine.cancel();
    assert(out.size() == 1 && engine.idle()); pinch_event(out[0],Phase::cancel);
    assert(engine.cancel().empty());

    engine.scroll(1,0,command,6);
    for (int frame = 1; frame <= 7; ++frame) engine.tick(6 + frame/60.0,command,1.0/60);
    out = engine.modifiers_changed(0); // Release after momentum has begun.
    assert(out.size() == 1 && engine.animating()); pinch_event(out[0],Phase::end);
    wheel(engine.tick(6 + 8.0/60,0,1.0/60),6);
    assert(engine.modifiers_changed(command).empty() && !engine.animating());
}
static void overrides_and_invalid_inputs() {
    auto config = configuration(false);
    config.applications.push_back({"example.target",true,false,false});
    ScrollEngine engine(config);
    assert(engine.scroll(1,0,command|shift,1,"example.target").empty());
    auto out = engine.tick(1.01,command|shift,1.0/60);
    wheel(out,9);
    assert(out[0].consumed_modifiers == 0);
    out = engine.scroll(1,0,shift,1.02,"example.target.suffix");
    wheel(out,0,1,false);
    assert(engine.idle());
    assert(engine.scroll(0,0,0,2).empty());
    assert(engine.scroll(1,0,0,std::numeric_limits<double>::infinity()).empty());
    assert(engine.tick(std::numeric_limits<double>::quiet_NaN(),0,1.0/60).empty());
    engine.configure(configuration());
    engine.scroll(1,0,0,3);
    assert(engine.tick(3.01,0,0).empty());
    assert(engine.tick(3.01,0,-1).empty());
    assert(engine.tick(3.01,0,std::numeric_limits<double>::infinity()).empty());
    // Elapsed wall time never replaces the explicit frame period.
    wheel(engine.tick(4,0,1.0/60),9);
    assert(engine.tick(3.9,0,1.0/60).empty() && engine.idle());
}
static void arithmetic_limits() {
    for (int sign : {-1,1}) for (bool horizontal : {false,true}) {
        ScrollEngine burst(configuration(true,80));
        burst.scroll(horizontal ? 0 : sign,horizontal ? sign : 0,command,1);
        burst.tick(1 + 1.0/60,command,1.0/60); // A pinch has reached the caller.
        bool overflow = false;
        // Four wheel events per 60Hz frame: a 240Hz wheel can grow the
        // accelerated integer buffer beyond its representation in seconds.
        for (int event = 5; event < 2400 && !overflow; ++event) {
            const double time = 1 + event/240.0;
            try {
                burst.scroll(horizontal ? 0 : sign,horizontal ? sign : 0,command,time);
                if (event % 4 == 0) burst.tick(time + .000001,command,1.0/60);
            } catch (const std::overflow_error &) { overflow = true; }
        }
        assert(overflow);
        const auto cancelled = burst.cancel();
        assert(cancelled.size() == 1 && burst.idle());
        pinch_event(cancelled[0],Phase::cancel);
    }
    for (bool momentum : {false,true}) {
        ScrollEngine huge_period(configuration());
        huge_period.scroll(1,0,command,1);
        for (int frame = 1; frame <= (momentum ? 7 : 1); ++frame)
            huge_period.tick(1 + frame/60.0,command,1.0/60);
        bool overflow = false;
        try { huge_period.tick(2,0,1e300); }
        catch (const std::overflow_error &) { overflow = true; }
        assert(overflow);
        const auto cancelled = huge_period.cancel();
        assert(cancelled.size() == 1);
        pinch_event(cancelled[0],Phase::cancel); // Release must not lose the pinch on failure.
    }
    for (bool smooth : {false,true}) for (bool horizontal : {false,true}) {
        auto config = configuration(smooth);
        config.scroll.reverse = true;
        ScrollEngine reversed(config);
        reversed.scroll(1,0,command,1);
        if (smooth) reversed.tick(1.01,command,1.0/60);
        bool overflow = false;
        try { reversed.scroll(horizontal ? 0 : std::numeric_limits<int>::min(),
                              horizontal ? std::numeric_limits<int>::min() : 0,0,2); }
        catch (const std::overflow_error &) { overflow = true; }
        assert(overflow);
        const auto cancelled = reversed.cancel();
        assert(cancelled.size() == 1);
        pinch_event(cancelled[0],Phase::cancel);
    }
    // INT_MIN itself remains valid without reversal, including a direction change.
    ScrollEngine rough_limits(configuration(false));
    rough_limits.scroll(1,1,0,1);
    wheel(rough_limits.scroll(std::numeric_limits<int>::min(),std::numeric_limits<int>::min(),0,2),
          std::numeric_limits<int>::min(),std::numeric_limits<int>::min(),false);
}
int main() {
    reference_frames(); consecutive_ticks(); fast_swipes(); reversal_and_horizontal();
    rough(); smooth_pinch(); overrides_and_invalid_inputs(); arithmetic_limits();
    std::cout << "scroll engine tests passed (MMF reference traces; no macOS event injection)\n";
}
