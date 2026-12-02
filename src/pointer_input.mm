// SPDX-License-Identifier: MIT
#include "pointer_input.hpp"
#include "button_engine.hpp"
#include "pointer_source.hpp"
#include "target_report.hpp"
#include "input_policy.hpp"
#include "input_wire.hpp"
#include "log.hpp"
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <algorithm>
#include <deque>
#include <limits>
#include <stdexcept>
#include <utility>

namespace mc203se::input {
namespace {
bool needs_tap(const Config &config) { return remap_sources(config) || needs_scroll_output(config); }
uint32_t modifiers(CGEventFlags flags) {
    uint32_t result = 0;
    if (flags & kCGEventFlagMaskShift) result |= shift;
    if (flags & kCGEventFlagMaskControl) result |= control;
    if (flags & kCGEventFlagMaskAlternate) result |= option;
    if (flags & kCGEventFlagMaskCommand) result |= command;
    if (flags & kCGEventFlagMaskSecondaryFn) result |= fn;
    return result;
}
bool property(io_service_t service, CFStringRef key, int64_t expected, bool &readable) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    int64_t number = 0;
    const bool valid = value && CFGetTypeID(value) == CFNumberGetTypeID() &&
        CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &number);
    if (!valid) readable = false;
    if (value) CFRelease(value);
    return valid && number == expected;
}
bool button_device_matches(IOHIDDeviceRef device) {
    CFTypeRef name = IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductKey));
    if (!name || CFGetTypeID(name) != CFStringGetTypeID() ||
        !CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"))) return false;
    for (auto [key, expected] : {std::pair{CFSTR(kIOHIDVendorIDKey), int64_t(0x16c0)},
            {CFSTR(kIOHIDProductIDKey), int64_t(0x27da)},
            {CFSTR(kIOHIDPrimaryUsagePageKey), int64_t(1)}, {CFSTR(kIOHIDPrimaryUsageKey), int64_t(2)}}) {
        CFTypeRef value = IOHIDDeviceGetProperty(device, key);
        int64_t number = 0;
        if (!value || CFGetTypeID(value) != CFNumberGetTypeID() ||
            !CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &number) ||
            number != expected) return false;
    }
    return true;
}
uint64_t button_device_id(IOHIDDeviceRef device) {
    uint64_t id = 0;
    const io_service_t service = IOHIDDeviceGetService(device);
    return service && IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? id : 0;
}
struct PointingServices { uint64_t id = 0; unsigned count = 0; bool readable = false; };
PointingServices pointing_services() {
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleUserHIDEventService"), &iterator)) return {};
    if (!iterator) return {0,0,true}; // Successful empty query.
    PointingServices result{0,0,true};
    while (io_service_t service = IOIteratorNext(iterator)) {
        CFTypeRef name = IORegistryEntryCreateCFProperty(service, CFSTR("Product"), kCFAllocatorDefault, 0);
        const bool matches = name && CFGetTypeID(name) == CFStringGetTypeID() &&
            CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0")) &&
            property(service, CFSTR("VendorID"), 0x16c0, result.readable) &&
            property(service, CFSTR("ProductID"), 0x27da, result.readable) &&
            property(service, CFSTR("PrimaryUsagePage"), 1, result.readable) &&
            property(service, CFSTR("PrimaryUsage"), 2, result.readable);
        if (matches) {
            ++result.count;
            if (IORegistryEntryGetRegistryEntryID(service, &result.id) != KERN_SUCCESS || !result.id)
                result.readable = false;
        }
        if (name) CFRelease(name);
        IOObjectRelease(service);
    }
    if (!IOIteratorIsValid(iterator)) result.readable = false;
    IOObjectRelease(iterator);
    return result;
}
bool down(CGEventType type) {
    return type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventOtherMouseDown;
}
bool up(CGEventType type) {
    return type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp || type == kCGEventOtherMouseUp;
}
bool movement(CGEventType type) {
    return type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged ||
        type == kCGEventRightMouseDragged || type == kCGEventOtherMouseDragged;
}
}
struct PointerInput::Impl {
    using CopyHID = CFTypeRef (*)(CGEventRef);
    using SenderID = uint64_t (*)(CFTypeRef);
    enum class Origin { target, other, unknown };
    struct Attribution { Origin origin; PointerSource::Match match; };
    EffectSink effects;
    WheelSink wheel;
    ModifierSink changed;
    Clock clock;
    Config config;
    ButtonEngine engine{config};
    CFMachPortRef tap = nullptr;
    CFRunLoopSourceRef source = nullptr;
    CFRunLoopRef runloop = nullptr;
    IOHIDManagerRef button_manager = nullptr;
    uint64_t button_device = 0;
    PointerSource sources;
    struct MarkerDecision { unsigned number; bool down, forward; };
    struct MarkerEvent { PointerSource::Key key; CGEventRef event; };
    struct SystemInput {
        Frame frame;
        uint32_t flags;
        double time;
        CGEventRef event = nullptr;
        unsigned number = 0;
        bool down = false;
        uint64_t cg_order = 0;
    };
    std::deque<MarkerDecision> decisions;
    std::deque<MarkerEvent> marker_events;
    std::deque<SystemInput> system_inputs;
    std::array<Observation, unsigned(Family::count)> observed{};
    std::array<uint64_t,5> native_orders{};
    CopyHID copy_hid = reinterpret_cast<CopyHID>(dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent"));
    SenderID sender_id = reinterpret_cast<SenderID>(dlsym(RTLD_DEFAULT, "IOHIDEventGetSenderID"));
    uint64_t sender = 0;
    uint8_t held = 0, cg_held = 0, report_markers = 0, report_native = 0, native = 0, fallback = 0;
    uint32_t flags = 0;
    double sender_check_at = 0, open_at = 0;
    unsigned unattributed_markers = 0;
    bool failed = false, configured = false, device_removed = false;
    std::string error, diagnostic;
    Impl(EffectSink effect_sink, WheelSink wheel_sink, ModifierSink modifier_sink, Clock time)
        : effects(std::move(effect_sink)), wheel(std::move(wheel_sink)),
          changed(std::move(modifier_sink)), clock(time) {}
    bool system_pointer() const { return config.gestures.motion_source == GestureMotion::system_pointer; }
    CGEventRef process(CGEventRef event, Attribution attribution, double time);
    void observation(CGEventRef event, Observation state) {
        const auto set = [&](Family family) {
            auto &value = observed[unsigned(family)];
            if (value != Observation::fault || state == Observation::fault) value = state;
        };
        const auto type = CGEventGetType(event);
        if (down(type) || up(type)) set(Family::buttons);
        else if (type == kCGEventMouseMoved) set(Family::movement);
        else if (movement(type)) set(Family::dragged);
        else if (type == kCGEventScrollWheel) {
            if (CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1))
                set(Family::vertical_wheel);
            if (CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2))
                set(Family::horizontal_wheel);
        }
    }
    bool fail(std::string reason) { failed = true; error = std::move(reason); return false; }
    void check_button_evidence() {
        if (failed || !sources.lost_button_evidence()) return;
        observed[unsigned(Family::buttons)] = Observation::fault;
        diagnostic = "Pending target button identity evidence was evicted";
        // Session handles failure by stopping and balancing only owned output.
        fail("Target button identity evidence lost; restart enhancements");
    }
    bool deliver(const EngineResult &result) {
        for (const auto &effect : result.effects) {
            if (!effects(effect)) return fail("Cannot execute remapped pointer action");
        }
        return true;
    }
    void clear_markers() {
        for (const auto &entry : marker_events) CFRelease(entry.event);
        for (const auto &entry : system_inputs) if (entry.event) CFRelease(entry.event);
        marker_events.clear(); system_inputs.clear(); decisions.clear();
    }
    void flush_markers() {
        while (!failed && !marker_events.empty()) {
            const auto entry = marker_events.front();
            auto decision = std::find_if(decisions.begin(),decisions.end(),
                [&](const MarkerDecision &value) { return value.number == entry.key.detail && value.down == entry.key.down; });
            if (decision == decisions.end()) return;
            const bool forward = decision->forward;
            decisions.erase(decision); marker_events.pop_front();
            if (forward) {
                const unsigned physical = entry.key.detail - 3;
                const uint8_t bit = uint8_t(1u << physical), before = native | fallback;
                if (entry.key.down) fallback |= bit; else fallback &= uint8_t(~bit);
                if ((before ^ (native | fallback)) & bit) {
                    CGEventSetIntegerValueField(entry.event,kCGMouseEventButtonNumber,physical);
                    CGEventSetType(entry.event,entry.key.down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp);
                    CGEventPost(kCGSessionEventTap,entry.event);
                }
            }
            CFRelease(entry.event);
        }
    }
    // Raw reports authorize physical edges; only CG arrival order determines
    // recognition, including motion, modifier context and callback time.
    auto marker_credit(unsigned number) {
        return std::find_if(decisions.begin(),decisions.end(),
            [&](const MarkerDecision &value) { return value.number == number; });
    }
    bool update_native(unsigned number, bool down, uint64_t order) {
        if (order && order <= native_orders[number]) return false;
        if (order) native_orders[number] = order;
        const uint8_t bit = uint8_t(1u << number);
        if (down) native |= bit; else native &= uint8_t(~bit);
        return true;
    }
    CGEventRef process_native(CGEventRef event, unsigned number, bool down, uint64_t order) {
        const uint8_t bit = uint8_t(1u << number), before = native | fallback;
        if (!update_native(number,down,order)) return nullptr;
        // A native down may have passed before its identity arrived. Do not
        // swallow its up unless our fallback still owns the same button.
        return (((before ^ (native | fallback)) & bit) || (!down && !(fallback & bit))) ? event : nullptr;
    }
    // Stopping discards pending recognition, but selected native transitions
    // still belong to applications. Drain them before balancing fallback holds.
    void drain_native_inputs() {
        for (const auto &input : system_inputs) {
            if (!input.event) continue;
            if (input.number < 5) {
                if (const auto event = process_native(input.event,input.number,input.down,input.cg_order))
                    CGEventPost(kCGSessionEventTap,event);
            }
            CFRelease(input.event);
        }
        system_inputs.clear();
    }
    CGEventRef process_system(const SystemInput &input) {
        if (input.event && input.number < 5) return process_native(input.event,input.number,input.down,input.cg_order);
        const uint8_t before = native | fallback;
        held = input.frame.buttons;
        if (!deliver(engine.process(input.frame,input.flags,input.time))) return nullptr;
        if (!input.event) return nullptr;
        fallback = engine.native_buttons();
        const unsigned physical = input.number - 3;
        if (!((before ^ (native | fallback)) & (1u << physical))) return nullptr;
        CGEventSetIntegerValueField(input.event,kCGMouseEventButtonNumber,physical);
        CGEventSetType(input.event,input.down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp);
        return input.event;
    }
    bool queue_system(SystemInput input) {
        if (system_inputs.size() == 64) return fail("System pointer report delivery stalled; restart enhancements");
        if (input.event) {
            input.event = CGEventCreateCopy(input.event);
            if (!input.event) return fail("Cannot retain target marker event");
        }
        try { system_inputs.push_back(input); }
        catch (const std::exception &) {
            if (input.event) CFRelease(input.event);
            return fail("Cannot retain ordered pointer input");
        }
        return true;
    }
    void flush_system() {
        while (!failed && !system_inputs.empty()) {
            const auto input = system_inputs.front();
            if (input.event && input.number >= 5) {
                const auto credit = marker_credit(input.number);
                if (credit == decisions.end() || credit->down != input.down) return;
                decisions.erase(credit);
            }
            system_inputs.pop_front();
            // Release the retained marker even if recognition/effect delivery throws.
            try {
                if (const auto event = process_system(input)) CGEventPost(kCGSessionEventTap,event);
            } catch (...) { if (input.event) CFRelease(input.event); throw; }
            if (input.event) CFRelease(input.event);
        }
    }
    void target_report(std::string_view payload) {
        auto &s = *this;
        if (s.failed || !s.configured) return;
        TargetReport value;
        if (!decode_target_report(reinterpret_cast<const uint8_t *>(payload.data()),payload.size(),value)) {
            s.observed[unsigned(Family::buttons)] = Observation::fault;
            s.diagnostic = "Invalid report from authenticated receiver";
            s.fail("Target report stream failed; restart enhancements"); return;
        }
        s.report_native = value.native;
        try {
            if (s.system_pointer()) {
                const uint8_t markers = value.markers & remap_sources(s.config);
                for (unsigned physical = 2; physical < 5; ++physical) {
                    const uint8_t bit = uint8_t(1u << physical);
                    if (!((s.report_markers ^ markers) & bit)) continue;
                    if (s.decisions.size() == 64) {
                        s.fail("Target marker delivery stalled; restart enhancements"); return;
                    }
                    s.decisions.push_back({physical + 3,(markers & bit) != 0,false});
                }
                s.report_markers = markers;
                s.flush_system();
                return;
            }
            const double time = s.clock();
            const uint8_t before = s.held, before_native = s.engine.native_buttons();
            s.held = value.markers & remap_sources(s.config);
            const auto result = s.engine.process({s.held,value.x,value.y},s.flags,time);
            const uint8_t after_native = s.engine.native_buttons();
            for (unsigned physical = 2; physical < 5; ++physical) {
                const uint8_t bit = uint8_t(1u << physical);
                if (!((before ^ s.held) & bit)) continue;
                const bool down = (s.held & bit) != 0;
                if (s.decisions.size() == 64) {
                    s.diagnostic = "Pending target marker decisions overflowed";
                    s.fail("Target marker delivery stalled; restart enhancements"); return;
                }
                s.decisions.push_back({physical + 3,down,((down ? after_native : before_native) & bit) != 0});
            }
            if (before != s.held) s.observed[unsigned(Family::buttons)] = Observation::observed;
            if (value.x || value.y)
                s.observed[unsigned(s.held ? Family::dragged : Family::movement)] = Observation::observed;
            if (s.failed || !s.deliver(result)) return;
            s.flush_markers();
        } catch (const std::exception &) { s.fail("Cannot process target input report"); }
    }
    bool validate_sender(double time) {
        if (!tap || time < sender_check_at) return true;
        sender_check_at = time + .5;
        const auto current = pointing_services();
        if (current.readable && current.count == 1 && current.id == sender) return true;
        // The registry can change before the run loop delivers HID removal.
        // Only a complete, unambiguous scan proves a lifecycle replacement.
        if (current.readable && current.count <= 1) {
            device_removed = true;
            return fail("Virtual pointing service was removed or replaced");
        }
        return fail("Virtual pointing service is unreadable or ambiguous");
    }
    static void button_value(void *context, IOReturn status, void *, IOHIDValueRef value) {
        if (status != kIOReturnSuccess || !value) return;
        auto &s = *static_cast<Impl *>(context);
        if (s.failed) return;
        const auto element = IOHIDValueGetElement(value);
        const unsigned page = IOHIDElementGetUsagePage(element);
        const unsigned usage = IOHIDElementGetUsage(element);
        if (page == 9 && usage >= 1 && usage <= 8) {
            const bool pressed = IOHIDValueGetIntegerValue(value) != 0;
            const auto match = s.sources.observe(PointerSource::Key::button(IOHIDValueGetTimeStamp(value), usage - 1,
                pressed), button_device_id(IOHIDElementGetDevice(element)),s.button_device);
            // This native edge already passed unchanged. Learn its ownership
            // without reposting it; older HID aliases cannot undo newer CG input.
            if (usage <= 5 && match.cg_first && match.source == s.button_device)
                (void)s.update_native(usage - 1,pressed,match.cg_order);
            s.check_button_evidence();
        } else if (page == 1 && (usage == 0x30 || usage == 0x31) && IOHIDElementIsRelative(element)) {
            const auto stamp = IOHIDValueGetTimeStamp(value);
            const auto id = button_device_id(IOHIDElementGetDevice(element));
            s.sources.observe(PointerSource::Key::motion(stamp),id,s.button_device);
        }
    }
    static void button_removed(void *context, IOReturn, void *, IOHIDDeviceRef device) {
        auto &s = *static_cast<Impl *>(context);
        if (!s.failed && s.button_device && button_device_id(device) == s.button_device) {
            s.sources.clear();
            s.device_removed = true;
            s.fail("Virtual pointing button device was removed");
        }
    }
    bool open_buttons() {
        button_manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
        if (!button_manager) { error = "Cannot create pointer button observer"; return false; }
        // Observe pointing devices to detect same-key conflicts, but retain the
        // exact virtual device as the only source eligible for remapping.
        IOHIDManagerSetDeviceMatchingMultiple(button_manager, (__bridge CFArrayRef)@[
            @{@"DeviceUsagePage": @1, @"DeviceUsage": @1},
            @{@"DeviceUsagePage": @1, @"DeviceUsage": @2}]);
        IOHIDManagerSetInputValueMatchingMultiple(button_manager, (__bridge CFArrayRef)@[
            @{@"UsagePage": @9}, @{@"UsagePage": @1, @"Usage": @0x30}, @{@"UsagePage": @1, @"Usage": @0x31}]);
        IOHIDManagerRegisterInputValueCallback(button_manager, button_value, this);
        IOHIDManagerRegisterDeviceRemovalCallback(button_manager, button_removed, this);
        IOHIDManagerScheduleWithRunLoop(button_manager, runloop, kCFRunLoopCommonModes);
        if (IOHIDManagerOpen(button_manager, kIOHIDOptionsTypeNone) != kIOReturnSuccess) {
            error = "Cannot open read-only pointer button observer"; return false;
        }
        CFSetRef devices = IOHIDManagerCopyDevices(button_manager);
        unsigned count = 0;
        if (devices) {
            const auto visit = [](const void *value, void *context) {
                auto &[s, count] = *static_cast<std::pair<Impl *, unsigned *> *>(context);
                const auto device = static_cast<IOHIDDeviceRef>(const_cast<void *>(value));
                if (!button_device_matches(device)) return;
                const uint64_t id = button_device_id(device);
                if (!id || id == s->button_device) return;
                ++*count;
                if (!s->button_device) s->button_device = id;
            };
            std::pair context{this, &count};
            CFSetApplyFunction(devices, visit, &context);
            CFRelease(devices);
        }
        if (count != 1) { error = "Expected one matching virtual pointing button device"; return false; }
        return true;
    }
    void release_fallback() {
        // Rewritten fallback downs have reached applications. Once the tap is
        // removed their marker ups cannot release them; release only targets
        // that are not still held by native HID input. A hardware hold of the
        // same button on any device delivers its own up, so do not release
        // another mouse's hold early.
        const uint8_t buttons = fallback & uint8_t(~native);
        if (!buttons) return;
        CGEventRef cursor = CGEventCreate(nullptr);
        const CGPoint location = cursor ? CGEventGetLocation(cursor) : CGPointZero;
        if (cursor) CFRelease(cursor);
        for (unsigned button = 2; button < 5; ++button) {
            if (!(buttons & (1u << button)) ||
                CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, CGMouseButton(button))) continue;
            if (CGEventRef event = CGEventCreateMouseEvent(nullptr, kCGEventOtherMouseUp, location, CGMouseButton(button))) {
                CGEventPost(kCGSessionEventTap, event);
                CFRelease(event);
            }
        }
    }
    void close_tap() {
        if (tap) CGEventTapEnable(tap, false);
        if (source) { CFRunLoopRemoveSource(runloop, source, kCFRunLoopCommonModes); CFRelease(source); }
        if (tap) { CFMachPortInvalidate(tap); CFRelease(tap); }
        if (button_manager) {
            IOHIDManagerClose(button_manager, kIOHIDOptionsTypeNone);
            IOHIDManagerUnscheduleFromRunLoop(button_manager, runloop, kCFRunLoopCommonModes);
            CFRelease(button_manager);
        }
        clear_markers();
        button_manager = nullptr; button_device = 0; sources.clear(); native_orders = {};
        source = nullptr; tap = nullptr; runloop = nullptr; sender = 0; sender_check_at = 0;
    }
    static CGEventRef callback(CGEventTapProxy, CGEventType type, CGEventRef event, void *context) {
        auto &s = *static_cast<Impl *>(context);
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            s.fail("Pointer event tap was disabled"); return event;
        }
        uint64_t sender = 0;
        if (CFTypeRef hid = s.copy_hid(event)) { sender = s.sender_id(hid); CFRelease(hid); }
        PointerSource::Match observed;
        if (down(type) || up(type)) {
            const auto button = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
            if (button >= 0 && button < 8) {
                // On the supported macOS, anonymous CGHID button timestamps
                // are the original Mach ticks, exactly as in IOHIDValue.
                // Session-tap timestamps are rewritten; never use a time window.
                const auto key = PointerSource::Key::button(CGEventGetTimestamp(event), unsigned(button), down(type));
                // A directly identified CG event may precede its HID alias.
                // Remember it as consumed so that alias cannot look pending.
                const bool eligible = sender ? sender == s.sender :
                    CGEventGetIntegerValueField(event,kCGEventSourceUnixProcessID) == 0;
                if (eligible) {
                    if (sender) s.sources.observe(key,s.button_device,s.button_device);
                    observed = s.sources.take(key);
                }
                s.check_button_evidence();
            }
        } else if (movement(type)) {
            // Dragged events can lose the embedded sender too. Exact HID
            // identity authorizes the system pointer delta, never raw counts
            // or all movement during a held-button window.
            const bool eligible = sender ? sender == s.sender :
                CGEventGetIntegerValueField(event,kCGEventSourceUnixProcessID) == 0;
            if (eligible) observed = s.sources.take(PointerSource::Key::motion(CGEventGetTimestamp(event)));
        }
        Origin origin = Origin::unknown;
        if (sender) origin = sender == s.sender ? Origin::target : Origin::other;
        else if (CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == 0 &&
                 observed.state == PointerSource::State::unique &&
                 (!movement(type) || (CGEventGetFlags(event) & kCGEventFlagMaskNonCoalesced)))
            origin = observed.source == s.button_device ? Origin::target : Origin::other;
        if (origin != Origin::target && (down(type) || up(type))) {
            // Only the receiver emits private marker buttons; one without
            // target identity means source matching no longer recognizes it.
            const auto number = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
            if (number >= 5 && number <= 7 && !(s.unattributed_markers++ & (s.unattributed_markers - 1))) {
                s.diagnostic = "Private marker button without target identity";
                mc203se::log("MARKER_UNATTRIBUTED count=%u button=%lld sender=%llx expected=%llx pid=%lld evidence=%d",
                    s.unattributed_markers, number, (unsigned long long)sender, (unsigned long long)s.sender,
                    CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID), int(observed.state));
            }
        }
        try { return s.process(event,{origin,observed},s.clock()); }
        catch (const std::exception &) { s.fail("Cannot process pointer input"); return event; }
    }
};
PointerInput::PointerInput(EffectSink effects, WheelSink wheel, ModifierSink modifiers, Clock clock)
    : impl_(std::make_unique<Impl>(std::move(effects), std::move(wheel), std::move(modifiers), clock)) {}
