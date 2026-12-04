// SPDX-License-Identifier: MIT
#import <AppKit/AppKit.h>
#include "config_revision.hpp"
#include "input_config.hpp"
#include "input_policy.hpp"
#include "input_wire.hpp"
#include "local_channel.hpp"
#include "mac_effects.hpp"
#include "pointer_input.hpp"
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <memory>
#include <optional>
#include <pthread/qos.h>
#include <signal.h>
#include <stdexcept>
#include <sys/stat.h>
#include <unistd.h>

using namespace mc203se;
using namespace mc203se::input;
namespace {
volatile sig_atomic_t stopping;
void stop(int number) { stopping = number; }
double now() { return NSProcessInfo.processInfo.systemUptime; }
std::string serialize(NSDictionary *value, bool pretty = false) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value
        options:pretty ? NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys : 0 error:nil];
    if (!data) throw std::runtime_error("Cannot encode status");
    return {static_cast<const char *>(data.bytes), data.length};
}
NSDictionary *dictionary(std::string_view json) {
    NSData *data = [NSData dataWithBytes:json.data() length:json.size()];
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
std::string directory() {
    return std::string(NSHomeDirectory().fileSystemRepresentation) + "/Library/Application Support/MC203SE";
}
void ensure_directory() {
    const std::string path = directory();
    struct stat state{};
    if (lstat(path.c_str(), &state) != 0) {
        if (errno != ENOENT || mkdir(path.c_str(), 0700)) throw std::runtime_error("Cannot create private configuration directory");
        if (lstat(path.c_str(), &state)) throw std::runtime_error("Cannot inspect private configuration directory");
    }
    if (!S_ISDIR(state.st_mode) || state.st_uid != getuid() || (state.st_mode & 0022))
        throw std::runtime_error("Configuration directory must be owned by this user and not writable by others");
}
std::string read_config(const std::string &path) {
    int fd = open(path.c_str(), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) throw std::runtime_error("Cannot read configuration file");
    struct stat state{};
    if (fstat(fd, &state) || !S_ISREG(state.st_mode) || state.st_size < 0 || state.st_size > off_t(config_max_bytes)) {
        close(fd); throw std::runtime_error("Configuration must be a regular file of at most 128 KiB");
    }
    std::string result;
    char buffer[4096];
    while (true) {
        const ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { close(fd); throw std::runtime_error("Cannot read configuration file"); }
        if (!count) break;
        result.append(buffer, size_t(count));
        if (result.size() > config_max_bytes) { close(fd); throw std::runtime_error("Configuration exceeds 128 KiB"); }
    }
    close(fd);
    return result;
}
void save_config(std::string_view source, const std::string &state_directory) {
    std::string path = state_directory + "/.config-XXXXXX";
    int fd = mkstemp(path.data());
    if (fd < 0) throw std::runtime_error("Cannot prepare saved configuration");
    size_t offset = 0;
    while (offset < source.size()) {
        ssize_t written = write(fd, source.data() + offset, source.size() - offset);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) { close(fd); unlink(path.c_str()); throw std::runtime_error("Cannot save configuration"); }
        offset += size_t(written);
    }
    bool durable = fsync(fd) == 0;
    close(fd);
    if (!durable || rename(path.c_str(), (state_directory + "/config.yaml").c_str())) {
        unlink(path.c_str()); throw std::runtime_error("Cannot commit saved configuration");
    }
}
std::string capability_problem(const Config &config, const MacEffects &effects, bool include_permission) {
    if (needs_event_output(config) && include_permission && !accessibility_allowed())
        return "Grant Accessibility permission to MC203SE before applying desktop actions or enhanced scrolling";
    if (!include_permission && !accessibility_allowed()) return {};
    const auto capabilities = effects.capabilities();
    for (const auto &binding : config.bindings) {
        const auto problem = effects.action_problem(binding.action);
        if (!problem.empty()) return problem;
        for (const auto &capability : capabilities) {
            if (capability.action == binding.action.type && !capability.available) return capability.reason;
        }
    }
    return {};
}
struct Pending {
    std::string source, revision;
    Config config;
    bool sent = false, preparing = false, prepared = false;
    double prepare_at = 0;
    explicit Pending(std::string text) : source(std::move(text)), revision(config_revision(source)), config(parse_config(source)) {}
};
struct Client { LocalChannel channel; double accepted; bool replied = false; };

