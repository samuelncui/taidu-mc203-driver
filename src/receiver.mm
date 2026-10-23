// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include "receiver_state.hpp"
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
#include <signal.h>
#include <unistd.h>

using Clock = std::chrono::steady_clock;
using mc203se::ReceiverState;
static volatile sig_atomic_t stop_signal;
static void signal_stop(int number) { stop_signal = number; }

static NSNumber *number(io_service_t service, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, key, NULL, 0));
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static CFMutableDictionaryRef receiver_match() {
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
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

// No strings, serial numbers or registry paths are read or logged.
static unsigned receiver_count(io_service_t expected = IO_OBJECT_NULL) {
    CFMutableDictionaryRef match = receiver_match();
    if (!match) return UINT_MAX;
    // Normal matching queries require completed driver matching. Count the same
    // publication phase as our arrival notification, including early candidates.
    IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
    if (!port) { CFRelease(match); return UINT_MAX; }
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t status = IOServiceAddMatchingNotification(port, kIOFirstPublishNotification,
        match, +[](void *, io_iterator_t) {}, nullptr, &iterator);
    unsigned count = 0;
    BOOL expected_found = expected == IO_OBJECT_NULL;
    BOOL valid = status == KERN_SUCCESS && iterator != IO_OBJECT_NULL;
    if (valid) {
        io_service_t service;
        while ((service = IOIteratorNext(iterator))) {
            ++count;
            if (expected && IOObjectIsEqualTo(expected, service)) expected_found = YES;
            IOObjectRelease(service);
        }
        valid = IOIteratorIsValid(iterator);
    }
    // This port is never scheduled. Release the iterator before destroying the
    // port; only the initial snapshot is used, with no asynchronous callbacks.
    if (iterator) IOObjectRelease(iterator);
    IONotificationPortDestroy(port);
    return valid && expected_found ? count : UINT_MAX;
}

struct Registry {
    io_service_t services[3] = {};
    uint64_t ids[3] = {};
    unsigned hid = 0;
    unsigned interfaces = 0;
    bool valid = false;
    ~Registry() { for (io_service_t service : services) if (service) IOObjectRelease(service); }
};

static void read_registry(io_service_t device, Registry &state) {
    io_iterator_t children = IO_OBJECT_NULL;
    if (IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) != KERN_SUCCESS) return;
    BOOL valid = YES;
    io_service_t child;
    while ((child = IOIteratorNext(children))) {
        if (!IOObjectConformsTo(child, "IOUSBHostInterface")) { IOObjectRelease(child); continue; }
        ++state.interfaces;
        NSNumber *value = number(child, CFSTR("bInterfaceNumber"));
        NSInteger index = value ? value.integerValue : -1;
        if (index < 0 || index > 2 || state.services[index]) {
            valid = NO;
            IOObjectRelease(child);
            continue;
        }
        state.services[index] = child;
        valid &= IORegistryEntryGetRegistryEntryID(child, &state.ids[index]) == KERN_SUCCESS && state.ids[index];
        io_iterator_t drivers = IO_OBJECT_NULL;
        if (IORegistryEntryGetChildIterator(child, kIOServicePlane, &drivers) != KERN_SUCCESS) {
            valid = NO;
            continue;
        }
        io_service_t driver;
        while ((driver = IOIteratorNext(drivers))) {
            if (IOObjectConformsTo(driver, "AppleUserHIDDevice") || IOObjectConformsTo(driver, "IOHIDDevice"))
                state.hid |= 1u << index;
            IOObjectRelease(driver);
        }
        valid &= IOIteratorIsValid(drivers);
        IOObjectRelease(drivers);
    }
    valid &= IOIteratorIsValid(children);
    IOObjectRelease(children);
    state.valid = valid;
}

