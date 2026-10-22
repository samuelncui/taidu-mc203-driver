// SPDX-License-Identifier: MIT
// Opt-in real macOS effects. Never linked into the installed helper or check.
#import <AppKit/AppKit.h>
#include "../src/input_config.hpp"
#include "../src/mac_effects.hpp"
#include <cerrno>
#include <cmath>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <poll.h>
#include <stdexcept>
#include <unistd.h>

using namespace mc203se::input;
namespace {
volatile sig_atomic_t stopped = 0;
void stop(int) { stopped = 1; }
void output(NSDictionary *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    std::fwrite(data.bytes, 1, data.length, stdout);
    std::putchar('\n'); std::fflush(stdout);
}
void context(NSMutableDictionary *value) {
    value[@"accessibility_allowed"] = @(accessibility_allowed());
    if (CGEventRef cursor = CGEventCreate(nullptr)) {
        const CGPoint point = CGEventGetLocation(cursor);
        value[@"pointer"] = @[@(point.x), @(point.y)];
        CFRelease(cursor);
    }
    value[@"pointer_application"] = @(application_under_pointer().c_str());
    value[@"front_application"] = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"";
}
Effect request(NSDictionary *value) {
    for (NSString *key in value)
        if (![@[@"id", @"action", @"button", @"phase", @"x", @"y", @"application"] containsObject:key])
            throw std::runtime_error("Unknown request field");
    NSString *button = value[@"button"];
    if (![@[@"middle", @"rear_side", @"front_side"] containsObject:button ?: NSNull.null])
        throw std::runtime_error("button must be middle, rear_side or front_side");
    id action = value[@"action"];
    if (![action isKindOfClass:NSString.class] && ![action isKindOfClass:NSDictionary.class])
        throw std::runtime_error("action must be a name or action object");
    NSString *name = [action isKindOfClass:NSDictionary.class] ? action[@"type"] : action;
    const bool drag = [name isKindOfClass:NSString.class] && [name isEqualToString:@"mission_control_spaces"];
    NSDictionary *document = @{@"version": @1, @"bindings": @[@{@"button": button,
        @"trigger": drag ? @"drag" : @"click", @"action": action}]};
    NSData *data = [NSJSONSerialization dataWithJSONObject:document options:0 error:nil];
    const auto config = parse_config(std::string_view(static_cast<const char *>(data.bytes), data.length));
    NSString *phase = value[@"phase"] ?: @"once";
    const NSArray *phases = @[@"once", @"begin", @"change", @"end", @"cancel"];
    const NSUInteger index = [phases indexOfObject:phase];
    if (index == NSNotFound || (drag ? index == 0 : index != 0))
        throw std::runtime_error("Discrete actions require once; mission_control_spaces requires begin/change/end/cancel");
    double coordinates[2]{};
    for (unsigned i = 0; i < 2; ++i) {
        id number = value[i ? @"y" : @"x"];
        if (!number) continue;
        if (!drag || ![number isKindOfClass:NSNumber.class] || !std::isfinite([number doubleValue]))
            throw std::runtime_error("x/y require finite numbers and a continuous drag action");
        coordinates[i] = [number doubleValue];
    }
    constexpr Phase phase_values[] = {Phase::once, Phase::begin, Phase::change, Phase::end, Phase::cancel};
    return {config.bindings[0].action, phase_values[index], config.bindings[0].button, coordinates[0], coordinates[1]};
}
void line(const std::string &text, MacEffects &effects) {
    NSMutableDictionary *result = [@{@"type": @"result", @"dispatched": @NO} mutableCopy];
    @try {
        try {
            NSData *data = [NSData dataWithBytes:text.data() length:text.size()];
            id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![value isKindOfClass:NSDictionary.class]) throw std::runtime_error("Expected a JSON object");
            if (value[@"id"]) result[@"id"] = value[@"id"];
            const auto effect = request(value);
            context(result);
            NSString *application = value[@"application"];
            if (![application isKindOfClass:NSString.class] || !application.length)
                throw std::runtime_error("application must name the expected foreground bundle ID");
            if (![application isEqualToString:result[@"front_application"]])
                throw std::runtime_error("Foreground application changed; no action dispatched");
            const bool accepted = effects.execute(effect);
            result[@"dispatched"] = @(accepted);
            if (!accepted) result[@"error"] = @(effects.error().c_str());
        } catch (const std::exception &e) { result[@"error"] = @(e.what()); }
    } @catch (NSException *exception) {
        result[@"error"] = exception.reason ?: @"Invalid JSON request";
    }
    output(result);
}
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && std::strcmp(argv[1], "--check") == 0) {
            NSMutableDictionary *value = [NSMutableDictionary dictionary];
            context(value); output(value); return 0;
        }
        if (argc != 1) {
            std::fprintf(stderr, "Usage: live-action-probe [--check | --help]\n"
                "OPT IN: no arguments dispatch real macOS effects from NDJSON stdin.\n"
                "May move the desktop or change brightness/volume. Run as the user from a trusted terminal.\n"
                "No installation, root, or permission prompts. --check only prints access and pointer context.\n"
                "Request: {\"id\":1,\"action\":\"middle_click\",\"button\":\"middle\",\"application\":\"com.google.Chrome\"}\n"
                "Keyboard action: {\"type\":\"keyboard_shortcut\",\"key\":\"a\",\"modifiers\":[\"command\"]}\n"
                "Continuous mission_control_spaces: phase begin/change/end/cancel, x/y receiver raw counts.\n"
                "dispatched means execute accepted, not observed application success. EOF/SIGINT cancels.\n");
            return argc == 2 && std::strcmp(argv[1], "--help") == 0 ? 0 : 2;
        }
        std::signal(SIGINT, stop); std::signal(SIGTERM, stop);
        MacEffects effects(Config{});
        output(@{@"type": @"ready", @"accessibility_allowed": @(accessibility_allowed()),
                 @"meaning": @"dispatched means execute accepted, not observed success"});
        std::string pending;
        bool discard = false, failed = false, eof = false;
        while (!stopped && !eof && !failed) {
            @autoreleasepool {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, .001, false);
                if (!effects.tick(NSProcessInfo.processInfo.systemUptime)) {
                    output(@{@"type": @"runtime_error", @"error": @(effects.error().c_str())}); failed = true; break;
                }
                pollfd input{STDIN_FILENO, POLLIN, 0};
                const int ready = poll(&input, 1, 10);
                if (ready < 0) {
                    if (errno == EINTR) continue;
                    output(@{@"type": @"runtime_error", @"error": @(std::strerror(errno))}); failed = true; break;
                }
                if (!ready) continue;
                char bytes[4096];
                const ssize_t count = read(STDIN_FILENO, bytes, sizeof(bytes));
                if (count < 0) {
                    if (errno == EINTR) continue;
                    output(@{@"type": @"runtime_error", @"error": @(std::strerror(errno))}); failed = true; break;
                }
                if (!count) { eof = true; break; }
                for (ssize_t i = 0; i < count && !stopped; ++i) {
                    if (bytes[i] == '\n') {
                        if (!discard) line(pending, effects);
                        pending.clear(); discard = false;
                    } else if (!discard) {
                        if (pending.size() == config_max_bytes) {
                            output(@{@"type": @"result", @"dispatched": @NO, @"error": @"Input line exceeds 128 KiB"});
                            pending.clear(); discard = true;
                        } else pending.push_back(bytes[i]);
                    }
                }
            }
        }
        if (!pending.empty() && !discard) output(@{@"type": @"result", @"dispatched": @NO, @"error": @"Incomplete line at EOF or interruption"});
        effects.cancel();
        output(@{@"type": @"cleanup", @"cancel_requested": @YES, @"restoration_pending": @(!effects.idle()),
                 @"last_error": @(effects.error().c_str())});
        return failed || !effects.idle() || !effects.error().empty() ? 1 : 0;
    }
}
