// SPDX-License-Identifier: MIT
// Bounded experiment, not an input driver. No reports or device strings are saved.
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
#include "../src/receiver_state.hpp"
#include <chrono>
#include <cerrno>
#include <cstring>
#include <poll.h>
#include <signal.h>
#include <unistd.h>

using Clock = std::chrono::steady_clock;
static volatile sig_atomic_t interrupted;
static void stop_signal(int number) { interrupted = number; }

static NSNumber *number(io_service_t service, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, key, NULL, 0));
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

// The unique VID/PID match and retained registry ID identify this experiment's device.
// Intentionally do not retrieve serial numbers, product strings, or registry paths.
static io_service_t find_receiver(unsigned *count) {
    *count = 0;
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    if (!match) return IO_OBJECT_NULL;
    CFDictionarySetValue(match, CFSTR("idVendor"), (__bridge CFNumberRef)@0xa8a5);
    CFDictionarySetValue(match, CFSTR("idProduct"), (__bridge CFNumberRef)@0x2255);
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) != KERN_SUCCESS)
        return IO_OBJECT_NULL;
    io_service_t selected = IO_OBJECT_NULL, next;
    while ((next = IOIteratorNext(iterator))) {
        ++*count;
        if (*count == 1) selected = next;
        else IOObjectRelease(next);
    }
    BOOL valid = IOIteratorIsValid(iterator);
    IOObjectRelease(iterator);
    if (!valid || *count != 1) {
        if (selected) IOObjectRelease(selected);
        return IO_OBJECT_NULL;
    }
    return selected;
}

static BOOL same_device(io_service_t original, uint64_t expected) {
    unsigned count = 0;
    io_service_t current = find_receiver(&count);
    uint64_t current_id = 0, original_id = 0;
    BOOL same = current &&
        IORegistryEntryGetRegistryEntryID(current, &current_id) == KERN_SUCCESS &&
        IORegistryEntryGetRegistryEntryID(original, &original_id) == KERN_SUCCESS &&
        current_id == expected && original_id == expected;
    if (current) IOObjectRelease(current);
    return same;
}

static BOOL registry_state(io_service_t device, io_service_t services[3],
                           uint64_t ids[3], unsigned *hid_mask) {
    for (unsigned i = 0; i < 3; ++i) { services[i] = IO_OBJECT_NULL; ids[i] = 0; }
    *hid_mask = 0;
    unsigned seen = 0;
    io_iterator_t children = IO_OBJECT_NULL;
    if (IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) != KERN_SUCCESS)
        return NO;
    BOOL valid = YES;
    io_service_t child;
    while ((child = IOIteratorNext(children))) {
        if (!IOObjectConformsTo(child, "IOUSBHostInterface")) {
            IOObjectRelease(child);
            continue;
        }
        NSNumber *value = number(child, CFSTR("bInterfaceNumber"));
        NSInteger index = value ? value.integerValue : -1;
        if (index < 0 || index > 2 || (seen & (1u << index))) {
            valid = NO;
            IOObjectRelease(child);
            continue;
        }
        seen |= 1u << index;
        services[index] = child;
        valid &= IORegistryEntryGetRegistryEntryID(child, &ids[index]) == KERN_SUCCESS;
        io_iterator_t drivers = IO_OBJECT_NULL;
        if (IORegistryEntryGetChildIterator(child, kIOServicePlane, &drivers) != KERN_SUCCESS) {
            valid = NO;
            continue;
        }
        io_service_t driver;
        while ((driver = IOIteratorNext(drivers))) {
            if (IOObjectConformsTo(driver, "AppleUserHIDDevice") ||
                IOObjectConformsTo(driver, "IOHIDDevice")) *hid_mask |= 1u << index;
            IOObjectRelease(driver);
        }
        valid &= IOIteratorIsValid(drivers);
        IOObjectRelease(drivers);
    }
    valid &= IOIteratorIsValid(children);
    IOObjectRelease(children);
    return valid && seen == 7;
}

static void release_services(io_service_t services[3]) {
    for (unsigned i = 0; i < 3; ++i) if (services[i]) IOObjectRelease(services[i]);
}

