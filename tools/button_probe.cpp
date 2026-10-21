// SPDX-License-Identifier: MIT
// Nonexclusive, bounded observer. Records only five button transitions from
// the existing Karabiner pointing device; never opens USB or injects input.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDManager.h>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <signal.h>

namespace {
volatile sig_atomic_t stopped;
void stop(int) { stopped = 1; }

struct Observation {
    IOHIDDeviceRef device = nullptr;
    std::array<int, 5> last = {-1, -1, -1, -1, -1};
    std::array<unsigned, 5> down{}, up{};
    bool removed = false;
};

void value_changed(void *context, IOReturn status, void *, IOHIDValueRef value) {
    if (status != kIOReturnSuccess || !value) return;
    auto &observation = *static_cast<Observation *>(context);
    IOHIDElementRef element = IOHIDValueGetElement(value);
    if (IOHIDElementGetDevice(element) != observation.device ||
        IOHIDElementGetUsagePage(element) != 9) return;
    const unsigned usage = IOHIDElementGetUsage(element);
    if (usage < 1 || usage > 5) return;
    const int pressed = IOHIDValueGetIntegerValue(value) != 0;
    const unsigned index = usage - 1;
    if (observation.last[index] == pressed) return;
    observation.last[index] = pressed;
    ++(pressed ? observation.down[index] : observation.up[index]);
    std::printf("BUTTON usage=%u state=%s\n", usage, pressed ? "down" : "up");
}

void removed(void *context, IOReturn, void *, IOHIDDeviceRef device) {
    auto &observation = *static_cast<Observation *>(context);
    if (device == observation.device) observation.removed = true;
}

void match_number(CFMutableDictionaryRef dictionary, CFStringRef key, int value) {
    CFNumberRef number = CFNumberCreate(nullptr, kCFNumberIntType, &value);
    CFDictionarySetValue(dictionary, key, number);
    CFRelease(number);
}
} // namespace

int main(int argc, char **argv) {
    if (argc == 2 && std::strcmp(argv[1], "--help") == 0) {
        std::puts("Usage: button-probe [--seconds 1..600]\n"
                  "Read only the existing Karabiner virtual mouse's five buttons. Default:120 seconds.");
        return 0;
    }
    long seconds = 120;
    if (argc != 1) {
        if (argc != 3 || std::strcmp(argv[1], "--seconds") != 0) return 2;
        char *end = nullptr;
        errno = 0;
        seconds = std::strtol(argv[2], &end, 10);
        if (errno || !end || *end || seconds < 1 || seconds > 600) return 2;
    }
    std::setbuf(stdout, nullptr);
    signal(SIGINT, stop);
    signal(SIGTERM, stop);
    Observation observation;
    IOHIDManagerRef manager = IOHIDManagerCreate(nullptr, kIOHIDOptionsTypeNone);
    if (!manager) return 3;
    auto dictionary = CFDictionaryCreateMutable(nullptr, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    match_number(dictionary, CFSTR(kIOHIDVendorIDKey), 0x16c0);
    match_number(dictionary, CFSTR(kIOHIDProductIDKey), 0x27da);
    match_number(dictionary, CFSTR(kIOHIDPrimaryUsagePageKey), 1);
    match_number(dictionary, CFSTR(kIOHIDPrimaryUsageKey), 2);
    IOHIDManagerSetDeviceMatching(manager, dictionary);
    CFDictionaryRemoveAllValues(dictionary);
    match_number(dictionary, CFSTR(kIOHIDElementUsagePageKey), 9);
    IOHIDManagerSetInputValueMatching(manager, dictionary);
    CFRelease(dictionary);
    IOHIDManagerRegisterInputValueCallback(manager, value_changed, &observation);
    IOHIDManagerRegisterDeviceRemovalCallback(manager, removed, &observation);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    const IOReturn status = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
    CFSetRef devices = status == kIOReturnSuccess ? IOHIDManagerCopyDevices(manager) : nullptr;
    const CFIndex count = devices ? CFSetGetCount(devices) : 0;
    int result = 3;
    if (status == kIOReturnSuccess && count == 1) {
        const void *entry = nullptr;
        CFSetGetValues(devices, &entry);
        observation.device = static_cast<IOHIDDeviceRef>(const_cast<void *>(entry));
        CFTypeRef transport = IOHIDDeviceGetProperty(observation.device, CFSTR(kIOHIDTransportKey));
        char transport_name[64] = {};
        const bool named_transport = transport && CFGetTypeID(transport) == CFStringGetTypeID() &&
            CFStringGetCString(static_cast<CFStringRef>(transport), transport_name,
                              sizeof(transport_name), kCFStringEncodingUTF8);
        std::printf("DEVICE vendor=16c0 product=27da transport=%s\n",
                    named_transport ? transport_name : (transport ? "unreadable" : "absent"));
        std::printf("READY matchingDevices=1 exclusive=0 input=buttons-only seconds=%ld\n", seconds);
        const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
        while (!stopped && !observation.removed && std::chrono::steady_clock::now() < end)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
        for (unsigned i = 0; i < 5; ++i)
            std::printf("SUMMARY usage=%u down=%u up=%u\n", i + 1, observation.down[i], observation.up[i]);
        result = observation.removed ? 4 : 0;
        std::printf("END removed=%d status=%d\n", observation.removed, result);
    } else {
        std::printf("NOT_READY openStatus=%08x matchingDevices=%ld\n", status, count);
    }
    IOHIDManagerClose(manager, kIOHIDOptionsTypeNone);
    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    if (devices) CFRelease(devices);
    CFRelease(manager);
    return result;
}
