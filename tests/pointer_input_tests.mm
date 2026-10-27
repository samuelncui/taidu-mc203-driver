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
bool permission = true, enabled = false, effect_ok = true, matching_vendor = true, tap_enable_ok = true;
bool sender_query_ok = true, sender_iterator_valid = true, sender_id_readable = true, sender_properties_readable = true;
bool sender_empty_iterator = false;
unsigned candidates = 1, cursor = 0, tap_creations = 0, tap_enabled_queries = 0, wheel_calls = 0;
uint64_t target = 12345, hid_generation = 0;
CGEventTapCallBack tap_callback = nullptr;
void *tap_context = nullptr, *value_context = nullptr, *removal_context = nullptr;
IOHIDValueCallback value_callback = nullptr;
IOHIDDeviceCallback removal_callback = nullptr;
uint64_t callback_sender = 0;
unsigned hid_candidates = 1, manager_opens = 0, manager_closes = 0;
CGEventFlags initial_flags = 0;
uint8_t hardware_buttons = 0;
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
bool CGEventSourceButtonState(CGEventSourceStateID state, CGMouseButton button) {
    assert(state == kCGEventSourceStateHIDSystemState && button < 8); return hardware_buttons & (1u << button);
}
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
    CFRelease(dictionary); cursor = 0;
    *iterator = sender_query_ok && !sender_empty_iterator ? 99 : 0;
    return sender_query_ok ? KERN_SUCCESS : kIOReturnError;
}
io_object_t IOIteratorNext(io_iterator_t iterator) { assert(iterator == 99); return cursor < candidates ? 100 + cursor++ : 0; }
boolean_t IOIteratorIsValid(io_iterator_t iterator) { assert(iterator == 99); return sender_iterator_valid; }
kern_return_t IOObjectRelease(io_object_t) { return KERN_SUCCESS; }
kern_return_t IORegistryEntryGetRegistryEntryID(io_registry_entry_t entry, uint64_t *id) {
    if (entry >= 200 && entry < 203) {
        const unsigned index = entry - 200;
        *id = 50000 + hid_generation + (hid_aliases && index == 2 ? 0 : index);
    } else {
        assert(entry >= 100 && entry < 100 + candidates);
        if (!sender_id_readable) return kIOReturnError;
        *id = target + entry - 100;
    }
    return KERN_SUCCESS;
}
CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t, CFStringRef key, CFAllocatorRef, IOOptionBits) {
    if (CFEqual(key,CFSTR("Product"))) return CFRetain(CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"));
    if (!sender_properties_readable) return nullptr;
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
void CGEventTapEnable(CFMachPortRef, bool state) { enabled = state && tap_enable_ok; }
bool CGEventTapIsEnabled(CFMachPortRef) { ++tap_enabled_queries; return enabled; }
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
    const auto result=cg(pressed ? kCGEventOtherMouseDown : kCGEventOtherMouseUp,stamp,button);
    if (result) std::fprintf(stderr,"unexpected marker passthrough: stamp=%llu button=%d down=%d\n",
        (unsigned long long)stamp,button,pressed);
    assert(!result);
}
void flags(CGEventFlags flags) { release(cg(kCGEventFlagsChanged,1,0,0,0,0,flags)); }
void foreign_value(uint64_t stamp,unsigned button=5,bool pressed=true,unsigned device=1) {
    HIDValue value{{hid_device(device),button+1,9},stamp,pressed ? 1 : 0};
    value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
CGEventRef native_edge(unsigned button,bool pressed,uint64_t stamp,uint64_t sender=0) {
    assert(button<5);
    const auto type=button==0 ? (pressed ? kCGEventLeftMouseDown : kCGEventLeftMouseUp) :
        button==1 ? (pressed ? kCGEventRightMouseDown : kCGEventRightMouseUp) :
        (pressed ? kCGEventOtherMouseDown : kCGEventOtherMouseUp);
    return cg(type,stamp,int(button),sender);
}
void motion_value(uint64_t stamp,unsigned device=0,unsigned usage=0x30,bool relative=true) {
    HIDValue value{{hid_device(device),usage,1,relative},stamp,127};
    value_callback(value_context,kIOReturnSuccess,nullptr,reinterpret_cast<IOHIDValueRef>(&value));
}
// Failed tap opens are retried at most every half second.
bool retry(PointerInput &p,const Config &c) { time_now+=.5; return p.ready(c); }
void source_and_readiness() {
    auto p=input(); auto c=drag_config();
    const auto before=tap_creations;
    assert(p.ready(native_config()) && tap_creations == before);
    permission=false; assert(!p.ready(c)); permission=true;
    matching_vendor=false; assert(!retry(p,c)); matching_vendor=true;
    for (unsigned count : {0u,2u}) { candidates=count; assert(!retry(p,c)); }
    candidates=1;
    for (unsigned count : {0u,2u}) { hid_candidates=count; assert(!retry(p,c)); }
    hid_candidates=1;
    // Session polls between attempts neither reopen HID nor clear the error.
    const auto opens=manager_opens;
    for (unsigned i=0;i<60;++i) { time_now+=1.0/120; assert(!p.ready(c)); }
    assert(manager_opens==opens && p.error()=="Expected one matching virtual pointing button device");
    assert(retry(p,c)); // Readiness does not arm recognition.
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
void readiness_does_not_poll_tap_state() {
    auto p=input(); auto c=drag_config();
    const auto before=tap_enabled_queries;
    assert(p.ready(c) && tap_enabled_queries==before+1);
    p.configure(c);
    for (unsigned i=0;i<1000;++i) { time_now+=.001; assert(p.ready(c)); }
    assert(tap_enabled_queries==before+1);
}
void initial_tap_enable_failure_is_rejected() {
    auto p=input(); auto c=drag_config();
    const auto before=tap_enabled_queries;
    tap_enable_ok=false;
    assert(!p.ready(c) && tap_enabled_queries==before+1);
    assert(!p.tick(time_now) && p.error()=="Pointer event tap is unavailable");
    p.stop();
    assert(p.idle() && !manager_scheduled);
    tap_enable_ok=true;
}
void tap_disable_notifications_cancel_and_balance_owned_output() {
    for (const auto type : {kCGEventTapDisabledByTimeout,kCGEventTapDisabledByUserInput}) {
        for (const bool native_held : {false,true}) {
            auto p=input(); auto c=drag_config();
            c.buttons[3]=ButtonMode::remap;
            c.bindings.push_back({Button::rear_side,Trigger::click,1,command,{}, {ActionType::back,{},0}});
            assert(p.ready(c)); p.configure(c);
            const uint8_t native=native_held ? 8 : 0;
            if (native_held) { packet(p,110,0,0,0,native); release(cg(kCGEventOtherMouseDown,110,3,target)); }
            packet(p,111,8,0,0,native); marker(true,111,6);
            assert(posted.size()==(native_held ? 0u : 1u));
            packet(p,112,12,0,0,native); marker(true,112);
            packet(p,113,12,8,0,native);
            assert(effects.size()==1 && effects.back().phase==Phase::begin && !p.idle());
            const auto queries=tap_enabled_queries;
            enabled=false;
            auto notification=event(kCGEventMouseMoved);
            assert(tap_callback(reinterpret_cast<CGEventTapProxy>(uintptr_t(1)),type,notification,tap_context)==notification);
            release(notification);
            assert(!p.ready(c) && !p.tick(time_now) && p.error()=="Pointer event tap was disabled");
            assert(tap_enabled_queries==queries);
            p.stop();
            assert(p.idle() && effects.size()==2 && effects.back().phase==Phase::cancel);
            assert(released_buttons.size()==(native_held ? 0u : 1u));
            if (!native_held) assert(released_buttons[0]==3);
            const auto outputs=posted.size();
            p.stop();
            assert(posted.size()==outputs && effects.size()==2);
        }
    }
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
    for (bool native_held : {false,true}) for (bool foreign_held : {false,true}) {
        auto p=input(); auto c=drag_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (native_held) { packet(p,6000,0,0,0,4); release(cg(kCGEventOtherMouseDown,6000,2,target)); }
        packet(p,6001,4,0,0,native_held ? 4 : 0); marker(true,6001);
        assert(posted.size()==(native_held ? 0u : 1u));
        // Another mouse still holding middle will release it itself.
        if (foreign_held) hardware_buttons=4;
        p.stop(); hardware_buttons=0;
        assert(released_buttons.size()==(native_held || foreign_held ? 0u : 1u) && p.idle());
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
        assert(p.device_removed()==(problem==3));
        if (problem<3) {
            removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device());
            assert(!p.device_removed()); // A later removal cannot reclassify a real input fault.
        }
        p.stop(); assert(effects.size()==2 && effects.back().phase==Phase::cancel && p.idle() && !p.device_removed());
    }
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    packet(p,7010,4); marker(true,7010); effect_ok=false;
    time_now+=.3; assert(!p.tick(time_now)); p.stop();
}
void selected_device_rebind_requires_unique_identity() {
    auto p=input(); const auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    packet(p,7100,4); marker(true,7100);
    packet(p,7101,4,8); assert(effects.size()==1 && effects[0].phase==Phase::begin);
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
    assert(!p.device_removed() && p.tick(time_now)); // Foreign unplug is not a recovery signal.
    removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device());
    assert(p.device_removed() && !p.tick(time_now));
    p.stop();
    assert(p.idle() && effects.size()==2 && effects.back().phase==Phase::cancel);
    for (unsigned count : {0u,2u}) { candidates=count; assert(!retry(p,c)); }
    candidates=1;
    for (unsigned count : {0u,2u}) { hid_candidates=count; assert(!retry(p,c)); }
    hid_candidates=1;
    matching_vendor=false; assert(!retry(p,c)); matching_vendor=true;
    const auto old_sender=target;
    target+=100; hid_generation+=100;
    assert(retry(p,c)); p.configure(c); prior_markers=0;
    release(cg(kCGEventOtherMouseDown,7100,5,old_sender));
    release(cg(kCGEventOtherMouseDown,7100)); // Old anonymous identity was cleared.
    assert(effects.size()==2 && p.idle());
    packet(p,7200,4); marker(true,7200);
    packet(p,7201,4,8);
    packet(p,7202); marker(false,7202);
    assert(effects.size()==4 && effects[2].phase==Phase::begin && effects[3].phase==Phase::end);
    p.stop(); target=old_sender; hid_generation=0;
}
void sender_lifecycle_does_not_depend_on_removal_callback_order() {
    for (unsigned problem=0;problem<8;++problem) {
        auto p=input(); const auto c=drag_config(); assert(p.ready(c)); p.configure(c);
        packet(p,7250,4); marker(true,7250);
        packet(p,7251,4,8); assert(effects.size()==1);
        const auto original_sender=target;
        if (problem==0) candidates=0;
        if (problem==1) ++target;
        if (problem==2) candidates=2;
        if (problem==3) sender_query_ok=false;
        if (problem==4) sender_iterator_valid=false;
        if (problem==5) sender_id_readable=false;
        if (problem==6) sender_properties_readable=false;
        if (problem==7) { candidates=0; sender_empty_iterator=true; }
        time_now+=.6; // Registry change precedes the queued HID removal callback.
        assert(!p.tick(time_now) && p.device_removed()==(problem<2 || problem==7));
        p.stop();
        assert(effects.size()==2 && effects.back().phase==Phase::cancel && p.idle());
        candidates=1; target=original_sender;
        sender_query_ok=sender_iterator_valid=sender_id_readable=sender_properties_readable=true;
        sender_empty_iterator=false;
    }
}
void foreign_removal_preserves_pending_target_identity() {
    for (const auto motion : {GestureMotion::receiver,GestureMotion::system_pointer}) {
        auto p=input(); auto c=drag_config(); c.gestures.motion_source=motion;
        assert(p.ready(c)); p.configure(c);
        packet(p,7300,4); // Raw marker and exact target HID evidence precede CG.
        removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
        marker(true,7300);
        packet(p,7301);
        removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
        marker(false,7301);
        assert(effects.size()==1 && effects[0].action.type==ActionType::back);
        assert(p.idle() && p.tick(time_now) && !p.device_removed());
    }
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
    p.stop(); assert(p.ready(c)); p.configure(c);
    pass(12007); // Closing the selected observer invalidates its retained evidence.
    assert(p.tick(time_now));
}
void native_button_history_does_not_disable_remapping() {
    for (const auto mode : {GestureMotion::receiver,GestureMotion::system_pointer}) {
        auto p=input(); auto c=drag_config(); c.gestures.motion_source=mode;
        assert(p.ready(c)); p.configure(c);
        // Anonymous native CG input can precede its HID identity callback.
        // Those already-delivered clicks leave unmatched cache entries, not
        // pending remap output. Expiring them must not disable all gestures.
        for (uint64_t stamp=30000;stamp<30080;stamp+=2) {
            release(cg(kCGEventLeftMouseDown,stamp,0));
            foreign_value(stamp,0,true,0);
            release(cg(kCGEventLeftMouseUp,stamp+1,0));
            foreign_value(stamp+1,0,false,0);
            assert(p.tick(time_now));
        }
        assert(p.idle() && effects.empty());
        packet(p,30100,4); marker(true,30100);
        packet(p,30101); marker(false,30101);
        assert(p.idle() && p.tick(time_now) && effects.size()==1 &&
            effects[0].action.type==ActionType::back && effects[0].phase==Phase::once);
    }
}
void native_callback_orders_preserve_delivered_holds() {
    for (const auto mode : {GestureMotion::receiver,GestureMotion::system_pointer}) {
        for (unsigned button=0;button<5;++button) {
            for (bool down_first : {false,true}) for (bool up_first : {false,true}) {
                auto p=input(); auto c=drag_config(); c.gestures.motion_source=mode;
                assert(p.ready(c)); p.configure(c);
                if (!down_first) foreign_value(30200,button,true,0);
                release(native_edge(button,true,30200));
                if (down_first) foreign_value(30200,button,true,0);
                assert(!p.idle());
                if (!up_first) foreign_value(30201,button,false,0);
                release(native_edge(button,false,30201));
                if (up_first) foreign_value(30201,button,false,0);
                assert(p.idle() && p.tick(time_now) && effects.empty() && posted.empty());
            }
        }
    }
}
void native_late_identity_does_not_replay_or_reorder_input() {
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    release(native_edge(0,true,30300));
    foreign_value(30300,0,true,0);
    foreign_value(30301,0,false,0); release(native_edge(0,false,30301));
    foreign_value(30300,0,true,0); // Old HID alias must not resurrect the hold.
    assert(p.idle() && p.tick(time_now) && posted.empty());

    release(native_edge(1,true,30310));
    foreign_value(30311,1,false,0); release(native_edge(1,false,30311));
    foreign_value(30310,1,true,0); // Even a first identity may arrive after a newer CG up.
    assert(p.idle() && p.tick(time_now) && posted.empty());

    release(native_edge(0,true,30320));
    foreign_value(30320,0,true,1); foreign_value(30320,0,true,0);
    assert(p.idle()); // Conflicting late identities cannot claim a native hold.
    release(native_edge(0,false,30321,999));
    assert(p.tick(time_now) && effects.empty() && posted.empty());
}
void consumed_native_identity_does_not_claim_foreign_replay() {
    for (const auto mode : {GestureMotion::receiver,GestureMotion::system_pointer}) {
        auto p=input(); auto c=drag_config(); c.gestures.motion_source=mode;
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        foreign_value(30400,2,true,0); release(native_edge(2,true,30400));
        foreign_value(30401,2,false,0); release(native_edge(2,false,30401));
        packet(p,30402,4);
        const bool system=mode==GestureMotion::system_pointer;
        const auto down=cg(kCGEventOtherMouseDown,30402);
        if (system) { assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==2); release(down); }
        else assert(!down && posted.size()==1 && posted[0].button==2);
        // An anonymous foreign event reusing a normally consumed key remains
        // untouched, even while suppressing an attributed up would protect a fallback.
        release(native_edge(2,false,30401));
        assert(posted.size()==(system ? 0u : 1u));
        packet(p,30403);
        const auto up=cg(kCGEventOtherMouseUp,30403);
        if (system) { assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==2); release(up); }
        else assert(!up && posted.size()==2 && posted.back().type==kCGEventOtherMouseUp);
        assert(p.idle() && p.tick(time_now) && effects.empty());
    }
}
void pending_identity_loss_still_balances_owned_output() {
    for (const auto mode : {GestureMotion::receiver,GestureMotion::system_pointer}) {
        for (bool marker_loss : {false,true}) {
            auto p=input(); auto c=drag_config(); c.gestures.motion_source=mode;
            c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
            assert(p.ready(c)); p.configure(c);
            packet(p,30500,4);
            const bool system=mode==GestureMotion::system_pointer;
            const auto down=cg(kCGEventOtherMouseDown,30500);
            if (system) { assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==2); release(down); }
            else assert(!down);
            if (marker_loss) packet(p,30501);
            else foreign_value(30501,0,false,0);
            for (uint64_t stamp=30502;stamp<30570;++stamp) foreign_value(stamp);
            assert(!p.tick(time_now) && p.error()=="Target button identity evidence lost; restart enhancements");
            p.stop();
            const auto expected=system ? 1u : 2u;
            assert(p.idle() && effects.empty() && posted.size()==expected &&
                posted.back().type==kCGEventOtherMouseUp && posted.back().button==2);
            p.stop(); assert(posted.size()==expected);
        }
    }
}
void foreign_removal_preserves_native_delivery_order() {
    auto p=input(); auto c=drag_config(); assert(p.ready(c)); p.configure(c);
    for (uint64_t stamp=30600;stamp<30606;stamp+=2) {
        foreign_value(stamp,0,true,0); release(native_edge(0,true,stamp));
        foreign_value(stamp+1,0,false,0); release(native_edge(0,false,stamp+1));
        removal_callback(removal_context,kIOReturnSuccess,nullptr,hid_device(1));
        assert(p.idle() && p.tick(time_now));
    }
}
void anonymous_native_edges_cannot_overtake_retained_native_input() {
    auto p=input(); auto c=drag_config(); c.gestures.motion_source=GestureMotion::system_pointer;
    assert(p.ready(c)); p.configure(c);
    assert(!cg(kCGEventOtherMouseDown,30700,5,target)); // Awaiting raw authorization.
    foreign_value(30701,2,true,0);
    assert(!native_edge(2,true,30701)); // Retained behind the marker.
    assert(posted.empty());
    // The target cannot press middle twice: another mouse's press passes.
    auto foreign_down=native_edge(2,true,30703);
    assert(foreign_down && CGEventGetType(foreign_down)==kCGEventOtherMouseDown &&
           CGEventGetIntegerValueField(foreign_down,kCGMouseEventButtonNumber)==2);
    release(foreign_down);
    assert(posted.empty() && p.tick(time_now) && p.error().empty() && !p.idle());
    // An opposite edge may be the target's late-identified release.
    release(native_edge(2,false,30702));
    assert(posted.size()==1 && posted[0].type==kCGEventOtherMouseDown && posted[0].button==2);
    assert(!p.tick(time_now) && !p.error().empty());
    p.stop(); assert(p.idle() && effects.empty() && posted.size()==1);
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
Config system_config() {
    auto c=drag_config();
    c.gestures.motion_source=GestureMotion::system_pointer;
    return c;
}
void system_motion_is_global_only_during_verified_target_hold() {
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    const auto unchanged=[&](CGEventType type,uint64_t stamp,uint64_t sender,int x,int y=0) {
        auto value=cg(type,stamp,5,sender,x,y);
        assert(value && CGEventGetType(value)==type && CGEventGetIntegerValueField(value,kCGMouseEventButtonNumber)==5);
        assert(CGEventGetIntegerValueField(value,kCGMouseEventDeltaX)==x && CGEventGetIntegerValueField(value,kCGMouseEventDeltaY)==y);
        release(value);
    };
    for (auto type : {kCGEventMouseMoved,kCGEventLeftMouseDragged,kCGEventRightMouseDragged,kCGEventOtherMouseDragged})
        unchanged(type,16000,999,100);
    assert(effects.empty() && p.idle());
    packet(p,16001,4); marker(true,16001);
    unchanged(kCGEventOtherMouseDragged,16002,0,4);
    unchanged(kCGEventMouseMoved,16003,999,3);
    assert(effects.empty()); // Exactly seven processed pointer units is not activation.
    unchanged(kCGEventRightMouseDragged,16004,999,1);
    assert(effects.size()==1 && effects[0].phase==Phase::begin && effects[0].x==8);
    unchanged(kCGEventLeftMouseDragged,16005,0,10,-4);
    assert(effects.size()==2 && effects.back().phase==Phase::change && effects.back().x==10 && effects.back().y==-4);
    // Scaling is applied once by the effects layer, not rounded in this ingress.
    packet(p,16006); marker(false,16006);
    assert(effects.size()==3 && effects.back().phase==Phase::end && p.idle());
    for (auto type : {kCGEventMouseMoved,kCGEventOtherMouseDragged}) unchanged(type,16007,0,100);
    assert(effects.size()==3 && p.idle() && posted.empty());
}
void system_buttons_and_wheel_keep_source_isolation() {
    auto p=input(); auto c=system_config(); c.scroll.smooth=true;
    assert(p.ready(c)); p.configure(c);
    foreign_value(16998);
    auto foreign_down=cg(kCGEventOtherMouseDown,16998);
    assert(foreign_down && CGEventGetIntegerValueField(foreign_down,kCGMouseEventButtonNumber)==5); release(foreign_down);
    release(cg(kCGEventMouseMoved,16999,0,999,100));
    assert(effects.empty() && p.idle());
    packet(p,17000,4); marker(true,17000);
    for (auto sender : {uint64_t(0),uint64_t(999)}) {
        auto up=cg(kCGEventOtherMouseUp,17001,5,sender);
        assert(up && CGEventGetType(up)==kCGEventOtherMouseUp && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==5);
        release(up);
        auto wheel=event(kCGEventScrollWheel); CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1,1);
        assert(dispatch(wheel,sender)==wheel && wheel_calls==0); CFRelease(wheel);
    }
    assert(!p.idle() && effects.empty());
    auto wheel=event(kCGEventScrollWheel); CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1,1);
    assert(!dispatch(wheel,target) && wheel_calls==1); CFRelease(wheel);
    // Foreign marker presses cannot add another physical recognition button.
    foreign_value(17002,6,true);
    auto down=cg(kCGEventOtherMouseDown,17002,6);
    assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==6); release(down);
    release(cg(kCGEventMouseMoved,17003,0,999,8));
    assert(effects.size()==1 && effects.back().button==Button::middle && effects.back().phase==Phase::begin);
    packet(p,17004); marker(false,17004);
    assert(effects.size()==2 && effects.back().phase==Phase::end && p.idle());
}
void system_all_remap_markers_own_their_release() {
    for (auto button : {Button::middle,Button::rear_side,Button::front_side}) {
        auto p=input(); auto c=system_config();
        c.bindings={{button,Trigger::drag,1,0,{}, {ActionType::mission_control_spaces,{},0}}};
        assert(p.ready(c)); p.configure(c);
        const int marker_number=int(button)+2;
        packet(p,17500,button_mask(button)); marker(true,17500,marker_number);
        release(cg(kCGEventMouseMoved,17501,0,999,0,-8));
        assert(effects.size()==1 && effects.back().button==button && effects.back().phase==Phase::begin);
        packet(p,17502); marker(false,17502,marker_number);
        assert(effects.size()==2 && effects.back().phase==Phase::end && p.idle());
    }
}
void system_raw_edges_block_configuration_until_cg_delivery() {
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    packet(p,17700,4); packet(p,17701);
    assert(!p.idle() && effects.empty());
    bool refused=false; try { p.configure(c); } catch (const std::logic_error &) { refused=true; }
    assert(refused);
    marker(true,17700); assert(!p.idle());
    marker(false,17701); assert(p.idle() && effects.size()==1);
}
void system_recognition_has_one_cg_ordering_owner() {
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    packet(p,18000,4,300,300);
    assert(effects.empty() && !p.idle()); // Raw edges require CG acknowledgement; motion cannot arm the engine.
    marker(true,18000);
    packet(p,18001,4,300,300); assert(effects.empty());
    release(cg(kCGEventMouseMoved,18002,0,0,8));
    assert(effects.size()==1 && effects.back().phase==Phase::begin);
    packet(p,18003,0,300,300); // Raw release arrives before its CG counterpart.
    assert(effects.size()==1 && !p.idle());
    release(cg(kCGEventOtherMouseDragged,18004,5,999,20));
    assert(effects.size()==2 && effects.back().phase==Phase::change && effects.back().x==20);
    marker(false,18003);
    assert(effects.size()==3 && effects.back().phase==Phase::end && p.idle());
    release(cg(kCGEventMouseMoved,18005,0,999,1000));
    packet(p,18006,4,300,300); packet(p,18007);
    assert(effects.size()==3 && !p.idle());
    marker(true,18006); marker(false,18007);
    assert(effects.size()==4 && p.idle());
    // Every old marker was acknowledged before an idle source switch.
    c.gestures.motion_source=GestureMotion::receiver; p.configure(c); effects.clear();
    packet(p,18008,4,8); marker(true,18008);
    assert(effects.size()==1 && effects.back().phase==Phase::begin);
    packet(p,18009); marker(false,18009); assert(p.idle());
}
void system_fallback_holds_and_shutdown_are_balanced() {
    for (bool native_held : {false,true}) {
        auto p=input(); auto c=system_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (native_held) release(cg(kCGEventOtherMouseDown,19000,2,target));
        packet(p,19001,4);
        auto down=cg(kCGEventOtherMouseDown,19001);
        if (native_held) assert(!down);
        else { assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==2); release(down); }
        auto foreign=cg(kCGEventOtherMouseDragged,19002,5,999,20);
        assert(foreign && CGEventGetType(foreign)==kCGEventOtherMouseDragged && CGEventGetIntegerValueField(foreign,kCGMouseEventButtonNumber)==5);
        release(foreign);
        auto target_drag=cg(kCGEventOtherMouseDragged,19003,5,target,20);
        assert(target_drag && CGEventGetType(target_drag)==kCGEventOtherMouseDragged && CGEventGetIntegerValueField(target_drag,kCGMouseEventButtonNumber)==2);
        release(target_drag); assert(effects.empty());
        p.stop();
        assert(p.idle() && released_buttons.size()==(native_held ? 0u : 1u));
        if (!native_held) assert(released_buttons[0]==2);
    }
    auto p=input(); auto c=system_config();
    c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
    assert(p.ready(c)); p.configure(c);
    packet(p,19010,4); auto down=cg(kCGEventOtherMouseDown,19010);
    assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==2); release(down);
    packet(p,19011); auto up=cg(kCGEventOtherMouseUp,19011);
    assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==2); release(up);
    assert(p.idle() && posted.empty() && effects.empty());
}
void system_partial_release_preserves_other_held_marker() {
    for (bool gesture_first : {false,true}) {
        auto p=input(); auto c=system_config();
        c.bindings.push_back({Button::rear_side,Trigger::click,1,command,{}, {ActionType::back,{},0}});
        assert(p.ready(c)); p.configure(c);
        packet(p,19500,8); auto rear_down=cg(kCGEventOtherMouseDown,19500,6);
        assert(rear_down && CGEventGetIntegerValueField(rear_down,kCGMouseEventButtonNumber)==3); release(rear_down);
        packet(p,19501,12); marker(true,19501);
        release(cg(kCGEventMouseMoved,19502,0,999,8));
        assert(effects.size()==1 && effects.back().phase==Phase::begin);
        if (gesture_first) {
            packet(p,19503,8); marker(false,19503);
            assert(effects.size()==2 && effects.back().phase==Phase::end && !p.idle());
            release(cg(kCGEventMouseMoved,19504,0,999,100));
            assert(effects.size()==2); // The remaining fallback cannot revive the middle gesture.
            packet(p,19505); auto rear_up=cg(kCGEventOtherMouseUp,19505,6);
            assert(rear_up && CGEventGetIntegerValueField(rear_up,kCGMouseEventButtonNumber)==3); release(rear_up);
        } else {
            packet(p,19503,4); auto rear_up=cg(kCGEventOtherMouseUp,19503,6);
            assert(rear_up && CGEventGetIntegerValueField(rear_up,kCGMouseEventButtonNumber)==3); release(rear_up);
            release(cg(kCGEventMouseMoved,19504,0,999,10));
            assert(effects.size()==2 && effects.back().phase==Phase::change && effects.back().x==10);
            packet(p,19505); marker(false,19505);
            assert(effects.size()==3 && effects.back().phase==Phase::end);
        }
        assert(p.idle() && posted.empty());
        p.stop(); assert(posted.empty());
    }
}
void system_cg_first_replays_order_and_original_times() {
    for (bool change_flags : {false,true}) {
        initial_flags=0;
        auto p=input(); auto c=system_config();
        c.bindings.push_back({Button::middle,Trigger::drag,1,command,{}, {ActionType::mission_control_spaces,{},0}});
        assert(p.ready(c)); p.configure(c);
        time_now+=.01; assert(!cg(kCGEventOtherMouseDown,19600,5,target));
        time_now+=.01; release(cg(kCGEventMouseMoved,19601,0,999,8));
        if (change_flags) { time_now+=.01; flags(kCGEventFlagMaskCommand); }
        time_now+=.01; assert(!cg(kCGEventOtherMouseUp,19602,5,target));
        // Logical CG release closes movement immediately, even while raw
        // authorization is pending. Neither tick nor flags can overtake it.
        time_now+=1; release(cg(kCGEventMouseMoved,19603,0,999,100));
        assert(p.tick(time_now) && effects.empty() && !p.idle());
        packet(p,19600,4,300,300);
        assert(effects.size()==(change_flags ? 2u : 1u));
        assert(effects[0].phase==Phase::begin && effects[0].x==8);
        if (change_flags) assert(effects[1].phase==Phase::cancel);
        packet(p,19602);
        assert(effects.size()==2 && effects.back().phase==(change_flags ? Phase::cancel : Phase::end));
        assert(p.idle() && p.tick(time_now) && posted.empty());
    }
}
void system_forced_release_waits_for_physical_release_or_stop() {
    for (unsigned mode=0;mode<3;++mode) {
        auto p=input(); auto c=system_config();
        if (mode==0) c.bindings[0].action.type=ActionType::original_click;
        if (mode==1) c.bindings={{Button::middle,Trigger::drag,1,0,{}, {ActionType::back,{},0},Direction::right}};
        assert(p.ready(c)); p.configure(c);
        packet(p,19700,4); marker(true,19700);
        if (mode) release(cg(kCGEventMouseMoved,19701,0,999,8));
        assert(effects.size()==(mode==2 ? 1u : 0u));
        time_now+=.01; assert(!cg(kCGEventOtherMouseUp,19702,5,target));
        time_now+=1; flags(0); release(cg(kCGEventMouseMoved,19703,0,999,100));
        assert(p.tick(time_now) && !p.idle());
        assert(effects.size()==(mode==2 ? 1u : 0u));
        p.stop();
        assert(p.idle() && effects.size()==(mode==2 ? 2u : 0u));
        if (mode==2) assert(effects.back().phase==Phase::cancel);
        p.stop(); assert(effects.size()==(mode==2 ? 2u : 0u));
    }
}
void system_queued_fallback_preserves_native_release_order() {
    for (bool native_held : {false,true}) for (bool native_first : {false,true}) {
        auto p=input(); auto c=system_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (native_held) {
            packet(p,19750,0,0,0,4);
            release(cg(kCGEventOtherMouseDown,19750,2,target));
        }
        assert(!cg(kCGEventOtherMouseDown,19751,5,target));
        packet(p,19751,4,0,0,native_held ? 4 : 0);
        assert(posted.size()==(native_held ? 0u : 1u));
        if (!native_held) assert(posted[0].type==kCGEventOtherMouseDown && posted[0].button==2 && posted[0].stamp==19751);
        const auto native_up=[&] {
            auto up=cg(kCGEventOtherMouseUp,19752,2,target);
            if (native_first) assert(!up); else release(up);
        };
        if (native_held && native_first) native_up();
        assert(!cg(kCGEventOtherMouseUp,19753,5,target));
        packet(p,19753,0,0,0,(native_held && !native_first) ? 4 : 0);
        if (native_held && !native_first) {
            native_up(); packet(p,19754);
        }
        assert(posted.size()==(!native_held ? 2u : native_first ? 1u : 0u));
        if (!posted.empty()) assert(posted.back().type==kCGEventOtherMouseUp && posted.back().button==2 && posted.back().stamp==19753);
        assert(p.idle() && effects.empty());
    }
    // An unauthorised forced up is dropped on stop; only the owned native
    // fallback gets a balancing release.
    auto p=input(); auto c=system_config();
    c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
    assert(p.ready(c)); p.configure(c);
    assert(!cg(kCGEventOtherMouseDown,19760,5,target)); packet(p,19760,4);
    assert(posted.size()==1);
    assert(!cg(kCGEventOtherMouseUp,19761,5,target));
    p.stop(); assert(posted.size()==2 && released_buttons.size()==1 && p.idle() && effects.empty());
    p.stop(); assert(posted.size()==2);
}
void system_blocked_native_edges_preserve_fallback_union() {
    for (bool native_up_first : {false,true}) {
        auto p=input(); auto c=system_config();
        c.bindings={{Button::middle,Trigger::click,1,command,{}, {ActionType::back,{},0}}};
        assert(p.ready(c)); p.configure(c);
        if (native_up_first) {
            release(cg(kCGEventOtherMouseDown,19770,2,target));
            assert(!cg(kCGEventOtherMouseDown,19771,5,target));
            assert(!cg(kCGEventOtherMouseUp,19772,2,target));
        } else {
            packet(p,19770,4); auto down=cg(kCGEventOtherMouseDown,19770);
            assert(down && CGEventGetIntegerValueField(down,kCGMouseEventButtonNumber)==2); release(down);
            assert(!cg(kCGEventOtherMouseUp,19771,5,target));
            assert(!cg(kCGEventOtherMouseDown,19772,2,target));
        }
        // Left/right and foreign buttons never wait for the remap queue.
        for (int button : {0,1}) {
            release(cg(kCGEventOtherMouseDown,19773,button,target));
            release(cg(kCGEventOtherMouseUp,19774,button,target));
        }
        release(cg(kCGEventOtherMouseDown,19775,2,999));
        release(cg(kCGEventOtherMouseUp,19776,2,999));
        packet(p,19771,native_up_first ? 4 : 0);
        assert(effects.empty());
        if (native_up_first) {
            assert(posted.empty()); // The original native down spans the fallback hold.
            packet(p,19777); auto up=cg(kCGEventOtherMouseUp,19777);
            assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==2); release(up);
        } else {
            assert(posted.size()==2 && posted[0].type==kCGEventOtherMouseUp && posted[0].stamp==19771);
            assert(posted[1].type==kCGEventOtherMouseDown && posted[1].stamp==19772);
            release(cg(kCGEventOtherMouseUp,19777,2,target));
        }
        assert(p.idle() && effects.empty());
    }
}
void system_stop_and_overflow_drain_only_native_edges() {
    for (unsigned mode=0;mode<3;++mode) {
        auto p=input(); auto c=system_config();
        assert(p.ready(c)); p.configure(c);
        release(cg(kCGEventOtherMouseDown,19780,2,target));
        assert(!cg(kCGEventOtherMouseDown,19781,5,target));
        if (mode==2) {
            // Overflow on the native up must drain the old native down/up
            // order before returning this current event.
            assert(!cg(kCGEventOtherMouseDown,19782,3,target));
            for (unsigned i=0;i<62;++i) flags(0);
            release(cg(kCGEventOtherMouseUp,19783,2,target));
            assert(!p.tick(time_now) && !p.error().empty());
            release(cg(kCGEventOtherMouseUp,19784,3,target));
            assert(posted.size()==1 && posted[0].type==kCGEventOtherMouseDown && posted[0].button==3);
        } else {
            assert(!cg(kCGEventOtherMouseUp,19782,2,target));
            if (mode==1) { const std::string bad(7,'\0'); p.target_report(bad); assert(!p.tick(time_now)); }
        }
        p.stop();
        assert(p.idle() && effects.empty());
        if (mode!=2) assert(posted.size()==1 && posted[0].type==kCGEventOtherMouseUp && posted[0].button==2 && posted[0].stamp==19782);
        const auto count=posted.size(); p.stop(); assert(posted.size()==count);
    }
    // An older queued down cannot be replayed after the native up that caused overflow.
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    assert(!cg(kCGEventOtherMouseDown,19785,5,target));
    assert(!cg(kCGEventOtherMouseDown,19786,2,target));
    for (unsigned i=0;i<62;++i) flags(0);
    release(cg(kCGEventOtherMouseUp,19787,2,target));
    assert(!p.tick(time_now) && effects.empty());
    assert(posted.size()==1 && posted[0].type==kCGEventOtherMouseDown && posted[0].stamp==19786);
    p.stop(); assert(p.idle() && posted.size()==1 && effects.empty());
}
void system_raw_credits_allow_different_button_delivery_order() {
    for (bool middle_first : {false,true}) {
        auto p=input(); auto c=system_config();
        c.bindings.push_back({Button::rear_side,Trigger::click,1,command,{}, {ActionType::back,{},0}});
        assert(p.ready(c)); p.configure(c);
        // One raw frame orders physical bits middle, rear; CG delivers rear first.
        packet(p,19800,12);
        auto rear_down=cg(kCGEventOtherMouseDown,19800,6);
        assert(rear_down && CGEventGetIntegerValueField(rear_down,kCGMouseEventButtonNumber)==3); release(rear_down);
        marker(true,19800);
        release(cg(kCGEventMouseMoved,19801,0,999,8));
        assert(effects.size()==1 && effects[0].phase==Phase::begin);
        packet(p,19802);
        const auto rear_up=[&] {
            auto up=cg(kCGEventOtherMouseUp,19802,6);
            assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==3); release(up);
        };
        if (middle_first) { marker(false,19802); assert(!p.idle()); rear_up(); }
        else { rear_up(); assert(!p.idle()); marker(false,19802); }
        assert(p.idle() && effects.size()==2 && effects.back().phase==Phase::end && posted.empty());
    }
}
void system_queues_fail_and_cancel_explicitly() {
    for (unsigned queue=0;queue<3;++queue) {
        auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
        packet(p,19900,4); marker(true,19900);
        release(cg(kCGEventMouseMoved,19901,0,999,8));
        assert(effects.size()==1 && effects[0].phase==Phase::begin);
        if (queue==0) {
            // A forced CG up has no physical raw authorization. Further CG
            // transitions cannot consume credits in the opposite direction.
            for (uint64_t i=0;i<65;++i)
                assert(!cg((i%2) ? kCGEventOtherMouseDown : kCGEventOtherMouseUp,19902+i,5,target));
        } else if (queue==1) {
            assert(!cg(kCGEventOtherMouseUp,19902,5,target));
            for (unsigned i=0;i<64;++i) flags(0);
        } else {
            // Raw decisions are independently bounded while CG delivery stalls.
            for (uint64_t i=0;i<65;++i) packet(p,19902+i,(i%2) ? 4 : 0);
        }
        assert(!p.tick(time_now) && !p.error().empty() && effects.size()==1);
        p.stop(); assert(p.idle() && effects.size()==2 && effects.back().phase==Phase::cancel);
    }
    // Movement snapshots share the same bound without retaining whole CG events.
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    assert(!cg(kCGEventOtherMouseDown,19990,5,target));
    for (unsigned i=0;i<64;++i) release(cg(kCGEventMouseMoved,19991+i,0,999,1));
    assert(!p.tick(time_now) && !p.error().empty() && effects.empty());
    p.stop(); assert(p.idle() && effects.empty());
}
void system_stop_and_identity_conflict_cancel_once() {
    for (bool conflict : {false,true}) {
        auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
        packet(p,20000,4); marker(true,20000);
        release(cg(kCGEventMouseMoved,20001,0,999,8));
        assert(effects.size()==1 && effects.back().phase==Phase::begin);
        if (conflict) {
            foreign_value(20002,5,false,0); foreign_value(20002,5,false,1);
            auto up=cg(kCGEventOtherMouseUp,20002);
            assert(up && CGEventGetIntegerValueField(up,kCGMouseEventButtonNumber)==5); release(up);
            assert(!p.tick(time_now) && !p.error().empty());
        } else {
            bool refused=false; try { p.configure(c); } catch (const std::logic_error &) { refused=true; }
            assert(refused);
        }
        p.stop(); assert(effects.size()==2 && effects.back().phase==Phase::cancel && p.idle());
        p.stop(); assert(effects.size()==2);
    }
    {
        // An ambiguous release also invalidates a CG hold awaiting its first
        // raw authorization; later reports must never activate that stale hold.
        auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
        assert(!cg(kCGEventOtherMouseDown,20010,5,target));
        foreign_value(20011,5,false,0); foreign_value(20011,5,false,1);
        release(cg(kCGEventOtherMouseUp,20011));
        packet(p,20010,4);
        assert(!p.tick(time_now) && !p.error().empty() && effects.empty());
        p.stop(); assert(p.idle() && effects.empty());
    }
    {
        auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
        packet(p,20020,4); packet(p,20021);
        foreign_value(20020,5,true,1);
        release(cg(kCGEventOtherMouseDown,20020));
        assert(!p.tick(time_now) && !p.error().empty() && effects.empty());
        p.stop(); assert(p.idle() && effects.empty());
    }
    // System mode validates receiver input even though its movement is ignored.
    auto p=input(); auto c=system_config(); assert(p.ready(c)); p.configure(c);
    const std::string bad(7,'\0'); p.target_report(bad);
    assert(!p.tick(time_now) && !p.error().empty() && effects.empty());
}
}
int main() { @autoreleasepool {
    source_and_readiness(); readiness_does_not_poll_tap_state(); initial_tap_enable_failure_is_rejected();
    tap_disable_notifications_cancel_and_balance_owned_output();
    complete_reports_own_gestures(); raw_layout_release_and_modifiers();
    unrelated_input_never_runs_recognition(); fallback_is_balanced_in_both_callback_orders();
    native_collision_and_shutdown(); failures_stop_without_manufacturing_actions();
    selected_device_rebind_requires_unique_identity();
    sender_lifecycle_does_not_depend_on_removal_callback_order();
    foreign_removal_preserves_pending_target_identity();
    direction_and_hold_are_orthogonal(); wheel_needs_its_own_identity(); modifier_snapshot_and_duplicate_events();
    exact_hid_selection_and_aliases(); anonymous_buttons_need_exact_unambiguous_evidence();
    native_button_history_does_not_disable_remapping();
    native_callback_orders_preserve_delivered_holds();
    native_late_identity_does_not_replay_or_reorder_input();
    consumed_native_identity_does_not_claim_foreign_replay();
    pending_identity_loss_still_balances_owned_output();
    foreign_removal_preserves_native_delivery_order();
    anonymous_native_edges_cannot_overtake_retained_native_input();
    axis_bursts_cannot_strand_a_fallback_release(); fallback_motion_repair_requires_its_own_identity();
    stalled_marker_queues_fail_explicitly();
    system_motion_is_global_only_during_verified_target_hold(); system_buttons_and_wheel_keep_source_isolation();
    system_all_remap_markers_own_their_release();
    system_raw_edges_block_configuration_until_cg_delivery();
    system_recognition_has_one_cg_ordering_owner(); system_fallback_holds_and_shutdown_are_balanced();
    system_partial_release_preserves_other_held_marker();
    system_cg_first_replays_order_and_original_times();
    system_forced_release_waits_for_physical_release_or_stop();
    system_queued_fallback_preserves_native_release_order();
    system_blocked_native_edges_preserve_fallback_union(); system_stop_and_overflow_drain_only_native_edges();
    system_raw_credits_allow_different_button_delivery_order(); system_queues_fail_and_cancel_explicitly();
    system_stop_and_identity_conflict_cancel_once();
    assert(manager_opens==manager_closes && !manager_scheduled);
    for (auto device : hid_devices) if (device) CFRelease(device);
    std::puts("pointer input tests passed (receiver frames, inert CG/HID callbacks, intercepted posting)");
} }
