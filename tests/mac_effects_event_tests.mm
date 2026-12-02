// SPDX-License-Identifier: MIT
// The executable supplies local CGEventPost/TCC/CGS symbols. No real events are
// posted, no TCC check/prompt is made, and hotkey writes affect a test map only.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreVideo/CoreVideo.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include "../src/mac_effects.hpp"
#include <cassert>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <initializer_list>
#include <limits>
#include <map>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>
#include <unistd.h>

using namespace mc203se::input;
static double test_screen_width = 2000;
static unsigned pointer_lookups = 0;
namespace {
struct FakeDisplay {
    CVDisplayLinkOutputCallback callback = nullptr;
    void *context = nullptr;
    bool running = false;
    std::thread frame_thread;
};
FakeDisplay *display = nullptr;
CGDisplayReconfigurationCallBack display_reconfiguration = nullptr;
void *display_reconfiguration_context = nullptr;
unsigned display_creations = 0;
std::mutex post_gate_mutex;
std::condition_variable post_gate;
bool block_callback_post = false, callback_post_reached = false, display_stopping = false;
double measured_period = .01;
bool fail_display_start = false, fail_display_create = false, fail_display_callback = false;
bool fail_display_observer = false;
std::vector<CGDirectDisplayID> selected_displays;
CVTime nominal_period{1,60,0};
unsigned display_frames = 0;
void frame(double period = .01) {
    assert(display && display->running);
    measured_period = period;
    CVOptionFlags flags = 0;
    CVTimeStamp timestamp{};
    assert(display->callback(reinterpret_cast<CVDisplayLinkRef>(display), &timestamp, &timestamp,
                             0, &flags, display->context) == kCVReturnSuccess);
    ++display_frames;
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
}
bool wheel_input(MacEffects &effects, int v, int h, uint32_t modifiers, double time) {
    CGEventRef event = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitLine, 2, v, h);
    assert(event);
    CGEventSetFlags(event, (modifiers & shift ? kCGEventFlagMaskShift : 0) |
                          (modifiers & command ? kCGEventFlagMaskCommand : 0));
    bool result = effects.scroll_event(event, time);
    CFRelease(event); return result;
}
struct Posted { CGEventTapLocation tap; CGEventRef event; };
std::vector<Posted> posted;
// Events posted per Dock update: macOS 27 posts the HID carrier alone.
const size_t D = [] { if (@available(macOS 27.0, *)) return size_t(1); return size_t(2); }();
bool legacy_dock() { return D == 2; }
CGEventRef dock_at(size_t update) { assert(update * D < posted.size()); return posted[update * D].event; }
bool permission = true;
CGEventFlags live_flags = 0;
unsigned post_calls = 0, accessibility_calls = 0, preflight_calls = 0;
unsigned space_queries = 0;
struct Hotkey {
    UniChar character, code;
    uint32_t modifiers;
    bool enabled;
    bool operator==(const Hotkey &) const = default;
};
std::map<int, Hotkey> hotkeys;
bool allow_hotkeys = false;
enum class HotkeyFailure { none, read, write, enable };
HotkeyFailure hotkey_failure = HotkeyFailure::none;
bool fail_hotkey(HotkeyFailure operation) {
    assert(allow_hotkeys);
    if (hotkey_failure != operation) return false;
    hotkey_failure = HotkeyFailure::none;
    return true;
}
void clear_events() {
    for (const auto &value : posted) CFRelease(value.event);
    posted.clear();
}
CGEventField field(int value) { return static_cast<CGEventField>(value); }
int64_t integer(CGEventRef event, int f) { return CGEventGetIntegerValueField(event, field(f)); }
double number(CGEventRef event, int f) { return CGEventGetDoubleValueField(event, field(f)); }
CGEventRef captured(size_t index, CGEventTapLocation tap, int type, int subtype = -1) {
    assert(index < posted.size() && posted[index].tap == tap);
    CGEventRef event = posted[index].event;
    assert(CGEventGetType(event) == unsigned(type));
    if (subtype >= 0) assert(integer(event, 110) == subtype);
    assert(CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == getpid());
    return event;
}
Effect action(ActionType type, Phase phase = Phase::once, double x = 0, double y = 0) {
    return {{type, {}, 0}, phase, Button::middle, x, y};
}
void mouse_click(size_t index, int type, unsigned button) {
    auto event = captured(index,kCGSessionEventTap,type);
    assert(CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber) == button);
    assert(CGEventGetIntegerValueField(event,kCGMouseEventClickState) == 1);
    NSEvent *ns = [NSEvent eventWithCGEvent:event];
    assert(ns && ns.type == unsigned(type));
    assert(ns.buttonNumber == button && ns.clickCount == 1);
}
void keyboard_event(size_t index, CGKeyCode code, CGEventFlags modifiers) {
    const auto type = index == 0 ? kCGEventKeyDown : kCGEventKeyUp;
    auto event = captured(index,kCGSessionEventTap,type);
    assert(CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode) == code);
    assert(CGEventGetFlags(event) == modifiers);
    NSEvent *ns = [NSEvent eventWithCGEvent:event];
    assert(ns && ns.type == unsigned(type) && ns.keyCode == code);
    assert(ns.modifierFlags == modifiers && !ns.ARepeat);
}
}

