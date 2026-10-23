// SPDX-License-Identifier: MIT
// Native run-loop publication timing with an intercepted registry property.
// Never invoke receiver run(), open USB, construct a backend or inject input.
// A fake pipe exercises the production completion/abort path.
#define main receiver_program_main
#include "../src/receiver.mm"
#undef main
#include <cassert>

@interface FakePipe : NSObject
@property(copy) IOUSBHostCompletionHandler completion;
@property unsigned submissions;
- (BOOL)enqueueIORequestWithData:(NSMutableData *)data completionTimeout:(NSTimeInterval)timeout
    error:(NSError **)error completionHandler:(IOUSBHostCompletionHandler)completion;
- (BOOL)abortWithError:(NSError **)error;
- (void)complete:(IOReturn)status length:(NSUInteger)length;
@end
@implementation FakePipe
- (BOOL)enqueueIORequestWithData:(NSMutableData *)data completionTimeout:(NSTimeInterval)timeout
    error:(NSError **)error completionHandler:(IOUSBHostCompletionHandler)completion {
    (void)error;
    assert(data.length == 8 && timeout == 0 && !self.completion);
    ++self.submissions;
    self.completion = completion;
    return YES;
}
- (BOOL)abortWithError:(NSError **)error {
    (void)error;
    if (self.completion) [self complete:kIOReturnAborted length:0];
    return YES;
}
- (void)complete:(IOReturn)status length:(NSUInteger)length {
    auto completion = self.completion;
    assert(completion);
    self.completion = nil;
    completion(status, length);
}
@end

namespace {
constexpr io_service_t test_receiver = 123;
int configuration = -1;
unsigned property_reads = 0;
unsigned backend_closes = 0, backend_reads = 0;

Notifications receiver() {
    stop_signal = 0;
    property_reads = 0;
    Notifications result;
    result.matched = test_receiver;
    return result;
}
CFRunLoopTimerRef after(double seconds, void (^action)()) {
    auto timer = CFRunLoopTimerCreateWithHandler(nullptr, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0,
        ^(CFRunLoopTimerRef) { action(); });
    assert(timer);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopDefaultMode);
    return timer;
}
void remove_timer(CFRunLoopTimerRef timer) {
    CFRunLoopTimerInvalidate(timer);
    CFRelease(timer);
}
void delayed_publication(int initial) {
    auto notifications = receiver();
    configuration = initial;
    auto timer = after(0.005, ^{ configuration = 1; });
    assert(initial_configuration_ready(notifications, Clock::now() + std::chrono::milliseconds(100)));
    assert(configuration == 1 && property_reads >= 2);
    remove_timer(timer);
}
} // namespace

extern "C" CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t entry, CFStringRef key,
                                                    CFAllocatorRef, IOOptionBits) {
    assert(entry == test_receiver && CFEqual(key, CFSTR("kUSBCurrentConfiguration")));
    ++property_reads;
    return configuration < 0 ? nullptr : CFBridgingRetain(@(configuration));
}
extern "C" int native_mouse_open(double) { assert(false); return 0; }
extern "C" int native_mouse_ready() { ++backend_reads; return 1; }
extern "C" int native_mouse_report(const uint8_t *, size_t) { assert(false); return 0; }
extern "C" void native_mouse_close() { ++backend_closes; }

int main() {
    @autoreleasepool {
        assert(getuid() != 0);
        // An I/O error stops the reader immediately without blocking its dispatch
        // queue on backend shutdown. The owner performs shutdown after run-loop return.
        {
            ReceiverState state;
            assert(state.begin(true) && state.acquired(7, 0, true));
            auto pipe = [FakePipe new];
            auto reader = [InputReader new];
            reader.state = &state;
            reader.pipe = (IOUSBHostPipe *)(id)pipe;
            reader.buffer = [NSMutableData dataWithLength:8];
            reader.active = YES;
            assert([reader arm]);
            [pipe complete:kIOReturnNotResponding length:0];
            assert(reader.failed && !reader.active && state.phase() == ReceiverState::Phase::stopped);
            assert(backend_closes == 0 && backend_reads == 0);
            assert(reader.completed == 1 && reader.enqueued == 1 && pipe.submissions == 1);
            assert(![reader arm] && [reader drain] && backend_closes == 0);
        }
        // Cleanup may abort an outstanding read. It must not rearm or deliver input.
        {
            ReceiverState state;
            assert(state.begin(true) && state.acquired(7, 0, true));
            auto pipe = [FakePipe new];
            auto reader = [InputReader new];
            reader.state = &state;
            reader.pipe = (IOUSBHostPipe *)(id)pipe;
            reader.buffer = [NSMutableData dataWithLength:8];
            reader.active = YES;
            assert([reader arm]);
            state.stop();
            assert([reader drain]);
            assert(!reader.active && !reader.failed && pipe.submissions == 1);
            assert(reader.completed == reader.enqueued && backend_closes == 0 && backend_reads == 0);
        }
        delayed_publication(-1);
        delayed_publication(0);

        for (int value : {-1, 0}) {
            auto notifications = receiver();
            configuration = value;
            const auto started = Clock::now();
            const auto deadline = started + std::chrono::milliseconds(15);
            assert(!initial_configuration_ready(notifications, deadline));
            assert(Clock::now() >= deadline && property_reads >= 2);
            assert(Clock::now() - started < std::chrono::seconds(1));
        }
        for (int value : {1, 2}) {
            auto notifications = receiver();
            configuration = value;
            assert(bool(initial_configuration_ready(notifications, Clock::now() + std::chrono::seconds(1))) == (value == 1));
            assert(property_reads == 1);
        }
        {
            auto notifications = receiver();
            configuration = -1;
            assert(!initial_configuration_ready(notifications, Clock::now()));
            assert(property_reads == 1);
        }
        {
            auto notifications = receiver();
            configuration = -1;
            auto timer = after(0.05, ^{ configuration = 1; });
            assert(!initial_configuration_ready(notifications, Clock::now() + std::chrono::milliseconds(10)));
            assert(configuration == -1); // A fresh 100 ms budget would incorrectly accept the timer.
            remove_timer(timer);
        }
        {
            auto notifications = receiver();
            configuration = -1;
            auto timer = after(0.005, ^{ stop_signal = SIGTERM; });
            assert(!initial_configuration_ready(notifications, Clock::now() + std::chrono::seconds(1)));
            assert(stop_signal == SIGTERM);
            remove_timer(timer);
        }
        for (auto flag : {&Notifications::invalid, &Notifications::removed, &Notifications::sleeping}) {
            auto notifications = receiver();
            auto *state = &notifications;
            configuration = -1;
            auto timer = after(0.005, ^{ state->*flag = true; configuration = 1; });
            assert(!initial_configuration_ready(notifications, Clock::now() + std::chrono::seconds(1)));
            assert(notifications.*flag && configuration == 1);
            remove_timer(timer);
        }
    }
    puts("receiver startup tests passed (fake registry/pipe; bounded publication and callback cleanup; no USB or input)");
}
