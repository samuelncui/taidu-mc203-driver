// SPDX-License-Identifier: MIT
// Compile the real Session poll/IPC logic, replacing only its external effect
// and pointer boundary implementations. Use the real scroll engine; never post to the desktop or
// invoke the renamed CLI entry.
#define main mc203se_unused_cli_main
#include "../src/session_main.mm"
#undef main
#include "../src/scroll_engine.hpp"

#include <algorithm>
#include <cassert>
#include <cstdio>
#include <filesystem>
#include <iterator>

namespace session_test {
double time = 1000;
double clock_step = 0;
bool permission = true, fail_action = false, fail_tick = false;
uint32_t modifiers = 0;
unsigned prompts = 0, capability_calls = 0, configurations = 0, cancellations = 0;
unsigned permission_queries = 0;
std::vector<Effect> executions;
std::vector<std::string> target_frames;
std::vector<ScrollOutput> scroll_output;
std::string unavailable_key;
bool prompt_requested = false, pointer_available = true, pointer_busy = false, remove_pointer = false;
unsigned pointer_configurations = 0;
std::array<PointerInput::Observation, unsigned(PointerInput::Family::count)> pointer_observations{};
std::string pointer_diagnostic, pointer_failure;
std::function<void(const Effect &)> effect_ingress;
std::function<void(CGEventRef)> wheel_ingress;
std::function<void(double, double)> display_frame;
double clock() { time += clock_step; return time; }
void reset() {
    time = 1000; clock_step = 0;
    permission = true; fail_action = fail_tick = false; modifiers = 0;
    prompts = capability_calls = configurations = cancellations = 0;
    permission_queries = 0;
    executions.clear(); target_frames.clear(); scroll_output.clear(); unavailable_key.clear(); prompt_requested = false;
    pointer_available = true; pointer_busy = remove_pointer = false; pointer_configurations = 0;
    pointer_observations = {}; pointer_diagnostic.clear(); pointer_failure.clear();
    effect_ingress = {}; wheel_ingress = {}; display_frame = {};
}
void record_scroll(const std::vector<ScrollOutput> &output) {
    scroll_output.insert(scroll_output.end(), output.begin(), output.end());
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
bool accessibility_allowed() { ++session_test::permission_queries; return session_test::permission; }
std::string application_under_pointer() { return "test.application"; }
struct MacEffects::Impl {
    bool busy = false;
    std::string error;
    ScrollEngine scrolling;
    explicit Impl(const Config &config) : scrolling(config) {}
};
MacEffects::MacEffects(const Config &config)
    : impl_(std::make_unique<Impl>(config)) {
    session_test::display_frame = [this](double time, double period) {
        session_test::record_scroll(impl_->scrolling.tick(time,session_test::modifiers,period));
    };
}
MacEffects::~MacEffects() = default;
void MacEffects::configure(const Config &config) {
    assert(idle()); ++session_test::configurations; impl_->scrolling.configure(config);
}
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
    if (session_test::fail_action) { impl_->error = "fake action failure"; return false; }
    session_test::executions.push_back(effect);
    if (effect.action.type == ActionType::mission_control_spaces)
        impl_->busy = effect.phase != Phase::end && effect.phase != Phase::cancel;
    return true;
}
bool MacEffects::scroll_event(CGEventRef event, double time) {
    assert(time == session_test::time);
    session_test::record_scroll(impl_->scrolling.scroll(
        int(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1)),
        int(CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis2)),session_test::modifiers,time));
    return true;
}
bool MacEffects::modifiers_changed(uint32_t modifiers) {
    session_test::record_scroll(impl_->scrolling.modifiers_changed(modifiers)); return true;
}
bool MacEffects::tick(double time) {
    assert(time <= session_test::time);
    if (session_test::fail_tick) { impl_->error = "fake asynchronous output failure"; return false; }
    session_test::record_scroll(impl_->scrolling.modifiers_changed(session_test::modifiers));
    return true;
}
void MacEffects::cancel() {
    impl_->busy = false; impl_->scrolling.cancel(); ++session_test::cancellations;
}
bool MacEffects::idle() const { return !impl_->busy && impl_->scrolling.idle(); }
const std::string &MacEffects::error() const { return impl_->error; }
// Fake only the OS pointer boundary here; pointer_input_tests exercises its
// real ingress/recognizer independently with an inert tap and registry.
struct PointerInput::Impl {
    EffectSink effect; WheelSink wheel; ModifierSink modifiers; Clock clock;
    bool configured = false, failed = false, removed = false;
    std::string error;
};
PointerInput::PointerInput(EffectSink effect, WheelSink wheel, ModifierSink modifiers, Clock clock)
    : impl_(std::make_unique<Impl>(Impl{std::move(effect),std::move(wheel),std::move(modifiers),clock,false,false,false,{}})) {
    session_test::effect_ingress = [this](const Effect &value) {
        if (!impl_->configured || impl_->failed) return;
        if (!impl_->effect(value)) { impl_->failed = true; impl_->error = "fake pointer action failure"; }
    };
    session_test::wheel_ingress = [this](CGEventRef value) {
        if (!impl_->configured || impl_->failed) return;
        if (!impl_->wheel(value,impl_->clock())) { impl_->failed = true; impl_->error = "fake pointer wheel failure"; }
    };
}
PointerInput::~PointerInput() = default;
void PointerInput::target_report(std::string_view payload) {
    assert(impl_->configured);
    session_test::target_frames.emplace_back(payload);
    if (payload.size()!=8) { impl_->failed=true; impl_->error="fake invalid target report"; }
}
bool PointerInput::ready(const Config &config) {
    return !needs_event_output(config) || (!impl_->failed && session_test::pointer_available && session_test::permission);
}
void PointerInput::configure(const Config &) {
    assert(idle()); impl_->configured = true; impl_->failed = false; impl_->error.clear();
    ++session_test::pointer_configurations;
}
bool PointerInput::tick(double time) {
    assert(time <= session_test::time);
    if (impl_->configured && !session_test::pointer_failure.empty()) {
        impl_->failed = true; impl_->error = std::move(session_test::pointer_failure);
        session_test::pointer_failure.clear();
    }
    if (session_test::remove_pointer && impl_->configured && !impl_->failed) {
        session_test::remove_pointer = false;
        impl_->failed = impl_->removed = true;
        impl_->error = "Virtual pointing button device was removed";
    }
    return !impl_->failed;
}
void PointerInput::stop() {
    impl_->configured = impl_->failed = impl_->removed = false; session_test::pointer_busy = false;
}
bool PointerInput::idle() const { return !session_test::pointer_busy; }
bool PointerInput::device_removed() const { return impl_->removed; }
const std::string &PointerInput::error() const { return impl_->error; }
const std::string &PointerInput::diagnostic() const { return session_test::pointer_diagnostic; }
std::array<PointerInput::Observation, unsigned(PointerInput::Family::count)> PointerInput::observations() const {
    return session_test::pointer_observations;
}
} // namespace mc203se::input