extern "C" {
// macOS 27 Dock path: fake IOHIDEvents are dictionaries. Attaching one records
// its payload in the legacy CGEvent fields, so one set of assertions covers both
// paths; only the legacy path posts a type-29 companion per update.
CFTypeRef IOHIDEventCreate(CFAllocatorRef, uint32_t type, uint64_t, uint32_t options) {
    return (__bridge_retained CFTypeRef)[NSMutableDictionary dictionaryWithDictionary:
        @{@"type": @(type), @"options": @(options), @"children": [NSMutableArray array]}];
}
void IOHIDEventSetIntegerValue(CFTypeRef event, uint32_t field, CFIndex value) {
    ((__bridge NSMutableDictionary *)event)[@(field)] = @(value);
}
void IOHIDEventSetDoubleValue(CFTypeRef event, uint32_t field, double value) {
    ((__bridge NSMutableDictionary *)event)[@(field)] = @(value);
}
void IOHIDEventAppendEvent(CFTypeRef parent, CFTypeRef child, uint32_t options) {
    assert(options == 0);
    [((__bridge NSMutableDictionary *)parent)[@"children"] addObject:(__bridge id)child];
}
void SLEventSetIOHIDEvent(CGEventRef event, CFTypeRef hid) {
    NSDictionary *swipe = (__bridge NSDictionary *)hid;
    assert(CGEventGetType(event) == 30 && [swipe[@"type"] intValue] == 23);
    assert([swipe[@(23 << 16 | 5)] intValue] == 3); // Dock primary flavor.
    const int64_t phase = [swipe[@"options"] unsignedIntValue] >> 24;
    CGEventSetIntegerValueField(event, field(110), 23);
    CGEventSetIntegerValueField(event, field(132), phase);
    CGEventSetIntegerValueField(event, field(134), phase);
    CGEventSetDoubleValueField(event, field(123), [swipe[@(23 << 16 | 1)] intValue]);
    CGEventSetDoubleValueField(event, field(124), -[swipe[@(23 << 16 | 2)] doubleValue]);
    NSArray *children = swipe[@"children"];
    assert(children.count == ((phase == 4 || phase == 8) ? 1u : 0u));
    for (NSDictionary *velocity in children) {
        assert([velocity[@"type"] intValue] == 9 && [velocity[@(9 << 16 | 2)] doubleValue] == 0);
        CGEventSetDoubleValueField(event, field(129), [velocity[@(9 << 16)] doubleValue]);
        CGEventSetDoubleValueField(event, field(130), [velocity[@(9 << 16 | 1)] doubleValue]);
    }
}
CVReturn CVDisplayLinkCreateWithActiveCGDisplays(CVDisplayLinkRef *out) {
    assert(!display);
    if (fail_display_create) { *out = nullptr; return kCVReturnError; }
    display = new FakeDisplay;
    ++display_creations;
    *out = reinterpret_cast<CVDisplayLinkRef>(display); return kCVReturnSuccess;
}
CVReturn CVDisplayLinkSetOutputCallback(CVDisplayLinkRef link, CVDisplayLinkOutputCallback callback, void *context) {
    assert(reinterpret_cast<FakeDisplay *>(link) == display);
    if (fail_display_callback) return kCVReturnError;
    display->callback = callback; display->context = context; return kCVReturnSuccess;
}
CVReturn CVDisplayLinkSetCurrentCGDisplay(CVDisplayLinkRef, CGDirectDisplayID selected) {
    selected_displays.push_back(selected); return kCVReturnSuccess;
}
CGError CGGetDisplaysWithPoint(CGPoint point, uint32_t maximum, CGDirectDisplayID *out, uint32_t *count) {
    assert(maximum >= 1); out[0] = point.x < 500 ? 42 : 99; *count = 1; return kCGErrorSuccess;
}
CGDirectDisplayID CGDisplayPrimaryDisplay(CGDirectDisplayID value) { return value; }
CGDirectDisplayID CGMainDisplayID(void) { return 42; }
CGRect CGDisplayBounds(CGDirectDisplayID value) {
    assert(value == 42); return CGRectMake(0,0,test_screen_width,1000);
}
// Count hit-tests without asking Accessibility; no application is resolved.
AXError AXUIElementCopyElementAtPosition(AXUIElementRef, float, float, AXUIElementRef *element) {
    ++pointer_lookups; *element = nullptr; return kAXErrorCannotComplete;
}
CVReturn CVDisplayLinkStart(CVDisplayLinkRef) {
    if (fail_display_start) return kCVReturnError;
    display->running = true; return kCVReturnSuccess;
}
CVReturn CVDisplayLinkStop(CVDisplayLinkRef) {
    display->running = false;
    {
        std::lock_guard lock(post_gate_mutex);
        display_stopping = true;
    }
    post_gate.notify_all();
    if (display->frame_thread.joinable()) display->frame_thread.join();
    return kCVReturnSuccess;
}
Boolean CVDisplayLinkIsRunning(CVDisplayLinkRef) { return display->running; }
double CVDisplayLinkGetActualOutputVideoRefreshPeriod(CVDisplayLinkRef) { return measured_period; }
CVTime CVDisplayLinkGetNominalOutputVideoRefreshPeriod(CVDisplayLinkRef) { return nominal_period; }
void CVDisplayLinkRelease(CVDisplayLinkRef link) {
    assert(reinterpret_cast<FakeDisplay *>(link) == display); delete display; display = nullptr;
}
CGError CGDisplayRegisterReconfigurationCallback(CGDisplayReconfigurationCallBack callback, void *context) {
    assert(!display_reconfiguration);
    if (fail_display_observer) return kCGErrorFailure;
    display_reconfiguration = callback; display_reconfiguration_context = context;
    return kCGErrorSuccess;
}
CGError CGDisplayRemoveReconfigurationCallback(CGDisplayReconfigurationCallBack callback, void *context) {
    assert(display_reconfiguration == callback && display_reconfiguration_context == context);
    display_reconfiguration = nullptr; display_reconfiguration_context = nullptr;
    return kCGErrorSuccess;
}

// Strong definitions in this executable bind calls from mac_effects.mm here.
Boolean AXIsProcessTrusted(void) { ++accessibility_calls; return permission; }
bool CGPreflightPostEventAccess(void) { ++preflight_calls; return permission; }
CGEventFlags CGEventSourceFlagsState(CGEventSourceStateID) { return live_flags; }
void CGEventPost(CGEventTapLocation tap, CGEventRef event) {
    assert(event);
    {
        std::unique_lock lock(post_gate_mutex);
        if (block_callback_post) {
            callback_post_reached = true;
            post_gate.notify_all();
            assert(post_gate.wait_for(lock,std::chrono::seconds(2),[] { return display_stopping; }));
        }
    }
    CGEventRef copy = CGEventCreateCopy(event);
    assert(copy);
    posted.push_back({tap, copy}); ++post_calls;
}
// These read-only substitutes make Dock scaling independent of the user's
// Spaces configuration. RTLD_DEFAULT identity is checked before any effects.
int CGSMainConnectionID(void) { return 456; }
CFArrayRef CGSCopySpaces(int connection, int options) {
    assert(connection == 456 && options == 7);
    ++space_queries;
    return (__bridge_retained CFArrayRef)@[@1, @2, @3, @3];
}
CGError CGSGetSymbolicHotKeyValue(int id, UniChar *character, UniChar *code, uint32_t *modifiers) {
    if (fail_hotkey(HotkeyFailure::read)) return kCGErrorFailure;
    const auto &value = hotkeys.at(id);
    *character = value.character; *code = value.code; *modifiers = value.modifiers;
    return kCGErrorSuccess;
}
bool CGSIsSymbolicHotKeyEnabled(int id) {
    assert(allow_hotkeys);
    return hotkeys.at(id).enabled;
}
CGError CGSSetSymbolicHotKeyValue(int id, UniChar character, CGKeyCode code, uint32_t modifiers) {
    if (fail_hotkey(HotkeyFailure::write)) return kCGErrorFailure;
    auto &value = hotkeys.at(id);
    value.character = character; value.code = code; value.modifiers = modifiers;
    return kCGErrorSuccess;
}
CGError CGSSetSymbolicHotKeyEnabled(int id, bool enabled) {
    if (fail_hotkey(HotkeyFailure::enable)) return kCGErrorFailure;
    hotkeys.at(id).enabled = enabled;
    return kCGErrorSuccess;
}
}