class Session {
    const std::string state_directory_, receiver_path_;
    const uid_t receiver_uid_;
    double (*const clock_)();
    LocalListener listener_;
    void (*wake_)() = nullptr;
    LocalChannel receiver_;
    MacEffects effects_{default_config()};
    PointerInput pointer_{
        [this](const Effect &effect) { return effects_.execute(effect); },
        [this](CGEventRef event, double time) { return effects_.scroll_event(event, time); },
        [this](uint32_t modifiers) { return effects_.modifiers_changed(modifiers); }, clock_};
    Config active_ = default_config();
    std::string active_source_, active_revision_, error_;
    std::optional<Pending> pending_;
    NSDictionary *receiver_status_ = @{@"receiver": @"unavailable", @"enhancements": @"native-forwarding"};
    std::vector<Client> clients_;
    double reconnect_at_ = 0, context_at_ = 0;
    uint32_t last_ready_ = UINT32_MAX;
    bool pointer_configured_ = false;
    bool permission_ = false;
    double permission_at_ = 0;
    std::string checked_revision_, capability_error_;

    void disconnected() {
        pointer_.stop(); pointer_configured_ = false; effects_.cancel(); receiver_.close();
        active_revision_.clear();
        checked_revision_.clear();
        receiver_status_ = @{@"receiver": @"unavailable", @"enhancements": @"native-forwarding"};
        if (pending_) pending_->sent = pending_->preparing = pending_->prepared = false;
        else if (!active_source_.empty()) pending_.emplace(active_source_);
        last_ready_ = UINT32_MAX;
    }
    void effect_failure() {
        const bool removed = pointer_.device_removed();
        error_ = (removed || effects_.error().empty()) ? pointer_.error() : effects_.error();
        pointer_.stop(); pointer_configured_ = false; effects_.cancel();
        // A failed input interval is cancelled, never replayed. Readiness may
        // be rebuilt on the next poll through the normal source/permission gates.
        if (pending_) pending_->preparing = pending_->prepared = false;
        ContextWire context{0};
        receiver_.send(MessageType::context, bytes(context));
        last_ready_ = 0;
    }
    void handle(const Message &message) {
        switch (message.type) {
        case MessageType::target_report:
            // This socket is connected with peer UID 0 in production. The
            // user-facing CLI socket never forwards input frames here.
            if (active_revision_.empty() || (pending_ && pending_->preparing)) {
                disconnected(); break;
            }
            // Reports already in flight when this side cancelled input are
            // stale. Drop them; readiness 0 already made the receiver release.
            if (pointer_configured_) pointer_.target_report(message.payload);
            break;
        case MessageType::status: {
            NSDictionary *value = dictionary(message.payload);
            if (!value) { disconnected(); break; }
            receiver_status_ = value;
            break;
        }
        case MessageType::prepare:
            if (!pending_ || message.payload != pending_->revision) { disconnected(); break; }
            pending_->preparing = true;
            pending_->prepare_at = clock_();
            // Readiness withdrawal can make the receiver restart this handshake.
            pending_->prepared = false;
            break;
        case MessageType::activated:
            if (!pending_ || message.payload != pending_->revision || !pending_->prepared) {
                disconnected(); break;
            }
            active_ = pending_->config; active_source_ = pending_->source; active_revision_ = pending_->revision;
            pending_.reset(); error_.clear();
            try { save_config(active_source_, state_directory_); }
            catch (const std::exception &error) { error_ = error.what(); }
            break;
        case MessageType::rejected:
            error_ = message.payload.substr(message.payload.find('\n') + 1);
            pending_.reset(); break;
        default: disconnected(); break;
        }
    }
    NSDictionary *status_value() const {
        NSMutableDictionary *input = [NSMutableDictionary dictionary];
        constexpr const char *families[] = {"buttons", "movement", "dragged", "vertical_wheel", "horizontal_wheel"};
        constexpr const char *states[] = {"unobserved", "observed", "fault"};
        const auto observations = pointer_.observations();
        static_assert(std::size(families) == unsigned(PointerInput::Family::count));
        for (unsigned i = 0; i < observations.size(); ++i)
            input[@(families[i])] = @(states[unsigned(observations[i])]);
        return @{@"ok": @YES, @"agent_running": @YES, @"accessibility": @(accessibility_allowed()),
            @"receiver_connected": @(receiver_.connected()), @"receiver": receiver_status_,
            @"input_observations": input,
            @"input_diagnostic": @(pointer_.diagnostic().c_str()),
            @"active_revision": @(active_revision_.c_str()),
            @"pending_revision": @(pending_ ? pending_->revision.c_str() : ""), @"error": @(error_.c_str())};
    }
    NSDictionary *capabilities_value() const {
        NSMutableArray *rows = [NSMutableArray array];
        for (const auto &value : effects_.capabilities())
            [rows addObject:@{@"action": @(action_name(value.action)), @"available": @(value.available),
                @"reason": @(value.reason.c_str())}];
        return @{@"ok": @YES, @"accessibility": @(accessibility_allowed()),
            @"runtime_behavior_verified": @NO, @"actions": rows, @"dpi_remapping": @"unverified"};
    }
    NSDictionary *request_permissions() {
        // TCC checks the calling process. The launchd agent must request its
        // own permission; the CLI's responsible process can be a terminal.
        const bool trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{
            (__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES});
        permission_at_ = 0;
        return @{@"ok": @(trusted), @"accessibility": @(trusted),
            @"instruction": @"Enable MC203SE in System Settings > Privacy & Security > Accessibility"};
    }
    void clients(double time) {
        auto candidate = listener_.accept(getuid());
        if (candidate.connected() && clients_.size() < 4) clients_.push_back({std::move(candidate), time});
        for (auto &client : clients_) {
            std::vector<Message> messages;
            if (!client.channel.receive(messages)) continue;
            if (messages.empty() || client.replied) continue;
            NSDictionary *reply;
            try {
                if (messages.size() != 1) throw std::runtime_error("Expected one request");
                if (messages[0].type == MessageType::client_status && messages[0].payload.empty()) reply = status_value();
                else if (messages[0].type == MessageType::client_capabilities && messages[0].payload.empty()) reply = capabilities_value();
                else if (messages[0].type == MessageType::client_permissions && messages[0].payload.empty()) reply = request_permissions();
                else if (messages[0].type == MessageType::client_apply) {
                    if (pending_ && !active_source_.empty() && last_ready_ != 0)
                        throw std::runtime_error("A configuration is pending; wait for it to become active");
                    if (!receiver_.connected()) throw std::runtime_error("Receiver service is unavailable; configuration was not applied");
                    Pending next(messages[0].payload);
                    const auto problem = capability_problem(next.config, effects_, true);
                    if (!problem.empty()) throw std::runtime_error(problem);
                    // Initial waits and currently unavailable updates may be replaced.
                    // Validate first, then discard the receiver's old handshake
                    // through the existing disconnect path before sending a new one.
                    if (pending_) disconnected();
                    error_.clear();
                    pending_ = std::move(next);
                    checked_revision_.clear();
                    reply = @{@"ok": @YES, @"state": @"pending", @"revision": @(pending_->revision.c_str())};
                } else throw std::runtime_error("Unknown request");
            } catch (const std::exception &error) { reply = @{@"ok": @NO, @"error": @(error.what())}; }
            client.channel.send(MessageType::client_result, serialize(reply)); client.replied = true;
        }
        std::erase_if(clients_, [time](const Client &client) { return !client.channel.connected() || time - client.accepted > 3; });
    }
public:
    Session(std::string state_directory = directory(), std::string receiver_path = receiver_socket,
            uid_t receiver_uid = 0, double (*clock)() = now)
        : state_directory_(std::move(state_directory)), receiver_path_(std::move(receiver_path)),
          receiver_uid_(receiver_uid), clock_(clock), listener_(state_directory_ + "/agent.sock", 0600) {
        const std::string path = state_directory_ + "/config.yaml";
        struct stat state{};
        if (lstat(path.c_str(), &state) == 0) {
            try { pending_.emplace(read_config(path)); }
            catch (const std::exception &error) { error_ = error.what(); }
        } else if (errno == ENOENT) pending_.emplace("version: 1\n");
        else error_ = "Cannot inspect saved configuration";
    }
    ~Session() { pointer_.stop(); effects_.cancel(); receiver_.close(); }
    // The agent loop sleeps between polls; wake is called on the main queue
    // when the receiver has written.
    void wake_on_receiver(void (*wake)()) { wake_ = wake; receiver_.wake_when_readable(wake_); }
    // No recognition or effect is waiting for a tick.
    bool idle() const { return pointer_.idle() && effects_.idle(); }
    // Receiver reports authorize button edges already waiting in the tap, so
    // the agent loop also reads them between ticks.
    void receive() {
        if (!receiver_.connected()) return;
        std::vector<Message> messages;
        if (!receiver_.receive(messages)) disconnected();
        else for (const auto &message : messages) {
            if (!receiver_.connected()) break;
            handle(message);
        }
    }
    void poll() {
        const double time = clock_();
        if (time >= permission_at_) {
            permission_at_ = time + .5;
            bool permission = accessibility_allowed();
            if (permission != permission_ || !capability_error_.empty()) checked_revision_.clear();
            if (!permission && permission_ && pointer_configured_ && needs_event_output(active_)) {
                effect_failure();
                error_ = "Accessibility/event-posting permission is unavailable";
            }
            permission_ = permission;
        }
        if (!receiver_.connected() && time >= reconnect_at_) {
            reconnect_at_ = time + 1.0;
            receiver_ = LocalChannel::connect(receiver_path_, receiver_uid_);
            receiver_.wake_when_readable(wake_);
            last_ready_ = UINT32_MAX;
        }
        receive();
        // CG callbacks and action handlers take their own timestamps. Tick with
        // fresh time after input handling so recognition cannot run backwards.
        const bool input_failed = !pointer_.tick(clock_()) || !effects_.tick(clock_());
        if (input_failed) effect_failure();
        if (receiver_.connected()) {
            const Config &candidate = pending_ ? pending_->config : active_;
            const std::string &revision = pending_ ? pending_->revision : active_revision_;
            if (checked_revision_ != revision) {
                checked_revision_ = revision;
                capability_error_ = capability_problem(candidate, effects_, false);
            }
            // Keep readiness withdrawn for the whole failure poll. The root
            // must suppress old held markers before a fresh binding is used.
            const bool ready = !input_failed && (pending_ || !active_revision_.empty()) && capability_error_.empty() &&
                (!needs_event_output(candidate) || permission_) && pointer_.ready(candidate);
            if (!capability_error_.empty()) error_ = capability_error_;
            else if (!ready && !pointer_.error().empty()) error_ = pointer_.error();
            if (ready && !pending_ && !pointer_configured_ && pointer_.idle()) {
                pointer_.configure(active_); pointer_configured_ = true;
                error_.clear();
            }
            if (!ready && last_ready_ == 1) {
                // Context 0 can force marker releases in the receiver. Cancel
                // recognition first; those releases must not complete actions.
                pointer_.stop(); pointer_configured_ = false; effects_.cancel();
                if (pending_) pending_->preparing = pending_->prepared = false;
            }
            if (uint32_t(ready) != last_ready_ || time - context_at_ >= 0.5) {
                ContextWire context{uint32_t(ready)};
                receiver_.send(MessageType::context, bytes(context));
                last_ready_ = ready; context_at_ = time;
            }
            if (pending_ && !pending_->sent) pending_->sent = receiver_.send(MessageType::configure, pending_->source);
            if (pending_ && pending_->preparing && !pending_->prepared && ready && effects_.idle() && pointer_.idle()) {
                // The receiver is paused at physical idle. Install both local
                // configurations before acknowledging that it may emit markers.
                pointer_.configure(pending_->config); pointer_configured_ = true;
                effects_.configure(pending_->config);
                pending_->prepared = receiver_.send(MessageType::prepared, pending_->revision);
            } else if (pending_ && pending_->preparing && !pending_->prepared && time - pending_->prepare_at > 1) {
                // The receiver stopped emitting at physical idle, so local
                // state that is still busy is stale. Cancel it; readiness
                // withdrawal makes the receiver prepare again.
                effect_failure();
            }
            if (!receiver_.connected()) disconnected();
        }
        clients(time);
    }
};