namespace {
constexpr std::string_view native_source =
    "version: 1\nbindings: []\nscroll: {smooth: false, reverse: false, horizontal_modifier: false, zoom_modifier: false}\napplications: []\n";
constexpr std::string_view drag_source =
    "version: 1\nbindings: [{button: middle, trigger: drag, action: mission_control_spaces}]\n";

struct Harness {
    std::string root, state, path;
    std::unique_ptr<LocalListener> listener;
    std::unique_ptr<Session> session;
    LocalChannel receiver;
    std::vector<Message> messages;

    explicit Harness(std::string_view initial = drag_source, bool permission = true,
                     uid_t expected_receiver = getuid(), std::string unavailable_key = {}, bool unreadable_config = false) {
        session_test::reset();
        session_test::permission = permission;
        session_test::unavailable_key = std::move(unavailable_key);
        char name[] = "/tmp/mc203se-session-XXXXXX";
        const char *created = mkdtemp(name);
        assert(created);
        root = created; state = root + "/state"; path = root + "/receiver.sock";
        assert(mkdir(state.c_str(), 0700) == 0);
        if (unreadable_config) assert(symlink("unreadable.yaml", (state + "/config.yaml").c_str()) == 0);
        else std::ofstream(state + "/config.yaml") << initial;
        listener = std::make_unique<LocalListener>(path, 0600);
        session = std::make_unique<Session>(state, path, expected_receiver, session_test::clock);
        pump();
        receiver = listener->accept(getuid());
        assert(receiver.connected() == (expected_receiver == getuid()));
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
        assert(session_test::effect_ingress);
        session_test::effect_ingress({{type,{},0},phase,Button::middle,12,0});
        pump();
    }
    std::string activate() {
        const auto source = take(MessageType::configure).payload;
        const auto revision = config_revision(source);
        const unsigned pointer_before = session_test::pointer_configurations;
        const unsigned effects_before = session_test::configurations;
        send(MessageType::prepare, revision);
        assert(take(MessageType::prepared).payload == revision);
        assert(session_test::pointer_configurations == pointer_before + 1);
        assert(session_test::configurations == effects_before + 1);
        send(MessageType::activated, revision);
        assert(session_test::pointer_configurations == pointer_before + 1);
        assert(session_test::configurations == effects_before + 1);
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

void target_input_has_one_authenticated_ingress() {
    const char data[]{32,0,0,char(128),char(255),127,0,0};
    const std::string frame(data,sizeof(data));
    {
        Harness h;
        h.activate();
        assert(h.latest_context().version==3);
        auto reply=h.request(MessageType::target_report,frame);
        assert(![reply[@"ok"] boolValue] && session_test::target_frames.empty());
        h.send(MessageType::target_report,frame);
        assert(session_test::target_frames.size()==1 && session_test::target_frames[0]==frame);
        h.send(MessageType::target_report,"bad");
        assert(h.latest_context().ready==0);
        h.pump(.6);
        assert(h.latest_context().ready==1);
    }
    {
        Harness h;
        h.send(MessageType::target_report,frame); // Before activation is a protocol violation.
        assert(session_test::target_frames.empty());
        assert(![h.request(MessageType::client_status)[@"receiver_connected"] boolValue]);
    }
    {
        Harness h(drag_source,true,getuid()+1000); // A different peer UID is refused.
        assert(!h.receiver.connected() && session_test::target_frames.empty());
        assert(![h.request(MessageType::client_status)[@"receiver_connected"] boolValue]);
    }
}
void permission_queries_do_not_scale_with_gesture_input() {
    Harness h; h.activate();
    const auto queries=session_test::permission_queries;
    h.effect(ActionType::mission_control_spaces,Phase::begin);
    for (unsigned i=0;i<1000;++i) h.effect(ActionType::mission_control_spaces,Phase::change);
    assert(session_test::executions.size()==1001 && session_test::permission_queries==queries);
    // Permission changes are owned by the existing half-second session poll.
    session_test::permission=false; h.pump(.6);
    assert(h.latest_context().ready==0);
    const auto count=session_test::executions.size();
    h.effect(ActionType::mission_control_spaces,Phase::change);
    assert(session_test::executions.size()==count);
}
void status_separates_activation_from_input_evidence() {
    Harness h;
    auto assert_unobserved = [&](NSDictionary *status) {
        NSDictionary *input = status[@"input_observations"];
        assert(input.count == unsigned(PointerInput::Family::count));
        for (NSString *key in @[@"buttons", @"movement", @"dragged", @"vertical_wheel", @"horizontal_wheel"])
            assert([input[key] isEqualToString:@"unobserved"]);
        assert([status[@"input_diagnostic"] isEqualToString:@""]);
    };
    assert_unobserved(h.request(MessageType::client_status));
    const auto revision = h.activate();
    assert_unobserved(h.request(MessageType::client_status));
    session_test::pointer_observations[unsigned(PointerInput::Family::buttons)] = PointerInput::Observation::observed;
    session_test::pointer_observations[unsigned(PointerInput::Family::dragged)] = PointerInput::Observation::fault;
    session_test::pointer_diagnostic = "Target motion has no attributed system event; gesture cancelled";
    NSDictionary *status = h.request(MessageType::client_status);
    assert([status[@"active_revision"] isEqualToString:@(revision.c_str())]);
    NSDictionary *input = status[@"input_observations"];
    assert([input[@"buttons"] isEqualToString:@"observed"]);
    assert([input[@"dragged"] isEqualToString:@"fault"]);
    for (NSString *key in @[@"movement", @"vertical_wheel", @"horizontal_wheel"])
        assert([input[key] isEqualToString:@"unobserved"]);
    assert([status[@"input_diagnostic"] isEqualToString:@(session_test::pointer_diagnostic.c_str())]);
}

void permission_loss_during_gesture_then_grant() {
    Harness h; const auto revision = h.activate();
    assert(h.latest_context().ready == 1);
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    assert(session_test::executions.size() == 1);
    session_test::permission = false;
    h.pump(.6);
    assert(h.latest_context().ready == 0 && session_test::cancellations > 0);
    assert([h.request(MessageType::client_status)[@"error"] isEqualToString:@"Accessibility/event-posting permission is unavailable"]);
    session_test::permission = true;
    h.pump(.6);
    assert(h.latest_context().ready == 1);
    assert(h.active_revision() == revision);
    assert([h.request(MessageType::client_status)[@"error"] length] == 0);
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    h.effect(ActionType::mission_control_spaces, Phase::end);
    assert(session_test::executions.size() == 3);
}

void withdrawn_readiness_cancels_before_forcing_marker_release() {
    Harness h; h.activate(); assert(h.latest_context().ready==1);
    h.effect(ActionType::mission_control_spaces,Phase::begin);
    session_test::pointer_busy=true;
    const auto cancelled=session_test::cancellations;
    const auto configured=session_test::pointer_configurations;
    session_test::pointer_available=false;
    h.pump(.1);
    // This context can force root's marker Up. Recognition must already be
    // stopped, so that release cannot finish a click or a directional action.
    assert(h.latest_context().ready==0);
    assert(session_test::cancellations==cancelled+1 && !session_test::pointer_busy);
    h.effect(ActionType::back);
    assert(session_test::executions.size()==1);
    session_test::pointer_available=true;
    h.pump(.6);
    assert(h.latest_context().ready==1);
    assert(session_test::pointer_configurations==configured+1);
    h.effect(ActionType::mission_control_spaces,Phase::begin);
    h.effect(ActionType::mission_control_spaces,Phase::end);
    assert(session_test::executions.size()==3);
}

void input_and_action_failures_cancel_then_recover_without_apply() {
    for (const std::string reason : {"", "Pointer event tap was disabled", "Target button identity evidence lost"}) {
        Harness h; const auto revision = h.activate(); h.latest_context();
        h.effect(ActionType::mission_control_spaces, Phase::begin);
        session_test::pointer_busy = true;
        const auto cancelled = session_test::cancellations;
        const auto configured = session_test::pointer_configurations;
        if (reason.empty()) {
            session_test::fail_action = true;
            h.effect(ActionType::mission_control_spaces, Phase::change);
            session_test::fail_action = false;
        } else {
            session_test::pointer_failure = reason;
            h.pump();
        }
        assert(h.latest_context().ready == 0);
        assert(session_test::cancellations == cancelled + 1 && !session_test::pointer_busy);
        assert(session_test::pointer_configurations == configured);
        assert(session_test::executions.size() == 1);
        // Old input between cancellation and rearming cannot become an action.
        session_test::effect_ingress({{ActionType::back,{},0},Phase::once,Button::middle,0,0});
        h.pump(.6);
        assert(h.latest_context().ready == 1);
        assert(session_test::executions.size() == 1);
        assert(session_test::pointer_configurations == configured + 1);
        assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == drag_source);
        assert([h.request(MessageType::client_status)[@"error"] length] == 0);
        h.effect(ActionType::mission_control_spaces, Phase::begin);
        h.effect(ActionType::mission_control_spaces, Phase::end);
        assert(session_test::executions.size() == 3 && session_test::prompts == 0);
    }
}

void asynchronous_output_failure_recovers_after_the_boundary_is_available() {
    Harness h; const auto revision = h.activate(); h.latest_context();
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    const auto configured = session_test::pointer_configurations;
    session_test::fail_tick = true;
    h.pump();
    assert(h.latest_context().ready == 0);
    h.pump(.6);
    assert(h.latest_context().ready == 0 && session_test::pointer_configurations == configured);
    session_test::fail_tick = false;
    h.pump(.6);
    assert(h.latest_context().ready == 1 && session_test::pointer_configurations == configured + 1);
    assert(h.active_revision() == revision);
    assert(session_test::executions.size() == 1); // No old gesture is replayed.
    h.effect(ActionType::back);
    assert(session_test::executions.size() == 2);
}

void selected_device_replacement_recovers_without_apply_or_permission_change() {
    for (const bool reconnect : {false, true}) {
        Harness h; const auto revision = h.activate(); h.latest_context();
        h.effect(ActionType::mission_control_spaces, Phase::begin);
        session_test::pointer_busy = true;
        const auto cancelled = session_test::cancellations;
        session_test::remove_pointer = true;
        session_test::pointer_available = false;
        h.pump(.1);
        assert(h.latest_context().ready == 0);
        assert(session_test::cancellations == cancelled + 1 && !session_test::pointer_busy);
        h.effect(ActionType::back); // A forced old release cannot finish an action.
        assert(session_test::executions.size() == 1);
        h.pump(.6);
        assert(h.latest_context().ready == 0); // No replacement yet.
        if (reconnect) {
            h.receiver.close(); h.pump();
            assert(h.active_revision().empty());
            h.pump(1.1);
            h.receiver = h.listener->accept(getuid());
            assert(h.receiver.connected()); h.collect();
            assert(h.latest_context().ready == 0);
        }
        session_test::pointer_available = true;
        h.pump(.6);
        assert(h.latest_context().ready == 1);
        if (reconnect) assert(h.activate() == revision);
        assert(h.active_revision() == revision);
        assert([h.request(MessageType::client_status)[@"error"] length] == 0);
        h.effect(ActionType::mission_control_spaces, Phase::begin);
        h.effect(ActionType::mission_control_spaces, Phase::end);
        assert(session_test::executions.size() == 3 && session_test::prompts == 0);
        assert(read_config(h.state + "/config.yaml") == drag_source);
    }
}
void selected_device_loss_with_replacement_still_withdraws_readiness() {
    Harness h; const auto revision=h.activate(); h.latest_context();
    const auto configured=session_test::pointer_configurations;
    session_test::remove_pointer=true; // A replacement is already enumerable.
    h.pump();
    assert(h.latest_context().ready==0 && session_test::pointer_configurations==configured);
    h.pump();
    assert(h.latest_context().ready==1 && session_test::pointer_configurations==configured+1);
    assert(h.active_revision()==revision && [h.request(MessageType::client_status)[@"error"] length]==0);
}

void actor_handles_permission_and_capability_requests() {
    Harness h(native_source); h.activate();
    assert(h.latest_context().ready == 1);
    session_test::modifiers = command;
    h.pump(.1); assert(!h.has(MessageType::context));
    h.pump(.41);
    const auto heartbeat = h.latest_context();
    assert(heartbeat.ready == 1 && heartbeat.version == 3);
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
    const unsigned pointer_before = session_test::pointer_configurations;
    const unsigned effects_before = session_test::configurations;
    h.send(MessageType::prepare, next_revision);
    assert(!h.has(MessageType::prepared));
    assert(session_test::pointer_configurations == pointer_before && session_test::configurations == effects_before);
    assert(h.active_revision() == old_revision);
    assert(read_config(h.state + "/config.yaml") == drag_source);
    h.effect(ActionType::mission_control_spaces, Phase::end);
    assert(h.take(MessageType::prepared).payload == next_revision);
    assert(session_test::pointer_configurations == pointer_before + 1 && session_test::configurations == effects_before + 1);
    // Acknowledging prepare still must not expose or save the pending config.
    assert(h.active_revision() == old_revision);
    h.send(MessageType::activated, next_revision);
    assert(h.active_revision() == next_revision);
    assert(read_config(h.state + "/config.yaml") == native_source);
    assert(session_test::configurations == 2);
}

void failed_pending_update_recovers_without_apply() {
    for (const bool preparing : {false, true}) {
        Harness h;
        const auto old_revision = h.activate();
        h.latest_context();
        h.effect(ActionType::mission_control_spaces, Phase::begin);
        assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]);
        h.pump();
        const auto revision = config_revision(h.take(MessageType::configure).payload);
        if (preparing) h.send(MessageType::prepare, revision);
        assert(!h.has(MessageType::prepared));
        assert(![h.request(MessageType::client_apply, drag_source)[@"ok"] boolValue]);
        if (preparing) {
            session_test::fail_action = true;
            h.effect(ActionType::mission_control_spaces, Phase::end);
            session_test::fail_action = false;
        } else h.send(MessageType::target_report, "bad");
        assert(h.latest_context().ready == 0);
        h.pump(.6);
        assert(h.latest_context().ready == 1 && !h.has(MessageType::prepared));
        assert(h.active_revision() == old_revision);
        assert(read_config(h.state + "/config.yaml") == drag_source);
        // Readiness withdrawal invalidated root's earlier prepare. Only a new
        // prepare at physical idle may acknowledge this still-pending proposal.
        session_test::pointer_busy = true;
        h.send(MessageType::prepare, revision);
        assert(!h.has(MessageType::prepared));
        session_test::pointer_busy = false;
        h.pump();
        assert(h.take(MessageType::prepared).payload == revision);
        assert(read_config(h.state + "/config.yaml") == drag_source);
        h.send(MessageType::activated, revision);
        assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == native_source);
        assert([h.request(MessageType::client_status)[@"pending_revision"] length] == 0);
        assert([h.request(MessageType::client_status)[@"error"] length] == 0);
        assert(session_test::executions.size() == 1);
    }
}