PointerInput::~PointerInput() { stop(); }
void PointerInput::target_report(std::string_view payload) { impl_->target_report(payload); }
bool PointerInput::ready(const Config &candidate) {
    auto &s = *impl_;
    if (!needs_tap(candidate)) return true;
    if (s.failed) return false;
    if (s.tap) {
        if (!s.validate_sender(s.clock())) return false;
        s.error.clear(); return true;
    }
    // A missing or ambiguous service is retried at the sender-check cadence,
    // not on every session poll. The last failure remains the reported error.
    const double time = s.clock();
    if (time < s.open_at) return false;
    s.open_at = time + .5;
    s.error.clear();
    if (!s.copy_hid || !s.sender_id) { s.error = "Required pointer source APIs are unavailable"; return false; }
    if (!AXIsProcessTrusted()) { s.error = "Accessibility permission is unavailable for pointer input"; return false; }
    const auto current = pointing_services();
    if (!current.readable || current.count != 1) {
        s.error = "Expected one readable matching Karabiner virtual pointing service"; return false;
    }
    s.sender = current.id;
    s.sender_check_at = time + .5;
    // Bootstrap modifiers already held when the observer starts. Subsequent
    // changes come only from delivered keyboard flagsChanged events, never
    // from sampling global state during a report/animation callback.
    s.flags = modifiers(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState));
    s.runloop = CFRunLoopGetCurrent();
    if (!s.open_buttons()) { s.close_tap(); return false; }
    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventLeftMouseDragged) |
        CGEventMaskBit(kCGEventRightMouseDragged) | CGEventMaskBit(kCGEventOtherMouseDragged) |
        CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventLeftMouseUp) |
        CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventRightMouseUp) |
        CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventOtherMouseUp) |
        CGEventMaskBit(kCGEventScrollWheel) | CGEventMaskBit(kCGEventFlagsChanged);
    s.tap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, Impl::callback, &s);
    if (!s.tap) { s.close_tap(); s.error = "Cannot create pointer event tap"; return false; }
    s.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, s.tap, 0);
    if (!s.source) { s.close_tap(); s.error = "Cannot create pointer runloop source"; return false; }
    CFRunLoopAddSource(s.runloop, s.source, kCFRunLoopCommonModes);
    CGEventTapEnable(s.tap, true);
    if (!CGEventTapIsEnabled(s.tap)) return s.fail("Pointer event tap is unavailable");
    s.open_at = 0;
    return true;
}
void PointerInput::configure(const Config &config) {
    auto &s = *impl_;
    if (!idle()) throw std::logic_error("pointer configuration requires idle input");
    s.engine.configure(config); s.config = config; s.failed = s.device_removed = false; s.configured = true; s.error.clear(); s.diagnostic.clear();
    s.sources.clear(); s.clear_markers(); s.observed = {}; s.native_orders = {};
    if (!needs_tap(config)) s.close_tap();
}
bool PointerInput::tick(double time) {
    auto &s = *impl_;
    if (s.failed) return false;
    if (!s.validate_sender(time)) return false;
    if (s.system_pointer() && !s.system_inputs.empty()) return true;
    return s.deliver(s.engine.tick(time));
}
void PointerInput::stop() {
    auto &s = *impl_;
    s.drain_native_inputs();
    s.release_fallback();
    s.close_tap();
    const double time = s.clock();
    (void)s.deliver(s.engine.cancel(time));
    (void)s.engine.process({}, 0, s.clock());
    s.held = s.cg_held = s.report_markers = s.report_native = s.native = s.fallback = 0; s.flags = 0;
    s.failed = false; s.configured = false; s.device_removed = false;
}
bool PointerInput::idle() const {
    return !impl_->held && !impl_->cg_held && !impl_->report_markers && !impl_->report_native && !impl_->native && !impl_->fallback &&
        impl_->decisions.empty() && impl_->marker_events.empty() && impl_->system_inputs.empty() && impl_->engine.idle();
}
const std::string &PointerInput::error() const { return impl_->error; }
bool PointerInput::device_removed() const { return impl_->device_removed; }
const std::string &PointerInput::diagnostic() const { return impl_->diagnostic; }
std::array<PointerInput::Observation, unsigned(PointerInput::Family::count)> PointerInput::observations() const {
    return impl_->observed;
}
CGEventRef PointerInput::Impl::process(CGEventRef event, Attribution attribution, double time) {
    auto &s = *this;
    const auto type = CGEventGetType(event);
    if (attribution.origin == Origin::target && !s.failed) s.observation(event,Observation::observed);
    if (!s.configured) return event;
    if (attribution.origin == Origin::unknown && (down(type) || up(type)) && !s.system_inputs.empty()) {
        const auto number = CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber);
        const auto pending_native = std::find_if(s.system_inputs.rbegin(),s.system_inputs.rend(),
            [number](const SystemInput &input) { return input.event && input.number < 5 && input.number == number; });
        // The target's next edge for this button must reverse its newest
        // retained edge. A repeated direction is another device's input.
        if (pending_native != s.system_inputs.rend() && pending_native->down != down(type)) {
            // This may be a target edge whose identity arrived late. Preserve
            // native order without retaining or rewriting the anonymous event.
            s.drain_native_inputs();
            s.fail("Native button input overtook pending target delivery; restart enhancements");
            return event;
        }
    }
    if (type == kCGEventFlagsChanged) {
        if (s.failed) return event;
        s.flags = modifiers(CGEventGetFlags(event));
        if (!s.changed(s.flags)) { s.fail("Cannot update pointer modifiers"); return event; }
        if (s.system_pointer() && !s.system_inputs.empty())
            (void)s.queue_system({{s.cg_held},s.flags,time});
        else if (!s.deliver(s.engine.process({s.held}, s.flags, time)))
            s.fail("Cannot update pointer modifiers");
        return event;
    }
    if (s.system_pointer() && movement(type)) {
        // Explicit global-motion mode: movement from any mouse may contribute
        // only while a source-verified TAIDU remap marker is held. This does not
        // attribute the movement to TAIDU or authorize rewriting another mouse.
        if (!s.failed && s.cg_held) {
            const auto x = CGEventGetIntegerValueField(event,kCGMouseEventDeltaX);
            const auto y = CGEventGetIntegerValueField(event,kCGMouseEventDeltaY);
            if (x < std::numeric_limits<int>::min() || x > std::numeric_limits<int>::max() ||
                y < std::numeric_limits<int>::min() || y > std::numeric_limits<int>::max()) {
                s.fail("System pointer movement exceeds supported range");
            } else {
                s.observation(event,Observation::observed);
                const SystemInput input{{s.cg_held,int(x),int(y)},s.flags,time};
                if (s.system_inputs.empty()) (void)s.process_system(input);
                else (void)s.queue_system(input);
            }
        }
        if (attribution.origin != Origin::target) return event;
    }
    if (attribution.origin == Origin::unknown && attribution.match.target_seen &&
        attribution.match.state == PointerSource::State::ambiguous &&
        CGEventGetIntegerValueField(event,kCGEventSourceUnixProcessID) == 0) {
        s.observation(event,Observation::fault);
        s.diagnostic = "Conflicting system pointer identity";
        // An ambiguous release cannot be rewritten or left as a live owned
        // hold. Session failure closes the tap and balances only our fallback
        // output; the unknown event itself remains untouched.
        if ((down(type) || up(type)) && (s.native || s.fallback || !s.marker_events.empty() ||
            (s.system_pointer() && (s.cg_held || !s.decisions.empty() || !s.system_inputs.empty() || !s.engine.idle()))))
            s.fail("Target button identity conflict; restart enhancements");
    }
    if (attribution.origin != Origin::target) return event;
    if (type == kCGEventScrollWheel) {
        if (s.failed || !needs_scroll_output(s.config) || CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous)) return event;
        if (!s.wheel(event, time)) s.fail("Cannot transform pointer wheel input");
        return nullptr;
    }
    if (down(type) || up(type)) {
        const auto number = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
        if (number >= 0 && number < 5) {
            if (s.system_pointer() && number >= 2 && !s.system_inputs.empty()) {
                if (!s.failed && s.queue_system({{},s.flags,time,event,unsigned(number),down(type),attribution.match.cg_order})) return nullptr;
                // A failed enqueue must not let this newest native up overtake
                // an older retained down. Drain output before handling it live.
                s.drain_native_inputs();
            }
            return s.process_native(event,unsigned(number),down(type),attribution.match.cg_order);
        }
        if (number < 5 || number > 7) return event;
        const auto physical = unsigned(number - 3);
        const uint8_t bit = uint8_t(1u << physical);
        if (!(remap_sources(s.config) & bit)) return event;
        if (s.failed) return nullptr; // Keep already-owned marker transitions private.
        if (attribution.match.state == PointerSource::State::consumed) return nullptr;
        if (s.system_pointer()) {
            if (bool(s.cg_held & bit) == down(type)) return nullptr;
            if (down(type)) s.cg_held |= bit; else s.cg_held &= uint8_t(~bit);
            const SystemInput input{{s.cg_held},s.flags,time,event,unsigned(number),down(type)};
            const auto credit = s.marker_credit(unsigned(number));
            if (s.system_inputs.empty() && credit != s.decisions.end() && credit->down == down(type)) {
                s.decisions.erase(credit);
                return s.process_system(input);
            }
            (void)s.queue_system(input);
            s.flush_system();
            return nullptr;
        }
        if (s.marker_events.size() == 64) {
            s.fail("Target marker report delivery stalled; restart enhancements"); return nullptr;
        }
        const auto copy = CGEventCreateCopy(event);
        if (!copy) { s.fail("Cannot retain target marker event"); return nullptr; }
        try {
            s.marker_events.push_back({PointerSource::Key::button(CGEventGetTimestamp(event),unsigned(number),down(type)),copy});
        } catch (...) { CFRelease(copy); throw; }
        s.flush_markers();
        return nullptr;
    }
    if (movement(type)) {
        // Receiver mode recognizes only complete target reports; system mode
        // has already consumed its selected global delta above.
        // The HID state contains private markers but not rewritten fallback
        // holds. Preserve existing native drags (including another device's
        // hold); repair marker drags and movement while a fallback is held.
        const auto button = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
        if ((type == kCGEventOtherMouseDragged && button >= 5 && button <= 7) ||
            (type == kCGEventMouseMoved && s.fallback)) {
            const uint8_t native = s.native | s.fallback;
            if (!native) CGEventSetType(event, kCGEventMouseMoved);
            else {
                unsigned target = button >= 0 && button < 5 && (native & (1u << button)) ? unsigned(button) : 0;
                while (!(native & (1u << target))) ++target;
                CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, target);
                CGEventSetType(event, target == 0 ? kCGEventLeftMouseDragged :
                    target == 1 ? kCGEventRightMouseDragged : kCGEventOtherMouseDragged);
            }
        }
    }
    return event;
}
}
