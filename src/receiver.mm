// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include "log.hpp"
#include "virtual_mouse_backend.h"
#include "input_service.hpp"
#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mach/mach.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <signal.h>
#include <unistd.h>

using Clock = std::chrono::steady_clock;
static volatile sig_atomic_t stop_signal;
static void signal_stop(int number) { stop_signal = number; }
static double monotonic_time() { return std::chrono::duration<double>(Clock::now().time_since_epoch()).count(); }
static NSNumber *number(io_service_t service, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, key, nullptr, 0));
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}
static CFMutableDictionaryRef receiver_match(const char *type = "IOUSBHostDevice") {
    auto match = IOServiceMatching(type);
    if (match) {
        CFDictionarySetValue(match, CFSTR("idVendor"), (__bridge CFNumberRef)@0xa8a5);
        CFDictionarySetValue(match, CFSTR("idProduct"), (__bridge CFNumberRef)@0x2255);
    }
    return match;
}
static BOOL is_receiver(io_service_t service) {
    return [number(service, CFSTR("idVendor")) isEqual:@0xa8a5] &&
        [number(service, CFSTR("idProduct")) isEqual:@0x2255];
}

// The output transport's threads are plain std::thread: default class,
// priority 31, with no hook to change that from inside them. This process only
// forwards input, so move every other thread to 31 + 6, the level the main
// thread gets. Dispatch worker threads keep their own class.
static void raise_threads() {
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) return;
    const thread_act_t self = pthread_mach_thread_np(pthread_self());
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        thread_precedence_policy_data_t policy{6};
        if (threads[i] != self)
            thread_policy_set(threads[i], THREAD_PRECEDENCE_POLICY, thread_policy_t(&policy), THREAD_PRECEDENCE_POLICY_COUNT);
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), vm_address_t(threads), count * sizeof(*threads));
}

struct Registry {
    io_service_t services[3] = {};
    unsigned hid = 0;
    ~Registry() { for (auto service : services) if (service) IOObjectRelease(service); }
};
static void read_registry(io_service_t device, Registry &state) {
    io_iterator_t children = IO_OBJECT_NULL;
    if (IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) != KERN_SUCCESS || !children) return;
    while (auto child = IOIteratorNext(children)) {
        if (!IOObjectConformsTo(child, "IOUSBHostInterface")) { IOObjectRelease(child); continue; }
        NSNumber *value = number(child, CFSTR("bInterfaceNumber"));
        const NSInteger index = value ? value.integerValue : -1;
        if (index < 0 || index > 2 || state.services[index]) { IOObjectRelease(child); continue; }
        state.services[index] = child;
        io_iterator_t drivers = IO_OBJECT_NULL;
        if (IORegistryEntryGetChildIterator(child, kIOServicePlane, &drivers) != KERN_SUCCESS || !drivers) continue;
        while (auto driver = IOIteratorNext(drivers)) {
            if (IOObjectConformsTo(driver, "AppleUserHIDDevice") || IOObjectConformsTo(driver, "IOHIDDevice"))
                state.hid |= 1u << index;
            IOObjectRelease(driver);
        }
        IOObjectRelease(drivers);
    }
    IOObjectRelease(children);
}