void unavailable_pending_update_can_be_replaced() {
    Harness h; h.activate(); h.latest_context();
    h.effect(ActionType::mission_control_spaces, Phase::begin);
    assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]); h.pump();
    const auto revision = config_revision(h.take(MessageType::configure).payload);
    h.send(MessageType::prepare, revision);
    session_test::fail_tick = true;
    h.pump();
    assert(h.latest_context().ready == 0);
    // An invalid replacement cannot discard either the pending or saved policy.
    assert(![h.request(MessageType::client_apply, "version: 1\nunknown: true\n")[@"ok"] boolValue]);
    assert(h.receiver.connected());
    assert([h.request(MessageType::client_status)[@"pending_revision"] isEqualToString:@(revision.c_str())]);
    assert(read_config(h.state + "/config.yaml") == drag_source);
    assert([h.request(MessageType::client_apply, drag_source)[@"ok"] boolValue]);
    assert(!h.receiver.connected()); // Discard the receiver's obsolete handshake.
    session_test::fail_tick = false;
    h.pump(1.1);
    h.receiver = h.listener->accept(getuid());
    assert(h.receiver.connected()); h.collect();
    assert(h.latest_context().ready == 1);
    assert(h.activate() == config_revision(drag_source));
    assert([h.request(MessageType::client_status)[@"pending_revision"] length] == 0);
    assert([h.request(MessageType::client_status)[@"error"] length] == 0);
}