namespace {
void symbolic_hotkeys() {
    allow_hotkeys = true;
    const std::pair<ActionType, int> actions[] = {
        {ActionType::mission_control,32}, {ActionType::application_windows,33},
        {ActionType::show_desktop,36}, {ActionType::launchpad,160},
        {ActionType::look_up,70}, {ActionType::space_left,79}, {ActionType::space_right,81}};
    for (const auto &[type, id] : actions) for (bool enabled : {false,true}) {
        const Hotkey original{'x',7,0x40000,enabled};
        hotkeys = {{id,original}};
        clear_events();
        MacEffects effects(Config{});
        const double before = NSProcessInfo.processInfo.systemUptime;
        assert(effects.execute(action(type)) && posted.size() == 3 && !effects.idle());
        assert((hotkeys.at(id) == Hotkey{0xffff,UniChar(id+400),0xa00000,true}));
        for (size_t index : {size_t(0),size_t(1)}) keyboard_event(index,id+400,0xa00000);
        captured(2,kCGSessionEventTap,kCGEventNull);
        assert(effects.tick(before) && !effects.idle());
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime + 1));
        assert(effects.idle() && hotkeys.at(id) == original);
    }
    const Hotkey original{'q',12,0x100000,false};
    // Repeated actions must retain the user's original binding, rather than
    // eventually restoring one of our temporary bindings.
    {
        hotkeys = {{32,original}}; clear_events();
        MacEffects effects(Config{});
        assert(effects.execute(action(ActionType::mission_control)));
        assert(effects.execute(action(ActionType::mission_control)) && posted.size() == 6);
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime + 1));
        assert(effects.idle() && hotkeys.at(32) == original);
    }
    // Read/bind/enable errors must not post a shortcut or lose saved settings.
    for (auto failure : {HotkeyFailure::read,HotkeyFailure::write,HotkeyFailure::enable}) {
        hotkeys = {{32,original}}; clear_events(); hotkey_failure = failure;
        MacEffects effects(Config{});
        assert(!effects.execute(action(ActionType::mission_control)));
        assert(posted.empty() && hotkeys.at(32) == original && effects.idle());
        assert(!effects.error().empty() && hotkey_failure == HotkeyFailure::none);
    }
    // Failed restoration stays pending; later ticks and cancellation retry it.
    // Restoring settings must still work after event-posting permission is lost.
    for (auto failure : {HotkeyFailure::write,HotkeyFailure::enable}) {
        hotkeys = {{32,original}}; clear_events();
        MacEffects effects(Config{});
        assert(effects.execute(action(ActionType::mission_control)));
        hotkey_failure = failure; permission = false;
        assert(!effects.tick(NSProcessInfo.processInfo.systemUptime + 1));
        assert(!effects.idle() && hotkeys.at(32) != original);
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime + 2));
        assert(effects.idle() && hotkeys.at(32) == original);
        permission = true;
        assert(effects.execute(action(ActionType::mission_control)));
        hotkey_failure = failure; permission = false;
        effects.cancel();
        assert(!effects.idle());
        effects.cancel();
        assert(effects.idle() && hotkeys.at(32) == original);
        permission = true;
    }
    // Destruction restores every outstanding action, not just the latest one.
    hotkeys = {{32,original},{79,Hotkey{'a',0,0,true}}};
    const auto originals = hotkeys;
    {
        MacEffects effects(Config{});
        assert(effects.execute(action(ActionType::mission_control)));
        assert(effects.execute(action(ActionType::space_left)));
        assert(!effects.idle());
    }
    assert(hotkeys == originals);
    clear_events(); hotkeys.clear(); allow_hotkeys = false;
}

void navigation_and_zoom() {
    MacEffects effects(Config{});
    for (const auto &value : {std::pair{ActionType::back, 4}, std::pair{ActionType::forward, 8}}) {
        clear_events();
        assert(effects.execute(action(value.first)) && posted.size() == 2);
        auto begin = captured(0, kCGHIDEventTap, 29, 16);
        auto end = captured(1, kCGHIDEventTap, 29, 16);
        assert(integer(begin, 132) == 1 && integer(begin, 115) == value.second);
        assert(integer(end, 132) == 4 && integer(end, 115) == 0);
        NSEvent *ns = [NSEvent eventWithCGEvent:begin];
        assert(ns.type == NSEventTypeSwipe && ns.phase == NSEventPhaseBegan);
        ns = [NSEvent eventWithCGEvent:end];
        assert(ns.type == NSEventTypeSwipe && ns.phase == NSEventPhaseEnded);
    }
    clear_events();
    assert(effects.execute(action(ActionType::smart_zoom)) && posted.size() == 1);
    assert([NSEvent eventWithCGEvent:captured(0, kCGHIDEventTap, 29, 22)].type == NSEventTypeSmartMagnify);

    Config rough; rough.scroll.smooth = false; rough.scroll.reverse = false;
    effects.configure(rough);
    clear_events(); live_flags = kCGEventFlagMaskCommand;
    const double time = NSProcessInfo.processInfo.systemUptime;
    assert(wheel_input(effects,1,0,command,time) && posted.size() == 2);
    auto begin = captured(0,kCGHIDEventTap,29,8);
    auto change = captured(1,kCGHIDEventTap,29,8);
    assert(integer(begin,132) == 1 && number(begin,113) == 0);
    assert(integer(change,132) == 2 && std::abs(number(change,113) - .02) < 1e-6);
    // No invented idle timeout: Command owns the magnification lifecycle.
    assert(effects.tick(time + 1) && posted.size() == 2 && !effects.idle());
    live_flags = 0;
    assert(effects.modifiers_changed(0) && posted.size() == 3 && effects.idle());
    assert(integer(captured(2,kCGHIDEventTap,29,8),132) == 4);

    Config smooth; smooth.scroll.reverse = false;
    effects.configure(smooth); clear_events(); live_flags = kCGEventFlagMaskCommand;
    const double next_time = NSProcessInfo.processInfo.systemUptime;
    assert(wheel_input(effects,1,0,command,next_time) && posted.empty());
    assert(effects.tick(next_time + .01) && posted.empty()); // Polls are not frames.
    frame();
    assert(posted.size() == 2);
    assert(integer(captured(0,kCGHIDEventTap,29,8),132) == 1);
    change = captured(1,kCGHIDEventTap,29,8);
    assert(integer(change,132) == 2 && number(change,113) > 0 && number(change,113) < .02);
    live_flags = 0;
    assert(effects.modifiers_changed(0) && posted.size() == 3 && !effects.idle());
    assert(integer(captured(2,kCGHIDEventTap,29,8),132) == 4);
    frame();
    captured(3,kCGSessionEventTap,kCGEventScrollWheel);
    effects.cancel();

}

