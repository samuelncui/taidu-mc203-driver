// SPDX-License-Identifier: MIT
// Read-only diagnosis of private HID markers and generated mouse clicks.
// No keyboard data, pointer coordinates, application content or input injection.
#import <ApplicationServices/ApplicationServices.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <array>
#include <csignal>
#include <cstdio>
#include <utility>

namespace {
volatile sig_atomic_t stopped = 0;
void stop(int) { stopped = 1; }
using CopyHID = CFTypeRef (*)(CGEventRef);
using SenderID = uint64_t (*)(CFTypeRef);
const auto copy_hid = reinterpret_cast<CopyHID>(dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent"));
const auto sender_id = reinterpret_cast<SenderID>(dlsym(RTLD_DEFAULT, "IOHIDEventGetSenderID"));
const auto children = reinterpret_cast<CFArrayRef (*)(CFTypeRef)>(dlsym(RTLD_DEFAULT, "IOHIDEventGetChildren"));
mach_timebase_info_data_t timebase{};
IOHIDDeviceRef device = nullptr;
uint64_t device_id = 0;
std::array<int, 8> last = {-1, -1, -1, -1, -1, -1, -1, -1};
void value_changed(void *, IOReturn status, void *, IOHIDValueRef value) {
    if (status || !value) return;
    const auto element = IOHIDValueGetElement(value);
    uint64_t id = 0;
    if (IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(IOHIDElementGetDevice(element)), &id) ||
        id != device_id || IOHIDElementGetUsagePage(element) != 9) return;
    const unsigned usage = IOHIDElementGetUsage(element);
    if (usage < 1 || usage > last.size()) return;
    const int pressed = IOHIDValueGetIntegerValue(value) != 0;
    if (last[usage - 1] == pressed) return;
    last[usage - 1] = pressed;
    const auto stamp = uint64_t((static_cast<__uint128_t>(IOHIDValueGetTimeStamp(value)) * timebase.numer) / timebase.denom);
    std::printf("HID usage=%u state=%s timestamp=%llu\n", usage, pressed ? "down" : "up", (unsigned long long)stamp);
}
CGEventRef event(CGEventTapProxy, CGEventType type, CGEventRef value, void *context) {
    const auto label = static_cast<const char *>(context);
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        std::printf("TAP_DISABLED stage=%s\n", label); stopped = 1; return value;
    }
    const auto button = CGEventGetIntegerValueField(value, kCGMouseEventButtonNumber);
    if (button < 2 || button > 7) return value;
    uint64_t sender = 0;
    CFTypeRef hid = copy_hid(value);
    if (hid) sender = sender_id(hid);
    std::printf("CG stage=%s type=%u button=%lld sender=%llu pid=%lld timestamp=%llu hid=%d", label,
        unsigned(type), (long long)button, (unsigned long long)sender,
        (long long)CGEventGetIntegerValueField(value, kCGEventSourceUnixProcessID),
        (unsigned long long)CGEventGetTimestamp(value), hid != nullptr);
    if (hid && children) {
        if (const auto items = children(hid))
            for (CFIndex i = 0; i < CFArrayGetCount(items) && i < 8; ++i)
                std::printf(" childSender=%llu", (unsigned long long)sender_id(CFArrayGetValueAtIndex(items, i)));
    }
    std::putchar('\n');
    if (hid) CFRelease(hid);
    return value;
}
}
int main() {
    std::setbuf(stdout, nullptr);
    mach_timebase_info(&timebase);
    std::signal(SIGINT, stop); std::signal(SIGTERM, stop);
    if (!copy_hid || !sender_id) { std::puts("NOT_READY missing source APIs"); return 2; }
    auto manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    if (!manager) return 2;
    IOHIDManagerSetDeviceMatchingMultiple(manager, (__bridge CFArrayRef)@[
        @{@"DeviceUsagePage": @1, @"DeviceUsage": @1},
        @{@"DeviceUsagePage": @1, @"DeviceUsage": @2}]);
    IOHIDManagerSetInputValueMatching(manager, (__bridge CFDictionaryRef)@{@"UsagePage": @9});
    IOHIDManagerRegisterInputValueCallback(manager, value_changed, nullptr);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    const auto status = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
    CFSetRef devices = status == kIOReturnSuccess ? IOHIDManagerCopyDevices(manager) : nullptr;
    long count = 0;
    if (devices) {
        CFSetApplyFunction(devices, [](const void *entry, void *context) {
            const auto candidate = static_cast<IOHIDDeviceRef>(const_cast<void *>(entry));
            CFTypeRef name = IOHIDDeviceGetProperty(candidate, CFSTR(kIOHIDProductKey));
            if (!name || CFGetTypeID(name) != CFStringGetTypeID() ||
                !CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0"))) return;
            for (auto [key, expected] : {std::pair{CFSTR(kIOHIDVendorIDKey), int64_t(0x16c0)},
                    {CFSTR(kIOHIDProductIDKey), int64_t(0x27da)},
                    {CFSTR(kIOHIDPrimaryUsagePageKey), int64_t(1)}, {CFSTR(kIOHIDPrimaryUsageKey), int64_t(2)}}) {
                CFTypeRef value = IOHIDDeviceGetProperty(candidate, key);
                int64_t number = 0;
                if (!value || CFGetTypeID(value) != CFNumberGetTypeID() ||
                    !CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &number) || number != expected) return;
            }
            uint64_t id = 0;
            if (IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(candidate), &id) || !id || id == device_id) return;
            device = candidate; device_id = id;
            ++*static_cast<long *>(context);
        }, &count);
    }
    std::array<CFMachPortRef, 2> taps{};
    std::array<CFRunLoopSourceRef, 2> sources{};
    const CGEventMask mask = CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventOtherMouseUp);
    const std::array<CGEventTapLocation, 2> locations = {kCGHIDEventTap, kCGSessionEventTap};
    const std::array<const char *, 2> labels = {"hid-head", "session-tail"};
    bool ready = device && count == 1;
    for (unsigned i = 0; i < taps.size() && ready; ++i) {
        taps[i] = CGEventTapCreate(locations[i], i ? kCGTailAppendEventTap : kCGHeadInsertEventTap,
            kCGEventTapOptionListenOnly, mask, event, const_cast<char *>(labels[i]));
        if (!taps[i]) { ready = false; break; }
        sources[i] = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, taps[i], 0);
        if (!sources[i]) { ready = false; break; }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), sources[i], kCFRunLoopDefaultMode);
        CGEventTapEnable(taps[i], true);
        ready = CGEventTapIsEnabled(taps[i]);
    }
    std::printf("%s matchingDevices=%ld openStatus=%08x readOnly=1 seconds=600\n",
        ready ? "READY" : "NOT_READY", count, status);
    const auto end = CFAbsoluteTimeGetCurrent() + 600;
    while (ready && !stopped && CFAbsoluteTimeGetCurrent() < end)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, .1, false);
    for (unsigned i = 0; i < taps.size(); ++i) {
        if (sources[i]) {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), sources[i], kCFRunLoopDefaultMode);
            CFRelease(sources[i]);
        }
        if (taps[i]) { CFMachPortInvalidate(taps[i]); CFRelease(taps[i]); }
    }
    IOHIDManagerClose(manager, kIOHIDOptionsTypeNone);
    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    if (devices) CFRelease(devices);
    CFRelease(manager);
    std::puts("END");
    return ready ? 0 : 2;
}
