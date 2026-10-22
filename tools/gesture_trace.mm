// SPDX-License-Identifier: MIT
// Opt-in, read-only callback-arrival trace; never posts input or requests access.
// xcrun clang++ -std=c++23 -O2 -Wall -Wextra -Werror -fobjc-arc \
//   tools/gesture_trace.mm -framework Foundation -framework ApplicationServices \
//   -framework IOKit -o build/gesture-trace
#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/IOKitLib.h>
#include <mach/mach_time.h>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <cerrno>
#include <climits>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <set>
#include <utility>
#include <vector>

namespace {
constexpr uint64_t bin_ns = 10000000;
volatile sig_atomic_t stopped = 0;
void stop(int) { stopped = 1; }
void deadline(int) {
    constexpr char message[] = "INCOMPLETE hard-deadline reached\n";
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}
bool positive(const char *text, unsigned limit, unsigned &result) {
    if (!*text || *text < '0' || *text > '9') return false;
    errno = 0;
    char *end = nullptr;
    const auto value = std::strtoul(text, &end, 10);
    if (errno || *end || !value || value > limit) return false;
    result = unsigned(value);
    return true;
}
void usage() {
    std::puts("Usage: gesture-trace --pid PID --seconds N\n"
        "       gesture-trace --help\n"
        "N is an integer from 1 to 600. Observe only the exact Karabiner virtual\n"
        "pointing device and helper PID's CG event types 29/30, without injection\n"
        "or permission requests. Missing access fails without prompting.\n"
        "Held-marker counts cover middle only (HID usage 6), not side-button holds.\n"
        "Times are callback arrivals on one monotonic clock, not USB-to-app latency.\n"
        "Each 10ms bin retains exact per-type phase132/134 pair counts; ordering\n"
        "within a bin is not retained. Type30 is labelled primary30 and type29\n"
        "companion29; these labels do not infer event pairing or display frames.");
}
bool exact_device(IOHIDDeviceRef device) {
    CFTypeRef name = IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductKey));
    if (!name || CFGetTypeID(name) != CFStringGetTypeID() ||
        !CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"))) return false;
    for (const auto &[key, expected] : std::array<std::pair<CFStringRef, int64_t>, 4>{{
            {CFSTR(kIOHIDVendorIDKey), 0x16c0}, {CFSTR(kIOHIDProductIDKey), 0x27da},
            {CFSTR(kIOHIDPrimaryUsagePageKey), 1}, {CFSTR(kIOHIDPrimaryUsageKey), 2}}}) {
        CFTypeRef value = IOHIDDeviceGetProperty(device, key);
        int64_t number = 0;
        if (!value || CFGetTypeID(value) != CFNumberGetTypeID() ||
            !CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &number) ||
            number != expected) return false;
    }
    return true;
}
struct PhaseCount { int64_t p132 = 0, p134 = 0; uint64_t count = 0; };
struct Events {
    uint64_t count = 0, first = 0, last = 0, flags_last = 0, flags_or = 0;
    double offset124 = 0, axis123 = 0, velocity129 = 0, velocity130 = 0;
    std::array<PhaseCount, 8> phases{};
    unsigned phase_count = 0;
};
struct Bin {
    uint64_t x_callbacks = 0, y_callbacks = 0, marker_down = 0, marker_up = 0;
    int64_t dx = 0, dy = 0;
    int marker_initial = -1;
    std::array<Events, 2> cg{};
};
struct Trace {
    unsigned pid;
    mach_timebase_info_data_t timebase{};
    uint64_t started = 0;
    std::vector<Bin> bins;
    // The retained CopyDevices set owns these aliases for the whole observation.
    std::vector<IOHIDDeviceRef> devices;
    uint64_t target_id = 0;
    int marker = -1;
    bool ready = false;
    const char *failure = nullptr;
    uint64_t x_callbacks = 0, y_callbacks = 0, marker_down = 0, marker_up = 0;
    int64_t dx = 0, dy = 0;
    uint64_t last_hid_motion = 0, first_cg = 0, last_cg = 0, max_cg_gap = 0;
    bool saw_hid_motion = false;
    std::array<uint64_t, 2> cg_count{};

