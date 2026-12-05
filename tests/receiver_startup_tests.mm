// SPDX-License-Identifier: MIT
// Compile the production owner loop with inert USB objects, registry/power APIs
// and backend. No test opens USB, registers an OS notification or posts input
// to the desktop.
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <cassert>
#include <array>
#include <cstring>
#include <map>
#include <vector>
#include <unistd.h>

namespace fixture {
constexpr io_service_t receiver = 101, alias = 102, other = 103, foreign = 104;
constexpr io_iterator_t added = 801, removed = 802, published = 803;
struct Iterator { std::vector<io_object_t> values; size_t next = 0; bool valid = true; };
struct State {
    bool native_bound = false, device_available = true, configure_available = true;
    bool pipe_available = true, enqueue_available = true, backend_available = true, backend_failed = false;
    bool output_available = true, stall_available = true;
    unsigned interface_throws = 0, busy = 0, native_mask = 0;
    int missing_interface = -1;
    unsigned generation = 0, interface_opens = 0, interface_destroys = 0;
    unsigned device_opens = 0, device_destroys = 0, configure_calls = 0;
    unsigned current_configuration = 1;
    std::vector<unsigned> configuration_values;
    bool configuration_one_available = true;
    unsigned starts = 0, closes = 0, power_acks = 0, resets = 0;
    unsigned ports_created = 0, ports_destroyed = 0;
    io_iterator_t next_iterator = 1000;
    std::map<io_iterator_t, Iterator> iterators;
    std::map<io_object_t, unsigned> releases;
    std::vector<io_service_t> interfaces_opened;
    std::vector<std::array<uint8_t, 8>> reports;
    IOServiceMatchingCallback arrival = nullptr, removal = nullptr;
    IOServiceInterestCallback power = nullptr;
    void *notification_context = nullptr, *power_context = nullptr;
    CFRunLoopSourceRef source = nullptr;
} state;
void reset() {
    assert(!state.source);
    state = {};
    state.iterators[added].values = {receiver};
    state.iterators[removed] = {};
    state.iterators[published] = {};
}
io_iterator_t iterator(std::vector<io_object_t> values) {
    const auto result = state.next_iterator++;
    state.iterators[result] = {std::move(values)};
    return result;
}
uid_t root_for_owner_loop() { return 0; }
bool sink(const uint8_t *bytes, size_t length) {
    assert(length == 8);
    std::array<uint8_t, 8> report;
    memcpy(report.data(), bytes, 8);
    state.reports.push_back(report);
    return state.output_available;
}
} // namespace fixture

@interface FakePipe : NSObject
@property(copy) IOUSBHostCompletionHandler completion;
@property NSMutableData *data;
@property unsigned submissions;
@property unsigned stall_clears;
- (BOOL)enqueueIORequestWithData:(NSMutableData *)data completionTimeout:(NSTimeInterval)timeout
    error:(NSError **)error completionHandler:(IOUSBHostCompletionHandler)completion;
- (BOOL)abortWithError:(NSError **)error;
- (BOOL)clearStallWithError:(NSError **)error;
- (void)complete:(IOReturn)status length:(NSUInteger)length buttons:(uint16_t)buttons;
@end
static __weak FakePipe *last_pipe;
@implementation FakePipe
- (BOOL)enqueueIORequestWithData:(NSMutableData *)data completionTimeout:(NSTimeInterval)timeout
    error:(NSError **)error completionHandler:(IOUSBHostCompletionHandler)completion {
    assert(data.length == 8 && timeout == 0 && !self.completion);
    if (!fixture::state.enqueue_available) {
        if (error) *error = [NSError errorWithDomain:@"test" code:kIOReturnBusy userInfo:nil];
        return NO;
    }
    ++self.submissions; self.data = data; self.completion = completion;
    return YES;
}
- (BOOL)clearStallWithError:(NSError **)error {
    (void)error; ++self.stall_clears; return fixture::state.stall_available;
}
- (BOOL)abortWithError:(NSError **)error {
    (void)error;
    if (self.completion) [self complete:kIOReturnAborted length:0 buttons:0];
    return YES;
}
- (void)complete:(IOReturn)status length:(NSUInteger)length buttons:(uint16_t)buttons {
    auto completion = self.completion;
    assert(completion);
    auto bytes = static_cast<uint8_t *>(self.data.mutableBytes);
    memset(bytes, 0, 8); bytes[0] = buttons; bytes[1] = buttons >> 8;
    self.completion = nil;
    completion(status, length);
}
@end