static BOOL descriptors_match(IOUSBHostInterface *interface, unsigned expected) {
    const IOUSBConfigurationDescriptor *configuration = interface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *descriptor = interface.interfaceDescriptor;
    if (!configuration || !descriptor) {
        mc203se::log("DESCRIPTOR_CHECK interface=%u configurationPresent=%d interfacePresent=%d",
            expected, configuration != NULL, descriptor != NULL);
        return NO;
    }
    unsigned length = CFSwapInt16LittleToHost(configuration->wTotalLength);
    mc203se::ConfigurationCheck cache = mc203se::check_receiver_configuration((const uint8_t *)configuration, length);
    BOOL property = mc203se::receiver_interface_matches((const uint8_t *)descriptor, sizeof(*descriptor), expected);
    mc203se::log("DESCRIPTOR_CHECK interface=%u configurationLength=%u propertyValid=%d "
        "propertyNumber=%u class=%u subclass=%u protocol=%u endpoints=%u cacheValid=%d "
        "cacheFailure=%s cacheOffset=%zu cacheInterface=%u actual=%u", expected, length, property,
        descriptor->bInterfaceNumber, descriptor->bInterfaceClass, descriptor->bInterfaceSubClass,
        descriptor->bInterfaceProtocol, descriptor->bNumEndpoints, cache.failure == nullptr,
        cache.failure ? cache.failure : "none", cache.offset, cache.interface_number, cache.actual);
    return property && !cache.failure;
}

struct Notifications {
    io_service_t matched = IO_OBJECT_NULL;
    bool invalid = false;
    bool removed = false;
    bool sleeping = false;
    io_connect_t power = IO_OBJECT_NULL;
    long sleep_token = 0;
};

static void attached(void *context, io_iterator_t iterator) {
    auto &state = *(Notifications *)context;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        if (!is_receiver(service)) { IOObjectRelease(service); continue; }
        if (state.matched) {
            state.invalid = true;
            IOObjectRelease(service);
        } else state.matched = service;
    }
    if (!IOIteratorIsValid(iterator)) state.invalid = true;
    CFRunLoopStop(CFRunLoopGetCurrent());
}

static void detached(void *context, io_iterator_t iterator) {
    auto &state = *(Notifications *)context;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        if (state.matched && IOObjectIsEqualTo(state.matched, service)) state.removed = true;
        IOObjectRelease(service);
    }
    if (!IOIteratorIsValid(iterator)) state.invalid = true;
    CFRunLoopStop(CFRunLoopGetCurrent());
}

static void power_changed(void *context, io_service_t, natural_t type, void *argument) {
    auto &state = *(Notifications *)context;
    if (type == kIOMessageCanSystemSleep) IOAllowPowerChange(state.power, (long)argument);
    if (type == kIOMessageSystemWillSleep) {
        state.sleeping = true;
        state.sleep_token = (long)argument;
        // Acknowledge after best-effort input release in the main cleanup path.
        CFRunLoopStop(CFRunLoopGetCurrent());
    }
}

@interface InputReader : NSObject
@property IOUSBHostPipe *pipe;
@property NSMutableData *buffer;
@property ReceiverState *state;
@property mc203se::InputService *inputService;
@property BOOL active;
@property BOOL failed;
@property unsigned enqueued;
@property unsigned completed;
@property unsigned reports;
@property unsigned forwarded;
@property unsigned discarded;
- (BOOL)arm;
- (BOOL)drain;
@end