void raw_dock_updates_are_coalesced() {
    Config config;
    MacEffects effects(config);
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    // One received batch can contain many raw reports. Recognition still sees
    // each report, but Dock must receive one accumulated position per tick.
    for (unsigned i=0;i<1000;++i)
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,1)));
    assert(posted.empty());
    const double time=NSProcessInfo.processInfo.systemUptime;
    assert(effects.tick(time) && posted.size()==D);
    assert(integer(dock_at(0),132)==1);
    assert(std::abs(number(dock_at(0),124)-1.25)<1e-6);
    assert(effects.tick(time) && posted.size()==D); // No invented animation tail.

    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,4)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,-1)));
    // Release flushes the final position before completion, even within the
    // same received batch. Exit velocity remains the last raw selected delta.
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(posted.size()==3*D && integer(dock_at(1),132)==2 && integer(dock_at(2),132)==8);
    assert(std::abs(number(dock_at(1),124)-1.25375)<1e-6);
    assert(std::abs(number(dock_at(2),129)+.125)<1e-6);
    assert(effects.tick(time+1) && effects.idle());
    assert(posted.size()==4*D && number(dock_at(3),129)==0);
    clear_events();

    // A complete short gesture in one receive batch still publishes Began
    // before End. The next gesture must not inherit any accumulated motion.
    for (int direction : {1,-1}) {
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,direction*10)));
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    }
    assert(posted.size()==4*D);
    for (size_t i : {size_t(0),size_t(4)}) {
        assert(integer(dock_at(i/2),132)==1 && integer(dock_at(i/2+1),132)==4);
        assert(std::abs(number(dock_at(i/2),124)-(i ? -.0125 : .0125))<1e-6);
    }
    effects.cancel(); clear_events();

    // Opposite motion within a batch can cancel before anything is rendered.
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,10)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,-10)));
    assert(effects.tick(time) && posted.empty());
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(effects.idle() && posted.empty());

    // Cancel drops unrendered motion. A new Begin does the same, while closing
    // an already rendered gesture. Later ticks must never revive stale motion.
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,20)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::cancel)));
    assert(effects.tick(time) && effects.idle() && posted.empty());
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,20)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,51,0)));
    assert(effects.tick(time) && posted.empty()); // No Cancel without a published Begin.
    effects.cancel();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,20)));
    assert(effects.tick(time) && posted.size()==D);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,40)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,51,0)));
    assert(posted.size()==2*D && integer(dock_at(1),132)==8);
    assert(effects.tick(time) && posted.size()==2*D);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,10,0)));
    // An unrelated action retains effect order, flushing earlier Dock movement.
    assert(effects.execute(action(ActionType::back)) && posted.size()==3*D+2);
    assert(integer(dock_at(2),55)==30 && number(dock_at(2),123)==1);
    assert(std::abs(number(dock_at(2),124)+.0125)<1e-6);
    assert(integer(posted[3*D].event,55)==29 && integer(posted[3*D].event,110)==16);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,10,0)));
    effects.cancel();
    assert(posted.size()==4*D+2 && integer(posted[3*D+2].event,132)==8);
    assert(effects.tick(time+1) && effects.idle() && posted.size()==4*D+2);
    clear_events();

    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
    for (unsigned i=0;i<1000;++i) {
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,1)));
        if ((i+1)%8==0) assert(effects.tick(time+(i+1)*.001));
    }
    assert(posted.size()==125*D); // 125 polls, not 1000 updates.
    assert(std::abs(number(dock_at(124),124)-1.25)<1e-6);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(posted.size()==126*D && integer(dock_at(125),132)==4);
    assert(std::abs(number(dock_at(125),129)-.125)<1e-6);
    effects.cancel(); clear_events();
}

