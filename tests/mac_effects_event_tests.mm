// SPDX-License-Identifier: MIT
// The executable supplies local CGEventPost/TCC/CGS symbols. No real events are
// posted, no TCC check/prompt is made, and hotkey writes affect a test map only.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "../src/mac_effects.hpp"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <initializer_list>
#include <limits>
#include <map>
#include <utility>
#include <vector>
#include <unistd.h>

using namespace mc203se::input;
namespace {
struct Posted { CGEventTapLocation tap; CGEventRef event; };
std::vector<Posted> posted;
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
}

extern "C" {
// Strong definitions in this executable bind calls from mac_effects.mm here.
Boolean AXIsProcessTrusted(void) { ++accessibility_calls; return permission; }
bool CGPreflightPostEventAccess(void) { ++preflight_calls; return permission; }
CGEventFlags CGEventSourceFlagsState(CGEventSourceStateID) { return live_flags; }
void CGEventPost(CGEventTapLocation tap, CGEventRef event) {
    assert(event);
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
        for (size_t index : {size_t(0),size_t(1)}) {
            auto event = captured(index,kCGSessionEventTap,index == 0 ? kCGEventKeyDown : kCGEventKeyUp);
            assert(CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode) == id+400);
            assert(CGEventGetFlags(event) == 0xa00000);
        }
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
    }
    clear_events();
    assert(effects.execute(action(ActionType::smart_zoom)) && posted.size() == 1);
    assert([NSEvent eventWithCGEvent:captured(0, kCGHIDEventTap, 29, 22)].type == NSEventTypeSmartMagnify);

    clear_events(); live_flags = kCGEventFlagMaskCommand;
    const double time = NSProcessInfo.processInfo.systemUptime;
    assert(effects.scroll(1, 0, command, time) && posted.size() == 2);
    auto begin = captured(0, kCGHIDEventTap, 29, 8);
    auto change = captured(1, kCGHIDEventTap, 29, 8);
    assert(integer(begin, 132) == 1 && number(begin, 113) == 0);
    assert(integer(change, 132) == 2 && std::abs(number(change, 113) - .02) < 1e-6);
    live_flags = 0;
    assert(effects.tick(time + .01) && posted.size() == 3);
    assert(integer(captured(2, kCGHIDEventTap, 29, 8), 132) == 8);
    assert(effects.idle());

    Config smooth; smooth.scroll.smooth = true;
    effects.configure(smooth); clear_events(); live_flags = kCGEventFlagMaskCommand;
    const double next_time = NSProcessInfo.processInfo.systemUptime;
    assert(effects.scroll(1,0,command,next_time) && posted.size() == 1);
    assert(integer(captured(0,kCGHIDEventTap,29,8),132) == 1);
    assert(effects.tick(next_time + .01) && posted.size() == 2);
    change = captured(1,kCGHIDEventTap,29,8);
    assert(integer(change,132) == 2 && number(change,113) > 0 && number(change,113) < .02);
    live_flags = 0;
    assert(effects.tick(next_time + .02) && posted.size() == 3);
    assert(integer(captured(2,kCGHIDEventTap,29,8),132) == 8 && effects.idle());
}

void continuous_dock() {
    MacEffects effects(Config{});
    for (bool horizontal : {true, false}) {
        clear_events();
        auto begin = action(ActionType::mission_control_spaces, Phase::begin,
                            horizontal ? 20 : 0, horizontal ? 0 : 20);
        assert(effects.execute(begin) && posted.size() == 2);
        auto event = captured(0, kCGSessionEventTap, 30, 23);
        captured(1, kCGSessionEventTap, 29);
        const int axis = horizontal ? 1 : 2;
        assert(integer(event, 132) == 1 && integer(event, 134) == 1);
        assert(number(event, 123) == axis && number(event, 165) == axis && number(event, 136) == 1);
        const double encoded = axis * double(std::numeric_limits<float>::denorm_min());
        assert(number(event, 119) == encoded && number(event, 139) == encoded);
        const double origin = number(event, 124);
        assert(horizontal ? origin < 0 : origin > 0);
        const float as_float = origin; uint32_t bits = 0;
        std::memcpy(&bits, &as_float, sizeof(bits));
        assert(integer(event, 135) == bits);
        clear_events();
        assert(effects.execute(action(ActionType::mission_control_spaces, Phase::change,
                                      horizontal ? 10 : 0, horizontal ? 0 : 10)));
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
        assert(posted.size() == 2 && integer(captured(0, kCGSessionEventTap, 30, 23), 132) == 4);
        assert(effects.idle());
    }
    assert(space_queries == 2);
    clear_events();
    assert(effects.execute(action(ActionType::mission_control_spaces, Phase::begin, 20, 0)));
    clear_events(); effects.cancel();
    assert(posted.size() == 2 && integer(captured(0, kCGSessionEventTap, 30, 23), 132) == 8);
    assert(effects.idle());
}

