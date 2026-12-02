// SPDX-License-Identifier: MIT
// Symbolic-hotkey and system-key strategy adapted from Noah Nuebling's MIT
// Actions.m, MMF 2.2.5. See compat/mac-mouse-fix/effects-MIT.txt.
#include "mac_effects.hpp"
#include "scroll_engine.hpp"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreVideo/CoreVideo.h>
#include <dlfcn.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <mutex>
#include <cmath>
#include <cstring>
#include <map>
#include <limits>
#include <utility>

namespace mc203se::input {
namespace {
CGEventFlags flags(uint32_t mods) {
    CGEventFlags value = 0;
    if (mods & shift) value |= kCGEventFlagMaskShift;
    if (mods & control) value |= kCGEventFlagMaskControl;
    if (mods & option) value |= kCGEventFlagMaskAlternate;
    if (mods & command) value |= kCGEventFlagMaskCommand;
    if (mods & fn) value |= kCGEventFlagMaskSecondaryFn;
    return value;
}
uint32_t normalized(CGEventFlags f) {
    uint32_t value = 0;
    if (f & kCGEventFlagMaskShift) value |= shift;
    if (f & kCGEventFlagMaskControl) value |= control;
    if (f & kCGEventFlagMaskAlternate) value |= option;
    if (f & kCGEventFlagMaskCommand) value |= command;
    if (f & kCGEventFlagMaskSecondaryFn) value |= fn;
    return value;
}
CGPoint pointer_location() {
    CGEventRef event = CGEventCreate(nullptr);
    if (!event) return CGPointZero;
    CGPoint point = CGEventGetLocation(event);
    CFRelease(event);
    return point;
}
void set_i(CGEventRef e, int field, int64_t value) {
    CGEventSetIntegerValueField(e, static_cast<CGEventField>(field), value);
}
void set_d(CGEventRef e, int field, double value) {
    CGEventSetDoubleValueField(e, static_cast<CGEventField>(field), value);
}
int phase_value(Phase phase) {
    switch (phase) {
    case Phase::begin: return 1;
    case Phase::change: return 2;
    case Phase::end: return 4;
    case Phase::cancel: return 8;
    case Phase::once: return 0;
    }
}
bool post_key(CGKeyCode key, CGEventFlags requested) {
    CGEventRef down = CGEventCreateKeyboardEvent(nullptr, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(nullptr, key, false);
    CGEventRef restore = CGEventCreate(nullptr);
    if (!down || !up || !restore) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        if (restore) CFRelease(restore);
        return false;
    }
    CGEventSetFlags(down, requested);
    CGEventSetFlags(up, requested);
    CGEventPost(kCGSessionEventTap, down);
    CGEventPost(kCGSessionEventTap, up);
    CGEventPost(kCGSessionEventTap, restore);
    CFRelease(down); CFRelease(up); CFRelease(restore);
    return true;
}
// Translate a character through the current keyboard layout instead of assuming
// US physical key positions. Named nonprinting keys intentionally use keycodes.
bool keycode(std::string_view name, CGKeyCode &key, CGEventFlags &extra) {
    static const std::map<std::string_view, CGKeyCode> names = {
        {"return",36},{"tab",48},{"space",49},{"delete",51},{"escape",53},
        {"left",123},{"right",124},{"down",125},{"up",126},{"home",115},
        {"end",119},{"page_up",116},{"page_down",121},{"forward_delete",117},
        {"f1",122},{"f2",120},{"f3",99},{"f4",118},{"f5",96},{"f6",97},
        {"f7",98},{"f8",100},{"f9",101},{"f10",109},{"f11",103},
        {"f12",111},{"f13",105},{"f14",107},{"f15",113},{"f16",106},
        {"f17",64},{"f18",79},{"f19",80},{"f20",90}};
    auto found = names.find(name);
    if (found != names.end()) { key = found->second; return true; }
    NSString *target = [[NSString alloc] initWithBytes:name.data() length:name.size()
                                               encoding:NSUTF8StringEncoding];
    if (!target) return false;
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    if (!source) return false;
    CFDataRef data = static_cast<CFDataRef>(TISGetInputSourceProperty(source,
                                                   kTISPropertyUnicodeKeyLayoutData));
    bool matched = false;
    if (data) {
        const auto *layout = reinterpret_cast<const UCKeyboardLayout *>(CFDataGetBytePtr(data));
        for (unsigned modifiers : {0u, unsigned(shiftKey), unsigned(optionKey),
                                    unsigned(shiftKey | optionKey)}) {
            for (unsigned code = 0; code < 128; ++code) {
                UInt32 dead = 0; UniChar chars[8]; UniCharCount count = 0;
                auto result = UCKeyTranslate(layout, code, kUCKeyActionDown,
                    modifiers >> 8, LMGetKbdType(), kUCKeyTranslateNoDeadKeysMask,
                    &dead, 8, &count, chars);
                if (result != noErr || !count) continue;
                NSString *candidate = [NSString stringWithCharacters:chars length:count];
                if (![candidate isEqualToString:target]) continue;
                key = code;
                if (modifiers & shiftKey) extra |= kCGEventFlagMaskShift;
                if (modifiers & optionKey) extra |= kCGEventFlagMaskAlternate;
                matched = true;
                break;
            }
            if (matched) break;
        }
    }
    CFRelease(source);
    return matched;
}
int symbolic_id(ActionType type) {
    switch (type) {
    case ActionType::mission_control: return 32;
    case ActionType::application_windows: return 33;
    case ActionType::show_desktop: return 36;
    case ActionType::launchpad: return 160;
    case ActionType::look_up: return 70;
    case ActionType::space_left: return 79;
    case ActionType::space_right: return 81;
    default: return -1;
    }
}
int consumer_key(ActionType type) {
    switch (type) {
    case ActionType::brightness_down: return 3;
    case ActionType::brightness_up: return 2;
    case ActionType::previous_track: return 20;
    case ActionType::play_pause: return 16;
    case ActionType::next_track: return 19;
    case ActionType::mute: return 7;
    case ActionType::volume_down: return 1;
    case ActionType::volume_up: return 0;
    default: return -1;
    }
}
}
bool accessibility_allowed() { return AXIsProcessTrusted() && CGPreflightPostEventAccess(); }
std::string application_under_pointer() {
    AXUIElementRef system = AXUIElementCreateSystemWide(), element = nullptr;
    if (!system) return {};
    AXUIElementSetMessagingTimeout(system, .02f);
    CGPoint point = pointer_location();
    AXError result = AXUIElementCopyElementAtPosition(system, point.x, point.y, &element);
    CFRelease(system);
    if (result != kAXErrorSuccess || !element) return {};
    pid_t pid = 0;
    result = AXUIElementGetPid(element, &pid);
    CFRelease(element);
    if (result != kAXErrorSuccess) return {};
    NSString *bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
    return bundle ? bundle.UTF8String : "";
}

// MMF 2.2.5 uses CVDisplayLink's measured frame period. Keep this API while
// matching its trajectory; session polling is not a display-frame clock.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
struct MacEffects::Impl {
    using GetHotkey = CGError (*)(int, UniChar *, UniChar *, uint32_t *);
    using SetHotkey = CGError (*)(int, UniChar, CGKeyCode, uint32_t);
    using GetEnabled = bool (*)(int);
    using SetEnabled = CGError (*)(int, bool);
    GetHotkey get = reinterpret_cast<GetHotkey>(dlsym(RTLD_DEFAULT, "CGSGetSymbolicHotKeyValue"));
    SetHotkey set = reinterpret_cast<SetHotkey>(dlsym(RTLD_DEFAULT, "CGSSetSymbolicHotKeyValue"));
    GetEnabled enabled = reinterpret_cast<GetEnabled>(dlsym(RTLD_DEFAULT, "CGSIsSymbolicHotKeyEnabled"));
    SetEnabled enable = reinterpret_cast<SetEnabled>(dlsym(RTLD_DEFAULT, "CGSSetSymbolicHotKeyEnabled"));
    using MainConnection = int (*)();
    using CopySpaces = CFArrayRef (*)(int, int);
    MainConnection main_connection = reinterpret_cast<MainConnection>(dlsym(RTLD_DEFAULT, "CGSMainConnectionID"));
    CopySpaces copy_spaces = reinterpret_cast<CopySpaces>(dlsym(RTLD_DEFAULT, "CGSCopySpaces"));
    // macOS 27 Dock reads dock swipes from an embedded IOHIDEvent, not CGEvent
    // fields (MMF 2.2.6). The attached event is copied; the caller releases it.
    using HIDCreate = CFTypeRef (*)(CFAllocatorRef, uint32_t, uint64_t, uint32_t);
    using HIDSetInteger = void (*)(CFTypeRef, uint32_t, CFIndex);
    using HIDSetDouble = void (*)(CFTypeRef, uint32_t, double);
    using HIDAppend = void (*)(CFTypeRef, CFTypeRef, uint32_t);
    using EventSetHID = void (*)(CGEventRef, CFTypeRef);
    HIDCreate hid_create = reinterpret_cast<HIDCreate>(dlsym(RTLD_DEFAULT, "IOHIDEventCreate"));
    HIDSetInteger hid_set_integer = reinterpret_cast<HIDSetInteger>(dlsym(RTLD_DEFAULT, "IOHIDEventSetIntegerValue"));
    HIDSetDouble hid_set_double = reinterpret_cast<HIDSetDouble>(dlsym(RTLD_DEFAULT, "IOHIDEventSetDoubleValue"));
    HIDAppend hid_append = reinterpret_cast<HIDAppend>(dlsym(RTLD_DEFAULT, "IOHIDEventAppendEvent"));
    EventSetHID event_set_hid = reinterpret_cast<EventSetHID>(dlsym(RTLD_DEFAULT, "SLEventSetIOHIDEvent"));
    bool hid_dock() const { return hid_create && hid_set_integer && hid_set_double && hid_append && event_set_hid; }
    struct Restore { int id; UniChar character, code; uint32_t modifiers; bool enabled; double at; };
    std::vector<Restore> restores;
    ScrollEngine scrolling;
    CGEventSourceRef scroll_source = nullptr;
    CVDisplayLinkRef display_link = nullptr;
    bool observing_displays = false;
    std::atomic<bool> displays_changed = false;
    // The display callback and input loop serialize only scrolling state.
    // Native pointer forwarding and button recognition do not take this lock.
    mutable std::mutex scroll_mutex;
    uint32_t scroll_modifiers = 0; // Last delivered wheel/flagsChanged event, in tap order.
    std::string scroll_error;
    bool display_failed = false;
    CGDirectDisplayID scroll_display = kCGNullDirectDisplay;
    bool application_overrides = false;
    std::string bundle; // Application under the pointer for the current tick sequence.
    std::string error;
    bool dragging = false, drag_started = false;
    bool repeat_dock_end = false;
    Phase dock_end_phase = Phase::end;
    double dock_repeat_at = 0;
    int drag_axis = 0;
    GestureConfig gestures;
    double drag_origin = 0, drag_last = 0, drag_scale = 0, drag_pending = 0;
    explicit Impl(const Config &config)
        : scrolling(config), application_overrides(!config.applications.empty()),
            gestures(config.gestures) {}
    ~Impl() {
        if (observing_displays) CGDisplayRemoveReconfigurationCallback(display_reconfigured, this);
        if (display_link) { CVDisplayLinkStop(display_link); CVDisplayLinkRelease(display_link); }
        if (scroll_source) CFRelease(scroll_source);
    }
    static void display_reconfigured(CGDirectDisplayID, CGDisplayChangeSummaryFlags flags, void *context) {
        if (flags & (kCGDisplayAddFlag | kCGDisplayRemoveFlag))
            static_cast<Impl *>(context)->displays_changed.store(true);
    }
    static CVReturn display_frame(CVDisplayLinkRef link, const CVTimeStamp *,
            const CVTimeStamp *, CVOptionFlags, CVOptionFlags *, void *context) {
        @autoreleasepool {
            auto &s = *static_cast<Impl *>(context);
            std::lock_guard lock(s.scroll_mutex);
            if (!s.scrolling.animating() || s.display_failed || s.displays_changed.load()) return kCVReturnSuccess;
            double period = CVDisplayLinkGetActualOutputVideoRefreshPeriod(link);
            if (!std::isfinite(period) || period <= 0) {
                const CVTime nominal = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link);
                period = !(nominal.flags & kCVTimeIsIndefinite) && nominal.timeScale > 0 ?
                    double(nominal.timeValue) / nominal.timeScale : 0;
            }
            try {
                if (!std::isfinite(period) || period <= 0) {
                    s.scroll_fail("Display refresh period is unavailable");
                } else {
                    s.send_scroll(s.scrolling.tick(NSProcessInfo.processInfo.systemUptime,
                                                   s.scroll_modifiers, period));
                }
            } catch (const std::exception &e) { s.scroll_fail(e.what()); }
            // The session loop stops the display link outside this mutex.
            // Never coalesce callbacks through a signalled run-loop source:
            // each display callback must advance exactly one MMF frame.
            s.display_failed = !s.scroll_error.empty();
        }
        return kCVReturnSuccess;
    }
    bool initialize_display() {
        if (display_link) return true;
        if (!observing_displays) {
            if (CGDisplayRegisterReconfigurationCallback(display_reconfigured, this) != kCGErrorSuccess)
                return fail("Cannot observe display changes for smooth scrolling");
            observing_displays = true;
        }
        const auto created = CVDisplayLinkCreateWithActiveCGDisplays(&display_link);
        if (created != kCVReturnSuccess || !display_link ||
            CVDisplayLinkSetOutputCallback(display_link, display_frame, this) != kCVReturnSuccess) {
            if (display_link) CVDisplayLinkRelease(display_link);
            display_link = nullptr;
            return fail("Cannot initialize display-synchronized scrolling");
        }
        return true;
    }
    bool refresh_displays() {
        if (!displays_changed.exchange(false)) return true;
        // Topology changes invalidate the link's original active-display set.
        // Cancel motion (including any open pinch), then recreate on the owner
        // loop. Stop may wait for display_frame, so hold no scroll state lock.
        if (display_link) { CVDisplayLinkStop(display_link); CVDisplayLinkRelease(display_link); display_link = nullptr; }
        scroll_display = kCGNullDirectDisplay;
        {
            std::lock_guard lock(scroll_mutex);
            const auto events = scrolling.cancel();
            scroll_modifiers = 0;
            display_failed = false;
            scroll_error.clear();
            if (!send_scroll(events)) return fail(scroll_error);
        }
        return initialize_display();
    }
    bool animate(const CGPoint *point = nullptr) {
        bool active;
        {
            std::lock_guard lock(scroll_mutex);
            active = scrolling.animating() && !display_failed;
        }
        // CVDisplayLinkStop can wait for its callback: never hold scroll_mutex.
        if (!active) {
            if (display_link && CVDisplayLinkIsRunning(display_link)) CVDisplayLinkStop(display_link);
            return true;
        }
        if (!initialize_display()) return false;
        if (point) {
            CGDirectDisplayID displays[2]; uint32_t count = 0;
            if (CGGetDisplaysWithPoint(*point, 2, displays, &count) != kCGErrorSuccess || !count)
                return fail("Cannot identify the display under the pointer");
            const auto selected = CGDisplayPrimaryDisplay(displays[0]);
            if (selected != scroll_display) {
                if (CVDisplayLinkSetCurrentCGDisplay(display_link, selected) != kCVReturnSuccess)
                    return fail("Cannot select the pointer display for smooth scrolling");
                scroll_display = selected;
            }
        }
        if (!CVDisplayLinkIsRunning(display_link) && CVDisplayLinkStart(display_link) != kCVReturnSuccess)
            return fail("Cannot start display-synchronized scrolling");
        return true;
    }
    bool scroll_fail(std::string message) { scroll_error = std::move(message); return false; }
    bool fail(std::string message) { error = std::move(message); return false; }
    bool hotkeys_available() const { return get && set && enabled && enable; }
    bool restore(const Restore &r) {
        const auto value = set(r.id, r.character, r.code, r.modifiers);
        const auto state = enable(r.id, r.enabled);
        if (value || state) return fail("Failed to restore symbolic hotkey " + std::to_string(r.id));
        return true;
    }
    bool symbolic(int id) {
        if (!hotkeys_available()) return fail("Required CGS symbolic-hotkey APIs are unavailable");
        // Set a private temporary binding, as 2.2.5 does for disabled or
        // layout-mismatched bindings. Never substitute a fixed user's shortcut.
        // A second invocation of this hotkey restores its previous temporary state.
        for (auto it = restores.begin(); it != restores.end(); ++it) {
            if (it->id != id) continue;
            if (!restore(*it)) return false;
            restores.erase(it);
            break;
        }
        Restore r{id, 0, 0, 0, enabled(id), NSProcessInfo.processInfo.systemUptime + .05};
        if (get(id, &r.character, &r.code, &r.modifiers)) return fail("Cannot read symbolic hotkey " + std::to_string(id));
        if (set(id, 0xffff, id + 400, 0xa00000)) return fail("Cannot bind symbolic hotkey " + std::to_string(id));
        restores.push_back(r);
        if (enable(id, true)) {
            if (restore(r)) restores.pop_back();
            return fail("Cannot enable symbolic hotkey " + std::to_string(id));
        }
        if (!post_key(id + 400, 0xa00000)) return fail("Cannot allocate keyboard events");
        return true;
    }
    bool gesture(int subtype, Phase phase, int value_field = 0, double value = 0, bool scrolling_event = false) {
        CGEventRef event = CGEventCreate(nullptr);
        if (!event) return scrolling_event ? scroll_fail("Cannot allocate gesture event") : fail("Cannot allocate gesture event");
        set_i(event, 55, 29); set_i(event, 110, subtype);
        set_i(event, 132, phase_value(phase));
        if (value_field == 115) set_i(event, value_field, int64_t(value));
        else if (value_field) set_d(event, value_field, value);
        CGEventSetLocation(event, pointer_location());
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
        return true;
    }
    bool dock(double delta, Phase phase) {
        if (phase == Phase::begin) drag_origin = delta;
        if (phase == Phase::change) drag_origin += delta;
        if (@available(macOS 27.0, *)) return hid_dock_event(phase);
        CGEventRef event = CGEventCreate(nullptr), companion = CGEventCreate(nullptr);
        if (!event || !companion) {
            if (event) CFRelease(event);
            if (companion) CFRelease(companion);
            return fail("Cannot allocate Dock gesture events");
        }
        const int axis = drag_axis;
        const int p = phase_value(phase);
        set_i(event, 55, 30); set_i(event, 110, 23);
        set_i(event, 132, p); set_i(event, 134, p);
        // Keep CGEventCreate's producer PID. A physical trial using MMF's fixed
        // source PID did not materially improve the delayed gesture response.
        set_i(companion, 55, 29);
        set_d(event, 124, drag_origin);
        const float offset = drag_origin; uint32_t bits = 0;
        std::memcpy(&bits, &offset, sizeof(bits));
        set_i(event, 135, bits);
        const double encoded_axis = axis * double(std::numeric_limits<float>::denorm_min());
        set_d(event, 119, encoded_axis); set_d(event, 139, encoded_axis);
        set_d(event, 123, axis); set_d(event, 165, axis); set_d(event, 136, 1);
        if (phase == Phase::end || phase == Phase::cancel) {
            set_d(event, 129, drag_last * 100); set_d(event, 130, drag_last * 100);
        }
        CGEventPost(kCGSessionEventTap, event); CGEventPost(kCGSessionEventTap, companion);
        CFRelease(event); CFRelease(companion);
        if (phase == Phase::cancel) drag_last = 0;
        return true;
    }
    bool hid_dock_event(Phase phase) {
        enum : uint32_t { dock_swipe = 23, velocity = 9, dock_primary = 3, phase_shift = 24 };
        if (!hid_dock()) return fail("Required macOS 27 Dock gesture APIs are unavailable");
        const int p = phase_value(phase);
        CFTypeRef hid = hid_create(kCFAllocatorDefault, dock_swipe, 0, uint32_t(p) << phase_shift);
        CGEventRef event = hid ? CGEventCreate(nullptr) : nullptr;
        if (!event) {
            if (hid) CFRelease(hid);
            return fail("Cannot allocate Dock gesture events");
        }
        hid_set_integer(hid, dock_swipe << 16 | 1, drag_axis);
        hid_set_integer(hid, dock_swipe << 16 | 5, dock_primary);
        // Field 136 marked the legacy delta as device-inverted; this path takes it unflipped.
        hid_set_double(hid, dock_swipe << 16 | 2, -drag_origin);
        if (phase == Phase::end || phase == Phase::cancel) {
            if (CFTypeRef exit = hid_create(kCFAllocatorDefault, velocity, 0, 0)) {
                hid_set_double(exit, velocity << 16 | 0, drag_last * 100);
                hid_set_double(exit, velocity << 16 | 1, drag_last * 100);
                hid_append(hid, exit, 0);
                CFRelease(exit);
            }
        }
        CGEventSetType(event, CGEventType(30));
        event_set_hid(event, hid);
        CFRelease(hid);
        CGEventPost(kCGSessionEventTap, event);
        CFRelease(event);
        if (phase == Phase::cancel) drag_last = 0;
        return true;
    }
    bool flush_dock() {
        if (!drag_pending) return true;
        const double delta = std::exchange(drag_pending, 0);
        const auto phase = drag_started ? Phase::change : Phase::begin;
        if (!dock(delta, phase)) return false;
        drag_started = true;
        return true;
    }
    bool send_scroll(const std::vector<ScrollOutput> &events, CGEventRef original = nullptr) {
        for (const auto &value : events) {
            if (value.kind == ScrollKind::pinch) {
                if (!gesture(8, value.phase, 113, value.vertical, true)) return false;
                continue;
            }
            CGEventRef event = nullptr;
            if (!value.smooth) {
                if (!original) return scroll_fail("Rough scrolling requires its original system event");
                event = CGEventCreateCopy(original);
                if (!event) return scroll_fail("Cannot copy wheel event");
                // Preserve the system's acceleration and fractional deltas.
                // Snapshot all fields first: setting line deltas rewrites others.
                const CGEventField axes[][2] = {
                    {kCGScrollWheelEventDeltaAxis1, kCGScrollWheelEventDeltaAxis2},
                    {kCGScrollWheelEventFixedPtDeltaAxis1, kCGScrollWheelEventFixedPtDeltaAxis2},
                    {kCGScrollWheelEventPointDeltaAxis1, kCGScrollWheelEventPointDeltaAxis2}};
                double values[3][2];
                for (size_t row = 0; row < 3; ++row)
                    for (size_t axis = 0; axis < 2; ++axis)
                        values[row][axis] = row == 1 ? CGEventGetDoubleValueField(original, axes[row][axis]) :
                            CGEventGetIntegerValueField(original, axes[row][axis]);
                for (size_t row = 0; row < 3; ++row) {
                    if (value.reversed) { values[row][0] = -values[row][0]; values[row][1] = -values[row][1]; }
                    if (value.consumed_modifiers == shift) {
                        values[row][1] += values[row][0]; values[row][0] = 0;
                    }
                    for (size_t axis = 0; axis < 2; ++axis) {
                        if (row == 1) CGEventSetDoubleValueField(event, axes[row][axis], values[row][axis]);
                        else CGEventSetIntegerValueField(event, axes[row][axis], int64_t(values[row][axis]));
                    }
                }
            } else {
                if (!scroll_source) scroll_source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
                if (!scroll_source) return scroll_fail("Cannot create wheel event source");
                event = CGEventCreateScrollWheelEvent(scroll_source, kCGScrollEventUnitPixel, 2, 0, 0);
                if (!event) return scroll_fail("Cannot allocate wheel event");
                CGEventSetLocation(event, pointer_location());
                // This is MMF 2.2.5's field sequence. It deliberately emits
                // phase-less pixel wheel events, including its friction tail.
                CGEventSetIntegerValueField(event, kCGScrollWheelEventScrollPhase, 0);
                CGEventSetIntegerValueField(event, kCGScrollWheelEventMomentumPhase, 0);
                CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1, int64_t(value.vertical) / 8);
                CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2, int64_t(value.horizontal) / 8);
                CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1, int64_t(value.vertical));
                CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2, int64_t(value.horizontal));
            }
            CGEventPost(kCGSessionEventTap, event);
            CFRelease(event);
        }
        return true;
    }
};
MacEffects::MacEffects(const Config &config)
    : impl_(std::make_unique<Impl>(config)) {}