// Validate cached descriptors only. No GET_DESCRIPTOR or configuration writes.
static NSData *cached_configuration(IOUSBDeviceInterface650 **device) {
    UInt8 count = 0;
    IOUSBConfigurationDescriptorPtr descriptor = NULL;
    if ((*device)->GetNumberOfConfigurations(device, &count) != kIOReturnSuccess || count != 1 ||
        (*device)->GetConfigurationDescriptorPtr(device, 0, &descriptor) != kIOReturnSuccess ||
        !descriptor || descriptor->bLength != 9 || descriptor->bDescriptorType != 2 ||
        descriptor->bConfigurationValue != 1 || descriptor->bNumInterfaces != 3) return nil;
    unsigned length = CFSwapInt16LittleToHost(descriptor->wTotalLength);
    if (length < 9 || length > 4096) return nil;
    const uint8_t *bytes = (const uint8_t *)descriptor;
    unsigned seen = 0, hid_seen = 0;
    mc203se::ReceiverEndpoints endpoints[3] = {
        mc203se::ReceiverEndpoints(0), mc203se::ReceiverEndpoints(1), mc203se::ReceiverEndpoints(2)};
    int current = -1;
    const unsigned protocols[3] = {2, 0, 1};
    const unsigned report_lengths[3] = {67, 27, 187};
    for (unsigned offset = 9; offset < length;) {
        if (offset + 2 > length || bytes[offset] < 2 || offset + bytes[offset] > length) return nil;
        const uint8_t *item = bytes + offset;
        if (item[1] == 4) {
            if (item[0] != 9 || item[2] > 2 || item[3] != 0 || item[4] != 2 || item[5] != 3 ||
                item[6] != 1 || item[7] != protocols[item[2]] || (seen & (1u << item[2]))) return nil;
            current = item[2];
            seen |= 1u << current;
        } else if (item[1] == 0x21) {
            if (current < 0 || item[0] != 9 || item[5] != 1 || item[6] != 0x22 ||
                (item[7] | (unsigned(item[8]) << 8)) != report_lengths[current] ||
                (hid_seen & (1u << current))) return nil;
            hid_seen |= 1u << current;
        } else if (item[1] == 5) {
            if (current < 0 || item[0] != 7 || !endpoints[current].add(
                item[2], item[3], item[4] | (unsigned(item[5]) << 8), item[6])) return nil;
        }
        offset += item[0];
    }
    if (seen != 7 || hid_seen != 7 || !endpoints[0].complete() ||
        !endpoints[1].complete() || !endpoints[2].complete()) return nil;
    return [NSData dataWithBytes:bytes length:length];
}

struct Counts {
    unsigned reports = 0, motion = 0, wheel = 0;
    unsigned presses[3] = {}, releases[3] = {};
    unsigned buttons = 0;
    BOOL have_previous = NO;
};

@interface Reader : NSObject {
@public Counts counts;
}
@property IOUSBHostPipe *pipe;
@property NSMutableData *buffer;
@property BOOL active;
@property BOOL failed;
@property unsigned enqueued;
@property unsigned completed;
- (BOOL)arm;
- (BOOL)stop;
@end

