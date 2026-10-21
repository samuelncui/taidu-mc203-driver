// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include "input_service.hpp"
#include "button_engine.hpp"
#include "config_revision.hpp"
#include "input_config.hpp"
#include "input_policy.hpp"
#include "input_wire.hpp"
#include "local_channel.hpp"
#include "log.hpp"
#include <optional>
#include <unistd.h>

namespace mc203se {
using namespace input;
namespace {
double now() { return NSProcessInfo.processInfo.systemUptime; }
uid_t console_uid() {
    uid_t uid = uid_t(-1); gid_t gid;
    CFStringRef user = SCDynamicStoreCopyConsoleUser(nullptr, &uid, &gid);
    if (user) CFRelease(user);
    return uid > 0 ? uid : uid_t(-1);
}
std::string json(NSDictionary *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return data ? std::string(static_cast<const char *>(data.bytes), data.length) : "{}";
}
Frame decode(const uint8_t *p) {
    auto s16 = [](const uint8_t *v) { const int n = v[0] | (int(v[1]) << 8); return n >= 32768 ? n - 65536 : n; };
    auto s8 = [](uint8_t v) { return v >= 128 ? int(v) - 256 : int(v); };
    return {p[0], s16(p + 2), s16(p + 4), s8(p[6]), s8(p[7])};
}
} // namespace

struct InputService::Impl {
    Sink sink;
    Options options;
    std::unique_ptr<LocalListener> listener;
    LocalChannel peer;
    uid_t peer_uid = uid_t(-1);
    uid_t config_uid = uid_t(-1);
    ButtonEngine engine{default_config()};
    Config active_config = default_config();
    ContextWire context_state{};
    bool enabled = false, prepared_sent = false, commit_received = false;
    uint8_t physical = 0, native_sources = 0, emitted = 0, blocked = 0;
    uint8_t retained_sources = 0;
    std::array<Button, 5> retained_targets{};
    double last_context = 0, last_authority = 0, last_status = 0;
    std::optional<Config> pending;
    std::string pending_revision, active_revision;
    const char *capture_state = "waiting-for-receiver";