@implementation InputReader
- (BOOL)arm {
    if (!self.active || self.failed || stop_signal) return NO;
    __weak InputReader *weak = self;
    NSError *error = nil;
    BOOL queued = [self.pipe enqueueIORequestWithData:self.buffer completionTimeout:0 error:&error
        completionHandler:^(IOReturn status, NSUInteger length) {
            InputReader *reader = weak;
            if (!reader) return;
            ++reader.completed;
            if (!reader.active) {
                if (status != kIOReturnSuccess && status != kIOReturnAborted) reader.failed = YES;
                return;
            }
            if (status != kIOReturnSuccess || length != 8 || !native_mouse_ready()) {
                mc203se::log("INPUT_FAILED status=%08x length=%lu", status, (unsigned long)length);
                reader.failed = YES;
            } else {
                ++reader.reports;
                const uint8_t *bytes = (const uint8_t *)reader.buffer.bytes;
                BOOL awaiting_release = reader.state->phase() == ReceiverState::Phase::awaiting_release;
                ReceiverState::Frame action = reader.state->report(bytes, length);
                if (action == ReceiverState::Frame::discard) ++reader.discarded;
                if (action == ReceiverState::Frame::fault) reader.failed = YES;
                if (action == ReceiverState::Frame::forward) {
                    if (reader.inputService->report(bytes, length)) ++reader.forwarded;
                    else reader.failed = YES;
                    if (!reader.failed && awaiting_release)
                        mc203se::log("STATE forwarding nativeConsumptionAck=unavailable");
                }
            }
            if (reader.failed) {
                reader.active = NO;
                reader.state->stop();
                // Backend shutdown can wait for IPC. Request owner cleanup
                // after this completion returns.
                CFRunLoopStop(CFRunLoopGetCurrent());
                return;
            }
            [reader arm];
        }];
    if (queued) ++self.enqueued;
    else { self.failed = YES; mc203se::log("INPUT_ENQUEUE_FAILED"); }
    return queued;
}
- (BOOL)drain {
    self.active = NO;
    if (!self.pipe) return YES;
    NSError *error = nil;
    BOOL aborted = [self.pipe abortWithError:&error];
    auto deadline = Clock::now() + std::chrono::seconds(2);
    while (self.completed < self.enqueued && Clock::now() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    BOOL drained = self.completed == self.enqueued;
    mc203se::log("INPUT_CLOSED aborted=%d drained=%d reports=%u forwarded=%u heldFramesDiscarded=%u",
        aborted, drained, self.reports, self.forwarded, self.discarded);
    return aborted && drained;
}
@end

static BOOL initial_configuration_ready(Notifications &notifications, Clock::time_point deadline) {
    NSNumber *initial = number(notifications.matched, CFSTR("kUSBCurrentConfiguration"));
    if ([initial isEqual:@1]) return YES;
    NSNumber *configuration = initial;
    // All three interfaces are already held. Allow only initial publication
    // (absent or zero) to finish within the acquisition's existing time budget.
    while ((!configuration || [configuration isEqual:@0]) && !stop_signal &&
           !notifications.invalid && !notifications.removed && !notifications.sleeping) {
        const double remaining = std::chrono::duration<double>(deadline - Clock::now()).count();
        if (remaining <= 0) break;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, std::min(0.001, remaining), false);
        configuration = number(notifications.matched, CFSTR("kUSBCurrentConfiguration"));
    }
    BOOL ready = [configuration isEqual:@1] && !stop_signal &&
        !notifications.invalid && !notifications.removed && !notifications.sleeping;
    mc203se::log("INITIAL_CONFIGURATION ready=%d initialPresent=%d initialValue=%lld "
        "configurationPresent=%d configurationValue=%lld", ready, initial != nil, initial.longLongValue,
        configuration != nil, configuration.longLongValue);
    return ready;
}

static BOOL ownership_valid(Notifications &notifications, uint64_t parent, const uint64_t expected[3]) {
    unsigned count = receiver_count(notifications.matched);
    if (notifications.invalid || notifications.removed || notifications.sleeping || count != 1) {
        mc203se::log("OWNERSHIP_FAILED receiverCount=%u notificationsInvalid=%d removed=%d sleeping=%d",
            count, notifications.invalid, notifications.removed, notifications.sleeping);
        return NO;
    }
    uint64_t current = 0;
    BOOL identity = IORegistryEntryGetRegistryEntryID(notifications.matched, &current) == KERN_SUCCESS && current == parent;
    NSNumber *configuration = number(notifications.matched, CFSTR("kUSBCurrentConfiguration"));
    if (!identity || ![configuration isEqual:@1]) {
        mc203se::log("OWNERSHIP_FAILED sameParent=%d configurationPresent=%d configurationValue=%lld",
            identity, configuration != nil, configuration.longLongValue);
        return NO;
    }
    Registry state;
    read_registry(notifications.matched, state);
    unsigned unchanged = 0;
    for (unsigned i = 0; i < 3; ++i) if (expected[i] && expected[i] == state.ids[i]) unchanged |= 1u << i;
    BOOL valid = state.valid && state.interfaces == 3 && state.hid == 0 && unchanged == 7;
    if (!valid) mc203se::log("OWNERSHIP_FAILED registryReadable=%d interfaces=%u hidMask=%u unchangedInterfaceMask=%u",
        state.valid, state.interfaces, state.hid, unchanged);
    return valid;
}

static int check() {
    unsigned count = receiver_count();
    if (count == UINT_MAX) { mc203se::log("CHECK registryReadFailed=1"); return 5; }
    mc203se::log("CHECK receiverCount=%u usbOpened=0 backendOpened=0 rootRequiredForRun=1", count);
    if (count != 1) return count > 1 ? 4 : 0;
    CFMutableDictionaryRef match = receiver_match();
    if (!match) return 5;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (!service) return 5;
    Registry state;
    read_registry(service, state);
    BOOL configuration = [number(service, CFSTR("kUSBCurrentConfiguration")) isEqual:@1];
    mc203se::log("CHECK topologyReadable=%d interfaces=%u hidMask=%u configurationOne=%d "
        "startupAction=wait-for-fresh-replug", state.valid, state.interfaces, state.hid, configuration);
    IOObjectRelease(service);
    return state.valid ? 0 : 5;
}