@interface FakeInterface : NSObject
@property io_service_t service;
- (instancetype)initWithIOService:(io_service_t)service options:(IOUSBHostObjectInitOptions)options
    queue:(dispatch_queue_t)queue error:(NSError **)error interestHandler:(IOUSBHostInterestHandler)handler;
- (FakePipe *)copyPipeWithAddress:(NSUInteger)address error:(NSError **)error;
- (void)destroy;
@end
@implementation FakeInterface
- (instancetype)initWithIOService:(io_service_t)service options:(IOUSBHostObjectInitOptions)options
    queue:(dispatch_queue_t)queue error:(NSError **)error interestHandler:(IOUSBHostInterestHandler)handler {
    assert(options == IOUSBHostObjectInitOptionsNone && queue == dispatch_get_main_queue() && !handler);
    ++fixture::state.interface_opens;
    if (fixture::state.interface_throws && fixture::state.interface_throws--)
        @throw [NSException exceptionWithName:@"MC203SETest" reason:nil userInfo:nil];
    if (fixture::state.native_bound || (fixture::state.native_mask & (1u << (service - 201) % 10))) {
        if (error) *error = [NSError errorWithDomain:@"test" code:kIOReturnExclusiveAccess userInfo:nil];
        return nil;
    }
    self = [super init];
    if (self) { self.service = service; fixture::state.interfaces_opened.push_back(service); }
    return self;
}
- (FakePipe *)copyPipeWithAddress:(NSUInteger)address error:(NSError **)error {
    (void)error; assert(address == 0x81);
    if (!fixture::state.pipe_available) return nil;
    auto pipe = [FakePipe new]; last_pipe = pipe; return pipe;
}
- (void)destroy { ++fixture::state.interface_destroys; }
@end

@interface FakeDevice : NSObject
- (instancetype)initWithIOService:(io_service_t)service options:(IOUSBHostObjectInitOptions)options
    queue:(dispatch_queue_t)queue error:(NSError **)error interestHandler:(IOUSBHostInterestHandler)handler;
- (BOOL)configureWithValue:(NSUInteger)value matchInterfaces:(BOOL)match error:(NSError **)error;
- (void)destroy;
@end
@implementation FakeDevice
- (instancetype)initWithIOService:(io_service_t)service options:(IOUSBHostObjectInitOptions)options
    queue:(dispatch_queue_t)queue error:(NSError **)error interestHandler:(IOUSBHostInterestHandler)handler {
    (void)error;
    assert(service == fixture::receiver && options == IOUSBHostObjectInitOptionsDeviceCapture);
    assert(queue == dispatch_get_main_queue() && !handler);
    ++fixture::state.device_opens;
    return fixture::state.device_available ? [super init] : nil;
}
- (BOOL)configureWithValue:(NSUInteger)value matchInterfaces:(BOOL)match error:(NSError **)error {
    (void)error; assert(value <= 1 && !match);
    ++fixture::state.configure_calls;
    fixture::state.configuration_values.push_back(unsigned(value));
    if (!fixture::state.configure_available || (value == 1 && !fixture::state.configuration_one_available)) return NO;
    // A request for the current configuration may leave already-open owners
    // intact. Force an unconfigured transition before relying on new interfaces.
    if (value == fixture::state.current_configuration) return YES;
    fixture::state.current_configuration = unsigned(value);
    if (!value) return YES;
    ++fixture::state.generation; fixture::state.native_bound = false;
    return YES;
}
- (void)destroy { ++fixture::state.device_destroys; }
@end

#define IOUSBHostPipe FakePipe
#define IOUSBHostInterface FakeInterface
#define IOUSBHostDevice FakeDevice
#define getuid fixture::root_for_owner_loop
#define geteuid fixture::root_for_owner_loop
#define main receiver_program_main
#include "../src/receiver.mm"
#undef main
#undef geteuid
#undef getuid
#undef IOUSBHostDevice
#undef IOUSBHostInterface
#undef IOUSBHostPipe