MacEffects::~MacEffects() { cancel(); }
void MacEffects::configure(const Config &config) {
    std::lock_guard lock(impl_->scroll_mutex);
    impl_->scrolling.configure(config);
    impl_->application_overrides = !config.applications.empty();
    impl_->gestures = config.gestures;
}
const std::string &MacEffects::error() const { return impl_->error; }
bool MacEffects::idle() const {
    std::lock_guard lock(impl_->scroll_mutex);
    return !impl_->dragging && !impl_->repeat_dock_end && impl_->scrolling.idle() && impl_->restores.empty();
}
std::vector<Capability> MacEffects::capabilities() const {
    std::vector<Capability> result;
    const bool permission = accessibility_allowed();
    for (int i = 0; i <= int(ActionType::mission_control_spaces); ++i) {
        auto action = static_cast<ActionType>(i);
        bool available = permission;
        std::string reason = permission ? "Available; real macOS/application behavior requires acceptance testing" :
            "Accessibility/event-posting permission is unavailable";
        if (symbolic_id(action) >= 0 && !impl_->hotkeys_available()) {
            available = false; reason = "Required CGS symbolic-hotkey APIs are unavailable";
        } else if (symbolic_id(action) >= 0) {
            UniChar character = 0, code = 0; uint32_t modifiers = 0;
            if (impl_->get(symbolic_id(action), &character, &code, &modifiers)) {
                available = false; reason = "CGS cannot read this symbolic hotkey on this macOS version";
            }
        }
        if (action == ActionType::mission_control_spaces &&
            (!impl_->main_connection || !impl_->copy_spaces)) {
            available = false; reason = "Required CGS Spaces enumeration APIs are unavailable";
        }
        if (@available(macOS 27.0, *)) {
            if (action == ActionType::mission_control_spaces && !impl_->hid_dock()) {
                available = false; reason = "Required macOS 27 Dock gesture APIs are unavailable";
            }
        }
        result.push_back({action, available, reason});
    }
    return result;
}
std::string MacEffects::action_problem(const Action &action) const {
    if (action.type != ActionType::keyboard_shortcut) return {};
    CGKeyCode code = 0;
    CGEventFlags modifiers = flags(action.modifiers);
    if (keycode(action.key, code, modifiers)) return {};
    return "Shortcut key is unavailable in the current keyboard layout: " + action.key;
}
bool MacEffects::execute(const Effect &effect) {
    auto &s = *impl_;
    s.error.clear();
    const auto type = effect.action.type;
    if (type == ActionType::mission_control_spaces) {
        if (effect.phase == Phase::begin) {
            s.repeat_dock_end = false;
            if (!s.main_connection || !s.copy_spaces)
                return s.fail("Required CGS Spaces enumeration APIs are unavailable");
            CFArrayRef spaces = s.copy_spaces(s.main_connection(), 7);
            if (!spaces) return s.fail("Cannot enumerate Spaces for continuous drag scaling");
            NSSet *unique = [NSSet setWithArray:(__bridge NSArray *)spaces];
            const auto count = unique.count;
            CFRelease(spaces);
            if (!count) return s.fail("Spaces enumeration returned no Spaces");
            double distance = s.gestures.full_swipe_counts, gain = 1;
            if (s.gestures.motion_source == GestureMotion::system_pointer) {
                // The agent has no NSApplication to refresh NSScreen.
                const double width = CGDisplayBounds(CGMainDisplayID()).size.width;
                if (width <= 0) return s.fail("Cannot read the main screen width for system-pointer gestures");
                // MMF 2.2.5 normalizes both axes by main-screen width + 63.
                // Apply the configured system-pointer ratio exactly once.
                distance = width + 63;
                gain = s.gestures.pointer_scale;
            }
            s.drag_scale = (count <= 1 ? 2.0 : 1.0 + 1.0 / (count - 1)) * gain / distance;
            if (s.dragging && s.drag_started && !s.dock(0, Phase::cancel)) return false;
            s.dragging = true; s.drag_started = false;
            s.drag_axis = std::abs(effect.x) >= std::abs(effect.y) ? 1 : 2;
            s.drag_origin = s.drag_last = s.drag_pending = 0;
            // Crossing the configured input threshold selects the axis.
            // Dock motion starts on the following event, without that offset.
            return true;
        }
        if (!s.dragging) return s.fail("Dock gesture change/end without begin");
        if (effect.phase == Phase::end || effect.phase == Phase::cancel) {
            auto phase = effect.phase;
            if (phase == Phase::end && !s.flush_dock()) return false;
            s.drag_pending = 0;
            const auto sign = [](double value) { return (value > 0) - (value < 0); };
            if (phase == Phase::end && sign(s.drag_origin) != sign(s.drag_last)) phase = Phase::cancel;
            bool ok = !s.drag_started || s.dock(0, phase);
            s.dragging = false;
            // 2.2.5 repeats completion after 200ms because Dock can lose its
            // initial completion under load. A new drag/cancel clears this.
            s.repeat_dock_end = ok && s.drag_started;
            s.dock_end_phase = phase;
            s.dock_repeat_at = NSProcessInfo.processInfo.systemUptime + .2;
            return ok;
        }
        if (!effect.x && !effect.y) return true;
        const double delta = (s.drag_axis == 1 ? -effect.x : effect.y) * s.drag_scale;
        if (delta == 0) return true;
        // Recognition sees every delivered input sample. Publish their sum
        // once per session tick, rather than flooding the CG stream with two
        // synthetic events per USB report. Keep the last input delta for exit
        // velocity so batching changes cadence, not completion sensitivity.
        s.drag_pending += delta;
        s.drag_last = delta;
        return true;
    }
    if (!s.flush_dock()) return false;
    if (effect.phase != Phase::once && effect.phase != Phase::begin) return true;
    const int symbolic = symbolic_id(type);
    if (symbolic >= 0) return s.symbolic(symbolic);
    const int consumer = consumer_key(type);
    if (consumer >= 0) {
        // NX_SYSDEFINED / NX_SUBTYPE_AUX_CONTROL_BUTTONS, balanced down/up.
        for (int state : {0xa00, 0xb00}) {
            NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined
                location:NSEvent.mouseLocation modifierFlags:0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:-1 context:nil
                subtype:8 data1:(consumer << 16) | state data2:-1];
            if (!event.CGEvent) return s.fail("Cannot allocate Apple consumer-key event");
            CGEventPost(kCGSessionEventTap, event.CGEvent);
        }
        return true;
    }
    switch (type) {
    case ActionType::back:
    case ActionType::forward:
        return s.gesture(16, Phase::begin, 115, type == ActionType::back ? 4 : 8) &&
               s.gesture(16, Phase::end, 115, 0);
    case ActionType::smart_zoom: return s.gesture(22, Phase::once);
    case ActionType::keyboard_shortcut: {
        CGKeyCode code = 0; CGEventFlags mods = flags(effect.action.modifiers);
        if (!keycode(effect.action.key, code, mods))
            return s.fail("Shortcut key is unavailable in the current keyboard layout: " + effect.action.key);
        return post_key(code, mods) || s.fail("Cannot allocate shortcut keyboard events");
    }
    case ActionType::middle_click:
    case ActionType::original_click: {
        const auto button = type == ActionType::middle_click ? kCGMouseButtonCenter :
            static_cast<CGMouseButton>(unsigned(effect.button) - 1);
        const CGEventType down_type = button == kCGMouseButtonLeft ? kCGEventLeftMouseDown :
            button == kCGMouseButtonRight ? kCGEventRightMouseDown : kCGEventOtherMouseDown;
        const CGEventType up_type = button == kCGMouseButtonLeft ? kCGEventLeftMouseUp :
            button == kCGMouseButtonRight ? kCGEventRightMouseUp : kCGEventOtherMouseUp;
        CGEventRef down = CGEventCreateMouseEvent(nullptr, down_type, pointer_location(), button);
        CGEventRef up = CGEventCreateMouseEvent(nullptr, up_type, pointer_location(), button);
        if (!down || !up) {
            if (down) CFRelease(down);
            if (up) CFRelease(up);
            return s.fail("Cannot allocate mouse click events");
        }
        CGEventSetIntegerValueField(down, kCGMouseEventClickState, 1);
        CGEventSetIntegerValueField(up, kCGMouseEventClickState, 1);
        CGEventPost(kCGSessionEventTap, down); CGEventPost(kCGSessionEventTap, up);
        CFRelease(down); CFRelease(up);
        return true;
    }
    default: return s.fail("Action has no executable implementation");
    }
}
bool MacEffects::scroll_event(CGEventRef event, double time) {
    auto &s = *impl_;
    s.error.clear();
    if (!s.refresh_displays()) return false;
    const auto v = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1);
    const auto h = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2);
    if (v < INT_MIN || v > INT_MAX || h < INT_MIN || h > INT_MAX)
        return s.fail("Wheel delta is outside the supported system-event range");
    // MMF 2.2.5 reloads app overrides only when a tick starts a new sequence.
    // The synchronous AX lookup runs outside the lock the display callback uses.
    bool continues;
    {
        std::lock_guard lock(s.scroll_mutex);
        continues = s.scrolling.continues(time);
    }
    if (!s.application_overrides) s.bundle.clear();
    else if (!continues) s.bundle = application_under_pointer();
    {
        std::lock_guard lock(s.scroll_mutex);
        if (s.display_failed) return s.fail(s.scroll_error);
        try {
            s.scroll_modifiers = normalized(CGEventGetFlags(event));
            const auto events = s.scrolling.scroll(int(v), int(h), s.scroll_modifiers, time, s.bundle);
            if (!s.send_scroll(events, event)) return s.fail(s.scroll_error);
        } catch (const std::exception &e) { return s.fail(e.what()); }
    }
    const auto point = CGEventGetLocation(event);
    return s.animate(&point);
}
bool MacEffects::modifiers_changed(uint32_t modifiers) {
    auto &s = *impl_;
    if (!s.refresh_displays()) return false;
    {
        std::lock_guard lock(s.scroll_mutex);
        if (s.display_failed) return s.fail(s.scroll_error);
        s.scroll_modifiers = modifiers;
        if (!s.send_scroll(s.scrolling.modifiers_changed(modifiers))) return s.fail(s.scroll_error);
    }
    return s.animate();
}
bool MacEffects::tick(double time) {
    auto &s = *impl_;
    if (!s.flush_dock()) return false;
    // Restoring configuration never depends on TCC/event-posting access.
    for (auto it = s.restores.begin(); it != s.restores.end();) {
        if (time < it->at) { ++it; continue; }
        if (!s.restore(*it)) return false;
        it = s.restores.erase(it);
    }
    if (!s.refresh_displays()) return false;
    if (s.repeat_dock_end && time >= s.dock_repeat_at) {
        s.repeat_dock_end = false;
        if (!s.dock(0, s.dock_end_phase)) return false;
    }
    {
        std::lock_guard lock(s.scroll_mutex);
        if (s.display_failed) return s.fail(s.scroll_error);
    }
    return s.animate();
}
void MacEffects::cancel() {
    auto &s = *impl_;
    if (s.display_link) CVDisplayLinkStop(s.display_link);
    {
        std::lock_guard lock(s.scroll_mutex);
        const auto events = s.scrolling.cancel();
        s.send_scroll(events);
        s.scroll_modifiers = 0;
        s.display_failed = false; s.scroll_error.clear();
    }
    if (s.dragging && s.drag_started) s.dock(0, Phase::cancel);
    s.dragging = false;
    s.drag_pending = 0;
    s.repeat_dock_end = false;
    for (auto it = s.restores.begin(); it != s.restores.end();) {
        if (s.restore(*it)) it = s.restores.erase(it);
        else ++it; // Keep the original binding for tick() to retry restoration.
    }
}
}
#pragma clang diagnostic pop
