// SPDX-License-Identifier: MIT
// Compile the real Session poll/IPC logic, replacing only its external effect
// implementation. Never link mac_effects.mm or invoke the renamed CLI entry.
#define main mc203se_unused_cli_main
#include "../src/session_main.mm"
#undef main

#include <algorithm>
#include <cassert>
#include <cstdio>
#include <filesystem>
#include <iterator>

namespace session_test {
double time = 1000;
bool permission = true, fail_action = false;
uint32_t modifiers = 0;
unsigned prompts = 0, capability_calls = 0, configurations = 0, cancellations = 0;
std::vector<Effect> executions;
std::string unavailable_key;
bool prompt_requested = false;
double clock() { return time; }
void reset() {
    time = 1000;
    permission = true; fail_action = false; modifiers = 0;
    prompts = capability_calls = configurations = cancellations = 0;
    executions.clear(); unavailable_key.clear(); prompt_requested = false;
}
} // namespace session_test

// This executable supplies the symbol used by Session::request_permissions;
// the real TCC function is never called, even if a regression adds a prompt.
extern "C" Boolean AXIsProcessTrustedWithOptions(CFDictionaryRef options) {
    ++session_test::prompts;
    session_test::prompt_requested = options &&
        CFDictionaryGetValue(options, kAXTrustedCheckOptionPrompt) == kCFBooleanTrue;
    return session_test::permission;
}

namespace mc203se::input {
bool accessibility_allowed() { return session_test::permission; }
uint32_t current_modifiers() { return session_test::modifiers; }
std::string application_under_pointer() { return "test.application"; }
struct MacEffects::Impl { bool busy = false; std::string error; };
MacEffects::MacEffects(const Config &) : impl_(std::make_unique<Impl>()) {}
MacEffects::~MacEffects() = default;
void MacEffects::configure(const Config &) { assert(idle()); ++session_test::configurations; }
std::vector<Capability> MacEffects::capabilities() const {
    ++session_test::capability_calls;
    std::vector<Capability> result;
    for (unsigned i = 0; i <= unsigned(ActionType::mission_control_spaces); ++i)
        result.push_back({ActionType(i), session_test::permission,
            session_test::permission ? "fake available" : "fake permission denied"});
    return result;
}
std::string MacEffects::action_problem(const Action &action) const {
    return !session_test::unavailable_key.empty() && action.key == session_test::unavailable_key ?
        "fake unavailable keyboard-layout key" : "";
}
bool MacEffects::execute(const Effect &effect) {
    if (!session_test::permission) { impl_->error = "fake permission lost"; return false; }
    if (session_test::fail_action) { impl_->error = "fake action failure"; return false; }
    session_test::executions.push_back(effect);
    if (effect.action.type == ActionType::mission_control_spaces)
        impl_->busy = effect.phase != Phase::end && effect.phase != Phase::cancel;
    return true;
}
bool MacEffects::scroll(int, int, uint32_t, double time) {
    assert(time == session_test::time);
    impl_->busy = true;
    return true;
}
bool MacEffects::tick(double time) {
    assert(time == session_test::time);
    if (impl_->busy && !session_test::permission) { impl_->error = "fake permission lost"; return false; }
    return true;
}
void MacEffects::cancel() { impl_->busy = false; ++session_test::cancellations; }
bool MacEffects::idle() const { return !impl_->busy; }
const std::string &MacEffects::error() const { return impl_->error; }
} // namespace mc203se::input

namespace {
constexpr std::string_view native_source =
    "version: 1\nbindings: []\nscroll: {smooth: false, reverse: false, horizontal_modifier: false, zoom_modifier: false}\n";
constexpr std::string_view drag_source =
    "version: 1\nbindings: [{button: middle, trigger: drag, action: mission_control_spaces}]\n";

struct Harness {
    std::string root, state, path;
    std::unique_ptr<LocalListener> listener;
    std::unique_ptr<Session> session;
    LocalChannel receiver;
    std::vector<Message> messages;