extern "C" CFMutableDictionaryRef IOServiceMatching(const char *name) {
    assert(strcmp(name, "IOUSBHostDevice") == 0 || strcmp(name, "IOUSBHostInterface") == 0);
    auto match = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(match, CFSTR("test-class"), (__bridge CFStringRef)@(name));
    return match;
}
extern "C" IONotificationPortRef IONotificationPortCreate(mach_port_t port) {
    assert(port == kIOMainPortDefault);
    ++fixture::state.ports_created;
    return reinterpret_cast<IONotificationPortRef>(uintptr_t(fixture::state.ports_created));
}
extern "C" void IONotificationPortDestroy(IONotificationPortRef port) {
    assert(uintptr_t(port) == 1 || uintptr_t(port) == 2);
    if (++fixture::state.ports_destroyed == fixture::state.ports_created) {
        CFRelease(fixture::state.source); fixture::state.source = nullptr;
    }
}
extern "C" CFRunLoopSourceRef IONotificationPortGetRunLoopSource(IONotificationPortRef port) {
    assert(uintptr_t(port) == 1 || uintptr_t(port) == 2);
    if (!fixture::state.source) {
        CFRunLoopSourceContext context{};
        fixture::state.source = CFRunLoopSourceCreate(nullptr, 0, &context);
    }
    return fixture::state.source;
}
extern "C" kern_return_t IOServiceAddMatchingNotification(IONotificationPortRef port,
    const io_name_t type, CFDictionaryRef match, IOServiceMatchingCallback callback,
    void *context, io_iterator_t *iterator) {
    assert(uintptr_t(port) == 1);
    assert(CFEqual(CFDictionaryGetValue(match, CFSTR("idVendor")), (__bridge CFNumberRef)@0xa8a5));
    assert(CFEqual(CFDictionaryGetValue(match, CFSTR("idProduct")), (__bridge CFNumberRef)@0x2255));
    const bool interface = CFEqual(CFDictionaryGetValue(match, CFSTR("test-class")), CFSTR("IOUSBHostInterface"));
    CFRelease(match);
    if (interface) {
        assert(strcmp(type, kIOFirstPublishNotification) == 0 && !context);
        *iterator = fixture::published; return KERN_SUCCESS;
    }
    fixture::state.notification_context = context;
    if (strcmp(type, kIOFirstPublishNotification) == 0) {
        fixture::state.arrival = callback; *iterator = fixture::added;
    } else {
        assert(strcmp(type, kIOTerminatedNotification) == 0);
        fixture::state.removal = callback; *iterator = fixture::removed;
    }
    return KERN_SUCCESS;
}
extern "C" kern_return_t IOServiceGetMatchingServices(mach_port_t, CFDictionaryRef match, io_iterator_t *iterator) {
    CFRelease(match); *iterator = fixture::iterator({fixture::receiver}); return KERN_SUCCESS;
}
extern "C" kern_return_t IORegistryEntryGetChildIterator(io_registry_entry_t service, const io_name_t plane, io_iterator_t *iterator) {
    assert(strcmp(plane, kIOServicePlane) == 0);
    std::vector<io_object_t> values;
    if (service == fixture::receiver || service == fixture::other) {
        for (int i = 0; i < 3; ++i) if (i != fixture::state.missing_interface)
            if (fixture::state.current_configuration) values.push_back(201 + 10 * fixture::state.generation + i);
    } else {
        assert(service >= 201 && service < 240);
        if (fixture::state.native_bound) values.push_back(501);
    }
    *iterator = fixture::iterator(std::move(values)); return KERN_SUCCESS;
}
extern "C" CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t service, CFStringRef key, CFAllocatorRef, IOOptionBits) {
    if (CFEqual(key, CFSTR("bInterfaceNumber"))) {
        assert(service >= 201 && service < 240);
        return CFBridgingRetain(@((service - 201) % 10));
    }
    assert(service >= fixture::receiver && service <= fixture::foreign);
    if (CFEqual(key, CFSTR("idVendor"))) return CFBridgingRetain(@(service == fixture::foreign ? 1 : 0xa8a5));
    assert(CFEqual(key, CFSTR("idProduct"))); return CFBridgingRetain(@0x2255);
}
extern "C" boolean_t IOObjectConformsTo(io_object_t object, const io_name_t name) {
    if (strcmp(name, "IOUSBHostInterface") == 0) return object >= 201 && object < 240;
    return object == 501 && (strcmp(name, "AppleUserHIDDevice") == 0 || strcmp(name, "IOHIDDevice") == 0);
}
extern "C" io_object_t IOIteratorNext(io_iterator_t iterator) {
    assert(fixture::state.iterators.contains(iterator));
    auto &value = fixture::state.iterators[iterator];
    return value.next < value.values.size() ? value.values[value.next++] : IO_OBJECT_NULL;
}
extern "C" boolean_t IOIteratorIsValid(io_iterator_t iterator) { return fixture::state.iterators.at(iterator).valid; }
extern "C" void IOIteratorReset(io_iterator_t iterator) {
    ++fixture::state.resets; fixture::state.iterators.at(iterator).valid = true;
}
extern "C" boolean_t IOObjectIsEqualTo(io_object_t first, io_object_t second) {
    if (first == fixture::alias) first = fixture::receiver;
    if (second == fixture::alias) second = fixture::receiver;
    return first == second;
}
extern "C" kern_return_t IOObjectRelease(io_object_t object) {
    assert(object >= fixture::receiver && object < fixture::state.next_iterator);
    ++fixture::state.releases[object]; return KERN_SUCCESS;
}
extern "C" io_connect_t IORegisterForSystemPower(void *context, IONotificationPortRef *port,
    IOServiceInterestCallback callback, io_object_t *notifier) {
    fixture::state.power_context = context; fixture::state.power = callback;
    *port = IONotificationPortCreate(kIOMainPortDefault); *notifier = 901; return 902;
}
extern "C" IOReturn IOAllowPowerChange(io_connect_t connection, intptr_t) {
    assert(connection == 902); ++fixture::state.power_acks; return kIOReturnSuccess;
}
extern "C" IOReturn IODeregisterForSystemPower(io_object_t *notifier) {
    assert(*notifier == 901); *notifier = 0; return kIOReturnSuccess;
}
extern "C" kern_return_t IOServiceClose(io_connect_t connection) { assert(connection == 902); return KERN_SUCCESS; }
extern "C" kern_return_t IOServiceGetBusyState(io_service_t service, uint32_t *busy) {
    assert(service == fixture::receiver); *busy = fixture::state.busy; return KERN_SUCCESS;
}
extern "C" int native_mouse_start() { ++fixture::state.starts; return 1; }
extern "C" int native_mouse_failed() { return fixture::state.backend_failed; }
extern "C" int native_mouse_ready() { return fixture::state.backend_available; }
extern "C" int native_mouse_report(const uint8_t *bytes, size_t length) { return fixture::sink(bytes, length); }
extern "C" void native_mouse_close() { ++fixture::state.closes; }