struct Notifications {
    io_service_t matched = IO_OBJECT_NULL;
    std::deque<io_service_t> arrivals;
    bool removed = false, sleeping = false, rescan = false;
    io_connect_t power = IO_OBJECT_NULL;
    ~Notifications() {
        if (matched) IOObjectRelease(matched);
        for (auto service : arrivals) IOObjectRelease(service);
    }
};
static void attached(void *context, io_iterator_t iterator) {
    auto &state = *static_cast<Notifications *>(context);
    while (auto service = IOIteratorNext(iterator)) {
        const bool duplicate = (state.matched && IOObjectIsEqualTo(state.matched, service)) ||
            std::any_of(state.arrivals.begin(), state.arrivals.end(), [service](auto value) { return IOObjectIsEqualTo(value, service); });
        if (!is_receiver(service) || duplicate) IOObjectRelease(service);
        else state.arrivals.push_back(service);
    }
    if (!IOIteratorIsValid(iterator)) { IOIteratorReset(iterator); state.rescan = true; }
    CFRunLoopStop(CFRunLoopGetCurrent());
}
static void interface_published(void *, io_iterator_t iterator) {
    // Wake acquisition as each interface appears; polling loses the race to native HID.
    do {
        while (auto service = IOIteratorNext(iterator)) IOObjectRelease(service);
    } while (!IOIteratorIsValid(iterator) && (IOIteratorReset(iterator), true));
    CFRunLoopStop(CFRunLoopGetCurrent());
}
static void detached(void *context, io_iterator_t iterator) {
    auto &state = *static_cast<Notifications *>(context);
    while (auto service = IOIteratorNext(iterator)) {
        if (state.matched && IOObjectIsEqualTo(state.matched, service)) state.removed = true;
        std::erase_if(state.arrivals, [service](auto value) {
            if (!IOObjectIsEqualTo(value, service)) return false;
            IOObjectRelease(value); return true;
        });
        IOObjectRelease(service);
    }
    if (!IOIteratorIsValid(iterator)) { IOIteratorReset(iterator); state.rescan = true; }
    CFRunLoopStop(CFRunLoopGetCurrent());
}
static void power_changed(void *context, io_service_t, natural_t type, void *argument) {
    auto &state = *static_cast<Notifications *>(context);
    if (type == kIOMessageCanSystemSleep || type == kIOMessageSystemWillSleep)
        IOAllowPowerChange(state.power, (long)argument);
    if (type == kIOMessageSystemWillSleep) state.sleeping = true;
    // Clear at the first wake message so output can restart as early as possible.
    if (type == kIOMessageSystemWillPowerOn || type == kIOMessageSystemHasPoweredOn) state.sleeping = false;
    CFRunLoopStop(CFRunLoopGetCurrent());
}

@interface InputReader : NSObject
@property IOUSBHostPipe *pipe;
@property NSMutableData *buffer;
@property mc203se::InputService *inputService;
@property BOOL active;
@property BOOL outputReady;
@property BOOL outputFailed;
@property BOOL awaitingRelease;
@property unsigned enqueued;
@property unsigned completed;
@property unsigned reports;
@property unsigned forwarded;
@property unsigned discarded;
@property unsigned malformed;
@property double retryAt;
@property IOReturn ioError;
- (BOOL)arm;
- (BOOL)drain;
- (void)retry:(IOReturn)status;
@end
@implementation InputReader
- (void)retry:(IOReturn)status {
    self.ioError = status;
    self.retryAt = monotonic_time() + .25;
    // A USB read error only resynchronizes input at the next release. Output
    // teardown is reserved for actual output failures.
    self.awaitingRelease = YES;
    self.outputReady = NO;
    mc203se::log("INPUT_RETRY status=%08x", status);
}
- (BOOL)arm {
    if (!self.active || stop_signal || self.completed != self.enqueued || monotonic_time() < self.retryAt) return NO;
    __weak InputReader *weak = self;
    NSError *error = nil;
    BOOL queued = [self.pipe enqueueIORequestWithData:self.buffer completionTimeout:0 error:&error
        completionHandler:^(IOReturn status, NSUInteger length) {
            InputReader *reader = weak;
            if (!reader) return;
            ++reader.completed;
            if (!reader.active) return;
            if (status != kIOReturnSuccess) {
                // Failed USB requests are retried by the owner loop. Neither a
                // transient read error nor backend loss releases USB ownership.
                [reader retry:status];
                return;
            }
            const auto *bytes = static_cast<const uint8_t *>(reader.buffer.bytes);
            ++reader.reports;
            if (length != 8 || bytes[1] || (bytes[0] & ~31u)) {
                ++reader.discarded; // No safe decode; the next correct frame remains usable.
                const unsigned malformed = ++reader.malformed;
                if (!(malformed & (malformed - 1))) mc203se::log("INPUT_DISCARD malformed=%u length=%lu", malformed, (unsigned long)length);
            } else if (!reader.outputReady || (reader.awaitingRelease && bytes[0])) {
                reader.awaitingRelease = YES;
                ++reader.discarded;
            } else {
                if (reader.inputService->report(bytes, length)) {
                    ++reader.forwarded;
                    if (reader.awaitingRelease) mc203se::log("STATE forwarding");
                    reader.awaitingRelease = NO;
                } else {
                    reader.outputReady = NO;
                    reader.outputFailed = YES;
                    reader.awaitingRelease = YES;
                }
            }
            [reader arm];
        }];
    if (queued) ++self.enqueued;
    else {
        [self retry:error ? IOReturn(error.code) : kIOReturnError];
    }
    return queued;
}
- (BOOL)drain {
    self.active = NO;
    self.outputReady = NO;
    if (!self.pipe) return YES;
    NSError *error = nil;
    [self.pipe abortWithError:&error];
    const auto deadline = Clock::now() + std::chrono::seconds(2);
    while (self.completed < self.enqueued && Clock::now() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, .01, false);
    return self.completed == self.enqueued;
}
@end