static int run(double run_for) {
    if (getuid() != 0 || geteuid() != 0) { mc203se::log("ROOT_REQUIRED usbOpened=0 backendOpened=0"); return 3; }
    signal(SIGINT, signal_stop);
    signal(SIGTERM, signal_stop);
    signal(SIGPIPE, signal_stop);
    auto began = Clock::now();
    auto expired = [&] { return run_for > 0 && std::chrono::duration<double>(Clock::now() - began).count() >= run_for; };
    Notifications notifications;
    ReceiverState state;
    IOUSBHostInterface *held[3] = {nil, nil, nil};
    uint64_t ids[3] = {}, parent = 0;
    InputReader *reader = nil;
    IONotificationPortRef port = NULL, power_port = NULL;
    CFRunLoopSourceRef source = NULL, power_source = NULL;
    io_iterator_t added = IO_OBJECT_NULL, removed = IO_OBJECT_NULL;
    io_object_t power_notifier = IO_OBJECT_NULL;
    BOOL backend_started = NO;
    std::unique_ptr<mc203se::InputService> input_service;
    CFRunLoopTimerRef input_timer = nullptr;
    __block BOOL input_service_failed = NO;
    const char *reason = "startup-failed";
    int result = 5;
    @try {
        do {
            backend_started = YES;
            if (!native_mouse_open(10.0) || !native_mouse_ready()) { reason = "backend-not-ready"; break; }
            input_service = std::make_unique<mc203se::InputService>(
                +[](const uint8_t *bytes, size_t size) { return native_mouse_report(bytes, size) != 0; });
            auto *service_ptr = input_service.get();
            input_timer = CFRunLoopTimerCreateWithHandler(nullptr, CFAbsoluteTimeGetCurrent(), 1.0 / 120, 0, 0,
                ^(CFRunLoopTimerRef) {
                    try { if (!service_ptr->poll()) input_service_failed = YES; }
                    catch (const std::exception &) { input_service_failed = YES; }
                });
            if (!input_timer) { reason = "input-service-timer-unavailable"; break; }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), input_timer, kCFRunLoopDefaultMode);
            if (stop_signal || expired()) { reason = "stopped-before-capture"; result = 0; break; }
            notifications.power = IORegisterForSystemPower(&notifications, &power_port, power_changed, &power_notifier);
            if (!notifications.power || !power_port) { reason = "power-notification-failed"; break; }
            power_source = IONotificationPortGetRunLoopSource(power_port);
            if (!power_source) { reason = "power-source-failed"; break; }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), power_source, kCFRunLoopDefaultMode);
            port = IONotificationPortCreate(kIOMainPortDefault);
            if (!port) { reason = "usb-notification-failed"; break; }
            source = IONotificationPortGetRunLoopSource(port);
            if (!source) { reason = "usb-source-failed"; break; }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
            CFMutableDictionaryRef addition_match = receiver_match(), removal_match = receiver_match();
            if (!addition_match || !removal_match) {
                if (addition_match) CFRelease(addition_match);
                if (removal_match) CFRelease(removal_match);
                reason = "matching-dictionary-failed"; break;
            }
            // First-match arrives after driver probing. Observe publication earlier
            // and retain the strict ownership checks below.
            kern_return_t status = IOServiceAddMatchingNotification(port, kIOFirstPublishNotification,
                addition_match, attached, &notifications, &added);
            if (status != KERN_SUCCESS) { CFRelease(removal_match); reason = "attach-notification-failed"; break; }
            status = IOServiceAddMatchingNotification(port, kIOTerminatedNotification,
                removal_match, detached, &notifications, &removed);
            if (status != KERN_SUCCESS) { reason = "detach-notification-failed"; break; }
            // Enumerating to the end arms both notifications. Existing devices are deliberately ignored.
            unsigned existing = 0;
            io_service_t service;
            while ((service = IOIteratorNext(added))) { ++existing; IOObjectRelease(service); }
            while ((service = IOIteratorNext(removed))) IOObjectRelease(service);
            if (!IOIteratorIsValid(added) || !IOIteratorIsValid(removed)) { reason = "notification-iterator-invalid"; break; }
            mc203se::log("%s attachNotification=first-publish",
                existing ? "STATE needs-replug reason=receiver-already-connected" : "STATE waiting-for-receiver");
            input_service->receiver_state(existing ? "needs-replug" : "waiting-for-receiver");
            while (!notifications.matched && !notifications.invalid && !notifications.sleeping && !stop_signal && !expired()) {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.25, false);
                if (!native_mouse_ready()) break;
            }
            if (stop_signal || expired()) { reason = "stopped-while-waiting"; result = 0; break; }
            if (notifications.sleeping) { reason = "system-sleep"; break; }
            if (!native_mouse_ready()) { reason = "backend-lost-while-waiting"; break; }
            const unsigned published_count = receiver_count(notifications.matched);
            mc203se::log("ACQUISITION_CANDIDATE present=%d notificationInvalid=%d removed=%d publishedCount=%u",
                notifications.matched != IO_OBJECT_NULL, notifications.invalid, notifications.removed, published_count);
            if (!notifications.matched || notifications.invalid || notifications.removed || published_count != 1) {
                reason = "receiver-not-unique-or-notification-failed"; break;
            }
            if (!state.begin(native_mouse_ready()) || !is_receiver(notifications.matched) ||
                ![number(notifications.matched, CFSTR("bcdDevice")) isEqual:@0x0100] ||
                IORegistryEntryGetRegistryEntryID(notifications.matched, &parent) != KERN_SUCCESS || !parent) {
                reason = "receiver-acquisition-unavailable"; break;
            }
            unsigned held_mask = 0;
            unsigned observed_interfaces = 0, observed_hid = 0, invalid_scans = 0;
            BOOL registry_readable = NO;
            BOOL acquisition_valid = YES;
            auto acquisition_deadline = Clock::now() + std::chrono::milliseconds(100);
            while (held_mask != 7 && !stop_signal && Clock::now() < acquisition_deadline) {
                Registry observed;
                read_registry(notifications.matched, observed);
                observed_interfaces = observed.interfaces;
                observed_hid = observed.hid;
                registry_readable = observed.valid;
                if (!observed.valid) { ++invalid_scans; usleep(500); continue; }
                if (observed.hid) { acquisition_valid = NO; reason = "native-hid-already-bound-needs-replug"; break; }
                for (unsigned i = 0; i < 3; ++i) {
                    if (held[i] && ids[i] != observed.ids[i]) {
                        acquisition_valid = NO;
                        reason = "held-interface-identity-changed-needs-replug";
                    }
                    if (!acquisition_valid || held[i] || !observed.services[i]) continue;
                    NSError *error = nil;
                    held[i] = [[IOUSBHostInterface alloc] initWithIOService:observed.services[i] options:0
                        queue:dispatch_get_main_queue() error:&error interestHandler:nil];
                    if (!held[i]) {
                        acquisition_valid = NO;
                        mc203se::log("INTERFACE_OPEN_FAILED interface=%u errorCode=%ld", i, (long)error.code);
                        reason = "interface-open-failed-needs-replug";
                        break;
                    }
                    ids[i] = observed.ids[i];
                    held_mask |= 1u << i;
                }
                if (!acquisition_valid) break;
                if (held_mask != 7) usleep(500);
            }
            if (stop_signal || expired()) { reason = "stopped-during-acquisition"; result = 0; break; }
            mc203se::log("ACQUISITION heldMask=%u observedInterfaces=%u hidMask=%u registryReadable=%d invalidScans=%u",
                held_mask, observed_interfaces, observed_hid, registry_readable, invalid_scans);
            if (!acquisition_valid || held_mask != 7) {
                if (acquisition_valid) reason = "early-interface-acquisition-incomplete-needs-replug";
                break;
            }
            BOOL descriptors_valid = YES;
            for (unsigned i = 0; i < 3; ++i) descriptors_valid &= descriptors_match(held[i], i);
            if (!descriptors_valid) { reason = "cached-descriptor-validation-failed-needs-replug"; break; }
            BOOL configuration_ready = initial_configuration_ready(notifications, acquisition_deadline);
            if (stop_signal || expired()) { reason = "stopped-during-acquisition"; result = 0; break; }
            if (!configuration_ready) { reason = "initial-configuration-not-ready-needs-replug"; break; }
            if (!ownership_valid(notifications, parent, ids)) { reason = "acquisition-ownership-lost-needs-replug"; break; }
            if (!state.acquired(held_mask, 0, true)) { reason = "acquisition-state-invalid"; break; }
            NSError *error = nil;
            reader = [InputReader new];
            reader.state = &state;
            reader.inputService = input_service.get();
            reader.pipe = [held[0] copyPipeWithAddress:0x81 error:&error];
            if (!reader.pipe) { reason = "input-pipe-unavailable"; break; }
            reader.buffer = [NSMutableData dataWithLength:8];
            reader.active = YES;
            if (![reader arm]) { reason = "input-read-unavailable"; break; }
            mc203se::log("STATE acquired forwardingGate=awaiting-all-buttons-released usbControlsSent=0");
            input_service->receiver_state("acquired");
            while (!stop_signal && !expired()) {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
                if (notifications.sleeping) { reason = "system-sleep"; break; }
                if (reader.failed || !native_mouse_ready()) { reason = "input-or-backend-failed"; break; }
                if (input_service_failed) { reason = "input-service-failed"; break; }
                if (state.phase() == ReceiverState::Phase::forwarding) input_service->receiver_state("forwarding");
                if (!ownership_valid(notifications, parent, ids)) { reason = "receiver-removed-or-ownership-lost"; break; }
                if (ferror(stdout)) { reason = "output-log-failed"; break; }
            }
            if (stop_signal || expired()) { reason = stop_signal ? "signal" : "run-for-completed"; result = 0; }
        } while (NO);
    } @catch (NSException *exception) {
        (void)exception;
        reason = "usb-exception";
    } @finally {
        alarm(15);
        if (input_timer) { CFRunLoopTimerInvalidate(input_timer); CFRelease(input_timer); }
        if (input_service) input_service->stop();
        state.stop();
        if (reader) reader.active = NO;
        mc203se::log("STATE stopping reason=%s signal=%d cleanupBestEffort=1", reason, stop_signal);
        if (backend_started) native_mouse_close();
        @try { if (reader && ![reader drain]) result = 5; }
        @catch (NSException *exception) { (void)exception; result = 5; mc203se::log("INPUT_DRAIN_FAILED"); }
        BOOL held_any = NO;
        for (int i = 2; i >= 0; --i) {
            if (!held[i]) continue;
            held_any = YES;
            @try { [held[i] destroy]; }
            @catch (NSException *exception) { (void)exception; result = 5; mc203se::log("INTERFACE_CLOSE_FAILED"); }
            held[i] = nil;
        }
        if (held_any && notifications.matched && !notifications.removed) {
            Registry released;
            read_registry(notifications.matched, released);
            BOOL restored = released.valid && released.interfaces == 3 && released.hid == 7;
            mc203se::log("STATE %s nativeClicks=unverified automaticReset=0",
                restored ? "native-hid-bindings-observed" : "needs-replug");
        }
        if (notifications.sleeping) IOAllowPowerChange(notifications.power, notifications.sleep_token);
        if (added) IOObjectRelease(added);
        if (removed) IOObjectRelease(removed);
        if (source) CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        if (port) IONotificationPortDestroy(port);
        if (power_notifier) IODeregisterForSystemPower(&power_notifier);
        if (power_source) CFRunLoopRemoveSource(CFRunLoopGetCurrent(), power_source, kCFRunLoopDefaultMode);
        if (notifications.power) IOServiceClose(notifications.power);
        if (power_port) IONotificationPortDestroy(power_port);
        if (notifications.matched) IOObjectRelease(notifications.matched);
        alarm(0);
    }
    mc203se::log("END status=%d", result);
    return result;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        if (argc == 1 || (argc == 2 && strcmp(argv[1], "--check") == 0)) return check();
        if (argc == 2 && strcmp(argv[1], "--help") == 0) {
            puts("Usage: mc203se-receiver --check | --run [--run-for SECONDS]\n"
                "--check reads the USB registry only. --run requires root and fresh receiver insertion.\n"
                "A capture ends on unplug, sleep or fault with status 5; signal/duration stop returns 0.");
            return 0;
        }
        double duration = 0;
        if (argc != 2 && argc != 4) return 2;
        if (strcmp(argv[1], "--run") != 0) return 2;
        if (argc == 4) {
            if (strcmp(argv[2], "--run-for") != 0) return 2;
            char *end = NULL;
            errno = 0;
            duration = strtod(argv[3], &end);
            if (errno || !end || *end || !std::isfinite(duration) || duration < 1 || duration > 86400) return 2;
        }
        return run(duration);
    }
}