namespace {
void reader_preserves_capture_and_recovers() {
    fixture::reset(); stop_signal = 0;
    Capture capture;
    assert(capture.acquire(fixture::receiver));
    assert(fixture::state.device_opens == 0 && fixture::state.configure_calls == 0);
    auto reader = capture.reader;
    auto pipe = reader.pipe;
    assert([reader arm]);
    // USB continues while output is unavailable. The held input is never replayed.
    [pipe complete:kIOReturnSuccess length:8 buttons:1];
    assert(reader.active && reader.discarded == 1 && reader.awaitingRelease && fixture::state.reports.empty());
    reader.outputReady = YES;
    [pipe complete:kIOReturnSuccess length:8 buttons:1];
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    [pipe complete:kIOReturnSuccess length:8 buttons:1];
    assert(reader.forwarded == 2 && !reader.awaitingRelease);
    assert(fixture::state.reports[0][0] == 0 && fixture::state.reports[1][0] == 1);
    // Invalid report shapes are dropped; the following valid release still works.
    for (auto buttons : {uint16_t(0x20), uint16_t(0x100)})
        [pipe complete:kIOReturnSuccess length:8 buttons:buttons];
    [pipe complete:kIOReturnSuccess length:7 buttons:0];
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    assert(reader.active && reader.forwarded == 3 && reader.discarded == 5);
    // An I/O error schedules another read without closing any USB owner/backend.
    [pipe complete:kIOReturnNotResponding length:0 buttons:0];
    assert(reader.active && !reader.outputFailed && reader.awaitingRelease);
    assert(![reader arm] && fixture::state.closes == 0 && fixture::state.interface_destroys == 0);
    reader.retryAt = 0; capture.recover_pipe();
    assert(pipe.stall_clears == 1 && !reader.ioError);
    reader.outputFailed = NO; reader.outputReady = YES;
    assert([reader arm]);
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    assert(reader.forwarded == 4);
    // Enqueue resource failure is also retryable without reallocating interfaces.
    fixture::state.enqueue_available = false;
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    assert(reader.active && reader.completed == reader.enqueued && ![reader arm]);
    fixture::state.enqueue_available = true; reader.retryAt = 0; capture.recover_pipe();
    reader.outputReady = YES; reader.outputFailed = NO;
    assert([reader arm]);
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    // Output transport failure only invalidates output, not the USB reader.
    fixture::state.output_available = false;
    [pipe complete:kIOReturnSuccess length:8 buttons:1];
    assert(reader.outputFailed && !reader.outputReady && reader.active);
    assert(fixture::state.interface_destroys == 0 && fixture::state.closes == 0);
    fixture::state.output_available = true; reader.outputReady = YES; reader.outputFailed = NO;
    [pipe complete:kIOReturnSuccess length:8 buttons:1];
    [pipe complete:kIOReturnSuccess length:8 buttons:0];
    assert(!reader.awaitingRelease);
    assert([reader drain] && !reader.active && reader.completed == reader.enqueued);
    const auto submitted = pipe.submissions;
    assert(![reader arm] && pipe.submissions == submitted);
}
void late_capture_and_resource_retry() {
    fixture::reset(); stop_signal = 0;
    Capture capture;
    fixture::state.native_bound = true; capture.late_after = 1;
    fixture::state.device_available = false;
    assert(!capture.acquire(fixture::receiver));
    assert(fixture::state.device_opens == 1 && !capture.device);
    const auto opens = fixture::state.interface_opens;
    assert(!capture.acquire(fixture::receiver) && fixture::state.interface_opens == opens);
    fixture::state.device_available = true; capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver) && capture.device);
    fixture::state.configure_available = false;
    assert(!capture.acquire(fixture::receiver) && !capture.configured);
    fixture::state.configure_available = true;
    fixture::state.configuration_one_available = false; capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver) && capture.unconfigured && !capture.configured);
    const auto zero_requests = std::count(fixture::state.configuration_values.begin(), fixture::state.configuration_values.end(), 0u);
    capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver));
    assert(std::count(fixture::state.configuration_values.begin(), fixture::state.configuration_values.end(), 0u) == zero_requests);
    fixture::state.configuration_one_available = true; fixture::state.missing_interface = 1; capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver) && capture.configured);
    const auto configurations = fixture::state.configure_calls;
    fixture::state.missing_interface = -1; fixture::state.pipe_available = false;
    assert(!capture.acquire(fixture::receiver));
    fixture::state.pipe_available = true; capture.retry_at = 0;
    assert(capture.acquire(fixture::receiver));
    assert(fixture::state.configure_calls == configurations && fixture::state.generation == 1);
    assert((fixture::state.interfaces_opened == std::vector<io_service_t>{211, 213, 212}));
    assert(capture.reader.active && capture.reader.awaitingRelease);
}
void pipe_recovery_distinguishes_timeout_stall_and_invalid_handles() {
    fixture::reset(); stop_signal = 0;
    Capture capture;
    fixture::state.native_bound = true; capture.late_after = 1;
    assert(!capture.acquire(fixture::receiver));
    assert(capture.acquire(fixture::receiver));
    assert((fixture::state.configuration_values == std::vector<unsigned>{0, 1}));
    auto reader = capture.reader;
    auto pipe = reader.pipe;
    [reader retry:kIOReturnTimeout]; reader.retryAt = 0;
    capture.recover_pipe();
    assert(!reader.ioError && pipe.stall_clears == 0 && fixture::state.interface_destroys == 0);
    [reader retry:kIOReturnNotResponding]; reader.retryAt = 0;
    fixture::state.stall_available = false;
    capture.recover_pipe();
    assert(reader.ioError == kIOReturnNotResponding && pipe.stall_clears == 1);
    capture.recover_pipe();
    assert(pipe.stall_clears == 1); // Honor the existing retry deadline.
    fixture::state.stall_available = true; reader.retryAt = 0;
    capture.recover_pipe();
    assert(!reader.ioError && pipe.stall_clears == 2 && capture.reader == reader);
    for (const auto error : {kIOReturnNoDevice, kIOReturnNotOpen, kIOReturnNotAttached}) {
        reader = capture.reader;
        assert([reader arm]);
        [reader.pipe complete:error length:0 buttons:0]; reader.retryAt = 0;
        capture.recover_pipe();
        assert(!capture.reader && !reader.active);
        assert(capture.device && capture.configured && fixture::state.device_destroys == 0);
        capture.retry_at = 0;
        assert(capture.acquire(fixture::receiver));
        assert(fixture::state.configure_calls == 2); // Do not reconfigure an owned USB device again.
    }
    assert(fixture::state.interface_destroys == 9 && fixture::state.closes == 0);
    // Consecutive clearStall failures reopen the interfaces under the parent capture.
    reader = capture.reader;
    auto pipe_with_stall = reader.pipe;
    fixture::state.stall_available = false;
    [reader retry:kIOReturnNotResponding];
    for (int i = 0; i < 2; ++i) { reader.retryAt = 0; capture.recover_pipe(); }
    fixture::state.stall_available = true; reader.retryAt = 0; capture.recover_pipe();
    assert(capture.reader == reader && capture.stall_failures == 0); // Success restarts the count.
    fixture::state.stall_available = false;
    [reader retry:kIOReturnNotResponding];
    for (int i = 0; i < 2; ++i) { reader.retryAt = 0; capture.recover_pipe(); }
    assert(capture.reader == reader && reader.ioError == kIOReturnNotResponding);
    reader.retryAt = 0; capture.recover_pipe();
    assert(!capture.reader && !reader.active && pipe_with_stall.stall_clears == 6);
    assert(fixture::state.interface_destroys == 12 && capture.device && fixture::state.device_destroys == 0);
    fixture::state.stall_available = true; capture.retry_at = 0;
    assert(capture.acquire(fixture::receiver) && fixture::state.configure_calls == 2);
}
void late_capture_waits_for_quiet_registry() {
    fixture::reset(); stop_signal = 0;
    Capture capture;
    fixture::state.native_bound = true; fixture::state.busy = 1;
    // A failed early open first waits out the settle period.
    assert(!capture.acquire(fixture::receiver) && capture.late_after > 0 && fixture::state.device_opens == 0);
    // Native drivers still matching or starting must not be captured.
    capture.late_after = 1; capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver) && fixture::state.device_opens == 0);
    fixture::state.busy = 0; capture.retry_at = 0;
    assert(!capture.acquire(fixture::receiver) && fixture::state.device_opens == 1 && capture.device);
    assert(capture.acquire(fixture::receiver));
    // Each arrival settles again.
    capture.close(); fixture::state.native_bound = true;
    assert(!capture.acquire(fixture::receiver) && fixture::state.device_opens == 1);
}
void interface_zero_is_enough_when_native_hid_keeps_others() {
    fixture::reset(); stop_signal = 0;
    Capture capture;
    // Native HID won interface 1 only: forward from interface 0, never capture.
    fixture::state.native_mask = 2;
    assert(capture.acquire(fixture::receiver) && capture.native_kept == 2 && !capture.device);
    assert(capture.interfaces[0] && !capture.interfaces[1] && capture.interfaces[2] && capture.reader.active);
    assert(fixture::state.device_opens == 0 && capture.late_after == 0);
    capture.close_interfaces();
    assert(capture.native_kept == 0);
    // Without interface 0, interfaces already held are released before the late wait.
    fixture::state.native_mask = 0; fixture::state.missing_interface = 0;
    assert(!capture.acquire(fixture::receiver) && capture.interfaces[1] && capture.interfaces[2]);
    fixture::state.missing_interface = -1; fixture::state.native_mask = 1; capture.retry_at = 0;
    const auto destroys = fixture::state.interface_destroys;
    assert(!capture.acquire(fixture::receiver) && !capture.interfaces[1] && !capture.interfaces[2]);
    assert(fixture::state.interface_destroys == destroys + 2 && capture.late_after > 0 && !capture.device);
}
void notifications_keep_existing_and_ignore_duplicates() {
    fixture::reset(); stop_signal = 0;
    {
        Notifications notifications;
        auto iterator = fixture::iterator({fixture::receiver, fixture::alias, fixture::foreign, fixture::other});
        fixture::state.iterators[iterator].valid = false;
        attached(&notifications, iterator);
        assert((notifications.arrivals == std::deque<io_service_t>{fixture::receiver, fixture::other}));
        assert(fixture::state.resets == 1 && fixture::state.releases[fixture::alias] == 1);
        notifications.matched = notifications.arrivals.front(); notifications.arrivals.pop_front();
        attached(&notifications, fixture::iterator({fixture::alias}));
        assert(notifications.arrivals.size() == 1 && !notifications.removed);
        detached(&notifications, fixture::iterator({fixture::other}));
        assert(notifications.arrivals.empty() && !notifications.removed);
        detached(&notifications, fixture::iterator({fixture::alias}));
        assert(notifications.removed);
    }
    assert(fixture::state.releases[fixture::receiver] == 1 && fixture::state.releases[fixture::other] == 2);
}
CFRunLoopTimerRef after(double seconds, void (^action)()) {
    auto timer = CFRunLoopTimerCreateWithHandler(nullptr, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0,
        ^(CFRunLoopTimerRef) { action(); });
    assert(timer); CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopDefaultMode); return timer;
}
void owner_resets_failed_output_without_destroying_usb() {
    fixture::reset(); stop_signal = 0;
    auto failure = after(.04, ^{
        assert(last_pipe.completion && fixture::state.reports.size() == 1);
        [last_pipe complete:kIOReturnSuccess length:8 buttons:0];
        fixture::state.output_available = false;
        [last_pipe complete:kIOReturnSuccess length:8 buttons:1];
    });
    auto finish = after(.09, ^{
        assert(fixture::state.closes == 1 && fixture::state.interface_destroys == 0);
        assert(fixture::state.device_destroys == 0 && fixture::state.ports_destroyed == 0);
        assert(last_pipe.completion); // Reader keeps receiving while output restarts.
        stop_signal = SIGTERM;
    });
    assert(run(.3) == 0);
    for (auto timer : {failure, finish}) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }
    assert(fixture::state.closes == 2 && fixture::state.interface_destroys == 3);
}
void owner_reconnects_a_new_receiver_in_the_same_process() {
    fixture::reset(); stop_signal = 0;
    auto reconnect = after(.04, ^{
        assert(fixture::state.interface_opens == 3 && last_pipe.completion);
        fixture::state.iterators[fixture::removed] = {{fixture::receiver}};
        fixture::state.removal(fixture::state.notification_context, fixture::removed);
        ++fixture::state.generation;
        fixture::state.iterators[fixture::added] = {{fixture::other}};
        fixture::state.arrival(fixture::state.notification_context, fixture::added);
    });
    auto finish = after(1.2, ^{
        assert(fixture::state.interface_opens == 6 && fixture::state.interface_destroys == 3);
        assert(fixture::state.starts == 2 && fixture::state.ports_destroyed == 0);
        assert(static_cast<Notifications *>(fixture::state.notification_context)->matched == fixture::other);
        assert(last_pipe.completion);
        const auto reports = fixture::state.reports.size();
        [last_pipe complete:kIOReturnSuccess length:8 buttons:0];
        [last_pipe complete:kIOReturnSuccess length:8 buttons:1];
        assert(fixture::state.reports.size() == reports + 2);
        stop_signal = SIGTERM;
    });
    assert(run(1.5) == 0);
    for (auto timer : {reconnect, finish}) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }
    assert(fixture::state.interface_destroys == 6 && fixture::state.ports_destroyed == 2);
}
void owner_closes_output_while_no_receiver_is_connected() {
    fixture::reset(); stop_signal = 0;
    auto removal = after(.04, ^{
        assert(fixture::state.starts == 1 && last_pipe.completion);
        fixture::state.iterators[fixture::removed] = {{fixture::receiver}};
        fixture::state.removal(fixture::state.notification_context, fixture::removed);
    });
    auto finish = after(1.2, ^{
        // Past the reconnect delay, the virtual mouse is still not restarted.
        assert(fixture::state.closes == 1 && fixture::state.starts == 1);
        stop_signal = SIGTERM;
        CFRunLoopStop(CFRunLoopGetCurrent());
    });
    assert(run(3) == 0);
    for (auto timer : {removal, finish}) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }
    assert(!strcmp(last_state, "waiting-for-receiver"));
}
void owner_acquires_arrival_during_sleep() {
    fixture::reset(); stop_signal = 0;
    fixture::state.iterators[fixture::added].values.clear();
    auto sleep = after(.04, ^{
        // No receiver: the virtual mouse is not started.
        assert(fixture::state.starts == 0 && fixture::state.interface_opens == 0);
        fixture::state.power(fixture::state.power_context, 0, kIOMessageSystemWillSleep, reinterpret_cast<void *>(1));
    });
    auto arrival = after(.09, ^{
        assert(fixture::state.closes == 0);
        fixture::state.iterators[fixture::added] = {{fixture::receiver}};
        fixture::state.arrival(fixture::state.notification_context, fixture::added);
    });
    auto wake = after(.2, ^{
        // Interfaces are opened by the early path before the system powers on.
        assert(static_cast<Notifications *>(fixture::state.power_context)->sleeping);
        assert(fixture::state.interface_opens == 3 && fixture::state.device_opens == 0 && last_pipe.completion);
        assert(fixture::state.starts == 0);
        fixture::state.power(fixture::state.power_context, 0, kIOMessageSystemWillPowerOn, nullptr);
        assert(!static_cast<Notifications *>(fixture::state.power_context)->sleeping);
    });
    auto finish = after(1.3, ^{
        assert(fixture::state.starts == 1 && fixture::state.interface_opens == 3 && fixture::state.interface_destroys == 0);
        stop_signal = SIGTERM;
    });
    assert(run(2) == 0);
    for (auto timer : {sleep, arrival, wake, finish}) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }
    assert(!strcmp(last_state, "acquired"));
}
void owner_survives_iteration_exception_and_read_error() {
    fixture::reset(); stop_signal = 0;
    fixture::state.interface_throws = 1;
    auto error = after(.2, ^{
        // The exception dropped output once; USB acquisition continued.
        assert(fixture::state.interface_opens == 4 && fixture::state.closes == 1 && last_pipe.completion);
        [last_pipe complete:kIOReturnNotResponding length:0 buttons:0];
    });
    auto finish = after(.55, ^{
        // A USB read error neither tears down output nor releases USB.
        assert(fixture::state.closes == 1 && last_pipe.stall_clears == 1 && last_pipe.completion);
        assert(fixture::state.interface_destroys == 0 && fixture::state.device_destroys == 0);
        stop_signal = SIGTERM;
    });
    assert(run(1) == 0);
    for (auto timer : {error, finish}) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }
    assert(fixture::state.interface_destroys == 3 && fixture::state.ports_destroyed == 2);
}
void owner_retains_usb_across_backend_failure_and_sleep() {
    fixture::reset(); stop_signal = 0;
    fixture::state.backend_available = false;
    auto unavailable = after(.04, ^{
        assert(fixture::state.interface_opens == 3 && fixture::state.interface_destroys == 0);
        assert(fixture::state.ports_destroyed == 0);
        fixture::state.backend_available = true;
    });
    auto failure = after(.09, ^{
        assert(!fixture::state.reports.empty());
        fixture::state.backend_failed = true;
    });
    auto recover = after(.14, ^{
        assert(fixture::state.closes == 1 && fixture::state.interface_destroys == 0);
        fixture::state.backend_failed = false;
    });
    auto sleep = after(1.2, ^{
        assert(fixture::state.starts == 2 && fixture::state.interface_opens == 3);
        fixture::state.power(fixture::state.power_context, 0, kIOMessageSystemWillSleep, reinterpret_cast<void *>(1));
    });
    auto wake = after(1.25, ^{
        assert(fixture::state.interface_destroys == 0 && fixture::state.ports_destroyed == 0);
        assert(static_cast<Notifications *>(fixture::state.power_context)->sleeping);
        fixture::state.power(fixture::state.power_context, 0, kIOMessageSystemHasPoweredOn, nullptr);
    });
    auto finish = after(2.4, ^{
        assert(fixture::state.starts == 3 && fixture::state.interface_opens == 3);
        assert(!static_cast<Notifications *>(fixture::state.power_context)->sleeping);
        assert(fixture::state.interface_destroys == 0 && fixture::state.device_destroys == 0);
        assert(fixture::state.arrival && fixture::state.removal && fixture::state.ports_destroyed == 0);
        stop_signal = SIGTERM;
    });
    assert(run(3) == 0);
    for (auto timer : {unavailable, failure, recover, sleep, wake, finish}) {
        CFRunLoopTimerInvalidate(timer); CFRelease(timer);
    }
    assert(fixture::state.starts == 3 && fixture::state.power_acks == 1);
    assert(fixture::state.interface_destroys == 3 && fixture::state.ports_destroyed == 2);
    assert(!strcmp(last_state, "acquired"));
}
} // namespace

int main() {
    @autoreleasepool {
        assert(getuid() != 0);
        reader_preserves_capture_and_recovers();
        late_capture_and_resource_retry();
        pipe_recovery_distinguishes_timeout_stall_and_invalid_handles();
        notifications_keep_existing_and_ignore_duplicates();
        owner_resets_failed_output_without_destroying_usb();
        owner_reconnects_a_new_receiver_in_the_same_process();
        owner_retains_usb_across_backend_failure_and_sleep();
        late_capture_waits_for_quiet_registry();
        interface_zero_is_enough_when_native_hid_keeps_others();
        owner_acquires_arrival_during_sleep();
        owner_closes_output_while_no_receiver_is_connected();
        owner_survives_iteration_exception_and_read_error();
    }
    puts("receiver startup tests passed (production owner/reader/capture; inert USB, registry, power and output)");
}
