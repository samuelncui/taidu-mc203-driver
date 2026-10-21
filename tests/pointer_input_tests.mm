// SPDX-License-Identifier: MIT
// Real CG event construction and recognizer; local registry/tap symbols create
// an inert Mach port. Posting is intercepted; no system tap, TCC prompt or USB.
#include "../src/pointer_input.hpp"
#import <IOKit/IOKitLib.h>
#include <cassert>
#include <cstdio>
#include <dlfcn.h>
#include <vector>
using namespace mc203se::input;
namespace {
double time_now = 1000;
double clock_now() { return time_now; }
bool permission = true, enabled = false, effect_ok = true, matching_vendor = true;
unsigned candidates = 1, cursor = 0, tap_creations = 0, wheel_calls = 0;
uint64_t target = 12345;
std::vector<Effect> effects;
std::vector<uint32_t> modifier_changes;
std::vector<int64_t> released_buttons;
Config drag_config() {
    Config c; c.buttons[2] = ButtonMode::remap;
    c.scroll.horizontal_modifier = c.scroll.zoom_modifier = false;
    c.bindings = {{Button::middle,Trigger::click,1,0,{}, {ActionType::back,{},0}},
        {Button::middle,Trigger::hold,1,0,{}, {ActionType::mission_control,{},0}},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::mission_control_spaces,{},0}}};
    return c;
}
Config native_config() {
    Config c; c.scroll.smooth = c.scroll.reverse = c.scroll.horizontal_modifier = c.scroll.zoom_modifier = false; return c;
}
PointerInput input() {
    effects.clear(); modifier_changes.clear(); released_buttons.clear(); effect_ok = true;
    return PointerInput([](const Effect &effect) { effects.push_back(effect); return effect_ok; },
        [](CGEventRef event, double time) { assert(CGEventGetType(event) == kCGEventScrollWheel && time == time_now); ++wheel_calls; return true; },
        [](uint32_t value) { modifier_changes.push_back(value); return true; },clock_now);
}
CGEventRef event(CGEventType type, int button = 5, int x = 0, int y = 0, CGEventFlags flags = 0) {
    auto result = CGEventCreate(nullptr); assert(result);
    CGEventSetType(result,type);
    CGEventSetIntegerValueField(result,kCGMouseEventButtonNumber,button);
    CGEventSetIntegerValueField(result,kCGMouseEventDeltaX,x);
    CGEventSetIntegerValueField(result,kCGMouseEventDeltaY,y);
    CGEventSetFlags(result,flags);
    return result;
}
CGEventRef send(PointerInput &input, CGEventType type, int button = 5, int x = 0, int y = 0,
                uint64_t sender = 12345, CGEventFlags flags = 0) {
    auto value = event(type,button,x,y,flags);
    time_now += .01;
    auto result = input.process(value,sender,time_now);
    // Retain the input when callers need to inspect rewritten event fields.
    if (!result) CFRelease(value);
    return result;
}
bool ready(PointerInput &input, const Config &config) {
    if (input.ready(config)) return true;
    auto value = event(kCGEventMouseMoved,0);
    assert(input.process(value,target,time_now) == value); CFRelease(value);
    return input.ready(config);
}
void release(CGEventRef event) { assert(event); CFRelease(event); }
}
extern "C" {
Boolean AXIsProcessTrusted(void) { return permission; }
CFTypeRef CGEventCopyIOHIDEvent(CGEventRef) { return nullptr; }
uint64_t IOHIDEventGetSenderID(CFTypeRef) { return 0; }
kern_return_t IOServiceGetMatchingServices(mach_port_t, CFDictionaryRef dictionary, io_iterator_t *iterator) {
    CFRelease(dictionary); cursor = 0; *iterator = 99; return KERN_SUCCESS;
}
io_object_t IOIteratorNext(io_iterator_t iterator) { assert(iterator == 99); return cursor < candidates ? 100 + cursor++ : 0; }
kern_return_t IOObjectRelease(io_object_t) { return KERN_SUCCESS; }
kern_return_t IORegistryEntryGetRegistryEntryID(io_registry_entry_t entry, uint64_t *id) {
    *id = target + entry - 100; return KERN_SUCCESS;
}
CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t, CFStringRef key, CFAllocatorRef, IOOptionBits) {
    if (CFEqual(key,CFSTR("Product"))) return CFRetain(CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"));
    int64_t value = CFEqual(key,CFSTR("VendorID")) ? (matching_vendor ? 0x16c0 : 0x1234) : CFEqual(key,CFSTR("ProductID")) ? 0x27da :
        CFEqual(key,CFSTR("PrimaryUsagePage")) ? 1 : 2;
    return CFNumberCreate(nullptr,kCFNumberSInt64Type,&value);
}
CFMachPortRef CGEventTapCreate(CGEventTapLocation location, CGEventTapPlacement placement, CGEventTapOptions options,
                            CGEventMask mask, CGEventTapCallBack, void *) {
    assert(location == kCGHIDEventTap && placement == kCGHeadInsertEventTap && options == kCGEventTapOptionDefault);
    assert(mask & CGEventMaskBit(kCGEventFlagsChanged)); assert(mask & CGEventMaskBit(kCGEventScrollWheel));
    ++tap_creations; enabled = true;
    return CFMachPortCreate(nullptr,[](CFMachPortRef,void *,CFIndex,void *){},nullptr,nullptr);
}
void CGEventTapEnable(CFMachPortRef, bool state) { enabled = state; }
bool CGEventTapIsEnabled(CFMachPortRef) { return enabled; }
void CGEventPost(CGEventTapLocation location, CGEventRef event) {
    assert(location == kCGSessionEventTap && CGEventGetType(event) == kCGEventOtherMouseUp);
    released_buttons.push_back(CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber));
}
}
namespace {
void readiness_and_configuration() {
    auto p = input(); const auto native = native_config();
    const unsigned before = tap_creations;
    assert(p.ready(native) && tap_creations == before); // No TCC needed.
    permission = false; assert(!p.ready(drag_config())); permission = true;
    matching_vendor = false; assert(!p.ready(drag_config())); matching_vendor = true;
    target = 0; assert(!p.ready(drag_config())); target = 12345;
    candidates = 0; assert(!p.ready(drag_config()));
    candidates = 2; assert(!p.ready(drag_config()));
    candidates = 1; assert(!p.ready(drag_config()));
    release(send(p,kCGEventMouseMoved,0,0,0,0)); assert(!p.ready(drag_config()));
    assert(ready(p,drag_config()));
    // Installing the observer before a prepare ack must not arm recognition.
    release(send(p,kCGEventOtherMouseDown)); assert(effects.empty() && p.idle());
    p.configure(drag_config());
    assert(!send(p,kCGEventOtherMouseDown));
    bool rejected = false; try { p.configure(native); } catch (const std::logic_error &) { rejected = true; }
    assert(rejected);
    assert(!send(p,kCGEventOtherMouseUp));
    assert(effects.size() == 1 && effects[0].action.type == ActionType::back);
    assert(p.idle()); p.configure(native); assert(!enabled);
}
void registry_changes_invalidate_readiness() {
    for (unsigned count : {0u, 2u}) {
        auto p = input(); auto c = drag_config();
        assert(ready(p,c)); p.configure(c);
        candidates = count;
        time_now += .51;
        assert(!p.tick(time_now) && !p.ready(c));
        p.stop(); candidates = 1;
    }
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    ++target; time_now += .51;
    assert(!p.ready(c)); p.stop(); --target;
}
void ordered_gesture_and_source_units() {
    auto p = input(); assert(ready(p,drag_config())); p.configure(drag_config());
    release(send(p,kCGEventOtherMouseDown,5,0,0,0)); // Synthetic source ignored.
    release(send(p,kCGEventOtherMouseDown,5,0,0,999));
    assert(effects.empty() && p.idle());
    // Existing native drag types remain intact when the hold belongs to a
    // different mouse; only this virtual sender's marker drags are rewritten.
    auto native_drag = send(p,kCGEventLeftMouseDragged,0,2);
    assert(CGEventGetType(native_drag) == kCGEventLeftMouseDragged); release(native_drag);
    assert(!send(p,kCGEventOtherMouseDown));
    for (int dx : {4,3}) {
        auto move = send(p,kCGEventOtherMouseDragged,5,dx);
        assert(CGEventGetType(move) == kCGEventMouseMoved); release(move);
    }
    assert(effects.empty());
    release(send(p,kCGEventOtherMouseDragged,5,1));
    assert(effects.size() == 1 && effects[0].phase == Phase::begin && effects[0].x == 8);
    // These are already macOS pointer deltas. No raw count, DPI or ratio enters
    // the path; axis-only begin precedes the first genuine change event.
    release(send(p,kCGEventOtherMouseDragged,5,40));
    assert(effects.size() == 2 && effects[1].phase == Phase::change && effects[1].x == 40);
    release(send(p,kCGEventOtherMouseDragged,5,-20,0,999)); assert(effects.size() == 2);
    assert(!send(p,kCGEventOtherMouseUp));
    assert(effects.size() == 3 && effects.back().phase == Phase::end && p.idle());
}
void native_collision_and_fallback() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    release(send(p,kCGEventOtherMouseDown,2)); // A daemon-native front->middle.
    assert(!send(p,kCGEventOtherMouseDown,5));
    auto move = send(p,kCGEventOtherMouseDragged,5,20);
    assert(CGEventGetType(move) == kCGEventOtherMouseDragged);
    assert(CGEventGetIntegerValueField(move,kCGMouseEventButtonNumber) == 2); release(move);
    assert(!send(p,kCGEventOtherMouseUp,5)); assert(!p.idle());
    release(send(p,kCGEventOtherMouseUp,2)); assert(p.idle());
    // Context-only remap falls back to its original application button. The
    // explicit native modes retain their real HID state in the daemon.
    c.bindings = {{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
    p.configure(c); effects.clear();
    auto down = send(p,kCGEventOtherMouseDown,5);
    assert(CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 2); release(down);
    move = send(p,kCGEventOtherMouseDragged,5,12);
    assert(CGEventGetType(move) == kCGEventOtherMouseDragged && CGEventGetIntegerValueField(move,kCGMouseEventButtonNumber) == 2); release(move);
    auto up = send(p,kCGEventOtherMouseUp,5);
    assert(CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber) == 2); release(up);
    assert(effects.empty() && p.idle());
    // A native source and an unclaimed marker can share the same target.
    // Applications must see one down, a continuous hold, and one final up.
    release(send(p,kCGEventOtherMouseDown,2));
    assert(!send(p,kCGEventOtherMouseDown,5));
    assert(!send(p,kCGEventOtherMouseUp,2));
    move = send(p,kCGEventMouseMoved,0,12);
    assert(CGEventGetType(move) == kCGEventOtherMouseDragged &&
        CGEventGetIntegerValueField(move,kCGMouseEventButtonNumber) == 2); release(move);
    release(send(p,kCGEventOtherMouseUp,5)); assert(p.idle());
    release(send(p,kCGEventOtherMouseDown,5));
    assert(!send(p,kCGEventOtherMouseDown,2));
    assert(!send(p,kCGEventOtherMouseUp,5));
    release(send(p,kCGEventOtherMouseUp,2)); assert(p.idle());
}
void fallback_cleanup_preserves_native_holds() {
    for (bool native_held : {false,true}) {
        auto p = input(); auto c = drag_config();
        c.bindings = {{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(ready(p,c)); p.configure(c);
        release(send(p,kCGEventOtherMouseDown,5));
        if (native_held) assert(!send(p,kCGEventOtherMouseDown,2));
        p.stop();
        assert(released_buttons.size() == (native_held ? 0u : 1u));
        if (!native_held) assert(released_buttons[0] == 2);
        assert(p.idle());
    }
}
void modifiers_wheel_failure_and_restart() {
    auto p = input(); auto c = drag_config(); c.scroll.smooth = true;
    assert(ready(p,c)); p.configure(c);
    assert(!send(p,kCGEventOtherMouseDown));
    release(send(p,kCGEventFlagsChanged,0,0,0,0,kCGEventFlagMaskCommand));
    assert(modifier_changes.back() == command);
    auto wheel = event(kCGEventScrollWheel);
    assert(!p.process(wheel,target,time_now)); assert(wheel_calls == 1); CFRelease(wheel);
    wheel = event(kCGEventScrollWheel);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventIsContinuous,1);
    assert(p.process(wheel,target,time_now) == wheel); CFRelease(wheel); assert(wheel_calls == 1);
    effect_ok = false;
    time_now += .3; assert(!p.tick(time_now));
    assert(!p.error().empty() && !p.ready(c));
    p.stop(); assert(p.idle()); effect_ok = true;
    assert(ready(p,c)); p.configure(c); effects.clear();
    assert(!send(p,kCGEventOtherMouseDown)); assert(!send(p,kCGEventOtherMouseUp));
    assert(effects.size() == 1 && effects[0].action.type == ActionType::back);
    enabled = false; assert(!p.ready(c)); p.stop();
}
}
int main() { @autoreleasepool {
    assert(dlsym(RTLD_DEFAULT,"CGEventCopyIOHIDEvent") == reinterpret_cast<void *>(&CGEventCopyIOHIDEvent));
    assert(dlsym(RTLD_DEFAULT,"IOHIDEventGetSenderID") == reinterpret_cast<void *>(&IOHIDEventGetSenderID));
    readiness_and_configuration(); registry_changes_invalidate_readiness();
    ordered_gesture_and_source_units(); native_collision_and_fallback(); fallback_cleanup_preserves_native_holds();
    modifiers_wheel_failure_and_restart();
    std::puts("pointer input tests passed (real CG ingress/recognizer, inert tap/registry, intercepted cleanup posting)");
} }