NSDictionary *query(uint32_t type, std::string_view payload) {
    auto channel = LocalChannel::connect(directory() + "/agent.sock", getuid());
    if (!channel.connected() || !channel.send(type, payload))
        throw std::runtime_error("MC203SE session agent is not running; start the installed agent first");
    const double deadline = now() + 3;
    while (now() < deadline) {
        std::vector<Message> messages;
        if (!channel.receive(messages)) throw std::runtime_error("Session agent disconnected");
        for (const auto &message : messages) {
            if (message.type == MessageType::client_result) {
                NSDictionary *reply = dictionary(message.payload);
                if (!reply) throw std::runtime_error("Invalid session agent response");
                return reply;
            }
        }
        usleep(5000);
    }
    throw std::runtime_error("Session agent response timed out");
}
void print(NSDictionary *value, bool json) { puts(serialize(value, !json).c_str()); }
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        bool json_output = argc > 1 && !strcmp(argv[argc - 1], "--json");
        if (json_output) --argc;
        try {
            if (argc == 2 && !strcmp(argv[1], "--agent")) {
                if (!getuid() || getuid() != geteuid()) throw std::runtime_error("Run the session agent as the logged-in user");
                umask(0077); ensure_directory();
                signal(SIGINT, stop); signal(SIGTERM, stop);
                // The event tap answers on this thread; keep it above ordinary CPU work.
                pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
                Session session;
                session.wake_on_receiver(+[] { CFRunLoopStop(CFRunLoopGetMain()); });
                // Poll slowly while idle. Tap and HID callbacks run inside the
                // run loop; leave the slow wait as soon as one starts work.
                static bool idle;
                Session *const current = &session;
                const auto observer = CFRunLoopObserverCreateWithHandler(nullptr, kCFRunLoopBeforeWaiting, true, 0,
                    ^(CFRunLoopObserverRef, CFRunLoopActivity) { if (idle && !current->idle()) CFRunLoopStop(CFRunLoopGetCurrent()); });
                CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopDefaultMode);
                while (!stopping) {
                    @autoreleasepool { session.poll(); }
                    idle = session.idle();
                    const double until = now() + (idle ? .1 : 1.0 / 120);
                    // A stop here is a receiver message, or work starting while idle.
                    // During work only read the message: ticks keep their rate.
                    for (double left; !stopping && (left = until - now()) > 0;) {
                        if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, left, false) != kCFRunLoopRunStopped || idle) break;
                        @autoreleasepool { session.receive(); }
                    }
                }
                CFRunLoopRemoveObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopDefaultMode);
                CFRelease(observer);
                return 0;
            }
            if (argc == 4 && !strcmp(argv[1], "config") &&
                (!strcmp(argv[2], "validate") || !strcmp(argv[2], "apply"))) {
                const std::string source = read_config(argv[3]);
                const Config config = parse_config(source);
                if (!strcmp(argv[2], "validate")) {
                    print(@{@"ok": @YES, @"schema_version": @(config.version),
                        @"revision": @(config_revision(source).c_str()), @"bindings": @(config.bindings.size()),
                        @"runtime_checked": @NO}, json_output);
                    return 0;
                }
                NSDictionary *reply = query(MessageType::client_apply, source);
                print(reply, json_output);
                return [reply[@"ok"] boolValue] ? 0 : 2;
            }
            if (argc == 2 && !strcmp(argv[1], "status")) {
                print(query(MessageType::client_status, {}), json_output); return 0;
            }
            if (argc == 2 && !strcmp(argv[1], "capabilities")) {
                print(query(MessageType::client_capabilities, {}), json_output);
                return 0;
            }
            if (argc == 2 && !strcmp(argv[1], "permissions")) {
                NSDictionary *reply = query(MessageType::client_permissions, {});
                print(reply, json_output);
                return [reply[@"ok"] boolValue] ? 0 : 3;
            }
            puts("Usage: mc203se config validate FILE [--json]\n"
                 "       mc203se config apply FILE [--json]\n"
                 "       mc203se status [--json]\n"
                 "       mc203se capabilities [--json]\n"
                 "       mc203se permissions [--json]\n"
                 "       mc203se --agent");
            return argc == 1 || (argc == 2 && !strcmp(argv[1], "--help")) ? 0 : 2;
        } catch (const std::exception &error) {
            print(@{@"ok": @NO, @"error": @(error.what())}, json_output); return 2;
        }
    }
}