    Trace(unsigned helper_pid, unsigned seconds) : pid(helper_pid), bins(size_t(seconds) * 100) {}
    uint64_t now() const {
        return uint64_t((static_cast<__uint128_t>(mach_absolute_time() - started) *
            timebase.numer) / timebase.denom);
    }
    bool known(IOHIDDeviceRef device) const {
        return std::find(devices.begin(), devices.end(), device) != devices.end();
    }
    Bin *at(uint64_t time) {
        const auto index = time / bin_ns;
        return index < bins.size() ? &bins[size_t(index)] : nullptr;
    }
    static void added(void *context, IOReturn status, void *, IOHIDDeviceRef device) {
        auto &t = *static_cast<Trace *>(context);
        if (t.ready && (status != kIOReturnSuccess || !t.known(device)))
            t.failure = "matching-device-set-changed";
    }
    static void removed(void *context, IOReturn, void *, IOHIDDeviceRef device) {
        auto &t = *static_cast<Trace *>(context);
        if (t.known(device)) t.failure = "target-device-removed";
    }
    static void hid(void *context, IOReturn status, void *, IOHIDValueRef value) {
        auto &t = *static_cast<Trace *>(context);
        if (!t.ready || t.failure) return;
        if (status != kIOReturnSuccess) { t.failure = "hid-value-error"; return; }
        if (!value) return;
        const auto element = IOHIDValueGetElement(value);
        if (!t.known(IOHIDElementGetDevice(element))) return;
        const uint64_t arrival = t.now();
        auto *bin = t.at(arrival);
        if (!bin) return;
        const unsigned page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element);
        const auto number = int64_t(IOHIDValueGetIntegerValue(value));
        if (page == 1 && (usage == 0x30 || usage == 0x31) && IOHIDElementIsRelative(element)) {
            if (usage == 0x30) { ++bin->x_callbacks; ++t.x_callbacks; bin->dx += number; t.dx += number; }
            else { ++bin->y_callbacks; ++t.y_callbacks; bin->dy += number; t.dy += number; }
            if (number) { t.saw_hid_motion = true; t.last_hid_motion = arrival; }
        }
        if (page != 9 || usage != 6) return;
        const int pressed = number != 0;
        if (t.marker == -1) bin->marker_initial = pressed;
        else if (pressed != t.marker) {
            if (pressed) { ++bin->marker_down; ++t.marker_down; }
            else { ++bin->marker_up; ++t.marker_up; }
        }
        t.marker = pressed;
    }
    static CGEventRef cg(CGEventTapProxy, CGEventType type, CGEventRef event, void *context) {
        auto &t = *static_cast<Trace *>(context);
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            t.failure = "listen-only-tap-disabled"; return event;
        }
        if (!t.ready || t.failure || !event || (type != 29 && type != 30) ||
            CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) != t.pid) return event;
        const uint64_t arrival = t.now();
        auto *bin = t.at(arrival);
        if (!bin) return event;
        const unsigned kind = type == 30 ? 0 : 1;
        auto &e = bin->cg[kind];
        if (!e.count) e.first = arrival;
        e.last = arrival; ++e.count;
        if (t.cg_count[0] + t.cg_count[1]) t.max_cg_gap = std::max(t.max_cg_gap, arrival - t.last_cg);
        else t.first_cg = arrival;
        t.last_cg = arrival; ++t.cg_count[kind];
        e.flags_last = uint64_t(CGEventGetFlags(event)); e.flags_or |= e.flags_last;
        e.offset124 = CGEventGetDoubleValueField(event, CGEventField(124));
        e.axis123 = CGEventGetDoubleValueField(event, CGEventField(123));
        e.velocity129 = CGEventGetDoubleValueField(event, CGEventField(129));
        e.velocity130 = CGEventGetDoubleValueField(event, CGEventField(130));
        const auto p132 = CGEventGetIntegerValueField(event, CGEventField(132));
        const auto p134 = CGEventGetIntegerValueField(event, CGEventField(134));
        unsigned i = 0;
        while (i < e.phase_count && (e.phases[i].p132 != p132 || e.phases[i].p134 != p134)) ++i;
        if (i == e.phase_count) {
            if (i == e.phases.size()) { t.failure = "phase-pair-capacity-exceeded"; return event; }
            e.phases[i].p132 = p132; e.phases[i].p134 = p134; ++e.phase_count;
        }
        ++e.phases[i].count;
        return event;
    }
    void print() const {
        std::puts("TRACE units=ms bin=10 clock=monotonic-callback-arrival HID=relative-axis-values-not-reports marker=middle "
            "phase-format=(132,134):count fields=last-value flagsOR=all-values");
        for (size_t i = 0; i < bins.size(); ++i) {
            const auto &b = bins[i];
            if (!b.x_callbacks && !b.y_callbacks && b.marker_initial == -1 && !b.marker_down &&
                !b.marker_up && !b.cg[0].count && !b.cg[1].count) continue;
            std::printf("bin=%zu..%zu hidX=%llu hidY=%llu dx=%lld dy=%lld markerInitial=%d down=%llu up=%llu",
                i * 10, (i + 1) * 10, (unsigned long long)b.x_callbacks, (unsigned long long)b.y_callbacks,
                (long long)b.dx, (long long)b.dy, b.marker_initial,
                (unsigned long long)b.marker_down, (unsigned long long)b.marker_up);
            for (unsigned kind = 0; kind < b.cg.size(); ++kind) {
                const auto &e = b.cg[kind];
                std::printf(" %s=%llu", kind == 0 ? "primary30" : "companion29", (unsigned long long)e.count);
                if (!e.count) continue;
                std::printf(" first=%.3f last=%.3f offset124=%.9g axis123=%.9g v129=%.9g v130=%.9g "
                    "flagsLast=0x%llx flagsOR=0x%llx phases=", e.first / 1e6, e.last / 1e6,
                    e.offset124, e.axis123, e.velocity129, e.velocity130,
                    (unsigned long long)e.flags_last, (unsigned long long)e.flags_or);
                for (unsigned j = 0; j < e.phase_count; ++j)
                    std::printf("%s(%lld,%lld):%llu", j ? "," : "", (long long)e.phases[j].p132,
                        (long long)e.phases[j].p134, (unsigned long long)e.phases[j].count);
            }
            std::putchar('\n');
        }
        std::printf("SUMMARY result=%s seconds=%.3f hidX=%llu hidY=%llu dx=%lld dy=%lld markerDown=%llu "
            "markerUp=%llu primary30=%llu companion29=%llu", failure ? "incomplete" : stopped ? "interrupted" : "complete",
            now() / 1e9, (unsigned long long)x_callbacks, (unsigned long long)y_callbacks,
            (long long)dx, (long long)dy, (unsigned long long)marker_down, (unsigned long long)marker_up,
            (unsigned long long)cg_count[0], (unsigned long long)cg_count[1]);
        if (saw_hid_motion) std::printf(" lastHIDMotion=%.3f", last_hid_motion / 1e6);
        else std::printf(" lastHIDMotion=absent");
        if (cg_count[0] + cg_count[1]) std::printf(" firstCG=%.3f lastCG=%.3f maxCGInterarrival=%.3f",
            first_cg / 1e6, last_cg / 1e6, max_cg_gap / 1e6);
        else std::printf(" firstCG=absent lastCG=absent maxCGInterarrival=absent");
        if (failure) std::printf(" reason=%s", failure);
        std::putchar('\n');
        std::puts("Arrival gaps compare these observers only; silence cannot prove access or Dock consumption. "
            "Animation continuing after lastCG requires a separate visual observation.");
    }
};
} // namespace