void wheel() {
    struct Input { int v, h; uint32_t modifiers; };
    const Input inputs[] = {{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},
                            {1,0,shift},{-1,0,shift},{1,-1,0}};
    for (unsigned speed : {1u,7u}) for (bool reverse : {false,true}) for (const auto &input : inputs) {
        Config config; config.scroll.smooth = true; config.scroll.speed = speed;
        config.scroll.reverse = reverse;
        MacEffects effects(config);
        clear_events(); live_flags = input.modifiers == shift ? kCGEventFlagMaskShift : 0;
        const double time = NSProcessInfo.processInfo.systemUptime;
        assert(effects.scroll(input.v,input.h,input.modifiers,time) && posted.empty());
        assert(effects.tick(time + .01) && posted.size() == 1);
        auto event = captured(0,kCGSessionEventTap,kCGEventScrollWheel);
        double v = input.v, h = input.h;
        if (reverse) { v = -v; h = -h; }
        if (input.modifiers == shift) { h += v; v = 0; }
        const double pixels = (speed + 1) * 10.0 * .01 / .09;
        v *= pixels; h *= pixels;
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventScrollPhase) == kCGScrollPhaseBegan);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventPointDeltaAxis1) == std::llround(v));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventPointDeltaAxis2) == std::llround(h));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1) == int64_t(v / 8));
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2) == int64_t(h / 8));
        assert(std::abs(CGEventGetDoubleValueField(event,kCGScrollWheelEventFixedPtDeltaAxis1) - v / 8) < .0001);
        assert(std::abs(CGEventGetDoubleValueField(event,kCGScrollWheelEventFixedPtDeltaAxis2) - h / 8) < .0001);
        assert(!(CGEventGetFlags(event) & kCGEventFlagMaskShift));
        CFDataRef data = CGEventCreateData(nullptr,event); assert(data);
        CGEventRef copy = CGEventCreateFromData(nullptr,data); assert(copy);
        for (int f : {11,12,88,93,94,96,97,99,123})
            assert(integer(copy,f) == integer(event,f));
        CFRelease(copy); CFRelease(data);
        clear_events(); effects.cancel();
        assert(posted.size() == 1 && CGEventGetIntegerValueField(captured(0,kCGSessionEventTap,
            kCGEventScrollWheel),kCGScrollWheelEventScrollPhase) == kCGScrollPhaseCancelled);
    }
    for (bool reverse : {false,true}) {
        Config config; config.scroll.reverse = reverse; config.scroll.zoom_modifier = false;
        MacEffects effects(config);
        clear_events(); live_flags = kCGEventFlagMaskShift | kCGEventFlagMaskCommand;
        assert(effects.scroll(2,-1,shift | command,NSProcessInfo.processInfo.systemUptime));
        assert(posted.size() == 1);
        auto event = captured(0,kCGSessionEventTap,kCGEventScrollWheel);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1) == 0);
        assert(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2) == (reverse ? -1 : 1));
        assert(CGEventGetFlags(event) & kCGEventFlagMaskCommand);
        assert(!(CGEventGetFlags(event) & kCGEventFlagMaskShift));
        assert(effects.idle());
    }
    live_flags = 0;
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
        assert(CGEventGetIntegerValueField(captured(0,kCGSessionEventTap,down),kCGMouseEventButtonNumber) == unsigned(button)-1);
        assert(CGEventGetIntegerValueField(captured(1,kCGSessionEventTap,up),kCGMouseEventButtonNumber) == unsigned(button)-1);
    }
    clear_events();
    assert(effects.execute(action(ActionType::middle_click)) && posted.size() == 2);
    assert(CGEventGetIntegerValueField(captured(0,kCGSessionEventTap,kCGEventOtherMouseDown),kCGMouseEventButtonNumber) == 2);
    captured(1,kCGSessionEventTap,kCGEventOtherMouseUp);
    clear_events();
    auto key = action(ActionType::keyboard_shortcut); key.action.key = "escape"; key.action.modifiers = command | shift;
    assert(effects.execute(key) && posted.size() == 3);
    for (size_t index : {size_t(0), size_t(1)}) {
        auto event = captured(index,kCGSessionEventTap,index == 0 ? kCGEventKeyDown : kCGEventKeyUp);
        assert(CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode) == 53);
        assert(CGEventGetFlags(event) == (kCGEventFlagMaskCommand | kCGEventFlagMaskShift));
    }
    captured(2,kCGSessionEventTap,kCGEventNull);
    for (const auto &value : {std::pair{ActionType::brightness_down,3}, std::pair{ActionType::brightness_up,2},
        std::pair{ActionType::previous_track,20}, std::pair{ActionType::play_pause,16},
        std::pair{ActionType::next_track,19}, std::pair{ActionType::mute,7},
        std::pair{ActionType::volume_down,1}, std::pair{ActionType::volume_up,0}}) {
        clear_events(); assert(effects.execute(action(value.first)) && posted.size() == 2);
        for (size_t index : {size_t(0),size_t(1)}) {
            NSEvent *event = [NSEvent eventWithCGEvent:captured(index,kCGSessionEventTap,NSEventTypeSystemDefined)];
            assert(event.subtype == 8 && event.data1 == ((value.second << 16) | (index == 0 ? 0xa00 : 0xb00)));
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
    symbolic_hotkeys(); navigation_and_zoom(); continuous_dock(); mouse_keyboard_consumer(); wheel();
    clear_events(); permission = false;
    { MacEffects effects(Config{}); assert(!effects.execute(action(ActionType::back))); assert(posted.empty()); }
    assert(post_calls > 40 && accessibility_calls > 0 && preflight_calls > 0);
    clear_events();
    std::puts("MacEffects event construction tests passed (CGEventPost/TCC/Spaces/hotkey stubs; no real event posting)");
} }