void continuous_dock() {
    const auto queries_before=space_queries;
    Config config;
    config.gestures.full_swipe_counts = 1200;
    MacEffects effects(config);
    for (bool horizontal : {true, false}) {
        clear_events();
        auto begin = action(ActionType::mission_control_spaces, Phase::begin,
                            horizontal ? 20 : 0, horizontal ? 0 : 20);
        assert(effects.execute(begin) && posted.empty());
        assert(effects.execute(action(ActionType::mission_control_spaces, Phase::change,
                                     horizontal ? 20 : 0, horizontal ? 0 : 20)));
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime) && posted.size()==D);
        auto event = captured(0, kCGSessionEventTap, 30, 23);
        if (legacy_dock()) captured(1, kCGSessionEventTap, 29);
        const int axis = horizontal ? 1 : 2;
        assert(integer(event, 132) == 1 && integer(event, 134) == 1);
        assert(number(event, 123) == axis);
        const double origin = number(event, 124);
        assert(std::abs(origin - (horizontal ? -.025 : .025)) < 1e-9);
        if (legacy_dock()) {
            assert(number(event, 165) == axis && number(event, 136) == 1);
            const double encoded = axis * double(std::numeric_limits<float>::denorm_min());
            assert(number(event, 119) == encoded && number(event, 139) == encoded);
            const float as_float = origin; uint32_t bits = 0;
            std::memcpy(&bits, &as_float, sizeof(bits));
            assert(integer(event, 135) == bits);
        }
        clear_events();
        assert(effects.execute(action(ActionType::mission_control_spaces, Phase::change,
                                      horizontal ? 10 : 0, horizontal ? 0 : 10)));
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
        event = captured(0, kCGSessionEventTap, 30, 23);
        assert(integer(event, 132) == 2 && std::abs(number(event, 124) - 1.5 * origin) < 1e-6);
        clear_events();
        assert(effects.execute(action(ActionType::mission_control_spaces, Phase::end)));
        event = captured(0, kCGSessionEventTap, 30, 23);
        assert(integer(event, 132) == 4);
        assert(std::abs(number(event, 129) - origin * 50) < 1e-6 && number(event, 130) == number(event, 129));
        assert(!effects.idle());
        clear_events();
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime + .3));
        assert(posted.size()==D && integer(captured(0, kCGSessionEventTap, 30, 23), 132) == 4);
        assert(effects.idle());
    }
    assert(space_queries == queries_before+2);
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::begin, 20, 0)) && posted.empty());
    effects.cancel(); assert(posted.empty() && effects.idle());
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::begin, 20, 0)));
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::change, 20, 0)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    clear_events(); effects.cancel();
    assert(posted.size()==D && integer(captured(0, kCGSessionEventTap, 30, 23), 132) == 8);
    assert(effects.idle());

    Config sensitive_config;
    sensitive_config.gestures.full_swipe_counts = 600;
    effects.configure(sensitive_config);
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::begin, 20, 0)) && posted.empty());
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::change, 20, 0)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    const double sensitive_origin = number(captured(0, kCGSessionEventTap, 30, 23), 124);
    assert(std::abs(sensitive_origin + .05) < 1e-9); // Half the count distance doubles gain.
    effects.cancel();
    assert(effects.idle());
}

void dock_axis_and_completion_edges() {
    Config config;
    MacEffects effects(config);
    const auto start_vertical = [&] {
        clear_events();
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,51)));
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,20)));
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
        assert(posted.size()==D);
    };
    start_vertical();
    const double initial_velocity=number(dock_at(0),124)*100;
    // Perpendicular-only movement must not emit another Changed pair or erase
    // the last selected-axis delta used for completion velocity.
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,10,0)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    assert(posted.size()==D);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(integer(dock_at(1),132)==4 && std::abs(number(dock_at(1),129)-initial_velocity)<1e-6);
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime+1));

    start_vertical();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,-20)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    assert(number(dock_at(1),124)==0);
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(integer(dock_at(2),132)==8 && number(dock_at(2),129)<0);
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime+1));
    assert(integer(dock_at(3),132)==8 && number(dock_at(3),129)==0);

    start_vertical();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::cancel)));
    assert(integer(dock_at(1),132)==8 && number(dock_at(1),129)>0);
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime+1));
    assert(integer(dock_at(2),132)==8 && number(dock_at(2),129)==0);
    assert(effects.idle());
    clear_events();
}

void system_pointer_scale() {
    // The executable's CGDisplayBounds substitutes the main display width. No
    // real display, pointer movement or event posting participates here.
    for (double scale : {.5,.95,1.0}) for (bool horizontal : {false,true}) {
        Config config;
        config.gestures.motion_source=GestureMotion::system_pointer;
        config.gestures.pointer_scale=scale;
        config.gestures.full_swipe_counts=300; // Raw distance must have no effect here.
        MacEffects effects(config);
        clear_events();
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,
                                      horizontal ? 8 : 0,horizontal ? 0 : 8)));
        for (unsigned i=0;i<100;++i)
            assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,
                                          horizontal ? 1 : 0,horizontal ? 0 : 1)));
        assert(posted.empty() && effects.tick(NSProcessInfo.processInfo.systemUptime));
        assert(posted.size()==D && integer(dock_at(0),132)==1);
        // Three unique Spaces => factor1.5; both axes use width2000+63,
        // as in pinned MMF. The gain is applied once, after activation.
        const double expected=(horizontal ? -1 : 1)*100*1.5*scale/2063;
        assert(std::abs(number(dock_at(0),124)-expected)<1e-7);
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
        assert(posted.size()==2*D && integer(dock_at(1),132)==4);
        assert(std::abs(number(dock_at(1),129)-expected)<1e-7);
        effects.cancel();
    }
    clear_events();
    test_screen_width=0;
    {
        Config config;
        config.gestures.motion_source=GestureMotion::system_pointer;
        MacEffects effects(config);
        assert(!effects.execute(action(ActionType::mission_control_spaces,Phase::begin,8,0)));
        assert(!effects.error().empty() && effects.idle() && posted.empty());
    }
    test_screen_width=2000;
    clear_events();
}

void high_rate_output_does_not_query_permissions() {
    Config config; config.scroll.smooth = true; config.scroll.reverse = false;
    MacEffects effects(config);
    const auto ax_before=accessibility_calls, preflight_before=preflight_calls;
    permission=false; // Posting is attempted without a permission preflight; macOS owns enforcement.
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,-51)));
    const auto start=std::chrono::steady_clock::now();
    for (unsigned i=0;i<1000;++i)
        assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,-1)));
    assert(posted.empty());
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    const auto duration=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
    assert(posted.size()==D && integer(dock_at(0),132)==1 && integer(posted.back().event,55)==(legacy_dock() ? 29 : 30));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::end)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime+1));
    assert(effects.idle());
    clear_events();
    assert(wheel_input(effects,1,0,0,10));
    frame();
    assert(!posted.empty());
    const auto count=posted.size();
    frame(); assert(posted.size()==count+1);
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    clear_events();
    assert(effects.execute(action(ActionType::back)) && posted.size()==2);
    clear_events(); effects.cancel(); assert(effects.idle() && posted.empty());
    assert(wheel_input(effects,1,0,command,NSProcessInfo.processInfo.systemUptime));
    frame(); assert(posted.size()==2);
    effects.cancel();
    assert(effects.idle() && posted.size()==3 && integer(posted.back().event,132)==8);
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::begin,0,-51)));
    assert(effects.execute(action(ActionType::mission_control_spaces,Phase::change,0,-1)));
    assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
    clear_events(); effects.cancel();
    assert(effects.idle() && posted.size()==D && integer(dock_at(0),132)==8);
    assert(accessibility_calls==ax_before && preflight_calls==preflight_before);
    permission=true;
    std::printf("1000 raw Dock updates -> 1 update: %.3f ms; 0 system permission queries (intercepted posting, not desktop latency)\n",duration);
}