@implementation Reader
- (BOOL)arm {
    if (!self.active || self.failed || interrupted) return NO;
    __weak Reader *weak = self;
    NSError *error = nil;
    BOOL queued = [self.pipe enqueueIORequestWithData:self.buffer completionTimeout:0 error:&error
        completionHandler:^(IOReturn status, NSUInteger length) {
            Reader *reader = weak;
            if (!reader) return;
            ++reader.completed;
            if (!reader.active) {
                if (status != kIOReturnSuccess && status != kIOReturnAborted) reader.failed = YES;
                return;
            }
            if (status != kIOReturnSuccess || length != 8) {
                printf("READ_FAILED status=%08x length=%lu\n", status, (unsigned long)length);
                reader.failed = YES;
                return;
            }
            const uint8_t *bytes = (const uint8_t *)reader.buffer.bytes;
            Counts &observed = reader->counts;
            ++observed.reports;
            if (bytes[2] || bytes[3] || bytes[4] || bytes[5]) ++observed.motion;
            if (bytes[6] || bytes[7]) ++observed.wheel;
            unsigned buttons = bytes[0] | ((unsigned)bytes[1] << 8);
            if (observed.have_previous) {
                for (unsigned i = 0; i < 3; ++i) {
                    if ((buttons & (1u << i)) && !(observed.buttons & (1u << i))) ++observed.presses[i];
                    if (!(buttons & (1u << i)) && (observed.buttons & (1u << i))) ++observed.releases[i];
                }
            }
            observed.buttons = buttons;
            observed.have_previous = YES;
            [reader arm];
        }];
    if (queued) ++self.enqueued;
    else { self.failed = YES; puts("READ_ENQUEUE_FAILED"); }
    return queued;
}
- (BOOL)stop {
    self.active = NO;
    if (!self.pipe) return YES;
    NSError *error = nil;
    BOOL aborted = [self.pipe abortWithError:&error];
    auto deadline = Clock::now() + std::chrono::seconds(2);
    while (self.completed < self.enqueued && Clock::now() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    BOOL drained = self.completed == self.enqueued;
    printf("DRAIN aborted=%d drained=%d enqueued=%u completed=%u\n",
        aborted, drained, self.enqueued, self.completed);
    return aborted && drained && !self.failed;
}
@end

static void summary(const char *phase, Reader *reader) {
    const Counts &c = reader->counts;
    printf("SUMMARY phase=%s reports=%u motion=%u wheel=%u presses=%u,%u,%u releases=%u,%u,%u "
        "buttonsReleased=%d rawReportsSaved=0 nativeClicks=UNTESTED\n", phase, c.reports,
        c.motion, c.wheel, c.presses[0], c.presses[1], c.presses[2],
        c.releases[0], c.releases[1], c.releases[2], c.have_previous && c.buttons == 0);
}

static BOOL held_state(io_service_t service, uint64_t parent, const uint64_t expected[3]) {
    if (!same_device(service, parent) || ![number(service, CFSTR("kUSBCurrentConfiguration")) isEqual:@1])
        return NO;
    io_service_t children[3];
    uint64_t ids[3];
    unsigned hid = 0;
    BOOL valid = registry_state(service, children, ids, &hid) && hid == 0;
    for (unsigned i = 0; i < 3; ++i) valid &= ids[i] == expected[i] && ids[i] != 0;
    release_services(children);
    return valid;
}

static BOOL open_interfaces(io_service_t service, uint64_t parent, NSData *expected,
                            IOUSBHostInterface *__strong held[3], uint64_t ids[3]) {
    if (!same_device(service, parent)) return NO;
    io_service_t children[3];
    unsigned hid = 0;
    BOOL valid = registry_state(service, children, ids, &hid) && hid == 0;
    for (unsigned i = 0; valid && i < 3; ++i) {
        NSError *error = nil;
        held[i] = [[IOUSBHostInterface alloc] initWithIOService:children[i] options:0
            queue:dispatch_get_main_queue() error:&error interestHandler:nil];
        if (!held[i]) { puts("INTERFACE_OPEN_FAILED"); valid = NO; break; }
        const IOUSBConfigurationDescriptor *configuration = held[i].configurationDescriptor;
        const IOUSBInterfaceDescriptor *interface = held[i].interfaceDescriptor;
        valid = configuration && interface && interface->bInterfaceNumber == i &&
            interface->bAlternateSetting == 0 &&
            CFSwapInt16LittleToHost(configuration->wTotalLength) == expected.length &&
            memcmp(configuration, expected.bytes, expected.length) == 0;
    }
    release_services(children);
    return valid && held_state(service, parent, ids);
}

static void close_interfaces(IOUSBHostInterface *__strong held[3]) {
    for (int i = 2; i >= 0; --i) { [held[i] destroy]; held[i] = nil; }
}

static BOOL observe_restoration() {
    auto deadline = Clock::now() + std::chrono::seconds(5);
    do {
        unsigned matches = 0;
        io_service_t current = find_receiver(&matches);
        if (current) {
            io_service_t children[3];
            uint64_t ids[3];
            unsigned hid = 0;
            BOOL ready = registry_state(current, children, ids, &hid) && hid == 7 &&
                [number(current, CFSTR("kUSBCurrentConfiguration")) isEqual:@1];
            release_services(children);
            IOObjectRelease(current);
            if (ready) return YES;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    } while (Clock::now() < deadline);
    return NO;
}

// A byte-at-a-time nonblocking gate avoids waiting indefinitely for a newline.
enum Command { None, Stop, Reset, Done, Invalid };
static Command command() {
    static char line[16];
    static unsigned length;
    for (;;) {
        struct pollfd input = {STDIN_FILENO, POLLIN, 0};
        int ready = poll(&input, 1, 0);
        if (ready == 0 || (ready < 0 && errno == EINTR)) return None;
        if (ready < 0 || (input.revents & (POLLERR | POLLNVAL))) return Invalid;
        char byte;
        ssize_t count = read(STDIN_FILENO, &byte, 1);
        if (count <= 0) return Stop;
        if (byte == '\n') {
            if (length && line[length - 1] == '\r') --length;
            line[length] = 0;
            length = 0;
            if (strcmp(line, "stop") == 0) return Stop;
            if (strcmp(line, "reset") == 0) return Reset;
            if (strcmp(line, "done") == 0) return Done;
            return Invalid;
        }
        if (byte == 0 || length == sizeof(line) - 1) return Invalid;
        line[length++] = byte;
    }
}

static Reader *start_reader(IOUSBHostInterface *interface) {
    Reader *reader = [Reader new];
    NSError *error = nil;
    reader.pipe = [interface copyPipeWithAddress:0x81 error:&error];
    if (!reader.pipe) return nil;
    reader.buffer = [NSMutableData dataWithLength:8];
    reader.active = YES;
    if (![reader arm]) return nil;
    return reader;
}

// Returns only a command; it does not infer that the person actually pressed buttons.
static Command observe(const char *phase, Reader *reader, io_service_t service,
                        uint64_t parent, const uint64_t ids[3]) {
    printf("READY phase=%s limitSeconds=120 commands=%s\n", phase,
        strcmp(phase, "before") == 0 ? "reset,stop" : "done,stop");
    auto deadline = Clock::now() + std::chrono::seconds(120);
    while (!interrupted && Clock::now() < deadline) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
        if (reader.failed || ferror(stdout) || !held_state(service, parent, ids)) return Invalid;
        Command action = command();
        if (action != None) return action;
    }
    puts("PHASE_ENDED reason=signal-or-deadline");
    return Stop;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        BOOL inspect = argc == 1 || (argc == 2 && strcmp(argv[1], "--inspect") == 0);
        BOOL run = argc == 2 && strcmp(argv[1], "--capture-reset") == 0;
        if (!inspect && !run) {
            fprintf(stderr, "Usage: %s [--inspect | --capture-reset]\n", argv[0]);
            return 2;
        }
        if (run && geteuid() != 0) { puts("ROOT_REQUIRED noUSBAction=1"); return 3; }
        unsigned matches = 0;
        io_service_t service = find_receiver(&matches);
        printf("MATCH vid=A8A5 pid=2255 count=%u registryOnly=%d\n", matches, inspect);
        if (!service) return 4;
        uint64_t parent = 0, ids[3];
        io_service_t children[3];
        unsigned hid = 0;
        BOOL valid = IORegistryEntryGetRegistryEntryID(service, &parent) == KERN_SUCCESS && parent;
        BOOL topology = registry_state(service, children, ids, &hid);
        release_services(children);
        printf("REGISTRY parent=%llu topologyValid=%d hidMask=%u configurationOne=%d\n",
            (unsigned long long)parent, topology, hid,
            [number(service, CFSTR("kUSBCurrentConfiguration")) isEqual:@1]);
        if (inspect || !valid || !topology) { IOObjectRelease(service); return inspect ? 0 : 4; }
        if (hid != 7 || ![number(service, CFSTR("kUSBCurrentConfiguration")) isEqual:@1] ||
            ![number(service, CFSTR("bcdDevice")) isEqual:@0x0100]) {
            puts("LATE_CAPTURE_REQUIRES_THREE_NATIVE_HID_BINDINGS_AND_CONFIGURATION_ONE");
            IOObjectRelease(service);
            return 4;
        }

        signal(SIGINT, stop_signal);
        signal(SIGTERM, stop_signal);
        signal(SIGPIPE, stop_signal);
        // SIGALRM retains its default action: even a stuck IOKit call cannot hold forever.
        alarm(300);
        IOUSBDeviceInterface650 **device = NULL;
        IOUSBHostInterface *held[3] = {nil, nil, nil};
        Reader *reader = nil;
        BOOL captured = NO, opened = NO;
        int result = 5;
        @try {
            do {
                IOCFPlugInInterface **plugin = NULL;
                SInt32 score = 0;
                IOReturn status = IOCreatePlugInInterfaceForService(service,
                    kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
                if (status != kIOReturnSuccess || !plugin) { puts("LEGACY_PLUGIN_UNAVAILABLE"); break; }
                HRESULT query = (*plugin)->QueryInterface(plugin,
                    CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (LPVOID *)&device);
                IODestroyPlugInInterface(plugin);
                if (query || !device) { puts("LEGACY_650_UNAVAILABLE noFallback=1"); break; }
                NSData *configuration = cached_configuration(device);
                if (!configuration || !same_device(service, parent)) {
                    puts("CACHED_DESCRIPTOR_VALIDATION_FAILED noCapture=1"); break;
                }
                printf("DESCRIPTORS cachedValidated=1 configurationBytes=%lu\n",
                    (unsigned long)configuration.length);
                if (interrupted) break;
                status = (*device)->USBDeviceReEnumerate(device, kUSBReEnumerateCaptureDeviceMask);
                printf("CAPTURE status=%08x resetEffect=UNVERIFIED\n", status);
                if (status != kIOReturnSuccess) break;
                captured = YES;
                // Capture invalidates exclusive-open state. This is a fresh open, not a reset fallback.
                status = (*device)->USBDeviceOpen(device);
                printf("CAPTURE_OPEN status=%08x\n", status);
                if (status != kIOReturnSuccess) break;
                opened = YES;
                if (!same_device(service, parent) ||
                    ![cached_configuration(device) isEqualToData:configuration] ||
                    !open_interfaces(service, parent, configuration, held, ids)) {
                    puts("CAPTURE_STATE_INVALID"); break;
                }
                reader = start_reader(held[0]);
                if (!reader) { puts("BEFORE_READ_UNAVAILABLE"); break; }
                Command action = observe("before", reader, service, parent, ids);
                BOOL drained = [reader stop];
                summary("before", reader);
                if (action == Stop) { result = drained ? 0 : 5; break; }
                if (action != Reset || !drained || !reader->counts.have_previous ||
                    (!reader->counts.motion && !reader->counts.wheel) || reader->counts.buttons != 0) {
                    puts("RESET_GATE_REJECTED require=reset-command,live-input,buttons-released,drained"); break;
                }
                reader = nil;
                // No interface object or pipe is borrowed across ResetDevice.
                close_interfaces(held);
                if (interrupted || !same_device(service, parent)) break;
                status = (*device)->ResetDevice(device);
                printf("RESET_DEVICE status=%08x attempts=1 physicalReset=UNVERIFIED\n", status);
                if (status != kIOReturnSuccess) break;
                if (!same_device(service, parent) ||
                    ![cached_configuration(device) isEqualToData:configuration] ||
                    !open_interfaces(service, parent, configuration, held, ids)) {
                    puts("AFTER_STATE_INVALID noConfigurationWrite=1 noRecapture=1"); break;
                }
                printf("AFTER_IDENTITY parentUnchanged=1 descriptorsUnchanged=1 interfacesReopened=3\n");
                reader = start_reader(held[0]);
                if (!reader) { puts("AFTER_READ_UNAVAILABLE"); break; }
                action = observe("after", reader, service, parent, ids);
                drained = [reader stop];
                summary("after", reader);
                if ((action == Done || action == Stop) && drained) result = 0;
            } while (NO);
        } @catch (NSException *exception) {
            (void)exception;
            puts("EXPERIMENT_EXCEPTION detailsSuppressed=1");
        } @finally {
            alarm(15);
            if (reader && reader.active && ![reader stop]) result = 5;
            close_interfaces(held);
            if (opened) {
                IOReturn status = (*device)->USBDeviceClose(device);
                printf("DEVICE_CLOSE status=%08x\n", status);
                if (status != kIOReturnSuccess) result = 5;
            }
            if (captured) {
                // Deliberate cleanup action, distinct from the one experimental ResetDevice.
                IOReturn status = (*device)->USBDeviceReEnumerate(device, kUSBReEnumerateReleaseDeviceMask);
                printf("CAPTURE_RELEASE status=%08x driversRematchRequested=1 restoration=UNVERIFIED\n", status);
                if (status != kIOReturnSuccess) result = 5;
            }
            if (device) (*device)->Release(device);
            IOObjectRelease(service);
            if (captured) {
                BOOL restored = observe_restoration();
                printf("RESTORATION threeNativeHIDBindings=%d clicks=UNVERIFIED "
                    "physicalReplugNeededIfFalse=1\n", restored);
                if (!restored) result = 5;
            }
            alarm(0);
        }
        printf("END result=%d resetOrCaptureSuccessDoesNotProveButtonRecovery=1 "
            "nativeClickValidation=NOT_PERFORMED\n", result);
        return result;
    }
}