    explicit Harness(std::string_view initial = drag_source, bool permission = true) {
        session_test::reset();
        session_test::permission = permission;
        char name[] = "/tmp/mc203se-session-XXXXXX";
        const char *created = mkdtemp(name);
        assert(created);
        root = created; state = root + "/state"; path = root + "/receiver.sock";
        assert(mkdir(state.c_str(), 0700) == 0);
        std::ofstream(state + "/config.yaml") << initial;
        listener = std::make_unique<LocalListener>(path, 0600);
        session = std::make_unique<Session>(state, path, getuid(), session_test::clock);
        pump();
        receiver = listener->accept(getuid());
        assert(receiver.connected());
        collect();
    }
    ~Harness() {
        receiver.close(); session.reset(); listener.reset();
        // Only this mkdtemp tree is removed; its state and IPC never use HOME.
        std::filesystem::remove_all(root);
    }
    void collect() {
        if (!receiver.connected()) return;
        std::vector<Message> next;
        (void)receiver.receive(next);
        for (auto &value : next) messages.push_back(std::move(value));
    }
    void pump(double elapsed = 0) {
        session_test::time += elapsed;
        session->poll();
        collect();
    }
    bool has(uint32_t type) const {
        return std::any_of(messages.begin(), messages.end(), [=](const Message &value) { return value.type == type; });
    }
    Message take(uint32_t type) {
        collect();
        auto found = std::find_if(messages.begin(), messages.end(), [=](const Message &value) { return value.type == type; });
        if (found == messages.end()) std::fprintf(stderr, "missing session message type %u at %g\n", type, session_test::time);
        assert(found != messages.end());
        Message result = std::move(*found);
        messages.erase(found);
        return result;
    }
    ContextWire latest_context() {
        collect();
        ContextWire context{};
        bool found = false;
        std::erase_if(messages, [&](const Message &message) {
            if (message.type != MessageType::context) return false;
            assert(unpack(message.payload, context)); found = true;
            return true;
        });
        assert(found);
        return context;
    }
    void send(uint32_t type, std::string_view payload) {
        assert(receiver.send(type, payload));
        pump();
    }
    void effect(ActionType type, Phase phase = Phase::once) {
        const auto wire = pack_effect({{type, {}, 0}, phase, Button::middle, 12, 0});
        send(MessageType::effect, bytes(wire));
    }
    std::string activate() {
        const auto source = take(MessageType::configure).payload;
        const auto revision = config_revision(source);
        send(MessageType::prepare, revision);
        assert(take(MessageType::prepared).payload == revision);
        send(MessageType::activated, revision);
        assert(read_config(state + "/config.yaml") == source);
        return revision;
    }
    NSDictionary *request(uint32_t type, std::string_view payload = {}) {
        LocalChannel client = LocalChannel::connect(state + "/agent.sock", getuid());
        assert(client.connected() && client.send(type, payload));
        pump();
        std::vector<Message> reply;
        assert(client.receive(reply) && reply.size() == 1 && reply[0].type == MessageType::client_result);
        NSDictionary *value = dictionary(reply[0].payload);
        assert(value);
        return value;
    }
    std::string active_revision() {
        return [request(MessageType::client_status)[@"active_revision"] UTF8String];
    }
};

void permission_loss_during_gesture_then_grant() {
    Harness h; const auto revision = h.activate();
    assert(h.latest_context().ready == 1);
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    assert(session_test::executions.size() == 1);
    session_test::permission = false;
    h.pump(.6);
    assert(h.latest_context().ready == 0 && session_test::cancellations > 0);
    assert([h.request(MessageType::client_status)[@"error"] isEqualToString:@"fake permission lost"]);
    session_test::permission = true;
    h.pump(.6);
    assert(h.latest_context().ready == 1);
    assert(h.active_revision() == revision);
    assert([h.request(MessageType::client_status)[@"error"] length] == 0);
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    h.effect(ActionType::mission_control_spaces, Phase::end);
    assert(session_test::executions.size() == 3);
}

void nonpermission_failure_requires_apply() {
    Harness h; h.activate(); h.latest_context();
    session_test::fail_action = true;
    h.effect(ActionType::back);
    assert(h.latest_context().ready == 0);
    session_test::fail_action = false;
    h.pump(.6); assert(h.latest_context().ready == 0);
    session_test::permission = false;
    h.pump(.6); assert(h.latest_context().ready == 0);
    session_test::permission = true;
    h.pump(.6); assert(h.latest_context().ready == 0);
    h.effect(ActionType::back);
    assert(session_test::executions.empty());
    NSDictionary *reply = h.request(MessageType::client_apply, native_source);
    assert([reply[@"ok"] boolValue] && [reply[@"state"] isEqualToString:@"pending"]);
    h.pump();
    assert(h.latest_context().ready == 1);
    h.activate();
    assert([h.request(MessageType::client_status)[@"error"] length] == 0);
}

void actor_handles_permission_and_capability_requests() {
    Harness h(native_source); h.activate();
    assert(session_test::prompts == 0);
    session_test::permission = false;
    const unsigned previous_capabilities = session_test::capability_calls;
    NSDictionary *capabilities = h.request(MessageType::client_capabilities);
    assert([capabilities[@"ok"] boolValue] && ![capabilities[@"accessibility"] boolValue]);
    assert([capabilities[@"actions"] count] == 22 && session_test::capability_calls > previous_capabilities);
    NSDictionary *permissions = h.request(MessageType::client_permissions);
    assert(![permissions[@"ok"] boolValue] && session_test::prompts == 1 && session_test::prompt_requested);
    NSDictionary *invalid = h.request(MessageType::client_permissions, "unexpected");
    assert(![invalid[@"ok"] boolValue] && session_test::prompts == 1);
    session_test::permission = true;
    permissions = h.request(MessageType::client_permissions);
    assert([permissions[@"ok"] boolValue] && session_test::prompts == 2);
}

void prepare_waits_for_effect_idle_and_activation_saves() {
    Harness h; const auto old_revision = h.activate();
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    NSDictionary *reply = h.request(MessageType::client_apply, native_source);
    assert([reply[@"ok"] boolValue]);
    h.pump();
    const auto proposal = h.take(MessageType::configure).payload;
    const auto next_revision = config_revision(proposal);
    h.send(MessageType::prepare, next_revision);
    assert(!h.has(MessageType::prepared));
    assert(h.active_revision() == old_revision);
    assert(read_config(h.state + "/config.yaml") == drag_source);
    h.effect(ActionType::mission_control_spaces, Phase::end);
    assert(h.take(MessageType::prepared).payload == next_revision);
    // Acknowledging prepare still must not expose or save the pending config.
    assert(h.active_revision() == old_revision);
    h.send(MessageType::activated, next_revision);
    assert(h.active_revision() == next_revision);
    assert(read_config(h.state + "/config.yaml") == native_source);
    assert(session_test::configurations == 2);
}

void invalid_updates_preserve_active_configuration() {
    Harness h; const auto revision = h.activate();
    for (const std::string_view source : {"version: 1\nunknown: true\n", "version: 1\nscroll: {speed: 99}\n"}) {
        NSDictionary *reply = h.request(MessageType::client_apply, source);
        assert(![reply[@"ok"] boolValue] && !h.has(MessageType::configure));
        assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == drag_source);
    }
    session_test::unavailable_key = "f20";
    NSDictionary *unavailable = h.request(MessageType::client_apply,
        "version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: f20}}]\n");
    assert(![unavailable[@"ok"] boolValue] && !h.has(MessageType::configure));
    assert(h.active_revision() == revision);
    session_test::unavailable_key.clear();
    assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]);
    h.pump();
    const auto next_revision = config_revision(h.take(MessageType::configure).payload);
    h.send(MessageType::rejected, next_revision + "\nfake receiver rejection");
    assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == drag_source);
    assert([h.request(MessageType::client_status)[@"error"] isEqualToString:@"fake receiver rejection"]);
}