// USB ownership outlives backend and user-helper connections. Only unplug or
// actual interface invalidation requires discarding these handles.
struct Capture {
    IOUSBHostDevice *device = nil;
    IOUSBHostInterface *interfaces[3] = {};
    InputReader *reader = nil;
    bool unconfigured = false, configured = false;
    double late_after = 0;
    unsigned stall_failures = 0;
    unsigned waiting_interface = 3, native_kept = 0;
    NSInteger waiting_error = 0;
    double retry_at = 0;
    ~Capture() { close(); }
    void close_interfaces() {
        if (reader) { [reader drain]; reader = nil; }
        native_kept = 0;
        stall_failures = 0;
        for (int i = 2; i >= 0; --i) {
            if (interfaces[i]) [interfaces[i] destroy];
            interfaces[i] = nil;
        }
    }
    void close() {
        close_interfaces();
        if (device) [device destroy];
        device = nil; unconfigured = configured = false; retry_at = late_after = 0;
    }
    void recover_pipe() {
        if (!reader || !reader.ioError || monotonic_time() < reader.retryAt) return;
        const auto status = reader.ioError;
        reader.ioError = kIOReturnSuccess;
        if (status == kIOReturnNoDevice || status == kIOReturnNotOpen || status == kIOReturnNotAttached) {
            close_interfaces();
            retry_at = monotonic_time() + .25;
        } else if (status != kIOReturnTimeout) {
            // IOUSBHost halts interrupt pipes after non-timeout errors. Clear
            // the endpoint before rearming; retrying a halted pipe is ineffective.
            NSError *error = nil;
            if ([reader.pipe clearStallWithError:&error]) stall_failures = 0;
            else if (++stall_failures >= 3) {
                // A pipe that cannot be cleared is treated as invalid handles.
                mc203se::log("INPUT_REOPEN status=%08x clearStall=%08x", status, unsigned(error.code));
                close_interfaces();
                retry_at = monotonic_time() + .25;
            } else {
                reader.ioError = status;
                reader.retryAt = monotonic_time() + 1;
            }
        }
    }
    bool acquire(io_service_t service) {
        if (reader) return true;
        if (monotonic_time() < retry_at) return false;
        if (device && !configured) {
            NSError *error = nil;
            // Selecting the current value can retain a kernel HID owner. Drop
            // the old configuration explicitly before creating unbound interfaces.
            if (!unconfigured) {
                unconfigured = [device configureWithValue:0 matchInterfaces:NO error:&error];
                if (!unconfigured) {
                    mc203se::log("USB_UNCONFIGURE_RETRY code=%08x", unsigned(error.code));
                    retry_at = monotonic_time() + 1; return false;
                }
            }
            configured = [device configureWithValue:1 matchInterfaces:NO error:&error];
            if (!configured) {
                mc203se::log("USB_CONFIGURE_RETRY code=%08x", unsigned(error.code));
                retry_at = monotonic_time() + 1; return false;
            }
            mc203se::log("USB_CONFIGURED sequence=0,1 matchInterfaces=0");
        }
        Registry registry;
        read_registry(service, registry);
        bool open_failed = false;
        for (unsigned i = 0; i < 3; ++i) {
            if (interfaces[i] || !registry.services[i] || (native_kept & (1u << i))) continue;
            NSError *error = nil;
            interfaces[i] = [[IOUSBHostInterface alloc] initWithIOService:registry.services[i]
                options:IOUSBHostObjectInitOptionsNone queue:dispatch_get_main_queue() error:&error interestHandler:nil];
            if (!interfaces[i]) {
                if (waiting_interface != i || waiting_error != error.code)
                    mc203se::log("INTERFACE_WAIT interface=%u code=%08x captured=%d", i, unsigned(error.code), device != nil);
                waiting_interface = i; waiting_error = error.code;
                // Interface 0 carries the mouse reports and the SET_PROTOCOL that
                // disables buttons. Once it is ours, native HID may keep the others.
                if (i && interfaces[0]) { native_kept |= 1u << i; continue; }
                open_failed = true; break;
            }
        }
        if (open_failed && !device) {
            // The early path remains control-write-free. If another driver got
            // there first, capture the target instead of refusing an already-bound device.
            // Capturing while native drivers are still matching or starting
            // terminates them mid-start, which panicked IOHIDFamily after wake
            // and during boot. Wait for a quiet registry and a settle period.
            // Interfaces held here keep native HID matching busy; release them.
            close_interfaces();
            const double now = monotonic_time();
            if (!late_after) { late_after = now + 1; mc203se::log("USB_LATE_CAPTURE_WAIT priorHidMask=%u", registry.hid); }
            uint32_t busy = 0;
            if (now < late_after || IOServiceGetBusyState(service, &busy) != KERN_SUCCESS || busy) {
                retry_at = now + .25; return false;
            }
            NSError *error = nil;
            device = [[IOUSBHostDevice alloc] initWithIOService:service
                options:IOUSBHostObjectInitOptionsDeviceCapture queue:dispatch_get_main_queue() error:&error interestHandler:nil];
            mc203se::log("USB_LATE_CAPTURE accepted=%d priorHidMask=%u code=%ld", device != nil, registry.hid, (long)error.code);
            retry_at = monotonic_time() + (device ? 0 : 1);
            return false;
        }
        if (open_failed) { retry_at = monotonic_time() + 1; return false; }
        for (unsigned i = 0; i < 3; ++i) if (!interfaces[i] && !(native_kept & (1u << i))) return false;
        NSError *error = nil;
        auto pipe = [interfaces[0] copyPipeWithAddress:0x81 error:&error];
        if (!pipe) { retry_at = monotonic_time() + 1; return false; }
        reader = [InputReader new];
        reader.pipe = pipe;
        reader.buffer = [NSMutableData dataWithLength:8];
        reader.active = YES; reader.awaitingRelease = YES;
        mc203se::log("STATE acquired lateCapture=%d nativeKept=%u", device != nil, native_kept);
        return true;
    }
};

