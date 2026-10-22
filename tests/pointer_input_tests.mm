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
CGEventFlags initial_flags = 0;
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

struct Posted { CGEventType type; int64_t button; uint64_t stamp; };
std::vector<Posted> posted;
extern uint8_t prior_markers;
std::vector<Effect> effects;
std::vector<uint32_t> modifier_changes;
std::vector<int64_t> released_buttons;
Config drag_config() {
    Config c; c.buttons[2] = ButtonMode::remap;
    c.scroll.horizontal_modifier = c.scroll.zoom_modifier = false;
    c.bindings = {{Button::middle,Trigger::click,1,0,{}, {ActionType::back,{},0}},
        {Button::middle,Trigger::hold,1,0,{}, {ActionType::mission_control,{},0}},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::mission_control_spaces,{},0}}};
    c.gestures.activation_counts = 7;
    return c;
}
Config native_config() {
    Config c; c.scroll.smooth = c.scroll.reverse = c.scroll.horizontal_modifier = c.scroll.zoom_modifier = false; return c;
}
PointerInput input() {
    prior_markers=0; effects.clear(); posted.clear(); modifier_changes.clear(); released_buttons.clear(); effect_ok = true; wheel_calls = 0;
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
void release(CGEventRef event) { assert(event); CFRelease(event); }
}
extern "C" {
Boolean AXIsProcessTrusted(void) { return permission; }
CGEventFlags CGEventSourceFlagsState(CGEventSourceStateID state) {
    assert(state == kCGEventSourceStateCombinedSessionState); return initial_flags;
}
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
    assert(location == kCGSessionEventTap);
    const auto type=CGEventGetType(event);
    assert(type == kCGEventOtherMouseDown || type == kCGEventOtherMouseUp);
    const auto button=CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
    posted.push_back({type,button,CGEventGetTimestamp(event)});
    if (type == kCGEventOtherMouseUp) released_buttons.push_back(button);
}
}
namespace {
uint8_t prior_markers=0;
void packet(PointerInput &p,uint64_t stamp,uint8_t markers=0,int x=0,int y=0,uint8_t native=0) {
    const uint8_t bytes[]={uint8_t(native | (markers << 3)),0,uint8_t(x),uint8_t(x >> 8),uint8_t(y),uint8_t(y >> 8),0,0};
    time_now += .001;
    p.target_report({reinterpret_cast<const char *>(bytes),sizeof(bytes)});
    // The separate CG evidence comes from virtual HID value callbacks, not the
    // receiver frame timestamp. Only this callback can identify anonymous CG.
    for (unsigned physical=2;physical<5;++physical) {
        const uint8_t bit=uint8_t(1u << physical);
        if (!((prior_markers ^ markers) & bit)) continue;
        HIDValue value{{hid_device(0),physical+4,9},stamp,(markers & bit) ? 1 : 0};
        value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
    }
    prior_markers=markers;
}
CGEventRef cg(CGEventType type,uint64_t stamp,int button=5,uint64_t sender=0,
              int x=0,int y=0,CGEventFlags flags=0,int pid=0) {
    auto value=event(type,button,x,y,flags);
    CGEventSetTimestamp(value,stamp);
    CGEventSetIntegerValueField(value,kCGEventSourceUnixProcessID,pid);
    auto result=dispatch(value,sender);
    if (!result) CFRelease(value); else assert(result == value);
    return result;
}
void marker(bool pressed,uint64_t stamp,int button=5) {
    assert(!cg(pressed ? kCGEventOtherMouseDown : kCGEventOtherMouseUp,stamp,button));
}
void flags(CGEventFlags flags) { release(cg(kCGEventFlagsChanged,1,0,0,0,0,flags)); }
void foreign_value(uint64_t stamp,unsigned button=5,bool pressed=true,unsigned device=1) {
    HIDValue value{{hid_device(device),button+1,9},stamp,pressed ? 1 : 0};
    value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
void motion_value(uint64_t stamp,unsigned device=0,unsigned usage=0x30,bool relative=true) {
    HIDValue value{{hid_device(device),usage,1,relative},stamp,127};
    value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
void source_and_readiness() {
    auto p=input(); auto c=drag_config();
    const auto before=tap_creations;
    assert(p.ready(native_config()) && tap_creations == before);
    permission=false; assert(!p.ready(c)); permission=true;
    matching_vendor=false; assert(!p.ready(c)); matching_vendor=true;
    for (unsigned count : {0u,2u}) { candidates=count; assert(!p.ready(c)); }
    candidates=1;
    for (unsigned count : {0u,2u}) { hid_candidates=count; assert(!p.ready(c)); }
    hid_candidates=1;
    assert(p.ready(c)); // Readiness does not arm recognition.
    const char early[]{32,0,0,0,0,0,0,0};
    p.target_report({early,sizeof(early)}); assert(effects.empty() && p.idle());
    p.configure(c);
    packet(p,101,4); marker(true,101);
    assert(!p.idle() && effects.empty());
    bool refused=false; try { p.configure(c); } catch (const std::logic_error &) { refused=true; }
    assert(refused);
    packet(p,102); marker(false,102);
    assert(p.idle() && effects.size()==1 && effects[0].action.type==ActionType::back);
    p.stop(); assert(!value_callback && !manager_scheduled);
}
void complete_reports_own_gestures() {
    for (bool cg_first : {false,true}) {
        auto p=input(); auto c=drag_config(); c.bindings.erase(c.bindings.begin()+1);
        assert(p.ready(c)); p.configure(c);
        if (cg_first) assert(!cg(kCGEventOtherMouseDown,200,5,target));
        packet(p,200,4);
        if (!cg_first) marker(true,200);
        packet(p,201,4,0,-8); assert(effects.size()==1 && effects[0].phase==Phase::begin);
        // Missing, coalesced, earlier/later, foreign and synthetic CG motion
        // cannot supply distance, cancel, or duplicate the exact-device input.
        for (const auto sender : {uint64_t(0),uint64_t(999),target}) {
            auto move=cg(kCGEventOtherMouseDragged,999999,5,sender,1000,1000);
            assert(move && CGEventGetIntegerValueField(move,kCGMouseEventDeltaY)==1000); release(move);
        }
        assert(effects.size()==1);
        for (unsigned i=0;i<1000;++i) packet(p,202+i,4,0,-1);
        assert(effects.size()==1001 && effects.back().phase==Phase::change);
        if (cg_first) assert(!cg(kCGEventOtherMouseUp,1300,5,target));
        packet(p,1300);
        if (!cg_first) marker(false,1300);
        assert(p.idle() && effects.size()==1002 && effects.back().phase==Phase::end);
        assert(p.diagnostic().empty() && p.tick(time_now) && posted.empty());
    }
}
void raw_layout_release_and_modifiers() {
    auto p=input(); auto c=drag_config(); c.bindings.erase(c.bindings.begin()+1);
    c.bindings.push_back({Button::middle,Trigger::drag,1,command,{}, {ActionType::mission_control_spaces,{},0}});
    assert(p.ready(c)); p.configure(c);
    flags(kCGEventFlagMaskCommand); assert(modifier_changes.back()==command);
    packet(p,2000,4,-8,0); marker(true,2000);
    assert(effects.size()==1 && effects[0].phase==Phase::begin && effects[0].x==-8);
    packet(p,2001,4,-128,127);
    assert(effects.back().x==-128 && effects.back().y==127);
    flags(0); assert(effects.back().phase==Phase::cancel);
    const auto count=effects.size();
    packet(p,2002,4,20,20); packet(p,2003); marker(false,2003);
    assert(effects.size()==count && p.idle());
    // A release report is one ordered state: motion after release cannot start a drag.
    p.configure(c); effects.clear();
    packet(p,2010,4); marker(true,2010);
    packet(p,2011,0,127,127); marker(false,2011);
    assert(effects.size()==1 && effects[0].phase==Phase::once);
}
void unrelated_input_never_runs_recognition() {
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    packet(p,3000,4); marker(true,3000);
    for (auto sender : {uint64_t(0),uint64_t(999),target}) {
        auto value=cg(kCGEventOtherMouseDragged,3001,5,sender,-100,100);
        assert(value); release(value);
    }
    assert(effects.empty());
    foreign_value(3002,5,false);
    auto up=cg(kCGEventOtherMouseUp,3002); assert(up); release(up);
    assert(effects.empty() && !p.idle());
    packet(p,3003); marker(false,3003);
    assert(effects.size()==1 && effects[0].action.type==ActionType::back && p.idle());
}
void fallback_is_balanced_in_both_callback_orders() {
    for (bool cg_first : {false,true}) {
        auto p=input(); auto c=drag_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (cg_first) assert(!cg(kCGEventOtherMouseDown,4000,5,target));
        packet(p,4000,4);
        if (!cg_first) marker(true,4000);
        assert(posted.size()==1 && posted[0].type==kCGEventOtherMouseDown && posted[0].button==2);
        if (cg_first) assert(!cg(kCGEventOtherMouseUp,4001,5,target));
        packet(p,4001);
        for (uint64_t stamp=4002;stamp<5002;++stamp) packet(p,stamp,0,1,1);
        if (!cg_first) marker(false,4001);
        assert(posted.size()==2 && posted[1].type==kCGEventOtherMouseUp && posted[1].button==2);
        assert(p.idle() && effects.empty() && p.error().empty());
        p.stop(); assert(posted.size()==2);
    }
}
void native_collision_and_shutdown() {
    for (bool native_held : {false,true}) {
        auto p=input(); auto c=drag_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (native_held) { packet(p,6000,0,0,0,4); release(cg(kCGEventOtherMouseDown,6000,2,target)); }
        packet(p,6001,4,0,0,native_held ? 4 : 0); marker(true,6001);
        assert(posted.size()==(native_held ? 0u : 1u));
        p.stop();
        assert(released_buttons.size()==(native_held ? 0u : 1u) && p.idle());
    }
}
void failures_stop_without_manufacturing_actions() {
    for (unsigned problem=0;problem<4;++problem) {
        auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
        packet(p,7000,4); marker(true,7000);
        packet(p,7001,4,8); assert(effects.size()==1 && effects[0].phase==Phase::begin);
        if (problem < 3) {
            std::string bad(problem==0 ? 7 : problem==1 ? 9 : 8,'\0');
            if (problem==2) bad[1]=1;
            p.target_report(bad);
        } else removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device());
        assert(!p.tick(time_now) && !p.error().empty());
        p.stop(); assert(effects.size()==2 && effects.back().phase==Phase::cancel && p.idle());
    }
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    packet(p,7010,4); marker(true,7010); effect_ok=false;
    time_now+=.3; assert(!p.tick(time_now)); p.stop();
}
void direction_and_hold_are_orthogonal() {
    auto p=input(); auto c=drag_config();
    c.bindings={{Button::middle,Trigger::click,1,0,{}, {ActionType::middle_click,{},0}},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::back,{},0},Direction::left},
        {Button::middle,Trigger::drag,1,0,{}, {ActionType::forward,{},0},Direction::right}};
    assert(p.ready(c)); p.configure(c);
    packet(p,8000,4); marker(true,8000);
    release(cg(kCGEventMouseMoved,8001,0,999,-100,0));
    packet(p,8001,4,8); packet(p,8002,4,-100);
    assert(effects.empty()); packet(p,8003); marker(false,8003);
    assert(effects.size()==1 && effects[0].action.type==ActionType::forward && p.idle());
    c=drag_config(); p.configure(c); effects.clear();
    packet(p,8010,4); marker(true,8010); time_now+=.3; assert(p.tick(time_now));
    assert(effects.size()==1 && effects[0].action.type==ActionType::mission_control);
    packet(p,8011,4,127); packet(p,8012); marker(false,8012);
    assert(effects.size()==1 && p.idle());
}
void wheel_needs_its_own_identity() {
    auto p=input(); auto c=drag_config(); c.scroll.smooth=true;
    assert(p.ready(c)); p.configure(c);
    packet(p,9000,0,20,20);
    auto wheel=event(kCGEventScrollWheel); CGEventSetTimestamp(wheel,9000);
    CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1,1);
    assert(dispatch(wheel,0)==wheel && wheel_calls==0);
    assert(dispatch(wheel,999)==wheel && wheel_calls==0);
    assert(!dispatch(wheel,target) && wheel_calls==1); CFRelease(wheel);
    assert(p.observations()[unsigned(PointerInput::Family::vertical_wheel)]==PointerInput::Observation::observed);
}
void modifier_snapshot_and_duplicate_events() {
    initial_flags=kCGEventFlagMaskCommand;
    auto p=input(); auto c=drag_config();
    c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
    assert(p.ready(c)); p.configure(c);
    // Changing global state early cannot override the delivered keyboard context.
    initial_flags=0;
    packet(p,9500,4); marker(true,9500);
    assert(!cg(kCGEventOtherMouseDown,9500,5,target)); // A direct alias cannot enqueue twice.
    packet(p,9501); marker(false,9501);
    assert(effects.size()==1 && effects[0].action.type==ActionType::back && p.idle());
    // Foreign/synthetic events cannot consume a pending target delivery record.
    flags(0); p.configure(c); effects.clear();
    packet(p,9510,4);
    release(cg(kCGEventOtherMouseDown,9510,5,999));
    release(cg(kCGEventOtherMouseDown,9510,5,0,0,0,0,777));
    marker(true,9510); packet(p,9511); marker(false,9511);
    assert(posted.size()==2 && effects.empty() && p.idle());
}
void exact_hid_selection_and_aliases() {
    auto dictionary=reinterpret_cast<CFMutableDictionaryRef>(hid_device());
    for (auto [key,invalid] : std::initializer_list<std::pair<CFStringRef,int>>{
        {CFSTR("VendorID"),0x1234},{CFSTR("ProductID"),1},
        {CFSTR("PrimaryUsagePage"),9},{CFSTR("PrimaryUsage"),1}}) {
        auto original=CFRetain(CFDictionaryGetValue(dictionary,key));
        auto value=CFNumberCreate(nullptr,kCFNumberIntType,&invalid);
        CFDictionarySetValue(dictionary,key,value); CFRelease(value);
        auto p=input(); assert(!p.ready(drag_config()) && !manager_scheduled);
        CFDictionarySetValue(dictionary,key,original); CFRelease(original);
    }
    const auto original=CFRetain(CFDictionaryGetValue(dictionary,CFSTR("Product")));
    CFDictionarySetValue(dictionary,CFSTR("Product"),CFSTR("Similar virtual mouse"));
    { auto p=input(); assert(!p.ready(drag_config()) && !manager_scheduled); }
    CFDictionarySetValue(dictionary,CFSTR("Product"),original); CFRelease(original);
    hid_candidates=2; hid_aliases=true;
    {
        auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
        packet(p,11000,4); foreign_value(11000,5,true,2); marker(true,11000);
        packet(p,11001); foreign_value(11001,5,false,2); marker(false,11001);
        assert(effects.size()==1 && p.idle());
        removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(2));
        assert(!p.tick(time_now));
    }
    hid_candidates=1; hid_aliases=false;
}
void anonymous_buttons_need_exact_unambiguous_evidence() {
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    const auto pass=[&](uint64_t stamp,int button=5) {
        auto value=cg(kCGEventOtherMouseDown,stamp,button);
        assert(value && CGEventGetIntegerValueField(value,kCGMouseEventButtonNumber)==button);
        release(value); assert(p.idle() && effects.empty());
    };
    pass(12000); // No HID identity.
    foreign_value(12001); pass(12001);
    foreign_value(12002,5,true,0); pass(12003); // No nearest-time match.
    foreign_value(12004,5,true,0); pass(12004,6); // Different button.
    for (bool target_first : {false,true}) {
        const auto stamp=target_first ? 12005 : 12006;
        foreign_value(stamp,5,true,target_first ? 0 : 1);
        foreign_value(stamp,5,true,target_first ? 1 : 0);
        pass(stamp); // A target-involved conflict cannot authorize rewriting.
    }
    foreign_value(12007,5,true,0);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
    pass(12007); // A removed observer invalidates retained identity evidence.
    assert(p.tick(time_now));
}
void axis_bursts_cannot_strand_a_fallback_release() {
    for (unsigned device : {0u,1u}) {
        auto p=input(); auto c=drag_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        packet(p,13000,4); marker(true,13000);
        packet(p,13001);
        for (uint64_t stamp=13002;stamp<14002;++stamp) {
            motion_value(stamp,device); motion_value(stamp,device,0x31);
        }
        marker(false,13001);
        assert(posted.size()==2 && posted.back().type==kCGEventOtherMouseUp);
        assert(p.idle() && p.tick(time_now) && effects.empty());
    }
}
void fallback_motion_repair_requires_its_own_identity() {
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    packet(p,15000,4); marker(true,15000);
    const auto pass=[&](uint64_t stamp,CGEventFlags flags=0,int pid=0,uint64_t sender=0) {
        auto value=cg(kCGEventOtherMouseDragged,stamp,5,sender,100,0,flags,pid);
        assert(value && CGEventGetType(value)==kCGEventOtherMouseDragged);
        release(value); assert(effects.empty());
    };
    motion_value(15001); pass(15001); // Exact time cannot authorize a coalesced delta.
    motion_value(15002,1); pass(15002,kCGEventFlagMaskNonCoalesced);
    motion_value(15003,0,0x30,false); pass(15003,kCGEventFlagMaskNonCoalesced);
    motion_value(15004);
    pass(15004,kCGEventFlagMaskNonCoalesced,0,999);
    pass(15004,kCGEventFlagMaskNonCoalesced,42);
    auto value=cg(kCGEventOtherMouseDragged,15004,5,0,100,0,kCGEventFlagMaskNonCoalesced);
    assert(value && CGEventGetType(value)==kCGEventMouseMoved); release(value);
    assert(effects.empty()); // Even a target CG delta cannot advance recognition.
    packet(p,15005); marker(false,15005); assert(p.idle() && effects.size()==1);
}
void stalled_marker_queues_fail_explicitly() {
    for (bool cg_first : {false,true}) {
        auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
        for (uint64_t stamp=10000;stamp<10065;++stamp) {
            if (cg_first) assert(!cg((stamp%2) ? kCGEventOtherMouseUp : kCGEventOtherMouseDown,stamp,5,target));
            else packet(p,stamp,(stamp%2) ? 0 : 4);
        }
        assert(!p.tick(time_now) && !p.error().empty());
        p.stop(); assert(p.idle() && posted.empty());
    }
}
}
int main() { @autoreleasepool {
    source_and_readiness(); complete_reports_own_gestures(); raw_layout_release_and_modifiers();
    unrelated_input_never_runs_recognition(); fallback_is_balanced_in_both_callback_orders();
    native_collision_and_shutdown(); failures_stop_without_manufacturing_actions();
    direction_and_hold_are_orthogonal(); wheel_needs_its_own_identity(); modifier_snapshot_and_duplicate_events();
    exact_hid_selection_and_aliases(); anonymous_buttons_need_exact_unambiguous_evidence();
    axis_bursts_cannot_strand_a_fallback_release(); fallback_motion_repair_requires_its_own_identity();
    stalled_marker_queues_fail_explicitly();
    assert(manager_opens==manager_closes && !manager_scheduled);
    for (auto device : hid_devices) if (device) CFRelease(device);
    std::puts("pointer input tests passed (receiver frames, inert CG/HID callbacks, intercepted posting)");
} }