void reconnect_reproposes_active_and_startup_error_can_recover() {
    {
        Harness h; const auto revision = h.activate(); h.latest_context();
        h.receiver.close();
        h.pump();
        assert(h.active_revision().empty());
        assert(read_config(h.state + "/config.yaml") == drag_source);
        h.pump(1.1);
        h.receiver = h.listener->accept(getuid());
        assert(h.receiver.connected());
        h.collect();
        assert(h.latest_context().ready == 1);
        assert(h.activate() == revision);
        assert(h.active_revision() == revision);
    }
    {
        Harness h("version: 1\nunknown: true\n");
        assert(!h.has(MessageType::configure));
        NSDictionary *status = h.request(MessageType::client_status);
        assert([status[@"active_revision"] length] == 0 && [status[@"error"] length] > 0);
        assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]);
        h.pump(); h.activate();
        assert(read_config(h.state + "/config.yaml") == native_source);
        assert([h.request(MessageType::client_status)[@"error"] length] == 0);
    }
}

void native_apply_replaces_initial_configuration_waiting_for_permission() {
    Harness h(drag_source, false);
    assert(h.latest_context().ready == 0);
    assert(h.take(MessageType::configure).payload == drag_source);
    assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]);
    assert(!h.receiver.connected()); // The obsolete initial root proposal is abandoned.
    h.pump(1.1);
    h.receiver = h.listener->accept(getuid());
    assert(h.receiver.connected());
    h.collect();
    assert(h.latest_context().ready == 1); // Native mapping needs no TCC grant.
    h.activate();
    assert(read_config(h.state + "/config.yaml") == native_source && session_test::prompts == 0);
}
} // namespace

int main() {
    @autoreleasepool {
        permission_loss_during_gesture_then_grant();
        nonpermission_failure_requires_apply();
        actor_handles_permission_and_capability_requests();
        prepare_waits_for_effect_idle_and_activation_saves();
        invalid_updates_preserve_active_configuration();
        reconnect_reproposes_active_and_startup_error_can_recover();
        native_apply_replaces_initial_configuration_waiting_for_permission();
        std::puts("session runtime tests passed (actual poll/IPC; fake effects, permission and clock)");
    }
}