int main(int argc, char **argv) {
    if (argc == 2 && std::strcmp(argv[1], "--help") == 0) { usage(); return 0; }
    if (argc == 2 && std::strcmp(argv[1], "--help") == 0) { usage(); return 0; }
    unsigned pid = 0, seconds = 0;
    for (int i = 1; i < argc; i += 2) {
        if (i + 1 == argc) { usage(); return 2; }
        if (std::strcmp(argv[i], "--pid") == 0 && !pid && positive(argv[i + 1], INT_MAX, pid)) continue;
        if (std::strcmp(argv[i], "--seconds") == 0 && !seconds && positive(argv[i + 1], 600, seconds)) continue;
        usage(); return 2;
    }
    if (!pid || !seconds) { usage(); return 2; }
    @autoreleasepool {
        Trace trace(pid, seconds);
        if (mach_timebase_info(&trace.timebase) != KERN_SUCCESS) return 2;
        std::signal(SIGINT, stop); std::signal(SIGTERM, stop); std::signal(SIGALRM, deadline);
        // Five seconds beyond the bounded observation for startup/teardown only.
        alarm(seconds + 5);
        auto manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
        if (!manager) { std::puts("NOT_READY cannot-create-hid-manager"); return 2; }
        IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
            @"Product": @"Karabiner DriverKit VirtualHIDPointing 1.8.0", @"VendorID": @0x16c0,
            @"ProductID": @0x27da, @"PrimaryUsagePage": @1, @"PrimaryUsage": @2});
        IOHIDManagerSetInputValueMatchingMultiple(manager, (__bridge CFArrayRef)@[
            @{@"UsagePage": @1, @"Usage": @0x30}, @{@"UsagePage": @1, @"Usage": @0x31},
            @{@"UsagePage": @9, @"Usage": @6}]);
        IOHIDManagerRegisterInputValueCallback(manager, Trace::hid, &trace);
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Trace::added, &trace);
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Trace::removed, &trace);
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        const auto status = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone); // Nonexclusive, virtual HID only.
        CFSetRef devices = status == kIOReturnSuccess ? IOHIDManagerCopyDevices(manager) : nullptr;
        std::set<uint64_t> ids;
        if (devices) {
            std::vector<const void *> entries(size_t(CFSetGetCount(devices)));
            CFSetGetValues(devices, entries.data());
            for (const auto entry : entries) {
                auto device = static_cast<IOHIDDeviceRef>(const_cast<void *>(entry));
                if (!exact_device(device)) continue;
                uint64_t id = 0;
                const auto service = IOHIDDeviceGetService(device);
                if (!service || IORegistryEntryGetRegistryEntryID(service, &id) != KERN_SUCCESS || !id) {
                    trace.failure = "target-device-id-unavailable"; break;
                }
                ids.insert(id); trace.devices.push_back(device);
            }
        }
        CFMachPortRef tap = nullptr;
        CFRunLoopSourceRef source = nullptr;
        if (status == kIOReturnSuccess && ids.size() == 1 && !trace.failure) {
            trace.target_id = *ids.begin();
            tap = CGEventTapCreate(kCGSessionEventTap, kCGTailAppendEventTap, kCGEventTapOptionListenOnly,
                CGEventMaskBit(CGEventType(29)) | CGEventMaskBit(CGEventType(30)), Trace::cg, &trace);
            if (tap) source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
            if (source) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
                CGEventTapEnable(tap, true);
                trace.ready = CGEventTapIsEnabled(tap);
            }
        }
        if (trace.ready) {
            trace.started = mach_absolute_time();
            std::printf("READY readOnly=1 pid=%u seconds=%u uniqueDeviceIDs=1 aliases=%zu deviceID=%llu "
                "hidOpen=nonexclusive tap=session-tail-listen-only binMS=10 marker=middle\n", pid, seconds,
                trace.devices.size(), (unsigned long long)trace.target_id);
            std::fflush(stdout);
            const uint64_t limit = uint64_t(seconds) * 1000000000;
            while (!stopped && !trace.failure) {
                const uint64_t elapsed = trace.now();
                if (elapsed >= limit) break;
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, std::min(.05, (limit - elapsed) / 1e9), false);
            }
            trace.ready = false;
            trace.print();
        } else std::printf("NOT_READY hidOpen=0x%x uniqueDeviceIDs=%zu aliases=%zu reason=%s\n", unsigned(status),
            ids.size(), trace.devices.size(), trace.failure ? trace.failure : "requires-unique-target-and-enabled-listen-only-tap");
        if (source) { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode); CFRelease(source); }
        if (tap) { CFMachPortInvalidate(tap); CFRelease(tap); }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        IOHIDManagerClose(manager, kIOHIDOptionsTypeNone);
        if (devices) CFRelease(devices);
        CFRelease(manager);
        alarm(0);
        return trace.started && !trace.failure ? 0 : 2;
    }
}
