// SPDX-License-Identifier: MIT
#include "pointer_input.hpp"
#include "button_engine.hpp"
#include "pointer_source.hpp"
#include "motion_continuity.hpp"
#include "input_policy.hpp"
#include "input_wire.hpp"
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <algorithm>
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
bool property(io_service_t service, CFStringRef key, int64_t expected) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    int64_t number = 0;
    bool matches = value && CFGetTypeID(value) == CFNumberGetTypeID() &&
        CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &number) && number == expected;
    if (value) CFRelease(value);
    return matches;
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
uint64_t unique_sender() {
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleUserHIDEventService"), &iterator)) return 0;
    uint64_t found = 0;
    unsigned count = 0;
    while (io_service_t service = IOIteratorNext(iterator)) {
        CFTypeRef name = IORegistryEntryCreateCFProperty(service, CFSTR("Product"), kCFAllocatorDefault, 0);
        const bool matches = name && CFGetTypeID(name) == CFStringGetTypeID() &&
            CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0")) &&
            property(service, CFSTR("VendorID"), 0x16c0) && property(service, CFSTR("ProductID"), 0x27da) &&
            property(service, CFSTR("PrimaryUsagePage"), 1) && property(service, CFSTR("PrimaryUsage"), 2);
        if (matches) {
            ++count;
            if (IORegistryEntryGetRegistryEntryID(service, &found) != KERN_SUCCESS) found = 0;
        }
        if (name) CFRelease(name);
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return count == 1 ? found : 0;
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
    MotionContinuity continuity;
    std::array<Observation, unsigned(Family::count)> observed{};
    std::optional<Effect> active_drag;
    CopyHID copy_hid = reinterpret_cast<CopyHID>(dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent"));
    SenderID sender_id = reinterpret_cast<SenderID>(dlsym(RTLD_DEFAULT, "IOHIDEventGetSenderID"));
    uint64_t sender = 0;
    uint8_t held = 0, native = 0, fallback = 0;
    uint32_t flags = 0;
    double sender_check_at = 0;
    bool failed = false, configured = false, needs_motion = false;
    std::string error, diagnostic;
    Impl(EffectSink effect_sink, WheelSink wheel_sink, ModifierSink modifier_sink, Clock time)
        : effects(std::move(effect_sink)), wheel(std::move(wheel_sink)),
          changed(std::move(modifier_sink)), clock(time) {}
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
    bool cancel_recognition(double time) {
        // Only synthetic recognition is cancelled. Already-delivered native
        // fallback holds retain their real release path.
        (void)engine.cancel_recognition(time);
        fallback = engine.native_buttons();
        if (active_drag) {
            auto cancel = *active_drag; cancel.phase = Phase::cancel;
            active_drag.reset();
            if (!effects(cancel)) return fail("Cannot cancel incomplete pointer gesture");
        }
        return true;
    }
    bool cancel_incomplete(double time) {
        observed[unsigned(Family::dragged)] = Observation::fault;
        diagnostic = "Target motion has no attributed system event; gesture cancelled";
        return cancel_recognition(time);
    }
    bool deliver(const EngineResult &result, double time, uint64_t stamp = UINT64_MAX) {
        const bool acts = std::any_of(result.effects.begin(),result.effects.end(),
            [](const Effect &effect) { return effect.phase != Phase::cancel; });
        if (needs_motion && acts && continuity.pending(stamp)) {
            return cancel_incomplete(time);
        }
        for (const auto &effect : result.effects) {
            if (!effects(effect)) return fail("Cannot execute remapped pointer action");
            if (effect.phase == Phase::begin) active_drag = effect;
            else if (effect.phase == Phase::end || effect.phase == Phase::cancel) active_drag.reset();
        }
        return true;
    }
    bool validate_sender(double time) {
        if (!tap || time < sender_check_at) return true;
        sender_check_at = time + .5;
        if (unique_sender() != sender) return fail("Virtual pointing service changed or is ambiguous");
        return true;
    }
    static void button_value(void *context, IOReturn status, void *, IOHIDValueRef value) {
        if (status != kIOReturnSuccess || !value) return;
        auto &s = *static_cast<Impl *>(context);
        if (s.failed) return;
        const auto element = IOHIDValueGetElement(value);
        const unsigned page = IOHIDElementGetUsagePage(element);
        const unsigned usage = IOHIDElementGetUsage(element);
        if (page == 9 && usage >= 1 && usage <= 8) {
            s.sources.observe(PointerSource::Key::button(IOHIDValueGetTimeStamp(value), usage - 1,
                IOHIDValueGetIntegerValue(value) != 0), button_device_id(IOHIDElementGetDevice(element)),s.button_device);
            s.check_button_evidence();
        } else if (page == 1 && (usage == 0x30 || usage == 0x31) && IOHIDElementIsRelative(element)) {
            const auto stamp = IOHIDValueGetTimeStamp(value);
            const auto id = button_device_id(IOHIDElementGetDevice(element));
            s.sources.observe(PointerSource::Key::motion(stamp),id,s.button_device);
            if (id == s.button_device && IOHIDValueGetIntegerValue(value)) s.continuity.observe(stamp);
        }
    }
    static void button_removed(void *context, IOReturn, void *, IOHIDDeviceRef device) {
        auto &s = *static_cast<Impl *>(context);
        s.sources.clear();
        if (button_device_id(device) == s.button_device) s.fail("Virtual pointing button device was removed");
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
        // that are not still held by native HID input.
        const uint8_t buttons = fallback & uint8_t(~native);
        if (!buttons) return;
        CGEventRef cursor = CGEventCreate(nullptr);
        const CGPoint location = cursor ? CGEventGetLocation(cursor) : CGPointZero;
        if (cursor) CFRelease(cursor);
        for (unsigned button = 2; button < 5; ++button) {
            if (!(buttons & (1u << button))) continue;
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
        button_manager = nullptr; button_device = 0; sources.clear(); continuity.clear();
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
                if (sender && sender == s.sender) s.sources.observe(key,s.button_device,s.button_device);
                observed = s.sources.take(key);
                s.check_button_evidence();
            }
        } else if (movement(type)) {
            // Dragged events can lose the embedded sender too. Exact HID
            // identity authorizes the system pointer delta, never raw counts
            // or all movement during a held-button window.
            observed = s.sources.take(PointerSource::Key::motion(CGEventGetTimestamp(event)));
        }
        Origin origin = Origin::unknown;
        if (sender) origin = sender == s.sender ? Origin::target : Origin::other;
        else if (CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == 0 &&
                 observed.state == PointerSource::State::unique)
            origin = observed.source == s.button_device ? Origin::target : Origin::other;
        try { return s.process(event,{origin,observed},s.clock()); }
        catch (const std::exception &) { s.fail("Cannot process pointer input"); return event; }
    }
};
PointerInput::PointerInput(EffectSink effects, WheelSink wheel, ModifierSink modifiers, Clock clock)
    : impl_(std::make_unique<Impl>(std::move(effects), std::move(wheel), std::move(modifiers), clock)) {}
PointerInput::~PointerInput() { stop(); }
bool PointerInput::ready(const Config &candidate) {
    auto &s = *impl_;
    if (!needs_tap(candidate)) return true;
    if (s.failed) return false;
    if (s.tap) {
        if (!CGEventTapIsEnabled(s.tap)) return s.fail("Pointer event tap is unavailable");
        if (!s.validate_sender(s.clock())) return false;
        s.error.clear(); return true;
    }
    s.error.clear();
    if (!s.copy_hid || !s.sender_id) { s.error = "Required pointer source APIs are unavailable"; return false; }
    if (!AXIsProcessTrusted()) { s.error = "Accessibility permission is unavailable for pointer input"; return false; }
    s.sender = unique_sender();
    if (!s.sender) { s.error = "Expected one matching Karabiner virtual pointing service"; return false; }
    s.sender_check_at = s.clock() + .5;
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
    return true;
}
void PointerInput::configure(const Config &config) {
    auto &s = *impl_;
    if (!idle()) throw std::logic_error("pointer configuration requires idle input");
    s.engine.configure(config); s.config = config; s.failed = false; s.configured = true; s.error.clear(); s.diagnostic.clear();
    s.needs_motion = std::any_of(config.bindings.begin(),config.bindings.end(),
        [](const Binding &binding) { return binding.trigger == Trigger::drag; });
    s.sources.clear(); s.continuity.clear(); s.observed = {};
    if (!needs_tap(config)) s.close_tap();
}
bool PointerInput::tick(double time) {
    auto &s = *impl_;
    if (s.failed) return false;
    if (!s.validate_sender(time)) return false;
    return s.deliver(s.engine.tick(time),time);
}
void PointerInput::stop() {
    auto &s = *impl_;
    s.release_fallback();
    s.close_tap();
    const double time = s.clock();
    (void)s.deliver(s.engine.cancel(time),time);
    (void)s.engine.process({}, 0, s.clock());
    s.held = s.native = s.fallback = 0; s.flags = 0;
    s.active_drag.reset();
    s.failed = false; s.configured = false;
}
bool PointerInput::idle() const { return !impl_->held && !impl_->native && impl_->engine.idle(); }
const std::string &PointerInput::error() const { return impl_->error; }
const std::string &PointerInput::diagnostic() const { return impl_->diagnostic; }
std::array<PointerInput::Observation, unsigned(PointerInput::Family::count)> PointerInput::observations() const {
    return impl_->observed;
}
CGEventRef PointerInput::Impl::process(CGEventRef event, Attribution attribution, double time) {
    auto &s = *this;
    const auto type = CGEventGetType(event);
    if (attribution.origin == Origin::target && !s.failed) s.observation(event,Observation::observed);
    if (!s.configured) return event;
    if (type == kCGEventFlagsChanged) {
        if (s.failed) return event;
        s.flags = modifiers(CGEventGetFlags(event));
        if (!s.changed(s.flags) || !s.deliver(s.engine.process({s.held}, s.flags, time),time))
            s.fail("Cannot update pointer modifiers");
        return event;
    }
    if (attribution.origin == Origin::unknown && attribution.match.target_seen &&
        attribution.match.state == PointerSource::State::ambiguous &&
        CGEventGetIntegerValueField(event,kCGEventSourceUnixProcessID) == 0) {
        s.observation(event,Observation::fault);
        s.diagnostic = "Conflicting target input identity; gesture cancelled";
        if (!s.engine.idle()) (void)s.cancel_recognition(time);
        // An ambiguous release cannot be rewritten or left as a live owned
        // hold. Session failure closes the tap and balances only our fallback
        // output; the unknown event itself remains untouched.
        if ((down(type) || up(type)) && (s.held || s.native || s.fallback))
            s.fail("Target button identity conflict; restart enhancements");
    }
    if (attribution.origin != Origin::target) return event;
    s.flags = modifiers(CGEventGetFlags(event));
    if (type == kCGEventScrollWheel) {
        if (s.failed || !needs_scroll_output(s.config) || CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous)) return event;
        if (!s.wheel(event, time)) s.fail("Cannot transform pointer wheel input");
        return nullptr;
    }
    if (down(type) || up(type)) {
        const auto number = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
        if (number >= 0 && number < 5) {
            const uint8_t bit = uint8_t(1u << number);
            const uint8_t before = s.native | s.fallback;
            if (down(type)) s.native |= bit; else s.native &= uint8_t(~bit);
            if (!((before ^ (s.native | s.fallback)) & bit)) return nullptr;
            return event;
        }
        if (number < 5 || number > 7) return event;
        const auto physical = unsigned(number - 3);
        const uint8_t bit = uint8_t(1u << physical);
        if (!(remap_sources(s.config) & bit)) return event;
        if (s.failed) return nullptr; // Keep already-owned marker transitions private.
        const uint8_t before = s.native | s.fallback;
        if (down(type) && !s.held) s.continuity.begin(CGEventGetTimestamp(event));
        if (down(type)) s.held |= bit; else s.held &= uint8_t(~bit);
        // Release can postpone a click for a multi-click rule. Resolve known
        // gaps before ending its epoch, even when this frame emits no effect.
        if (!s.held && s.needs_motion && s.continuity.pending(CGEventGetTimestamp(event)) &&
            !s.cancel_incomplete(time)) {
            s.continuity.end(CGEventGetTimestamp(event)); return nullptr;
        }
        auto result = s.engine.process({s.held}, s.flags, time);
        const bool delivered = s.deliver(result,time,CGEventGetTimestamp(event));
        if (!s.held) s.continuity.end(CGEventGetTimestamp(event));
        if (!delivered) return nullptr;
        s.fallback = s.engine.native_buttons();
        if (!((before ^ (s.native | s.fallback)) & bit)) return nullptr;
        CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, physical);
        CGEventSetType(event, down(type) ? kCGEventOtherMouseDown : kCGEventOtherMouseUp);
        return event;
    }
    if (movement(type)) {
        s.continuity.confirm(CGEventGetTimestamp(event));
        const int64_t x = CGEventGetIntegerValueField(event, kCGMouseEventDeltaX);
        const int64_t y = CGEventGetIntegerValueField(event, kCGMouseEventDeltaY);
        if (x < std::numeric_limits<int>::min() || x > std::numeric_limits<int>::max() ||
            y < std::numeric_limits<int>::min() || y > std::numeric_limits<int>::max()) {
            s.fail("Pointer movement exceeds supported range");
        } else if (!s.failed) {
            (void)s.deliver(s.engine.process({s.held, int(x), int(y)}, s.flags, time),time,CGEventGetTimestamp(event));
        }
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