void capability_queries_report_permissions() {
    allow_hotkeys=true;
    for (int id : {32,33,36,160,70,79,81}) hotkeys[id]={'x',7,0x40000,true};
    MacEffects effects(Config{});
    const auto ax_before=accessibility_calls, preflight_before=preflight_calls;
    permission=false;
    for (const auto &capability : effects.capabilities()) assert(!capability.available);
    assert(accessibility_calls==ax_before+1 && preflight_calls==preflight_before);
    permission=true;
    for (const auto &capability : effects.capabilities()) assert(capability.available);
    assert(accessibility_calls==ax_before+2 && preflight_calls==preflight_before+1);
    hotkeys.clear(); allow_hotkeys=false;
}

void wheel() {
    struct Input { int v, h; uint32_t modifiers; };
    const Input inputs[] = {{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},
                            {1,0,shift},{-1,0,shift},{1,-1,0}};
    for (unsigned pixels_per_step : {20u,80u}) for (bool reverse : {false,true}) for (const auto &input : inputs) {
        Config config; config.scroll.smooth = true; config.scroll.pixels_per_step = pixels_per_step;
        config.scroll.reverse = reverse;
        MacEffects effects(config);
        clear_events(); live_flags = input.modifiers == shift ? kCGEventFlagMaskShift : 0;
        const double time = NSProcessInfo.processInfo.systemUptime;
        assert(wheel_input(effects,input.v,input.h,input.modifiers,time) && posted.empty());
        assert(effects.tick(time + .01) && posted.empty());
        frame(); assert(posted.size() == 1);
        auto event = captured(0,kCGSessionEventTap,kCGEventScrollWheel);
        double v = input.v, h = input.h;
        if (reverse) { v = -v; h = -h; }
        if (input.modifiers == shift) { h += v; v = 0; }
        const double pixels = pixels_per_step * .01 / .09;
        v = std::round(v * pixels); h = std::round(h * pixels);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase) == 0);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventPointDeltaAxis1) == std::llround(v));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventPointDeltaAxis2) == std::llround(h));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1) == int64_t(v / 8));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2) == int64_t(h / 8));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventMomentumPhase) == 0);
        CFDataRef data = CGEventCreateData(nullptr,event); assert(data);
        CGEventRef copy = CGEventCreateFromData(nullptr,data); assert(copy);
        for (int f : {11,12,88,93,94,96,97,99,123})
            assert(integer(copy,f) == integer(event,f));
        CFRelease(copy); CFRelease(data);
        clear_events(); effects.cancel();
        assert(posted.empty() && display && !display->running);
    }
    for (bool reverse : {false,true}) {
        Config config; config.scroll.smooth = false; config.scroll.reverse = reverse; config.scroll.zoom_modifier = false;
        MacEffects effects(config);
        clear_events(); live_flags = kCGEventFlagMaskShift | kCGEventFlagMaskCommand;
        assert(wheel_input(effects,2,-1,shift | command,NSProcessInfo.processInfo.systemUptime));
        assert(posted.size() == 1);
        auto event = captured(0,kCGSessionEventTap,kCGEventScrollWheel);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1) == 0);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2) == (reverse ? -1 : 1));
        assert(CGEventGetFlags(event) & kCGEventFlagMaskCommand);
        assert(CGEventGetFlags(event) & kCGEventFlagMaskShift);
        assert(effects.idle());
    }
    live_flags = 0;
}

