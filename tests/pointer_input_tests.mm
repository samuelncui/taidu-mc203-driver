// SPDX-License-Identifier: MIT
// Real CG event construction and recognizer; local registry/tap symbols create
// an inert Mach port. HID ingress uses captured manager callbacks and fake
// values. Posting is intercepted; no system tap, TCC prompt or USB.
#include "../src/pointer_input.hpp"
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#include <cassert>
#include <cstdio>
#include <dlfcn.h>
#include <vector>
#include <utility>
#include <initializer_list>
using namespace mc203se::input;
namespace {
double time_now = 1000;
double clock_now() { return time_now; }
bool permission = true, enabled = false, effect_ok = true, matching_vendor = true;
unsigned candidates = 1, cursor = 0, tap_creations = 0, wheel_calls = 0;
uint64_t target = 12345;
CGEventTapCallBack tap_callback = nullptr;
void *tap_context = nullptr, *value_context = nullptr, *removal_context = nullptr;
IOHIDValueCallback value_callback = nullptr;
IOHIDDeviceCallback removal_callback = nullptr;
uint64_t callback_sender = 0;
unsigned hid_candidates = 1, manager_opens = 0, manager_closes = 0;
bool manager_scheduled = false, hid_aliases = false;
CFMutableDictionaryRef hid_devices[3]{};
struct HIDElement { IOHIDDeviceRef device; uint32_t usage, page; bool relative = true; };
struct HIDValue { HIDElement element; uint64_t timestamp; CFIndex state; };
IOHIDDeviceRef hid_device(unsigned index = 0) {
    if (!hid_devices[index]) {
        auto dictionary = CFDictionaryCreateMutable(nullptr,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(dictionary,CFSTR("Product"),index == 1 ? CFSTR("Unrelated mouse") : CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"));
        for (auto [key, number] : std::initializer_list<std::pair<CFStringRef,int>>{
            {CFSTR("TestIdentity"),int(index)},{CFSTR("VendorID"),0x16c0},{CFSTR("ProductID"),0x27da},
            {CFSTR("PrimaryUsagePage"),1},{CFSTR("PrimaryUsage"),2}}) {
            auto value = CFNumberCreate(nullptr,kCFNumberIntType,&number);
            CFDictionarySetValue(dictionary,key,value); CFRelease(value);
        }
        hid_devices[index] = dictionary;
    }
    return reinterpret_cast<IOHIDDeviceRef>(hid_devices[index]);
}
int64_t number(CFDictionaryRef dictionary, CFStringRef key) {
    int64_t result = -1;
    auto value = static_cast<CFNumberRef>(CFDictionaryGetValue(dictionary,key));
    assert(value && CFGetTypeID(value) == CFNumberGetTypeID());
    assert(CFNumberGetValue(value,kCFNumberSInt64Type,&result)); return result;
}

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
    effects.clear(); modifier_changes.clear(); released_buttons.clear(); effect_ok = true; wheel_calls = 0;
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
CGEventRef dispatch(CGEventRef value, uint64_t sender) {
    assert(tap_callback && enabled);
    callback_sender = sender;
    auto result = tap_callback(reinterpret_cast<CGEventTapProxy>(uintptr_t(1)),CGEventGetType(value),value,tap_context);
    callback_sender = 0;
    return result;
}
CGEventRef send(PointerInput &, CGEventType type, int button = 5, int x = 0, int y = 0,
                uint64_t sender = 12345, CGEventFlags flags = 0) {
    auto value = event(type,button,x,y,flags);
    time_now += .01;
    auto result = dispatch(value,sender);
    // Retain the input when callers need to inspect rewritten event fields.
    if (!result) CFRelease(value);
    return result;
}
bool ready(PointerInput &input, const Config &config) {
    return input.ready(config);
}
void release(CGEventRef event) { assert(event); CFRelease(event); }
}
extern "C" {
Boolean AXIsProcessTrusted(void) { return permission; }
CFTypeRef CGEventCopyIOHIDEvent(CGEventRef) {
    return callback_sender ? CFNumberCreate(nullptr,kCFNumberSInt64Type,&callback_sender) : nullptr;
}
uint64_t IOHIDEventGetSenderID(CFTypeRef event) {
    uint64_t sender = 0; assert(CFNumberGetValue(static_cast<CFNumberRef>(event),kCFNumberSInt64Type,&sender)); return sender;
}
IOHIDManagerRef IOHIDManagerCreate(CFAllocatorRef, IOOptionBits) {
    return reinterpret_cast<IOHIDManagerRef>(CFDictionaryCreateMutable(nullptr,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks));
}
void IOHIDManagerSetDeviceMatchingMultiple(IOHIDManagerRef, CFArrayRef matches) {
    assert(matches && CFArrayGetCount(matches) == 2);
    unsigned usages = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(matches); ++i) {
        auto match = static_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(matches,i));
        assert(CFDictionaryGetCount(match) == 2 && number(match,CFSTR("DeviceUsagePage")) == 1);
        auto usage = number(match,CFSTR("DeviceUsage")); assert(usage == 1 || usage == 2); usages |= 1u << usage;
    }
    assert(usages == 6); // Observe other pointing devices too, to detect ambiguity.
}
void IOHIDManagerSetInputValueMatching(IOHIDManagerRef, CFDictionaryRef match) {
    assert(match && CFDictionaryGetCount(match) == 1 && number(match,CFSTR("UsagePage")) == 9);
}
void IOHIDManagerSetInputValueMatchingMultiple(IOHIDManagerRef, CFArrayRef matches) {
    assert(matches && CFArrayGetCount(matches) == 3);
    unsigned seen = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(matches); ++i) {
        const auto match = static_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(matches,i));
        const auto page = number(match,CFSTR("UsagePage"));
        if (page == 9) { assert(CFDictionaryGetCount(match) == 1); seen |= 1; }
        else {
            assert(page == 1 && CFDictionaryGetCount(match) == 2);
            const auto usage = number(match,CFSTR("Usage"));
            assert(usage == 0x30 || usage == 0x31); seen |= usage == 0x30 ? 2 : 4;
        }
    }
    assert(seen == 7);
}
void IOHIDManagerRegisterInputValueCallback(IOHIDManagerRef, IOHIDValueCallback callback, void *context) {
    value_callback = callback; value_context = context;
}
void IOHIDManagerRegisterDeviceRemovalCallback(IOHIDManagerRef, IOHIDDeviceCallback callback, void *context) {
    removal_callback = callback; removal_context = context;
}
void IOHIDManagerScheduleWithRunLoop(IOHIDManagerRef, CFRunLoopRef loop, CFStringRef mode) {
    assert(loop == CFRunLoopGetCurrent() && CFEqual(mode,kCFRunLoopCommonModes)); manager_scheduled = true;
}
void IOHIDManagerUnscheduleFromRunLoop(IOHIDManagerRef, CFRunLoopRef loop, CFStringRef mode) {
    assert(loop == CFRunLoopGetCurrent() && CFEqual(mode,kCFRunLoopCommonModes)); manager_scheduled = false;
}
IOReturn IOHIDManagerOpen(IOHIDManagerRef, IOOptionBits options) {
    assert(options == kIOHIDOptionsTypeNone); ++manager_opens; return kIOReturnSuccess;
}
IOReturn IOHIDManagerClose(IOHIDManagerRef, IOOptionBits) {
    ++manager_closes; value_callback = nullptr; removal_callback = nullptr; return kIOReturnSuccess;
}
CFSetRef IOHIDManagerCopyDevices(IOHIDManagerRef) {
    const void *devices[] = {hid_device(1),hid_device(0),hid_device(2)};
    return CFSetCreate(nullptr,devices,1 + hid_candidates,&kCFTypeSetCallBacks);
}
CFTypeRef IOHIDDeviceGetProperty(IOHIDDeviceRef device, CFStringRef key) {
    return CFDictionaryGetValue(reinterpret_cast<CFDictionaryRef>(device),key);
}
io_service_t IOHIDDeviceGetService(IOHIDDeviceRef device) {
    return io_service_t(200 + number(reinterpret_cast<CFDictionaryRef>(device),CFSTR("TestIdentity")));
}
IOHIDElementRef IOHIDValueGetElement(IOHIDValueRef value) {
    return reinterpret_cast<IOHIDElementRef>(&reinterpret_cast<HIDValue *>(value)->element);
}
uint64_t IOHIDValueGetTimeStamp(IOHIDValueRef value) { return reinterpret_cast<const HIDValue *>(value)->timestamp; }
CFIndex IOHIDValueGetIntegerValue(IOHIDValueRef value) { return reinterpret_cast<const HIDValue *>(value)->state; }
IOHIDDeviceRef IOHIDElementGetDevice(IOHIDElementRef element) { return reinterpret_cast<const HIDElement *>(element)->device; }
uint32_t IOHIDElementGetUsagePage(IOHIDElementRef element) { return reinterpret_cast<const HIDElement *>(element)->page; }
uint32_t IOHIDElementGetUsage(IOHIDElementRef element) { return reinterpret_cast<const HIDElement *>(element)->usage; }
Boolean IOHIDElementIsRelative(IOHIDElementRef element) { return reinterpret_cast<const HIDElement *>(element)->relative; }
kern_return_t IOServiceGetMatchingServices(mach_port_t, CFDictionaryRef dictionary, io_iterator_t *iterator) {
    CFRelease(dictionary); cursor = 0; *iterator = 99; return KERN_SUCCESS;
}
io_object_t IOIteratorNext(io_iterator_t iterator) { assert(iterator == 99); return cursor < candidates ? 100 + cursor++ : 0; }
kern_return_t IOObjectRelease(io_object_t) { return KERN_SUCCESS; }
kern_return_t IORegistryEntryGetRegistryEntryID(io_registry_entry_t entry, uint64_t *id) {
    if (entry >= 200 && entry < 203) {
        const unsigned index = entry - 200;
        *id = 50000 + (hid_aliases && index == 2 ? 0 : index);
    } else {
        assert(entry >= 100 && entry < 100 + candidates);
        *id = target + entry - 100;
    }
    return KERN_SUCCESS;
}
CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t, CFStringRef key, CFAllocatorRef, IOOptionBits) {
    if (CFEqual(key,CFSTR("Product"))) return CFRetain(CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"));
    int64_t value = CFEqual(key,CFSTR("VendorID")) ? (matching_vendor ? 0x16c0 : 0x1234) : CFEqual(key,CFSTR("ProductID")) ? 0x27da :
        CFEqual(key,CFSTR("PrimaryUsagePage")) ? 1 : 2;
    return CFNumberCreate(nullptr,kCFNumberSInt64Type,&value);
}
CFMachPortRef CGEventTapCreate(CGEventTapLocation location, CGEventTapPlacement placement, CGEventTapOptions options,
                            CGEventMask mask, CGEventTapCallBack callback, void *context) {
    assert(location == kCGHIDEventTap && placement == kCGHeadInsertEventTap && options == kCGEventTapOptionDefault);
    assert(mask & CGEventMaskBit(kCGEventFlagsChanged)); assert(mask & CGEventMaskBit(kCGEventScrollWheel));
    ++tap_creations; enabled = true; tap_callback = callback; tap_context = context;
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
void observe(uint64_t timestamp, unsigned button = 5, bool down = true, unsigned device = 0,
             uint32_t page = 9, IOReturn status = kIOReturnSuccess) {
    assert(value_callback && manager_scheduled);
    HIDValue value{{hid_device(device),button + 1,page},timestamp,down ? 1 : 0};
    value_callback(value_context,status,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
void observe_motion(uint64_t timestamp, unsigned device = 0, unsigned usage = 0x30, bool relative = true) {
    assert(value_callback && manager_scheduled);
    // HID values identify the source only. Recognition must use the supplied
    // CG pointer delta, not this deliberately different raw count.
    HIDValue value{{hid_device(device),usage,1,relative},timestamp,127};
    value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
CGEventRef tap(CGEventType type, uint64_t timestamp, int button = 5, int64_t pid = 0, uint64_t sender = 0,
               int x = 0, int y = 0) {
    assert(tap_callback && enabled);
    auto value = event(type,button,x,y);
    CGEventSetTimestamp(value,timestamp);
    CGEventSetIntegerValueField(value,kCGEventSourceUnixProcessID,pid);
    time_now += .01;
    auto result = dispatch(value,sender);
    if (!result) CFRelease(value);
    else assert(result == value);
    return result;
}
void pass(PointerInput &p, CGEventType type, uint64_t timestamp, int button = 5, int64_t pid = 0, uint64_t sender = 0) {
    auto result = tap(type,timestamp,button,pid,sender);
    assert(result && CGEventGetType(result) == type && CGEventGetIntegerValueField(result,kCGMouseEventButtonNumber) == button);
    assert(CGEventGetTimestamp(result) == timestamp);
    release(result); assert(effects.empty() && p.idle());
}
void anonymous_target_callback() {
    auto p = input(); auto c = drag_config();
    assert(p.ready(c));
    // Exercise readiness through the production callbacks as well. The first
    // marker is observed before configuration and cannot trigger recognition.
    observe(100000); pass(p,kCGEventOtherMouseDown,100000);
    assert(p.ready(c)); p.configure(c);
    observe(100001); assert(!tap(kCGEventOtherMouseDown,100001));
    assert(effects.empty() && !p.idle());
    observe(100003,5,false,1);
    auto foreign_up = tap(kCGEventOtherMouseUp,100003);
    assert(foreign_up && CGEventGetType(foreign_up) == kCGEventOtherMouseUp &&
        CGEventGetIntegerValueField(foreign_up,kCGMouseEventButtonNumber) == 5);
    release(foreign_up); assert(effects.empty() && !p.idle());
    observe(100004,5,false); assert(!tap(kCGEventOtherMouseUp,100004));
    assert(p.idle() && effects.size() == 1 && effects[0].action.type == ActionType::back);
}
void anonymous_foreign_and_inexact_callbacks() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    // An unrelated device can use the same private-looking button number.
    observe(110000,5,true,1); pass(p,kCGEventOtherMouseDown,110000);
    observe(110001,5,false,1); pass(p,kCGEventOtherMouseUp,110001);
    pass(p,kCGEventOtherMouseDown,110002); // No HID observation.
    pass(p,kCGEventOtherMouseUp,110003);
    observe(110004); pass(p,kCGEventOtherMouseDown,110005); // No time window.
    observe(110006); pass(p,kCGEventOtherMouseDown,110006,6);
    observe(110007); pass(p,kCGEventOtherMouseUp,110007);
    // Defend the callback boundary even when an out-of-filter value arrives.
    observe(110008,5,true,0,1); pass(p,kCGEventOtherMouseDown,110008);
    observe(110009,8); pass(p,kCGEventOtherMouseDown,110009,8);
    observe(110010,5,true,0,9,kIOReturnError); pass(p,kCGEventOtherMouseDown,110010);
}
void anonymous_ambiguity_and_authoritative_sources() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    for (bool target_first : {false,true}) {
        const uint64_t stamp = target_first ? 120000 : 120001;
        observe(stamp,5,true,target_first ? 0 : 1);
        observe(stamp,5,true,target_first ? 1 : 0);
        pass(p,kCGEventOtherMouseDown,stamp);
    }
    observe(120002); pass(p,kCGEventOtherMouseDown,120002,5,42);
    pass(p,kCGEventOtherMouseDown,120002); // Rejected synthetic event consumed its record.
    observe(120003); pass(p,kCGEventOtherMouseDown,120003,5,0,999);
    pass(p,kCGEventOtherMouseDown,120003); // Known foreign sender cannot leave a reusable record.
    // A known target sender remains authoritative despite a foreign HID tuple.
    observe(120004,5,true,1); assert(!tap(kCGEventOtherMouseDown,120004,5,0,target));
    observe(120005,5,false,1); assert(!tap(kCGEventOtherMouseUp,120005,5,0,target));
    assert(p.idle() && effects.size() == 1);
}
void callback_records_are_single_use() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    observe(130000); observe(130000); // Duplicate collection callback is one observation.
    assert(!tap(kCGEventOtherMouseDown,130000));
    observe(130001,5,false); assert(!tap(kCGEventOtherMouseUp,130001));
    assert(effects.size() == 1 && p.idle()); effects.clear();
    pass(p,kCGEventOtherMouseDown,130000);
    pass(p,kCGEventOtherMouseUp,130001);
}
void callback_lifecycle_clears_records() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    observe(140000); p.configure(c); pass(p,kCGEventOtherMouseDown,140000);
    observe(140001);
    const unsigned closed = manager_closes;
    p.stop(); assert(manager_closes == closed + 1 && !manager_scheduled && !value_callback && !removal_callback);
    assert(ready(p,c)); p.configure(c); pass(p,kCGEventOtherMouseDown,140001);
    // Losing any observed device invalidates correlation, even if the target
    // survives; losing the target also stops recognition until restart.
    observe(140002); assert(removal_callback);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
    pass(p,kCGEventOtherMouseDown,140002); assert(p.tick(time_now));
    observe(140003);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device());
    assert(!p.tick(time_now) && !p.ready(c));
    p.stop(); assert(ready(p,c)); p.configure(c); pass(p,kCGEventOtherMouseDown,140003);
}
void callback_native_target_state() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    observe(150000,2); auto down = tap(kCGEventOtherMouseDown,150000,2);
    assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 2); release(down);
    assert(!p.idle() && effects.empty());
    observe(150001,2,false,1); auto foreign_up = tap(kCGEventOtherMouseUp,150001,2);
    assert(foreign_up && !p.idle()); release(foreign_up);
    observe(150002,2,false); auto up = tap(kCGEventOtherMouseUp,150002,2);
    assert(up && p.idle() && effects.empty()); release(up);
}
void aliased_hid_objects_share_device_identity() {
    hid_candidates = 2; hid_aliases = true;
    auto p = input(); auto c = drag_config();
    // Overlapping Pointer/Mouse matching can enumerate two distinct objects
    // for one registry device. Their shared identity is one eligible source.
    assert(hid_device(0) != hid_device(2));
    assert(ready(p,c)); p.configure(c);
    observe(160000,5,true,0); observe(160000,5,true,2);
    assert(!tap(kCGEventOtherMouseDown,160000));
    observe(160001,5,false,2); observe(160001,5,false,0);
    assert(!tap(kCGEventOtherMouseUp,160001));
    assert(p.idle() && effects.size() == 1 && effects[0].action.type == ActionType::back);
    effects.clear(); pass(p,kCGEventOtherMouseDown,160000);
    // Removal through either alias identifies the selected device and clears
    // pending correlation; object pointer equality cannot establish this.
    observe(160002,5,true,0);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(2));
    assert(!p.tick(time_now) && !p.ready(c));
    p.stop(); hid_candidates = 1; hid_aliases = false;
}
void hid_device_selection_and_cleanup() {
    // The HID observer must independently select the exact virtual device.
    // A matching registry sender cannot authorize a merely similar HID device.
    auto dictionary = reinterpret_cast<CFMutableDictionaryRef>(hid_device());
    for (auto [key, invalid] : std::initializer_list<std::pair<CFStringRef,int>>{
        {CFSTR("VendorID"),0x1234},{CFSTR("ProductID"),1},
        {CFSTR("PrimaryUsagePage"),9},{CFSTR("PrimaryUsage"),1},{CFSTR("PrimaryUsage"),3}}) {
        auto original = CFRetain(CFDictionaryGetValue(dictionary,key));
        auto number = CFNumberCreate(nullptr,kCFNumberIntType,&invalid);
        CFDictionarySetValue(dictionary,key,number); CFRelease(number);
        auto p = input(); assert(!p.ready(drag_config()) && !manager_scheduled);
        p.stop(); CFDictionarySetValue(dictionary,key,original); CFRelease(original);
    }
    for (unsigned count : {0u,2u}) {
        auto p = input(); hid_candidates = count;
        const unsigned closed = manager_closes;
        assert(!p.ready(drag_config()) && manager_closes == closed + 1 && !manager_scheduled);
        p.stop(); hid_candidates = 1;
    }
}
void readiness_and_configuration() {
    auto p = input(); const auto native = native_config();
    const unsigned before = tap_creations;
    assert(p.ready(native) && tap_creations == before); // No TCC needed.
    permission = false; assert(!p.ready(drag_config())); permission = true;
    matching_vendor = false; assert(!p.ready(drag_config())); matching_vendor = true;
    target = 0; assert(!p.ready(drag_config())); target = 12345;
    candidates = 0; assert(!p.ready(drag_config()));
    candidates = 2; assert(!p.ready(drag_config()));
    candidates = 1; assert(p.ready(drag_config()));
    release(send(p,kCGEventMouseMoved,0,0,0,0)); assert(p.ready(drag_config()));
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
void anonymous_motion_requires_exact_source() {
    auto p = input(); auto c = drag_config(); c.bindings.erase(c.bindings.begin() + 1);
    assert(ready(p,c)); p.configure(c);
    observe(180000); assert(!tap(kCGEventOtherMouseDown,180000));
    for (auto [stamp, delta] : {std::pair{180001u,4},std::pair{180002u,3}}) {
        observe_motion(stamp); observe_motion(stamp,0,0x31);
        auto move = tap(kCGEventOtherMouseDragged,stamp,5,0,0,delta);
        assert(move && CGEventGetType(move) == kCGEventMouseMoved); release(move);
        assert(effects.empty()); // Raw HID 127 must not replace the CG delta.
    }
    // While this mouse is held, unknown and unrelated motion must remain
    // unchanged and must not contribute to the recognizer's threshold.
    const auto ignored = [&](uint64_t stamp, int64_t pid = 0, uint64_t sender = 0) {
        auto move = tap(kCGEventOtherMouseDragged,stamp,5,pid,sender,100);
        assert(move && CGEventGetType(move) == kCGEventOtherMouseDragged);
        assert(CGEventGetIntegerValueField(move,kCGMouseEventDeltaX) == 100);
        release(move); assert(effects.empty());
    };
    ignored(180003);
    observe_motion(180004,1); ignored(180005); // No nearest timestamp match.
    observe_motion(180006,1); ignored(180006);
    observe_motion(180007,1); observe_motion(180007,2,0x31); ignored(180007); // Foreign-only ambiguity.
    observe_motion(180008,0,0x30,false); ignored(180008); // Absolute X.
    observe_motion(180009,0,0x38); ignored(180009); // Wheel is not motion.
    observe_motion(180010,1); ignored(180010,42);
    observe_motion(180010,1,0x31); ignored(180010); // Late alias cannot revive a consumed record.
    observe_motion(180011,1); ignored(180011,0,999);
    ignored(180011); // A known foreign sender also consumes the observation.
    observe_motion(180012);
    release(tap(kCGEventOtherMouseDragged,180012,5,0,0,1));
    assert(effects.size() == 1 && effects[0].phase == Phase::begin && effects[0].x == 8);
    observe_motion(180013);
    release(tap(kCGEventOtherMouseDragged,180013,5,0,0,40));
    assert(effects.size() == 2 && effects[1].phase == Phase::change && effects[1].x == 40);
    observe(180014,5,false); assert(!tap(kCGEventOtherMouseUp,180014));
    assert(p.idle() && effects.size() == 3 && effects.back().phase == Phase::end);
}
void input_family_observations_are_independent() {
    auto p = input(); auto c = drag_config(); c.scroll.smooth = true;
    assert(ready(p,c)); p.configure(c);
    using Family = PointerInput::Family;
    using Observation = PointerInput::Observation;
    const auto state = [&](Family family) { return p.observations()[unsigned(family)]; };
    for (auto value : p.observations()) assert(value == Observation::unobserved);
    observe(200000,0); release(tap(kCGEventLeftMouseDown,200000,0));
    observe(200001,0,false); release(tap(kCGEventLeftMouseUp,200001,0));
    assert(state(Family::buttons) == Observation::observed);
    for (auto family : {Family::movement,Family::dragged,Family::vertical_wheel,Family::horizontal_wheel})
        assert(state(family) == Observation::unobserved);
    observe_motion(200002); release(tap(kCGEventMouseMoved,200002,0,0,0,8));
    assert(state(Family::movement) == Observation::observed && state(Family::dragged) == Observation::unobserved);
    observe_motion(200003); release(tap(kCGEventOtherMouseDragged,200003,5,0,0,8));
    assert(state(Family::dragged) == Observation::observed);
    const unsigned before = wheel_calls;
    for (unsigned axis : {1u,2u}) {
        auto wheel = event(kCGEventScrollWheel);
        CGEventSetTimestamp(wheel,200010 + axis);
        CGEventSetIntegerValueField(wheel,axis == 1 ? kCGScrollWheelEventDeltaAxis1 : kCGScrollWheelEventDeltaAxis2,1);
        // Neither exact target XY evidence nor a foreign sender authorizes a wheel.
        observe_motion(200010 + axis);
        assert(dispatch(wheel,0) == wheel && wheel_calls == before + axis - 1);
        assert(dispatch(wheel,999) == wheel && wheel_calls == before + axis - 1);
        assert(!dispatch(wheel,target) && wheel_calls == before + axis);
        CFRelease(wheel);
        assert(state(axis == 1 ? Family::vertical_wheel : Family::horizontal_wheel) == Observation::observed);
        if (axis == 1) assert(state(Family::horizontal_wheel) == Observation::unobserved);
    }
    p.configure(c);
    for (auto value : p.observations()) assert(value == Observation::unobserved);
}
void known_motion_gaps_cancel_without_click_or_hold() {
    for (bool timer : {false,true}) {
        auto p = input(); auto c = drag_config();
        assert(ready(p,c)); p.configure(c);
        observe(210000); assert(!tap(kCGEventOtherMouseDown,210000));
        observe_motion(210001); // Positive target evidence, no attributable CG counterpart.
        release(tap(kCGEventOtherMouseDragged,210002,5,0,0,100));
        if (timer) { time_now += .3; assert(p.tick(time_now)); }
        observe(210003,5,false); assert(!tap(kCGEventOtherMouseUp,210003));
        assert(effects.empty() && p.idle() && !p.diagnostic().empty());
        assert(p.observations()[unsigned(PointerInput::Family::dragged)] == PointerInput::Observation::fault);
        time_now += 1; assert(p.tick(time_now) && effects.empty());
        // The cancelled epoch cannot poison a later stationary press.
        observe(210004); assert(!tap(kCGEventOtherMouseDown,210004));
        observe(210005,5,false); assert(!tap(kCGEventOtherMouseUp,210005));
        assert(effects.size() == 1 && effects[0].action.type == ActionType::back);
    }
}
void active_drag_gap_cancels_once_instead_of_ending() {
    for (bool change : {false,true}) {
        auto p = input(); auto c = drag_config();
        assert(ready(p,c)); p.configure(c);
        observe(220000); assert(!tap(kCGEventOtherMouseDown,220000));
        observe_motion(220001);
        release(tap(kCGEventOtherMouseDragged,220001,5,0,0,8));
        assert(effects.size() == 1 && effects[0].phase == Phase::begin);
        observe_motion(220002);
        if (change) {
            observe_motion(220003);
            release(tap(kCGEventOtherMouseDragged,220003,5,0,0,20));
        }
        observe(220004,5,false); assert(!tap(kCGEventOtherMouseUp,220004));
        assert(effects.size() == 2 && effects[1].phase == Phase::cancel && p.idle());
        p.stop(); assert(effects.size() == 2 && released_buttons.empty());
    }
}
void target_conflict_cancels_but_foreign_unknown_does_not() {
    for (bool conflicting_target : {false,true}) {
        auto p = input(); auto c = drag_config();
        assert(ready(p,c)); p.configure(c);
        observe(230000); assert(!tap(kCGEventOtherMouseDown,230000));
        observe_motion(230001,conflicting_target ? 0 : 1);
        observe_motion(230001,2);
        release(tap(kCGEventOtherMouseDragged,230001,5,0,0,100));
        observe(230002,5,false); assert(!tap(kCGEventOtherMouseUp,230002));
        assert(p.idle() && effects.size() == (conflicting_target ? 0u : 1u));
        assert(p.diagnostic().empty() != conflicting_target);
    }
    // A confirmed system event can precede the read-only HID alias callback.
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    observe(230003); assert(!tap(kCGEventOtherMouseDown,230003));
    release(tap(kCGEventOtherMouseDragged,230004,5,0,target,8));
    observe_motion(230004); observe_motion(230004,0,0x31);
    observe(230005,5,false); assert(!tap(kCGEventOtherMouseUp,230005));
    assert(effects.size() == 2 && effects[0].phase == Phase::begin && effects[1].phase == Phase::end);
}
void delayed_click_gap_and_directional_release_are_cancelled() {
    for (bool directional : {false,true}) {
        auto p = input(); auto c = drag_config();
        if (directional) c.bindings = {
            {Button::middle,Trigger::click,1,0,{}, {ActionType::middle_click,{},0}},
            {Button::middle,Trigger::drag,1,0,{}, {ActionType::forward,{},0},Direction::right}};
        else c.bindings.push_back({Button::middle,Trigger::click,2,0,{}, {ActionType::show_desktop,{},0}});
        assert(ready(p,c)); p.configure(c);
        observe(240000); assert(!tap(kCGEventOtherMouseDown,240000));
        if (directional) {
            observe_motion(240001); release(tap(kCGEventOtherMouseDragged,240001,5,0,0,8));
        }
        observe_motion(240002);
        observe(240003,5,false); assert(!tap(kCGEventOtherMouseUp,240003));
        assert(effects.empty() && p.idle() && !p.diagnostic().empty());
        time_now += 1; assert(p.tick(time_now) && effects.empty());
    }
}
void ambiguous_owned_release_fails_without_stuck_output() {
    for (bool fallback : {false,true}) {
        auto p = input(); auto c = drag_config();
        if (fallback) c.bindings = {{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(ready(p,c)); p.configure(c);
        observe(250000);
        auto down = tap(kCGEventOtherMouseDown,250000);
        if (fallback) { assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 2); release(down); }
        else assert(!down);
        observe(250001,5,false); observe(250001,5,false,1);
        auto up = tap(kCGEventOtherMouseUp,250001);
        assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber) == 5); release(up);
        assert(!p.tick(time_now) && !p.error().empty() && effects.empty());
        // The actual Session invokes stop after tick failure, balancing only
        // fallback output that this helper previously delivered.
        p.stop(); assert(p.idle() && released_buttons.size() == (fallback ? 1u : 0u));
        if (fallback) assert(released_buttons[0] == 2);
        c = drag_config(); assert(ready(p,c)); p.configure(c); effects.clear();
        observe(250002); assert(!tap(kCGEventOtherMouseDown,250002));
        observe(250003,5,false); assert(!tap(kCGEventOtherMouseUp,250003));
        assert(p.idle() && effects.size() == 1 && effects[0].action.type == ActionType::back);
    }
}
void target_conflict_cancels_released_multiclick() {
    auto p = input(); auto c = drag_config();
    c.bindings.push_back({Button::middle,Trigger::click,2,0,{}, {ActionType::show_desktop,{},0}});
    assert(ready(p,c)); p.configure(c);
    observe(255000); assert(!tap(kCGEventOtherMouseDown,255000));
    observe(255001,5,false); assert(!tap(kCGEventOtherMouseUp,255001));
    assert(effects.empty() && !p.idle()); // Released, but single-click is still pending.
    observe(255002); observe(255002,5,true,1);
    auto ambiguous = tap(kCGEventOtherMouseDown,255002);
    assert(ambiguous && CGEventGetIntegerValueField(ambiguous,kCGMouseEventButtonNumber) == 5);
    release(ambiguous);
    time_now += 1; assert(p.tick(time_now));
    assert(p.idle() && effects.empty() && !p.diagnostic().empty() && released_buttons.empty());
}
void motion_cancellation_preserves_delivered_fallback_hold() {
    auto p = input(); auto c = drag_config();
    c.buttons[3] = ButtonMode::remap;
    c.bindings.push_back({Button::rear_side,Trigger::click,1,command,{}, {ActionType::back,{},0}});
    assert(ready(p,c)); p.configure(c);
    observe(260000,6); auto down = tap(kCGEventOtherMouseDown,260000,6);
    assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 3); release(down);
    observe(260001); assert(!tap(kCGEventOtherMouseDown,260001));
    observe_motion(260002); time_now += .3; assert(p.tick(time_now));
    assert(effects.empty() && released_buttons.empty());
    observe(260003,5,false); assert(!tap(kCGEventOtherMouseUp,260003));
    assert(!p.idle());
    observe(260004,6,false); auto up = tap(kCGEventOtherMouseUp,260004,6);
    assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber) == 3); release(up);
    assert(p.idle() && effects.empty() && released_buttons.empty());
}
void movement_burst_preserves_pending_button_release() {
    for (unsigned device : {0u,1u}) {
        auto p = input(); auto c = drag_config();
        c.bindings = {{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(ready(p,c)); p.configure(c);
        observe(270000); auto down = tap(kCGEventOtherMouseDown,270000);
        assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 2); release(down);
        observe(270001,5,false); // HID release waits behind a burst of movement callbacks.
        for (uint64_t stamp = 270002; stamp <= 270065; ++stamp) observe_motion(stamp,device);
        auto up = tap(kCGEventOtherMouseUp,270001);
        assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber) == 2); release(up);
        assert(p.idle() && p.tick(time_now) && p.error().empty() && effects.empty());
        p.stop(); assert(released_buttons.empty()); // Real up already balanced the rewritten down.
    }
}
void overlapping_hid_presses_keep_future_motion_evidence() {
    enum class Evidence { missing, confirmed, evicted };
    for (const auto evidence : {Evidence::missing,Evidence::confirmed,Evidence::evicted}) {
        auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
        observe(280000); assert(!tap(kCGEventOtherMouseDown,280000));
        observe(280001,5,false);
        observe(280010); observe_motion(280011); observe(280012,5,false);
        if (evidence == Evidence::evicted)
            for (uint64_t stamp = 280013; stamp <= 280076; ++stamp) observe_motion(stamp);
        // The next HID press is already buffered before this first CG release.
        assert(!tap(kCGEventOtherMouseUp,280001));
        assert(effects.size() == 1 && effects[0].action.type == ActionType::back);
        assert(!tap(kCGEventOtherMouseDown,280010));
        if (evidence == Evidence::confirmed) release(tap(kCGEventOtherMouseDragged,280011,5,0,0,8));
        assert(!tap(kCGEventOtherMouseUp,280012));
        assert(p.idle() && p.tick(time_now) && p.error().empty());
        if (evidence == Evidence::confirmed) {
            assert(effects.size() == 3 && effects[1].phase == Phase::begin && effects[2].phase == Phase::end);
            assert(p.diagnostic().empty());
        } else {
            assert(effects.size() == 1 && !p.diagnostic().empty()); // Cancel, never manufacture another click.
        }
    }
}
void button_evidence_overflow_fails_without_stuck_output() {
    for (bool fallback : {false,true}) {
        auto p = input(); auto c = drag_config();
        if (fallback) c.bindings = {{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(ready(p,c)); p.configure(c);
        observe(290000); auto down = tap(kCGEventOtherMouseDown,290000);
        if (fallback) { assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber) == 2); release(down); }
        else assert(!down);
        observe(290001,5,false);
        for (uint64_t stamp = 290002; stamp <= 290065; ++stamp) observe(stamp,5,true,1);
        auto up = tap(kCGEventOtherMouseUp,290001);
        assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber) == 5); release(up);
        assert(!p.tick(time_now) && !p.error().empty() && !p.diagnostic().empty());
        assert(p.observations()[unsigned(PointerInput::Family::buttons)] == PointerInput::Observation::fault);
        assert(effects.empty());
        // Unknown and foreign input stays unchanged even during failure.
        auto foreign = tap(kCGEventOtherMouseDown,290066,5,0,999);
        assert(foreign && CGEventGetIntegerValueField(foreign,kCGMouseEventButtonNumber) == 5); release(foreign);
        // Session handles tick failure by stopping, balancing only owned output.
        p.stop(); assert(p.idle() && released_buttons.size() == (fallback ? 1u : 0u));
        if (fallback) assert(released_buttons[0] == 2);
        c = drag_config(); assert(ready(p,c)); p.configure(c);
        observe(290067); assert(!tap(kCGEventOtherMouseDown,290067));
        observe(290068,5,false); assert(!tap(kCGEventOtherMouseUp,290068));
        assert(p.idle() && p.tick(time_now) && p.error().empty() && p.diagnostic().empty());
        assert(effects.size() == 1 && effects[0].action.type == ActionType::back);
    }
}
void authoritative_buttons_before_hid_do_not_create_false_loss() {
    auto p = input(); auto c = drag_config(); assert(ready(p,c)); p.configure(c);
    for (uint64_t stamp = 300000; stamp < 300200; stamp += 2) {
        // Direct sender identity is sufficient before its read-only HID alias.
        assert(!tap(kCGEventOtherMouseDown,stamp,5,0,target)); observe(stamp);
        assert(!tap(kCGEventOtherMouseUp,stamp + 1,5,0,target)); observe(stamp + 1,5,false);
        auto alias = tap(kCGEventOtherMouseUp,stamp + 1);
        assert(alias && CGEventGetIntegerValueField(alias,kCGMouseEventButtonNumber) == 5); release(alias);
        assert(p.idle() && p.tick(time_now) && p.error().empty() && p.diagnostic().empty());
    }
    assert(effects.size() == 100);
}
void motion_lifecycle_and_authoritative_sender() {
    auto p = input(); auto c = drag_config(); c.bindings.erase(c.bindings.begin() + 1);
    assert(ready(p,c)); p.configure(c);
    observe_motion(190000); p.configure(c);
    observe(190001); assert(!tap(kCGEventOtherMouseDown,190001));
    release(tap(kCGEventMouseMoved,190000,0,0,0,100)); assert(effects.empty());
    observe_motion(190002);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
    release(tap(kCGEventMouseMoved,190002,0,0,0,100)); assert(effects.empty());
    observe(190003,5,false); assert(!tap(kCGEventOtherMouseUp,190003));
    assert(p.idle() && effects.empty() && !p.diagnostic().empty());
    p.configure(c);
    observe(190004); assert(!tap(kCGEventOtherMouseDown,190004));
    observe_motion(190005,1);
    release(tap(kCGEventMouseMoved,190005,0,0,target,0,-8));
    assert(effects.size() == 1 && effects[0].phase == Phase::begin && effects[0].y == -8);
    observe_motion(190006); p.stop(); assert(p.idle());
    assert(ready(p,c)); p.configure(c); effects.clear();
    observe(190007); assert(!tap(kCGEventOtherMouseDown,190007));
    release(tap(kCGEventMouseMoved,190006,0,0,0,100)); assert(effects.empty());
    p.stop();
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
void directional_drag_keeps_source_and_release_boundaries() {
    auto p = input(); auto c = drag_config();
    c.bindings = {
        {Button::middle,Trigger::click,1,0,{}, {ActionType::middle_click,{},0}},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::back,{},0},Direction::left},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::forward,{},0},Direction::right}};
    assert(ready(p,c)); p.configure(c);
    observe(170000,5,true); assert(!tap(kCGEventOtherMouseDown,170000));
    release(send(p,kCGEventMouseMoved,0,-100,0,999)); // Other mouse cannot select direction.
    release(send(p,kCGEventMouseMoved,0,8,0));
    assert(effects.empty() && !p.idle());
    observe(170001,5,false,1); release(tap(kCGEventOtherMouseUp,170001));
    assert(effects.empty() && !p.idle()); // Other mouse cannot release this gesture.
    observe(170002,5,false); assert(!tap(kCGEventOtherMouseUp,170002));
    assert(p.idle() && effects.size() == 1);
    assert(effects[0].action.type == ActionType::forward && effects[0].phase == Phase::once);
    effects.clear();
    observe(170003,5,true); assert(!tap(kCGEventOtherMouseDown,170003));
    release(send(p,kCGEventMouseMoved,0,-8,0));
    assert(effects.empty());
    p.stop(); assert(p.idle() && effects.empty()); // Stop must discard, not execute.
}
void modifiers_wheel_failure_and_restart() {
    auto p = input(); auto c = drag_config(); c.scroll.smooth = true;
    assert(ready(p,c)); p.configure(c);
    assert(!send(p,kCGEventOtherMouseDown));
    release(send(p,kCGEventFlagsChanged,0,0,0,0,kCGEventFlagMaskCommand));
    assert(modifier_changes.back() == command);
    auto wheel = event(kCGEventScrollWheel);
    assert(!dispatch(wheel,target)); assert(wheel_calls == 1); CFRelease(wheel);
    wheel = event(kCGEventScrollWheel);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventIsContinuous,1);
    assert(dispatch(wheel,target) == wheel); CFRelease(wheel); assert(wheel_calls == 1);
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
    anonymous_target_callback(); anonymous_foreign_and_inexact_callbacks();
    anonymous_ambiguity_and_authoritative_sources(); callback_records_are_single_use();
    callback_lifecycle_clears_records(); callback_native_target_state();
    aliased_hid_objects_share_device_identity(); hid_device_selection_and_cleanup();
    readiness_and_configuration(); registry_changes_invalidate_readiness();
    ordered_gesture_and_source_units(); anonymous_motion_requires_exact_source(); motion_lifecycle_and_authoritative_sender();
    input_family_observations_are_independent(); known_motion_gaps_cancel_without_click_or_hold();
    active_drag_gap_cancels_once_instead_of_ending(); target_conflict_cancels_but_foreign_unknown_does_not();
    delayed_click_gap_and_directional_release_are_cancelled(); ambiguous_owned_release_fails_without_stuck_output();
    target_conflict_cancels_released_multiclick();
    motion_cancellation_preserves_delivered_fallback_hold();
    movement_burst_preserves_pending_button_release(); overlapping_hid_presses_keep_future_motion_evidence();
    button_evidence_overflow_fails_without_stuck_output();
    authoritative_buttons_before_hid_do_not_create_false_loss();
    native_collision_and_fallback(); fallback_cleanup_preserves_native_holds();
    directional_drag_keeps_source_and_release_boundaries(); modifiers_wheel_failure_and_restart();
    assert(manager_opens == manager_closes && !manager_scheduled);
    for (auto device : hid_devices) if (device) CFRelease(device);
    std::puts("pointer input tests passed (CG/HID callbacks, real recognizer, inert tap/devices, intercepted cleanup posting)");
} }