void renewed_prepare_revalidates_after_readiness_withdrawal() {
    for (const bool replacing_active : {false, true}) {
        Harness h(replacing_active ? native_source : drag_source);
        if (replacing_active) {
            h.activate();
            assert([h.request(MessageType::client_apply, drag_source)[@"ok"] boolValue]);
            h.pump();
        }
        const auto revision = config_revision(h.take(MessageType::configure).payload);
        h.send(MessageType::prepare, revision);
        assert(h.take(MessageType::prepared).payload == revision);
        const auto configured = session_test::pointer_configurations;
        const auto effects_configured = session_test::configurations;
        session_test::pointer_available = false;
        h.pump(.1);
        assert(h.latest_context().ready == 0);
        session_test::pointer_available = true;
        h.pump(.6);
        assert(h.latest_context().ready == 1 && !h.has(MessageType::prepared));
        // Root keeps the proposal but forgets its acknowledgement after
        // readiness is withdrawn. Its next prepare must run the idle gate again.
        session_test::pointer_busy = true;
        h.send(MessageType::prepare, revision);
        assert(!h.has(MessageType::prepared));
        assert(session_test::pointer_configurations == configured && session_test::configurations == effects_configured);
        session_test::pointer_busy = false;
        h.pump();
        assert(h.take(MessageType::prepared).payload == revision);
        assert(session_test::pointer_configurations == configured + 1 && session_test::configurations == effects_configured + 1);
        h.send(MessageType::activated, revision);
        assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == drag_source);
    }
}