void application_lookup_once_per_tick_sequence() {
    Config config; config.scroll.smooth = false;
    config.applications = {{"test.application", true, {}, {}}};
    MacEffects effects(config);
    clear_events(); pointer_lookups = 0;
    const double time = NSProcessInfo.processInfo.systemUptime;
    // Ticks within 130 ms continue a sequence and reuse its application.
    for (double offset : {0.0, .1, .2, .3}) assert(wheel_input(effects,1,0,0,time + offset));
    assert(pointer_lookups == 1 && posted.size() == 4);
    assert(wheel_input(effects,1,0,0,time + .5) && pointer_lookups == 2);
    effects.configure(Config{});
    assert(wheel_input(effects,1,0,0,time + 1) && pointer_lookups == 2);
    clear_events(); effects.cancel();
}
void display_cadence_and_failure() {
    Config config; config.scroll.smooth = true; config.scroll.reverse = false; config.scroll.pixels_per_step = 40;
    live_flags = 0;
    {
        MacEffects effects(config); clear_events();
        const double time = NSProcessInfo.processInfo.systemUptime;
        assert(wheel_input(effects,1,0,0,time));
        for (unsigned i = 0; i < 100; ++i) assert(effects.tick(time + double(i) / 120));
        assert(posted.empty());
        frame(0); // Measured period unavailable: use the valid 60Hz nominal period.
        assert(posted.size() == 1);
        assert(CGEventGetIntegerValueField(posted[0].event,kCGScrollWheelEventPointDeltaAxis1) == 7);
        unsigned frames = 1;
        while (display->running && frames++ < 200) { frame(1.0/60); assert(effects.tick(NSProcessInfo.processInfo.systemUptime)); }
        assert(effects.idle() && frames < 200 && !display->running);
    }
    assert(!display);
    {
        MacEffects effects(config); clear_events(); selected_displays.clear();
        CGEventRef event = CGEventCreateScrollWheelEvent(nullptr,kCGScrollEventUnitLine,1,1);
        CGEventSetFlags(event,0); CGEventSetLocation(event,{10,10});
        assert(effects.scroll_event(event,NSProcessInfo.processInfo.systemUptime));
        measured_period = 1.0/120; CVTimeStamp stamp{}; CVOptionFlags flags = 0;
        // Both callbacks must run even while the main run loop is not serviced.
        for (int i = 0; i < 2; ++i)
            assert(display->callback(reinterpret_cast<CVDisplayLinkRef>(display),&stamp,&stamp,0,&flags,display->context) == kCVReturnSuccess);
        assert(posted.size() == 2);
        CGEventSetLocation(event,{600,10});
        assert(effects.scroll_event(event,NSProcessInfo.processInfo.systemUptime));
        assert((selected_displays == std::vector<CGDirectDisplayID>{42,99}));
        CFRelease(event);
    }
    for (bool *failure : {&fail_display_observer, &fail_display_create, &fail_display_callback, &fail_display_start}) {
        MacEffects effects(config); clear_events(); *failure = true;
        assert(!wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        assert(!effects.error().empty() && posted.empty());
        effects.cancel(); *failure = false;
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        frame(); assert(posted.size() == 1);
    }
    {
        MacEffects effects(config); clear_events();
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        nominal_period = {0,0,kCVTimeIsIndefinite}; frame(0);
        assert(posted.empty());
        assert(!effects.tick(NSProcessInfo.processInfo.systemUptime) && !effects.error().empty());
        effects.cancel(); assert(!display->running);
        nominal_period = {1,60,0};
    }
    assert(!display);
}

void ordered_scroll_modifiers() {
    Config config; config.scroll.reverse = false;
    {
        MacEffects effects(config); clear_events();
        assert(effects.modifiers_changed(command));
        assert(wheel_input(effects,1,0,command,NSProcessInfo.processInfo.systemUptime));
        // The global snapshot can be newer than the last delivered tap event.
        // Neither a poll nor a display frame may apply this undelivered release.
        live_flags = 0;
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
        frame(1.0/60);
        assert(posted.size() == 2);
        assert(integer(captured(0,kCGHIDEventTap,29,8),132) == 1);
        assert(integer(captured(1,kCGHIDEventTap,29,8),132) == 2);
        assert(effects.modifiers_changed(0));
        assert(integer(captured(2,kCGHIDEventTap,29,8),132) == 4);
        frame(1.0/60);
        captured(3,kCGSessionEventTap,kCGEventScrollWheel);
    }
    {
        MacEffects effects(config); clear_events(); live_flags = 0;
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        live_flags = kCGEventFlagMaskCommand;
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
        frame(1.0/60);
        assert(posted.size() == 1);
        captured(0,kCGSessionEventTap,kCGEventScrollWheel);
        // Delivered Command press intentionally discards the remaining motion.
        assert(effects.modifiers_changed(command) && effects.idle() && !display->running);
    }
    live_flags = 0;
}

void display_topology_and_callback_shutdown() {
    Config config; config.scroll.reverse = false;
    {
        MacEffects effects(config); clear_events(); selected_displays.clear();
        assert(wheel_input(effects,1,0,command,NSProcessInfo.processInfo.systemUptime));
        frame(1.0/60);
        assert(posted.size() == 2 && display_reconfiguration);
        const auto creations = display_creations;
        // Mode changes retain the link. Add/remove rebuild its active-display
        // set on the owner loop and close the old pinch exactly once.
        display_reconfiguration(42,kCGDisplaySetModeFlag,display_reconfiguration_context);
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime) && display_creations == creations);
        display_reconfiguration(42,kCGDisplayRemoveFlag,display_reconfiguration_context);
        frame(1.0/60);
        assert(posted.size() == 2); // Old-link callbacks stop advancing immediately.
        assert(effects.tick(NSProcessInfo.processInfo.systemUptime));
        assert(display_creations == creations + 1 && effects.idle() && !display->running);
        assert(posted.size() == 3 && integer(captured(2,kCGHIDEventTap,29,8),132) == 8);
        const auto selections = selected_displays.size();
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        assert(selected_displays.size() == selections + 1); // Reselect even the same display ID.
        frame(1.0/60);
        captured(3,kCGSessionEventTap,kCGEventScrollWheel);
        display_reconfiguration(99,kCGDisplayAddFlag,display_reconfiguration_context);
        // New input first processes topology cancellation, then queues its own
        // motion; it is not accidentally discarded by the later animate call.
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        assert(display_creations == creations + 2 && display->running);
        frame(1.0/60);
        captured(4,kCGSessionEventTap,kCGEventScrollWheel);
    }
    assert(!display && !display_reconfiguration && !display_reconfiguration_context);
    {
        MacEffects effects(config); clear_events();
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        display_reconfiguration(42,kCGDisplayRemoveFlag,display_reconfiguration_context);
        fail_display_create = true;
        assert(!effects.tick(NSProcessInfo.processInfo.systemUptime) && !effects.error().empty());
        assert(!display && effects.idle());
        effects.cancel(); fail_display_create = false;
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        frame(1.0/60);
        assert(posted.size() == 1);
    }
    {
        MacEffects effects(config); clear_events();
        assert(wheel_input(effects,1,0,0,NSProcessInfo.processInfo.systemUptime));
        {
            std::lock_guard lock(post_gate_mutex);
            block_callback_post = true; callback_post_reached = false; display_stopping = false;
        }
        display->frame_thread = std::thread([] {
            CVTimeStamp stamp{}; CVOptionFlags flags = 0;
            display->callback(reinterpret_cast<CVDisplayLinkRef>(display),&stamp,&stamp,0,&flags,display->context);
        });
        {
            std::unique_lock lock(post_gate_mutex);
            assert(post_gate.wait_for(lock,std::chrono::seconds(2),[] { return callback_post_reached; }));
        }
        // The callback holds scroll_mutex while posting. Stop waits for it to
        // return; cancel must reach Stop without first taking scroll_mutex.
        effects.cancel();
        assert(effects.idle() && !display->running && posted.size() == 1);
        {
            std::lock_guard lock(post_gate_mutex);
            block_callback_post = false;
        }
    }
    assert(!display && !display_reconfiguration);
}