    explicit Impl(Sink output, Options opts) : sink(output), options(std::move(opts)) {
        if (!options.authority) options.authority = console_uid;
        if (!options.clock) options.clock = now;
        if (options.socket_path.empty()) options.socket_path = receiver_socket;
        try { listener = std::make_unique<LocalListener>(options.socket_path, 0666); }
        catch (const std::exception &) { log("ENHANCEMENTS unavailable reason=control-socket"); }
    }
    double time() const { return options.clock(); }
    bool emit(Frame frame) {
        const uint8_t packet[] = {frame.buttons, 0, uint8_t(frame.x), uint8_t(frame.x >> 8),
            uint8_t(frame.y), uint8_t(frame.y >> 8), uint8_t(frame.wheel), uint8_t(frame.pan)};
        if (!sink(packet, sizeof(packet))) return false;
        emitted = frame.buttons;
        return true;
    }
    void disable() {
        // Never turn a swallowed, still-held gesture button into a surprise
        // native down during fallback. Existing native holds keep their release.
        blocked |= physical & uint8_t(~native_sources);
        auto cancellation = engine.cancel(time());
        for (const auto &effect : cancellation.effects) {
            const auto wire = pack_effect(effect);
            if (!peer.send(MessageType::effect, bytes(wire))) break;
        }
        enabled = false;
        prepared_sent = commit_received = false;
    }
    void disconnect() {
        disable(); peer.close(); peer_uid = uid_t(-1);
        context_state = {}; pending.reset(); pending_revision.clear(); active_revision.clear();
    }
    void console_changed(uid_t user) {
        if (config_uid == uid_t(-1) || config_uid == user) return;
        // Already-delivered native holds keep their old target until release.
        // New presses belong to the new user and start with identity output,
        // even when the previous user's helper disconnected before the switch.
        retained_sources = physical & native_sources;
        for (size_t i = 0; i < 5; ++i)
            retained_targets[i] = active_config.buttons[i] == ButtonMode::button ?
                active_config.targets[i] : Button(i + 1);
        active_config = default_config();
        config_uid = uid_t(-1);
    }
    void send_status() {
        const char *mode = enabled ? "active" : (peer.connected() ? "waiting-for-permission-or-idle" : "native-forwarding");
        peer.send(MessageType::status, json(@{
            @"receiver": @(capture_state), @"enhancements": @(mode),
            @"active_revision": @(active_revision.c_str()),
            @"pending_revision": @(pending_revision.c_str()),
            @"permission_ready": @(context_state.ready != 0),
            @"replug_required": @(!strcmp(capture_state, "needs-replug"))
        }));
    }
    void message(const Message &message) {
        switch (message.type) {
        case MessageType::context: {
            ContextWire received{};
            if (!unpack(message.payload, received) || (received.modifiers & ~31u) || received.ready > 1) {
                disconnect(); break;
            }
            if (!received.ready && context_state.ready) disable();
            context_state = received; last_context = time();
            break;
        }
        case MessageType::configure: {
            const std::string revision = config_revision(message.payload);
            if (pending) {
                peer.send(MessageType::rejected, revision + "\nAnother configuration is pending; wait for it to become active");
                break;
            }
            try {
                Config next = parse_config(message.payload);
                pending = std::move(next); pending_revision = revision;
                prepared_sent = commit_received = false;
                send_status();
            } catch (const std::exception &error) {
                peer.send(MessageType::rejected, revision + "\n" + error.what());
            }
            break;
        }
        case MessageType::prepared:
            if (pending && prepared_sent && message.payload == pending_revision) commit_received = true;
            else disconnect();
            break;
        default: disconnect(); break;
        }
    }
    void advance_configuration() {
        if (!enabled && !pending && !active_revision.empty() && context_state.ready && !physical && !blocked) {
            (void)engine.process(Frame{}, context_state.modifiers, time());
            enabled = true;
        }
        if (!pending || !context_state.ready || physical || blocked || !engine.idle()) return;
        if (!prepared_sent) {
            // Pause new transformations during the ordered prepare/commit
            // exchange. Pointer input continues through the ordinary path.
            prepared_sent = true;
            peer.send(MessageType::prepare, pending_revision);
        }
        if (!commit_received || !peer.connected()) return;
        (void)engine.process(Frame{}, context_state.modifiers, time());
        engine.configure(*pending);
        active_config = *pending;
        config_uid = peer_uid;
        active_revision = pending_revision;
        pending.reset(); pending_revision.clear();
        prepared_sent = commit_received = false; enabled = true;
        peer.send(MessageType::activated, active_revision);
        send_status();
    }
    bool result(EngineResult result) {
        for (const auto &effect : result.effects) {
            const auto wire = pack_effect(effect);
            if (!peer.send(MessageType::effect, bytes(wire))) { disconnect(); break; }
        }
        return !result.emit_pointer || emit(result.pointer);
    }
    bool report(const uint8_t *data, size_t length) {
        if (!data || length != 8 || data[1] || (data[0] & ~31u)) return false;
        Frame frame = decode(data);
        if (enabled && !peer.connected()) disconnect();
        physical = frame.buttons; blocked &= physical; retained_sources &= physical;
        if (!enabled || prepared_sent || !peer.connected()) {
            native_sources = physical & uint8_t(~blocked);
            frame.buttons = 0;
            for (size_t i = 0; i < 5; ++i) {
                if (!(native_sources & (1u << i))) continue;
                const Button target = retained_sources & (1u << i) ? retained_targets[i] :
                    active_config.buttons[i] == ButtonMode::button ? active_config.targets[i] : Button(i + 1);
                frame.buttons |= button_mask(target);
            }
            return emit(frame);
        }
        auto transformed = engine.process(frame, context_state.modifiers, time());
        native_sources = engine.native_buttons();
        if ((frame.wheel || frame.pan) && needs_scroll_output(active_config)) {
            const ScrollWire wire{frame.wheel, frame.pan, context_state.modifiers};
            if (!peer.send(MessageType::scroll, bytes(wire))) disconnect();
            // A failed send has uncertain delivery. Do not duplicate this step
            // as native output; later steps use fallback.
            transformed.pointer.wheel = transformed.pointer.pan = 0;
        }
        return result(std::move(transformed));
    }
    bool poll() {
        const double time = this->time();
        if (time - last_authority >= 0.1) {
            last_authority = time;
            const uid_t user = options.authority();
            console_changed(user);
            if (peer.connected() && (user != peer_uid || time - last_context > 2.0)) disconnect();
            if (listener) {
                auto candidate = listener->accept(user);
                if (candidate.connected() && !peer.connected()) {
                    peer = std::move(candidate); peer_uid = user; last_context = time;
                    send_status();
                }
            }
        }
        if (peer.connected()) {
            std::vector<Message> messages;
            if (!peer.receive(messages)) disconnect();
            else for (const auto &value : messages) {
                if (!peer.connected()) break;
                message(value);
            }
        }
        if (enabled && !peer.connected()) disconnect();
        if (enabled && !prepared_sent && !result(engine.tick(time))) return false;
        advance_configuration();
        if (peer.connected() && time - last_status >= 1.0) { last_status = time; send_status(); }
        return true;
    }
};
InputService::InputService(Sink sink) : InputService(sink, Options{}) {}
InputService::InputService(Sink sink, Options options) : impl_(std::make_unique<Impl>(sink, std::move(options))) {}
InputService::~InputService() = default;
bool InputService::report(const uint8_t *bytes, size_t length) { return impl_->report(bytes, length); }
bool InputService::poll() { return impl_->poll(); }
void InputService::receiver_state(const char *state) { impl_->capture_state = state; }
void InputService::stop() { impl_->disconnect(); }
} // namespace mc203se
