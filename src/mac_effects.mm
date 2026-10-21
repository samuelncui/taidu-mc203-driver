// SPDX-License-Identifier: MIT
// Symbolic-hotkey and system-key strategy adapted from Noah Nuebling's MIT
// Actions.m, MMF 2.2.5. See compat/mac-mouse-fix/effects-MIT.txt.
#include "mac_effects.hpp"
#include "scroll_engine.hpp"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <dlfcn.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <map>
#include <limits>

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
uint32_t current_modifiers() { return normalized(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)); }
std::string application_under_pointer() {
    if (!AXIsProcessTrusted()) return {};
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
    struct Restore { int id; UniChar character, code; uint32_t modifiers; bool enabled; double at; };
    std::vector<Restore> restores;
    ScrollEngine scrolling;
    bool application_overrides = false;
    std::string error;
    bool dragging = false;
    bool repeat_dock_end = false;
    Phase dock_end_phase = Phase::end;
    double dock_repeat_at = 0;
    int drag_axis = 0;
    double drag_origin = 0, drag_last = 0, drag_scale = 0;
    explicit Impl(const Config &config) : scrolling(config), application_overrides(!config.applications.empty()) {}
    bool fail(std::string message) { error = std::move(message); return false; }
    bool permitted() {
        if (!accessibility_allowed()) return fail("Accessibility/event-posting permission is unavailable for this user-session executable");
        return true;
    }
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
    bool gesture(int subtype, Phase phase, int value_field = 0, double value = 0) {
        CGEventRef event = CGEventCreate(nullptr);
        if (!event) return fail("Cannot allocate gesture event");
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
        // CGEventCreate supplies the real source PID. Field 41 is process
        // metadata, not a Dock gesture parameter.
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
        if (phase == Phase::begin || phase == Phase::change) drag_last = delta;
        return true;
    }
    bool send_scroll(const std::vector<ScrollOutput> &events) {
        for (const auto &value : events) {
            if (value.kind == ScrollKind::pinch) {
                if (!gesture(8, value.phase, 113, value.vertical)) return false;
                continue;
            }
            CGEventRef event = CGEventCreateScrollWheelEvent(nullptr,
                value.smooth ? kCGScrollEventUnitPixel : kCGScrollEventUnitLine,
                2, int(std::round(value.vertical)), int(std::round(value.horizontal)));
            if (!event) return fail("Cannot allocate wheel event");
            CGEventSetLocation(event, pointer_location());
            // Removing conversion modifiers prevents recipients from applying
            // Shift/Command a second time to the transformed event.
            CGEventSetFlags(event, CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) &
                            ~flags(value.consumed_modifiers));
            if (value.smooth) {
                CGEventSetIntegerValueField(event, kCGScrollWheelEventIsContinuous, 1);
                CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1, int64_t(value.vertical / 8));
                CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2, int64_t(value.horizontal / 8));
                CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1, value.vertical / 8);
                CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2, value.horizontal / 8);
                // Setting a line delta also rewrites its point delta. Restore
                // the actual pixel movement after updating the line fields.
                CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1, int64_t(std::round(value.vertical)));
                CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2, int64_t(std::round(value.horizontal)));
                CGEventSetIntegerValueField(event, kCGScrollWheelEventScrollPhase,
                    value.momentum ? 0 : phase_value(value.phase));
                // Momentum phases are 1/2/3 (begin/change/end), not NSEventPhase bits.
                int mp = 0;
                if (value.momentum) mp = value.phase == Phase::begin ? 1 :
                    value.phase == Phase::change ? 2 : 3;
                CGEventSetIntegerValueField(event, kCGScrollWheelEventMomentumPhase, mp);
            }
            CGEventPost(kCGSessionEventTap, event);
            CFRelease(event);
        }
        return true;
    }
};
MacEffects::MacEffects(const Config &config) : impl_(std::make_unique<Impl>(config)) {}
MacEffects::~MacEffects() { cancel(); }
void MacEffects::configure(const Config &config) {
    impl_->scrolling.configure(config);
    impl_->application_overrides = !config.applications.empty();
}
const std::string &MacEffects::error() const { return impl_->error; }
bool MacEffects::idle() const {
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
    if (!s.permitted()) return false;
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
            const double width = CGDisplayBounds(CGMainDisplayID()).size.width;
            s.drag_scale = (count <= 1 ? 2.0 : 1.0 + 1.0 / (count - 1)) / (width + 63.0);
            if (s.dragging) s.dock(0, Phase::cancel);
            s.dragging = true; s.drag_axis = 0; s.drag_origin = s.drag_last = 0;
        }
        if (!s.dragging) return s.fail("Dock gesture change/end without begin");
        if (effect.phase == Phase::end || effect.phase == Phase::cancel) {
            auto phase = effect.phase;
            if (phase == Phase::end && s.drag_origin * s.drag_last < 0) phase = Phase::cancel;
            bool ok = !s.drag_axis || s.dock(0, phase);
            s.dragging = false;
            // 2.2.5 repeats completion after 200ms because Dock can lose its
            // initial completion under load. A new drag/cancel clears this.
            s.repeat_dock_end = ok && s.drag_axis;
            s.dock_end_phase = phase;
            s.dock_repeat_at = NSProcessInfo.processInfo.systemUptime + .2;
            return ok;
        }
        if (!effect.x && !effect.y) return true;
        const bool first = s.drag_axis == 0;
        if (first) s.drag_axis = std::abs(effect.x) >= std::abs(effect.y) ? 1 : 2;
        const double delta = (s.drag_axis == 1 ? -effect.x : effect.y) * s.drag_scale;
        return s.dock(delta, first ? Phase::begin : Phase::change);
    }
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
bool MacEffects::scroll(int vertical, int horizontal, uint32_t modifiers, double time) {
    impl_->error.clear();
    if (!impl_->permitted()) return false;
    return impl_->send_scroll(impl_->scrolling.scroll(vertical, horizontal, modifiers, time,
        impl_->application_overrides ? application_under_pointer() : std::string{}));
}
bool MacEffects::tick(double time) {
    auto &s = *impl_;
    // Restoring configuration never depends on TCC/event-posting access.
    for (auto it = s.restores.begin(); it != s.restores.end();) {
        if (time < it->at) { ++it; continue; }
        if (!s.restore(*it)) return false;
        it = s.restores.erase(it);
    }
    if (s.repeat_dock_end && time >= s.dock_repeat_at) {
        s.repeat_dock_end = false;
        if (!s.permitted() || !s.dock(0, s.dock_end_phase)) return false;
    }
    if (s.dragging && !s.permitted()) return false;
    if (s.scrolling.idle()) return true;
    if (!s.permitted()) { s.scrolling.cancel(); return false; }
    return s.send_scroll(s.scrolling.tick(time, current_modifiers()));
}
void MacEffects::cancel() {
    auto &s = *impl_;
    const auto events = s.scrolling.cancel();
    if (accessibility_allowed()) {
        s.send_scroll(events);
        if (s.dragging && s.drag_axis) s.dock(0, Phase::cancel);
    }
    s.dragging = false;
    s.repeat_dock_end = false;
    for (auto it = s.restores.begin(); it != s.restores.end();) {
        if (s.restore(*it)) it = s.restores.erase(it);
        else ++it; // Keep the original binding for tick() to retry restoration.
    }
}
}
