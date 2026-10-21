// SPDX-License-Identifier: MIT
// Read-only, 120-second probe. Build without entitlements or TCC requests:
// xcrun clang++ -std=c++23 -O2 -Wall -Wextra -Werror -fobjc-arc \
//   tools/hid_stream_probe.mm -framework Foundation -framework IOKit -o build/hid-stream-probe
// Private ABI references: Apple IOHIDFamily HID/HIDEventSystemClient.m,
// HID/Headers/HIDEventSystemClient.h; IOHIDFamily-870.60.4 IOHIDEventTypes.h
// and IOHIDEventData.h. Public SDK headers expose service/property APIs only.
#import <Foundation/Foundation.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/hidsystem/IOHIDServiceClient.h>
#import <IOKit/hid/IOHIDManager.h>
#include <dlfcn.h>
#include <signal.h>
#include <unistd.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdint>
#include <set>

namespace {
using Event = CFTypeRef;
using Callback = void (*)(void *, void *, void *, Event);
constexpr uint32_t pointer_type = 17;
constexpr uint32_t accelerated_flag = 0x10000, absolute_flag = 1;
constexpr uint32_t pointer_x = pointer_type << 16, pointer_y = pointer_x + 1;
constexpr unsigned detail_limit = 96;
constexpr double observation_seconds = 118; // Leave time to print before the hard 120-second limit.
volatile sig_atomic_t interrupted = 0;
void interrupt(int) { interrupted = 1; }
void deadline(int) {
    constexpr char message[] = "probe-hard-deadline=120s result=incomplete exit=124\n";
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}
template<class T> T symbol(const char *name) {
    auto result = reinterpret_cast<T>(dlsym(RTLD_DEFAULT, name));
    if (!result) std::fprintf(stderr, "missing-symbol=%s\n", name);
    return result;
}
struct API {
    decltype(&IOHIDEventSystemClientCreateSimpleClient) simple = &IOHIDEventSystemClientCreateSimpleClient;
    IOHIDEventSystemClientRef (*create)(CFAllocatorRef, uint32_t, CFDictionaryRef) =
        symbol<decltype(create)>("IOHIDEventSystemClientCreateWithType");
    void (*matching)(IOHIDEventSystemClientRef, CFDictionaryRef) =
        symbol<decltype(matching)>("IOHIDEventSystemClientSetMatching");
    void (*callback)(IOHIDEventSystemClientRef, Callback, void *, void *) =
        symbol<decltype(callback)>("IOHIDEventSystemClientRegisterEventCallback");
    void (*schedule)(IOHIDEventSystemClientRef, CFRunLoopRef, CFStringRef) =
        symbol<decltype(schedule)>("IOHIDEventSystemClientScheduleWithRunLoop");
    void (*unschedule)(IOHIDEventSystemClientRef, CFRunLoopRef, CFStringRef) =
        symbol<decltype(unschedule)>("IOHIDEventSystemClientUnscheduleWithRunLoop");
    uint32_t (*type)(Event) = symbol<decltype(type)>("IOHIDEventGetType");
    uint32_t (*flags)(Event) = symbol<decltype(flags)>("IOHIDEventGetEventFlags");
    uint64_t (*timestamp)(Event) = symbol<decltype(timestamp)>("IOHIDEventGetTimeStamp");
    uint64_t (*sender)(Event) = symbol<decltype(sender)>("IOHIDEventGetSenderID");
    CFArrayRef (*children)(Event) = symbol<decltype(children)>("IOHIDEventGetChildren");
    double (*floating)(Event, uint32_t) = symbol<decltype(floating)>("IOHIDEventGetFloatValue");
    CFIndex (*integer)(Event, uint32_t) = symbol<decltype(integer)>("IOHIDEventGetIntegerValue");
    bool valid() const {
        return create && matching && callback && schedule && unschedule && type && flags &&
            timestamp && sender && children && floating && integer;
    }
};
uint64_t number(CFTypeRef value) {
    int64_t result = 0;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberSInt64Type, &result);
    return uint64_t(result);
}
bool property(IOHIDServiceClientRef service, CFStringRef key, uint64_t expected) {
    CFTypeRef value = IOHIDServiceClientCopyProperty(service, key);
    const bool result = value && number(value) == expected;
    if (value) CFRelease(value);
    return result;
}
uint64_t selected_service(IOHIDEventSystemClientRef client) {
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    unsigned count = 0;
    uint64_t selected = 0;
    if (services) {
        for (CFIndex i = 0; i < CFArrayGetCount(services); ++i) {
            auto service = static_cast<IOHIDServiceClientRef>(const_cast<void *>(CFArrayGetValueAtIndex(services, i)));
            CFTypeRef name = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            const bool matches = name && CFGetTypeID(name) == CFStringGetTypeID() &&
                CFEqual(name, CFSTR("Karabiner DriverKit VirtualHIDPointing 1.8.0")) &&
                property(service, CFSTR("VendorID"), 0x16c0) && property(service, CFSTR("ProductID"), 0x27da) &&
                property(service, CFSTR("PrimaryUsagePage"), 1) && property(service, CFSTR("PrimaryUsage"), 2);
            if (name) CFRelease(name);
            if (!matches) continue;
            const uint64_t id = number(IOHIDServiceClientGetRegistryID(service));
            if (id && id == selected) continue; // Service aliases share identity.
            ++count; selected = id;
            std::printf("candidate registryID=%llu product=Karabiner-DriverKit-VirtualHIDPointing-1.8.0 vendor=0x16c0 productID=0x27da usage=1/2\n", (unsigned long long)id);
        }
        CFRelease(services);
    }
    std::printf("matching-services=%u\n", count);
    return count == 1 ? selected : 0;
}
struct Probe {
    API &api;
    uint64_t target;
    uint64_t callbacks = 0, target_events = 0, foreign = 0, anonymous = 0;
    uint64_t pointer_nodes = 0, accelerated_nodes = 0, child_nodes = 0, backwards = 0, last = 0;
    uint64_t hid_target = 0, hid_buttons = 0, hid_relative = 0, hid_nonzero = 0;
    unsigned printed = 0;
    static uint64_t device_id(IOHIDDeviceRef device) {
        uint64_t id = 0;
        const io_service_t service = IOHIDDeviceGetService(device);
        if (service) IORegistryEntryGetRegistryEntryID(service, &id);
        return id;
    }
    static void hid_value(void *context, IOReturn status, void *, IOHIDValueRef value) {
        auto &p = *static_cast<Probe *>(context);
        if (status != kIOReturnSuccess || !value) return;
        const auto element = IOHIDValueGetElement(value);
        if (device_id(IOHIDElementGetDevice(element)) != p.hid_target) return;
        const unsigned page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element);
        if (page == 9 && usage >= 1 && usage <= 8) ++p.hid_buttons;
        if (page == 1 && (usage == 0x30 || usage == 0x31) && IOHIDElementIsRelative(element)) {
            ++p.hid_relative;
            if (IOHIDValueGetIntegerValue(value)) ++p.hid_nonzero;
        }
    }
    void inspect(Event event, unsigned depth) {
        if (!event || depth > 4) return;
        const uint32_t type = api.type(event);
        // Never read keyboard fields, vendor payloads, screen positions or apps.
        if (type == 3) return; // Keyboard: do not inspect or traverse.
        const uint32_t flags = api.flags(event);
        const auto timestamp = api.timestamp(event), sender = api.sender(event);
        if (depth) ++child_nodes;
        if (type == pointer_type) {
            ++pointer_nodes;
            if (flags & accelerated_flag) ++accelerated_nodes;
        }
        if (printed < detail_limit) {
            ++printed;
            std::printf("node=%s depth=%u type=%u options=0x%x timestamp=%llu sender=%llu relative=%ld accelerated=%d",
                depth ? "child" : "root", depth, type, flags, (unsigned long long)timestamp,
                (unsigned long long)sender, long(api.integer(event, 0)), bool(flags & accelerated_flag));
            if (type == pointer_type && !(flags & absolute_flag))
                std::printf(" dx=%.8g dy=%.8g", api.floating(event, pointer_x), api.floating(event, pointer_y));
            std::putchar('\n');
        }
        CFArrayRef children = api.children(event);
        if (!children) return;
        for (CFIndex i = 0; i < CFArrayGetCount(children) && i < 16; ++i)
            inspect(static_cast<Event>(CFArrayGetValueAtIndex(children, i)), depth + 1);
    }
    static void receive(void *context, void *, void *, Event event) {
        auto &p = *static_cast<Probe *>(context);
        ++p.callbacks;
        if (!event) return;
        const uint64_t sender = p.api.sender(event);
        if (!sender) { ++p.anonymous; return; }
        if (sender != p.target) { ++p.foreign; return; }
        ++p.target_events;
        const uint64_t time = p.api.timestamp(event);
        if (time < p.last) ++p.backwards;
        p.last = time;
        p.inspect(event, 0);
    }
};
} // namespace
int main() {
    @autoreleasepool {
        std::setvbuf(stdout, nullptr, _IOLBF, 0);
        signal(SIGALRM, deadline);
        alarm(120);
        std::printf("read-only=1 max-seconds=120 uid=%u euid=%u detail-limit=%u\n", getuid(), geteuid(), detail_limit);
        if (!getuid() || !geteuid()) { std::fprintf(stderr, "refusing-root\n"); return 1; }
        API api;
        if (!api.valid()) return 2;
        IOHIDEventSystemClientRef simple = api.simple(kCFAllocatorDefault);
        if (!simple) { std::fprintf(stderr, "simple-client=NULL\n"); return 3; }
        const uint64_t target = selected_service(simple);
        CFRelease(simple);
        if (!target) { std::fprintf(stderr, "unique-service-unavailable\n"); return 4; }
        // Monitor=1 in Apple's HIDEventSystemClientType. Never Admin/filter.
        IOHIDEventSystemClientRef monitor = api.create(kCFAllocatorDefault, 1, nullptr);
        std::printf("monitor-client=%s (Apple documents private event-monitor entitlement)\n", monitor ? "created" : "NULL");
        if (!monitor) return 5;
        NSDictionary *matching = @{@"Product": @"Karabiner DriverKit VirtualHIDPointing 1.8.0",
            @"VendorID": @0x16c0, @"ProductID": @0x27da, @"PrimaryUsagePage": @1, @"PrimaryUsage": @2};
        api.matching(monitor, (__bridge CFDictionaryRef)matching);
        Probe probe{api, target};
        IOHIDManagerRef hid = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
        if (!hid) { CFRelease(monitor); std::fprintf(stderr, "hid-manager=NULL\n"); return 6; }
        IOHIDManagerSetDeviceMatching(hid, (__bridge CFDictionaryRef)matching);
        IOHIDManagerSetInputValueMatchingMultiple(hid, (__bridge CFArrayRef)@[
            @{@"UsagePage": @9}, @{@"UsagePage": @1, @"Usage": @0x30}, @{@"UsagePage": @1, @"Usage": @0x31}]);
        IOHIDManagerRegisterInputValueCallback(hid, Probe::hid_value, &probe);
        IOHIDManagerScheduleWithRunLoop(hid, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        const IOReturn hid_open = IOHIDManagerOpen(hid, kIOHIDOptionsTypeNone);
        std::printf("hid-manager-open=0x%x\n", unsigned(hid_open));
        CFSetRef devices = IOHIDManagerCopyDevices(hid);
        std::set<uint64_t> ids;
        if (devices) {
            CFSetApplyFunction(devices, [](const void *device, void *context) {
                const uint64_t id = Probe::device_id(static_cast<IOHIDDeviceRef>(const_cast<void *>(device)));
                if (id) static_cast<std::set<uint64_t> *>(context)->insert(id);
            }, &ids);
            CFRelease(devices);
        }
        if (hid_open == kIOReturnSuccess && ids.size() == 1) probe.hid_target = *ids.begin();
        std::printf("hid-matching-devices=%zu hid-target-registryID=%llu\n", ids.size(), (unsigned long long)probe.hid_target);
        api.callback(monitor, Probe::receive, &probe, nullptr);
        api.schedule(monitor, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        signal(SIGINT, interrupt); signal(SIGTERM, interrupt);
        const auto started = std::chrono::steady_clock::now();
        const auto elapsed = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - started).count(); };
        while (!interrupted && elapsed() < observation_seconds)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, std::max(0.0, std::min(.1, observation_seconds - elapsed())), false);
        std::printf("summary seconds=%.3f callbacks=%llu target=%llu foreign=%llu anonymous=%llu pointer-nodes=%llu accelerated-pointer-nodes=%llu child-nodes=%llu backwards-root-timestamps=%llu details=%u\n",
            elapsed(), (unsigned long long)probe.callbacks,
            (unsigned long long)probe.target_events, (unsigned long long)probe.foreign,
            (unsigned long long)probe.anonymous, (unsigned long long)probe.pointer_nodes,
            (unsigned long long)probe.accelerated_nodes, (unsigned long long)probe.child_nodes,
            (unsigned long long)probe.backwards, probe.printed);
        std::printf("positive-control target-registryID=%llu button-values=%llu relative-xy-values=%llu nonzero-relative-xy-values=%llu\n",
            (unsigned long long)probe.hid_target, (unsigned long long)probe.hid_buttons,
            (unsigned long long)probe.hid_relative, (unsigned long long)probe.hid_nonzero);
        if (!probe.target_events)
            std::puts("result=no-target-callbacks; silence cannot distinguish no physical input from entitlement/access restriction");
        else if (!probe.accelerated_nodes)
            std::puts("result=target-callbacks-without-observed-accelerated-pointer-node");
        else std::puts("result=accelerated-pointer-node-observed; CG-unit-equivalence-and-mutation-path-not-proven");
        // Process exit releases these read-only subscriptions. Avoid potentially
        // blocking IOKit teardown after the bounded observation; never seize input.
        std::fflush(stdout);
        _exit(0);
    }
}