void invalid_updates_preserve_active_configuration() {
    Harness h; const auto revision = h.activate();
    for (const std::string_view source : {"version: 1\nunknown: true\n", "version: 1\nscroll: {pixels_per_step: 999}\n"}) {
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

void startup_load_failure_keeps_transformations_disabled() {
    for (const bool unreadable : {false, true}) {
        Harness h("version: 1\nunknown: true\n", true, getuid(), {}, unreadable);
        assert(h.latest_context().ready == 0 && !h.has(MessageType::configure));
        assert(session_test::pointer_configurations == 0 && session_test::configurations == 0);
        auto wheel = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitLine, 2, 1, 0);
        assert(wheel);
        session_test::wheel_ingress(wheel);
        CFRelease(wheel);
        h.pump(.6);
        session_test::display_frame(session_test::time, 1.0 / 120);
        assert(h.latest_context().ready == 0 && session_test::scroll_output.empty());
        NSDictionary *status = h.request(MessageType::client_status);
        assert([status[@"active_revision"] length] == 0 && [status[@"pending_revision"] length] == 0);
        assert([status[@"error"] length] > 0);
        assert([h.request(MessageType::client_apply, native_source)[@"ok"] boolValue]);
        h.pump();
        assert(h.latest_context().ready == 1);
        h.activate();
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

void recovery_rechecks_current_capabilities() {
    constexpr std::string_view source =
        "version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: a}}]\n";
    for (const bool reapply : {false, true}) {
        Harness h(source, true, getuid(), "a");
        assert(h.latest_context().ready == 0);
        assert(h.take(MessageType::configure).payload == source);
        // A printable shortcut can become available when the keyboard layout
        // changes. A retry must check the current environment, even for the
        // exact same YAML revision.
        session_test::unavailable_key.clear();
        if (reapply) {
            assert([h.request(MessageType::client_apply, source)[@"ok"] boolValue]);
        } else {
            h.receiver.close();
            h.pump();
        }
        h.pump(1.1);
        h.receiver = h.listener->accept(getuid());
        assert(h.receiver.connected()); h.collect();
        assert(h.latest_context().ready == 1);
        h.activate();
        assert(read_config(h.state + "/config.yaml") == source);
        assert([h.request(MessageType::client_status)[@"error"] length] == 0);
    }
}

void temporarily_unavailable_capability_is_rechecked_without_apply() {
    constexpr std::string_view source =
        "version: 1\nbindings: [{button: middle, trigger: click, action: {type: keyboard_shortcut, key: a}}]\n";
    Harness h(source, true, getuid(), "a");
    assert(h.latest_context().ready == 0);
    const auto checks = session_test::capability_calls;
    session_test::unavailable_key.clear();
    h.pump(.1);
    assert(session_test::capability_calls == checks);
    h.pump(.5);
    assert(h.latest_context().ready == 1 && session_test::capability_calls == checks + 1);
    h.activate();
    assert(read_config(h.state + "/config.yaml") == source);
}

void ordered_wheel_input_and_display_frames_use_monotonic_time() {
    for (bool smooth : {true, false}) for (uint32_t modifiers : {0u, uint32_t(shift), uint32_t(command)}) {
        const std::string source = std::string("version: 1\nbindings: []\napplications: []\nscroll: {smooth: ") +
            (smooth ? "true" : "false") + ", reverse: false, horizontal_modifier: true, zoom_modifier: true}\n";
        Harness h(source); h.activate();
        session_test::modifiers = modifiers;
        session_test::clock_step = .000001;
        auto wheel = CGEventCreateScrollWheelEvent(nullptr,kCGScrollEventUnitLine,2,1,0);
        assert(wheel);
        // The source timestamp is taken at actual CG ingress, and animation
        // advances only on subsequent display frames. Poll clocks may advance
        // between these boundaries without cancelling the new animation.
        session_test::wheel_ingress(wheel);
        session_test::wheel_ingress(wheel);
        CFRelease(wheel);
        for (unsigned frame = 0; frame < 90; ++frame) {
            h.pump(1.0 / 120);
            session_test::display_frame(session_test::clock(),1.0 / 120);
        }
        const auto &output = session_test::scroll_output;
        assert(std::any_of(output.begin(),output.end(),[=](const ScrollOutput &value) {
            return modifiers == shift ? value.horizontal != 0 : value.vertical != 0;
        }));
        for (const auto &value : output) {
            assert(value.kind == (modifiers == command ? ScrollKind::pinch : ScrollKind::wheel));
            assert(value.phase != Phase::cancel);
            if (value.kind == ScrollKind::wheel) assert(value.phase == Phase::once);
        }
    }
}
void prepare_waits_for_pointer_idle_and_failed_source_is_not_ready() {
    Harness h; h.activate(); h.latest_context();
    session_test::pointer_busy = true;
    assert([h.request(MessageType::client_apply,native_source)[@"ok"] boolValue]); h.pump();
    auto revision = config_revision(h.take(MessageType::configure).payload);
    h.send(MessageType::prepare,revision);
    const unsigned configured = session_test::pointer_configurations;
    assert(!h.has(MessageType::prepared));
    session_test::pointer_busy = false; h.pump();
    assert(h.take(MessageType::prepared).payload == revision);
    assert(session_test::pointer_configurations == configured + 1); // Before ack.
    h.send(MessageType::activated,revision);
    assert(h.active_revision() == revision);
    assert([h.request(MessageType::client_apply,drag_source)[@"ok"] boolValue]); h.pump();
    session_test::pointer_available = false; h.pump(.6);
    assert(h.latest_context().ready == 0);
    revision = config_revision(h.take(MessageType::configure).payload);
    h.send(MessageType::prepare,revision); assert(!h.has(MessageType::prepared));
    session_test::pointer_available = true; h.pump(.6);
    assert(h.latest_context().ready == 1 && h.take(MessageType::prepared).payload == revision);
}
void stale_busy_input_cannot_block_prepare_forever() {
    Harness h; const auto old_revision = h.activate(); h.latest_context();
    // Stale local state: the receiver prepares only at physical idle and
    // stops emitting, so nothing will ever make this pointer idle.
    session_test::pointer_busy = true;
    assert([h.request(MessageType::client_apply,native_source)[@"ok"] boolValue]); h.pump();
    const auto revision = config_revision(h.take(MessageType::configure).payload);
    const auto cancelled = session_test::cancellations;
    h.send(MessageType::prepare,revision);
    h.pump(.6);
    assert(!h.has(MessageType::prepared) && session_test::cancellations == cancelled);
    assert(h.latest_context().ready == 1);
    h.pump(.6);
    // Cancellation clears the stale state and withdraws readiness once.
    assert(session_test::cancellations == cancelled + 1 && !session_test::pointer_busy);
    assert(h.latest_context().ready == 0 && !h.has(MessageType::prepared));
    h.pump();
    assert(h.latest_context().ready == 1);
    h.send(MessageType::prepare,revision);
    assert(h.take(MessageType::prepared).payload == revision);
    assert(h.active_revision() == old_revision);
    h.send(MessageType::activated,revision);
    assert(h.active_revision() == revision && read_config(h.state + "/config.yaml") == native_source);
}
void in_flight_reports_after_cancellation_are_dropped() {
    const char data[]{32,0,0,0,0,0,0,0};
    const std::string frame(data,sizeof(data));
    Harness h; const auto revision = h.activate(); h.latest_context();
    session_test::fail_action = true;
    h.effect(ActionType::back);
    session_test::fail_action = false;
    assert(h.latest_context().ready == 0);
    // The receiver sent this before it observed readiness 0.
    h.send(MessageType::target_report,frame);
    assert(session_test::target_frames.empty());
    assert([h.request(MessageType::client_status)[@"receiver_connected"] boolValue]);
    assert(h.active_revision() == revision && !h.has(MessageType::configure));
    assert(h.latest_context().ready == 1);
    h.send(MessageType::target_report,frame);
    assert(session_test::target_frames.size() == 1);
}
} // namespace

int main() {
    @autoreleasepool {
        target_input_has_one_authenticated_ingress();
        permission_queries_do_not_scale_with_gesture_input();
        status_separates_activation_from_input_evidence();
        permission_loss_during_gesture_then_grant();
        withdrawn_readiness_cancels_before_forcing_marker_release();
        input_and_action_failures_cancel_then_recover_without_apply();
        asynchronous_output_failure_recovers_after_the_boundary_is_available();
        selected_device_replacement_recovers_without_apply_or_permission_change();
        selected_device_loss_with_replacement_still_withdraws_readiness();
        actor_handles_permission_and_capability_requests();
        prepare_waits_for_effect_idle_and_activation_saves();
        failed_pending_update_recovers_without_apply();
        unavailable_pending_update_can_be_replaced();
        startup_load_failure_keeps_transformations_disabled();
        renewed_prepare_revalidates_after_readiness_withdrawal();
        invalid_updates_preserve_active_configuration();
        reconnect_reproposes_active_and_startup_error_can_recover();
        native_apply_replaces_initial_configuration_waiting_for_permission();
        recovery_rechecks_current_capabilities();
        temporarily_unavailable_capability_is_rechecked_without_apply();
        ordered_wheel_input_and_display_frames_use_monotonic_time();
        prepare_waits_for_pointer_idle_and_failed_source_is_not_ready();
        stale_busy_input_cannot_block_prepare_forever();
        in_flight_reports_after_cancellation_are_dropped();
        std::puts("session runtime tests passed (actual poll/IPC/scroll; fake CG boundary, output, permission and clock)");
    }
}