static int check() {
    auto match = receiver_match();
    if (!match) return 5;
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) != KERN_SUCCESS) return 5;
    unsigned count = 0;
    if (iterator) {
        while (auto service = IOIteratorNext(iterator)) { ++count; IOObjectRelease(service); }
        IOObjectRelease(iterator);
    }
    mc203se::log("CHECK receiverCount=%u usbOpened=0 backendOpened=0 startupAction=acquire-existing-or-new", count);
    return 0;
}
static int run(double run_for) {
    if (getuid() != 0 || geteuid() != 0) { mc203se::log("ROOT_REQUIRED"); return 3; }
    // Default-QoS threads of a launchd job run at priority 31, level with
    // ordinary CPU work, and stalled forwarding for tens of milliseconds under
    // load. The system caps a daemon's user-interactive class at 37.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    signal(SIGINT, signal_stop); signal(SIGTERM, signal_stop); signal(SIGPIPE, SIG_IGN);
    const auto started = Clock::now();
    auto expired = [&] { return run_for > 0 && std::chrono::duration<double>(Clock::now() - started).count() >= run_for; };
    Notifications notifications;
    Capture capture;
    IONotificationPortRef port = nullptr, power_port = nullptr;
    io_iterator_t added = IO_OBJECT_NULL, removed = IO_OBJECT_NULL, published = IO_OBJECT_NULL;
    io_object_t power_notifier = IO_OBJECT_NULL;
    std::unique_ptr<mc203se::InputService> input_service;
    bool backend_started = false, output_ready = false;
    double reconnect_at = 0;
    const char *last_state = "";
    auto state = [&](const char *value) {
        if (strcmp(last_state, value)) { mc203se::log("STATE %s", value); last_state = value; }
        if (input_service) input_service->receiver_state(value);
    };
    auto reset_output = [&] {
        if (capture.reader) { capture.reader.outputReady = NO; capture.reader.awaitingRelease = YES; capture.reader.inputService = nullptr; }
        if (input_service) input_service->stop();
        input_service.reset();
        native_mouse_close();
        backend_started = output_ready = false;
        reconnect_at = monotonic_time() + 1;
    };
    int result = 0;
    @try {
        // Register USB before starting output transport. An output service that
        // is unavailable must never make us miss the insertion callback.
        port = IONotificationPortCreate(kIOMainPortDefault);
        if (!port) return 5;
        if (!IONotificationPortGetRunLoopSource(port)) return 5;
        CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
        if (IOServiceAddMatchingNotification(port, kIOFirstPublishNotification, receiver_match(), attached, &notifications, &added) ||
            IOServiceAddMatchingNotification(port, kIOTerminatedNotification, receiver_match(), detached, &notifications, &removed) ||
            IOServiceAddMatchingNotification(port, kIOFirstPublishNotification, receiver_match("IOUSBHostInterface"), interface_published, nullptr, &published)) return 5;
        attached(&notifications, added); // Includes a receiver already connected at startup.
        detached(&notifications, removed);
        interface_published(nullptr, published);
        notifications.power = IORegisterForSystemPower(&notifications, &power_port, power_changed, &power_notifier);
        if (!notifications.power) mc203se::log("POWER_NOTIFY_UNAVAILABLE");
        if (power_port && IONotificationPortGetRunLoopSource(power_port))
            CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(power_port), kCFRunLoopDefaultMode);
        while (!stop_signal && !expired()) {
            @autoreleasepool {
                // One failed iteration only drops output. Keeping USB handles
                // prevents native HID from rebinding the receiver.
                @try {
                    if (notifications.rescan) {
                        notifications.rescan = false;
                        attached(&notifications, added); detached(&notifications, removed);
                    }
                    if (notifications.removed) {
                        if (capture.reader) capture.reader.outputReady = NO;
                        reset_output(); capture.close();
                        IOObjectRelease(notifications.matched); notifications.matched = IO_OBJECT_NULL;
                        notifications.removed = false;
                    }
                    if (!notifications.matched && !notifications.arrivals.empty()) {
                        notifications.matched = notifications.arrivals.front(); notifications.arrivals.pop_front();
                    }
                    // Only output is paused for sleep. A receiver published
                    // during sleep or wake must still be acquired early.
                    if (notifications.sleeping) {
                        if (backend_started || input_service) reset_output();
                    } else if (capture.reader && capture.reader.outputFailed) {
                        capture.reader.outputFailed = NO; reset_output();
                    } else if (backend_started && native_mouse_failed()) reset_output();
                    capture.recover_pipe();
                    if (notifications.matched) capture.acquire(notifications.matched);
                    if (!notifications.sleeping) {
                        if (!backend_started && monotonic_time() >= reconnect_at) {
                            backend_started = native_mouse_start();
                            if (backend_started) raise_threads();
                            else reconnect_at = monotonic_time() + 1;
                        }
                        const bool ready = backend_started && native_mouse_ready();
                        if (ready && !input_service) {
                            input_service = std::make_unique<mc203se::InputService>(
                                +[](const uint8_t *p, size_t n) { return native_mouse_report(p, n) != 0; },
                                mc203se::InputService::Options{.wake = +[] { CFRunLoopStop(CFRunLoopGetMain()); }});
                            const uint8_t released[8] = {};
                            if (!native_mouse_report(released, sizeof(released))) reset_output();
                        }
                        output_ready = ready && input_service != nullptr;
                        if (input_service && !input_service->poll()) reset_output();
                    }
                    if (capture.reader) {
                        capture.reader.inputService = input_service.get();
                        capture.reader.outputReady = output_ready;
                        [capture.reader arm];
                    }
                    state(notifications.sleeping ? "sleeping" : !notifications.matched ? "waiting-for-receiver" :
                        !capture.reader ? "acquiring" : !output_ready ? "waiting-for-backend" :
                        capture.reader.awaitingRelease ? "acquired" : "forwarding");
                    // USB reads, device and power notifications and session
                    // messages arrive through the run loop. Settled states only
                    // need this loop for slow housekeeping.
                    const bool settled = !strcmp(last_state, "forwarding") ||
                        !strcmp(last_state, "waiting-for-receiver") || !strcmp(last_state, "sleeping");
                    CFRunLoopRunInMode(kCFRunLoopDefaultMode, settled ? .1 : 1.0 / 120, false);
                } @catch (NSException *exception) {
                    mc203se::log("USB_EXCEPTION name=%s", exception.name.UTF8String);
                    reset_output();
                    usleep(100000); // Bound a repeating failure to a slow retry.
                }
            }
        }
    } @catch (NSException *exception) {
        (void)exception; mc203se::log("USB_EXCEPTION"); result = 5;
    } @finally {
        if (capture.reader) capture.reader.active = NO;
        reset_output(); capture.close();
        if (added) IOObjectRelease(added);
        if (removed) IOObjectRelease(removed);
        if (published) IOObjectRelease(published);
        if (port) {
            if (auto source = IONotificationPortGetRunLoopSource(port)) CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
            IONotificationPortDestroy(port);
        }
        if (power_notifier) IODeregisterForSystemPower(&power_notifier);
        if (power_port) {
            if (auto source = IONotificationPortGetRunLoopSource(power_port)) CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
            IONotificationPortDestroy(power_port);
        }
        if (notifications.power) IOServiceClose(notifications.power);
    }
    mc203se::log("END status=%d", result);
    return result;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 1 || (argc == 2 && strcmp(argv[1], "--check") == 0)) return check();
        if (argc == 2 && !strcmp(argv[1], "--help")) {
            puts("Usage: mc203se-receiver --check | --run [--run-for SECONDS]\n"
                 "--check is read-only. --run requires root and handles existing/new receivers.\n"
                 "The service remains running across unplug, sleep and output reconnection.");
            return 0;
        }
        if ((argc != 2 && argc != 4) || strcmp(argv[1], "--run")) return 2;
        double duration = 0;
        if (argc == 4) {
            if (strcmp(argv[2], "--run-for")) return 2;
            char *end = nullptr; errno = 0; duration = strtod(argv[3], &end);
            if (errno || !end || *end || !std::isfinite(duration) || duration < 1 || duration > 86400) return 2;
        }
        return run(duration);
    }
}