void mouse_keyboard_consumer() {
    MacEffects effects(Config{});
    for (Button button : {Button::left, Button::right, Button::middle, Button::rear_side, Button::front_side}) {
        clear_events(); auto value = action(ActionType::original_click); value.button = button;
        assert(effects.execute(value) && posted.size() == 2);
        const int down = button == Button::left ? kCGEventLeftMouseDown :
            button == Button::right ? kCGEventRightMouseDown : kCGEventOtherMouseDown;
        const int up = button == Button::left ? kCGEventLeftMouseUp :
            button == Button::right ? kCGEventRightMouseUp : kCGEventOtherMouseUp;
        mouse_click(0,down,unsigned(button)-1);
        mouse_click(1,up,unsigned(button)-1);
    }
    clear_events();
    assert(effects.execute(action(ActionType::middle_click)) && posted.size() == 2);
    mouse_click(0,kCGEventOtherMouseDown,2);
    mouse_click(1,kCGEventOtherMouseUp,2);
    for (const auto &[modifiers, expected] : {
            std::pair<uint32_t,CGEventFlags>{0,0},
            {command | shift,kCGEventFlagMaskCommand | kCGEventFlagMaskShift},
            {control | option | fn,kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskSecondaryFn}}) {
        clear_events();
        auto key = action(ActionType::keyboard_shortcut);
        key.action.key = "escape"; key.action.modifiers = modifiers;
        assert(effects.execute(key) && posted.size() == 3);
        for (size_t index : {size_t(0), size_t(1)}) keyboard_event(index,53,expected);
        captured(2,kCGSessionEventTap,kCGEventNull);
    }
    clear_events();
    auto unavailable = action(ActionType::keyboard_shortcut); unavailable.action.key = "not-a-key";
    assert(!effects.execute(unavailable) && posted.empty() && !effects.error().empty());
    for (const auto &value : {std::pair{ActionType::brightness_down,3}, std::pair{ActionType::brightness_up,2},
        std::pair{ActionType::previous_track,20}, std::pair{ActionType::play_pause,16},
        std::pair{ActionType::next_track,19}, std::pair{ActionType::mute,7},
        std::pair{ActionType::volume_down,1}, std::pair{ActionType::volume_up,0}}) {
        clear_events(); assert(effects.execute(action(value.first)) && posted.size() == 2);
        for (size_t index : {size_t(0),size_t(1)}) {
            NSEvent *event = [NSEvent eventWithCGEvent:captured(index,kCGSessionEventTap,NSEventTypeSystemDefined)];
            assert(event && event.type == NSEventTypeSystemDefined && event.subtype == 8);
            assert(event.data1 == ((value.second << 16) | (index == 0 ? 0xa00 : 0xb00)));
            assert(event.data2 == -1 && event.modifierFlags == 0);
        }
    }
}
}

int main() { @autoreleasepool {
    // Fail closed before constructing MacEffects if link interposition did not
    // select the executable's safe substitutes, including dlsym-based CGS reads.
    assert(dlsym(RTLD_DEFAULT,"CGEventPost") == reinterpret_cast<void *>(&CGEventPost));
    assert(dlsym(RTLD_DEFAULT,"AXIsProcessTrusted") == reinterpret_cast<void *>(&AXIsProcessTrusted));
    assert(dlsym(RTLD_DEFAULT,"CGPreflightPostEventAccess") == reinterpret_cast<void *>(&CGPreflightPostEventAccess));
    assert(dlsym(RTLD_DEFAULT,"CGEventSourceFlagsState") == reinterpret_cast<void *>(&CGEventSourceFlagsState));
    assert(dlsym(RTLD_DEFAULT,"CGSMainConnectionID") == reinterpret_cast<void *>(&CGSMainConnectionID));
    assert(dlsym(RTLD_DEFAULT,"CGSCopySpaces") == reinterpret_cast<void *>(&CGSCopySpaces));
    assert(dlsym(RTLD_DEFAULT,"CGSGetSymbolicHotKeyValue") == reinterpret_cast<void *>(&CGSGetSymbolicHotKeyValue));
    assert(dlsym(RTLD_DEFAULT,"CGSIsSymbolicHotKeyEnabled") == reinterpret_cast<void *>(&CGSIsSymbolicHotKeyEnabled));
    assert(dlsym(RTLD_DEFAULT,"CGSSetSymbolicHotKeyValue") == reinterpret_cast<void *>(&CGSSetSymbolicHotKeyValue));
    assert(dlsym(RTLD_DEFAULT,"CGSSetSymbolicHotKeyEnabled") == reinterpret_cast<void *>(&CGSSetSymbolicHotKeyEnabled));
    assert(dlsym(RTLD_DEFAULT,"CVDisplayLinkCreateWithActiveCGDisplays") == reinterpret_cast<void *>(&CVDisplayLinkCreateWithActiveCGDisplays));
    assert(dlsym(RTLD_DEFAULT,"CVDisplayLinkSetCurrentCGDisplay") == reinterpret_cast<void *>(&CVDisplayLinkSetCurrentCGDisplay));
    assert(dlsym(RTLD_DEFAULT,"CGGetDisplaysWithPoint") == reinterpret_cast<void *>(&CGGetDisplaysWithPoint));
    assert(dlsym(RTLD_DEFAULT,"CGDisplayBounds") == reinterpret_cast<void *>(&CGDisplayBounds));
    assert(dlsym(RTLD_DEFAULT,"AXUIElementCopyElementAtPosition") == reinterpret_cast<void *>(&AXUIElementCopyElementAtPosition));
    assert(dlsym(RTLD_DEFAULT,"CVDisplayLinkStart") == reinterpret_cast<void *>(&CVDisplayLinkStart));
    assert(dlsym(RTLD_DEFAULT,"CGDisplayRegisterReconfigurationCallback") == reinterpret_cast<void *>(&CGDisplayRegisterReconfigurationCallback));
    assert(dlsym(RTLD_DEFAULT,"CGDisplayRemoveReconfigurationCallback") == reinterpret_cast<void *>(&CGDisplayRemoveReconfigurationCallback));
    symbolic_hotkeys(); navigation_and_zoom(); raw_dock_updates_are_coalesced();
    continuous_dock(); dock_axis_and_completion_edges();
    system_pointer_scale();
    high_rate_output_does_not_query_permissions();
    mouse_keyboard_consumer(); wheel(); application_lookup_once_per_tick_sequence(); display_cadence_and_failure();
    ordered_scroll_modifiers(); display_topology_and_callback_shutdown();
    clear_events(); permission = false;
    { MacEffects effects(Config{}); assert(effects.execute(action(ActionType::back))); assert(posted.size()==2); }
    assert(post_calls > 40 && accessibility_calls == 0 && preflight_calls == 0);
    clear_events();
    capability_queries_report_permissions();
    std::puts("MacEffects event construction tests passed (CGEventPost/TCC/Spaces/hotkey stubs; no real event posting)");
} }
