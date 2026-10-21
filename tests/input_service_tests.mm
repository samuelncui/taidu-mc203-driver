// SPDX-License-Identifier: MIT
// Real authenticated Unix channels, fake receiver sink/clock/console authority.
// Does not link MacEffects, open USB, post events or request permissions.
#import <Foundation/Foundation.h>
#include "../src/input_service.hpp"
#include "../src/input_wire.hpp"
#include "../src/config_revision.hpp"
#include "../src/local_channel.hpp"
#include <algorithm>
#include <array>
#include <cassert>
#include <cstdlib>
#include <iostream>
#include <memory>
#include <vector>
#include <unistd.h>

using namespace mc203se;
using namespace mc203se::input;
namespace {
double manual_time = 1000;
uid_t manual_authority = 0;
std::vector<std::array<uint8_t, 8>> *captured = nullptr;
double clock_now() { return manual_time; }
uid_t authority_now() { return manual_authority; }
bool sink(const uint8_t *data, size_t size) {
    assert(captured && size == 8);
    std::array<uint8_t, 8> packet;
    std::copy_n(data, size, packet.begin());
    captured->push_back(packet);
    return true;
}
constexpr std::string_view native_config = "version: 1\nbindings: []\n";
constexpr std::string_view click_config =
    "version: 1\nbindings: [{button: middle, trigger: click, action: back}]\n";
constexpr std::string_view drag_config =
    "version: 1\nbindings:\n"
    "- {button: middle, trigger: click, action: back}\n"
    "- {button: middle, trigger: drag, action: mission_control_spaces}\n";

struct Harness {
    std::string directory, path;
    std::vector<std::array<uint8_t, 8>> packets;
    std::unique_ptr<InputService> service;
    LocalChannel helper;
    std::vector<Message> messages;
    Harness() {
        manual_time = 1000;
        manual_authority = getuid();
        assert(manual_authority != 0); // Tests run as the ordinary current user.
        char name[] = "/tmp/mc203se-service-XXXXXX";
        const char *created = mkdtemp(name);
        assert(created);
        directory = created; path = directory + "/control.sock";
        captured = &packets;
        service = std::make_unique<InputService>(sink,
            InputService::Options{path, authority_now, clock_now});
    }
    ~Harness() {
        helper.close(); service.reset(); captured = nullptr;
        assert(rmdir(directory.c_str()) == 0);
    }
    void connect() {
        helper = LocalChannel::connect(path, getuid());
        assert(helper.connected());
        pump();
        assert(has(MessageType::status));
        messages.clear();
    }
    void read() {
        if (!helper.connected()) return;
        std::vector<Message> next;
        (void)helper.receive(next);
        for (auto &message : next) messages.push_back(std::move(message));
    }
    void pump(double elapsed = 0) {
        manual_time += elapsed;
        assert(service->poll());
        read();
    }
    bool has(uint32_t type) const {
        return std::any_of(messages.begin(), messages.end(), [=](const Message &m) { return m.type == type; });
    }
    Message take(uint32_t type) {
        read();
        auto found = std::find_if(messages.begin(), messages.end(), [=](const Message &m) { return m.type == type; });
        if (found == messages.end()) std::cerr << "missing message type " << type << " at " << manual_time << "\n";
        assert(found != messages.end());
        Message result = std::move(*found);
        messages.erase(found);
        return result;
    }
    void context(uint32_t modifiers = 0, bool ready = true) {
        assert(helper.send(MessageType::context, bytes(ContextWire{modifiers, ready ? 1u : 0u})));
        pump();
    }
    std::string propose(std::string_view yaml) {
        assert(helper.send(MessageType::configure, yaml));
        pump();
        return config_revision(yaml);
    }
    void activate(std::string_view yaml) {
        context();
        const auto revision = propose(yaml);
        assert(take(MessageType::prepare).payload == revision);
        assert(helper.send(MessageType::prepared, revision));
        pump();
        assert(take(MessageType::activated).payload == revision);
        messages.clear();
    }
    void report(uint8_t buttons, int x = 0, int y = 0, int wheel = 0, int pan = 0) {
        const uint8_t packet[] = {buttons, 0, uint8_t(x), uint8_t(x >> 8),
            uint8_t(y), uint8_t(y >> 8), uint8_t(wheel), uint8_t(pan)};
        assert(service->report(packet, sizeof(packet)));
        read();
        assert(!packets.empty());
    }
    void buttons(uint8_t expected) const {
        assert(!packets.empty() && packets.back()[0] == expected);
    }
    Effect effect(ActionType action, Phase phase = Phase::once) {
        Effect value;
        assert(unpack_effect(take(MessageType::effect).payload, value));
        assert(value.action.type == action && value.phase == phase);
        return value;
    }
};

void native_without_helper() {
    Harness h;
    for (unsigned mask = 0; mask < 32; ++mask) {
        h.report(mask, 30000, -32000, -2, 3);
        h.buttons(mask);
        const auto &p = h.packets.back();
        assert(p[2] == uint8_t(30000) && p[3] == uint8_t(30000 >> 8));
        assert(p[4] == uint8_t(-32000) && p[5] == uint8_t(-32000 >> 8));
        assert(p[6] == uint8_t(-2) && p[7] == 3);
    }
    const uint8_t invalid[] = {32, 0, 0, 0, 0, 0, 0, 0};
    const auto before = h.packets.size();
    assert(!h.service->report(invalid, sizeof(invalid)) && h.packets.size() == before);
    assert(!h.service->report(nullptr, 0));
}

void configuration_waits_for_physical_release() {
    Harness h; h.connect(); h.context();
    h.report(4); h.buttons(4);
    const auto revision = h.propose(click_config);
    assert(!h.has(MessageType::prepare) && !h.has(MessageType::activated));
    h.report(4, 10); h.buttons(4);
    h.report(0); h.pump();
    assert(h.take(MessageType::prepare).payload == revision);
    h.report(4); h.buttons(4); // Native during prepare/commit pause.
    assert(h.helper.send(MessageType::prepared, revision)); h.pump();
    assert(!h.has(MessageType::activated));
    h.report(0); h.pump();
    assert(h.take(MessageType::activated).payload == revision);
    h.report(4); h.buttons(0); h.effect(ActionType::back);
    h.report(0); assert(!h.has(MessageType::effect));
}

void effects_scroll_and_modifiers() {
    Harness h; h.connect();
    h.activate("version: 1\nbindings:\n"
        "- {button: middle, trigger: click, action: back}\n"
        "- {button: middle, trigger: click, modifiers: [command], action: forward}\n");
    h.context(command);
    h.report(4, 100, -100, 2, -1); h.buttons(0);
    h.effect(ActionType::forward);
    ScrollWire scroll_value{};
    assert(unpack(h.take(MessageType::scroll).payload, scroll_value));
    assert(scroll_value.vertical == 2 && scroll_value.horizontal == -1 && scroll_value.modifiers == command);
    assert(h.packets.back()[6] == 0 && h.packets.back()[7] == 0);
    h.report(0); h.context(shift);
    h.report(4); h.effect(ActionType::back); h.report(0);
    // Only calls through this receiver service generate output/messages.
    const auto count = h.packets.size();
    h.messages.clear(); h.pump(.01);
    assert(h.packets.size() == count && !h.has(MessageType::effect) && !h.has(MessageType::scroll));
}

void disabled_scroll_enhancements_keep_native_wheel() {
    Harness h; h.connect();
    h.activate("version: 1\nbindings: []\nscroll: {smooth: false, reverse: false, horizontal_modifier: false, zoom_modifier: false}\n");
    h.context(command | shift);
    h.report(4, 19, -23, 3, -2); h.buttons(4);
    const auto &packet = h.packets.back();
    assert(packet[6] == 3 && packet[7] == uint8_t(-2));
    assert(!h.has(MessageType::effect) && !h.has(MessageType::scroll));
    h.report(0);
}

void invalid_update_keeps_active_and_busy_pending() {
    Harness h; h.connect(); h.activate(click_config);
    const auto invalid = h.propose("version: 1\nscroll: {speed: 99}\n");
    assert(h.take(MessageType::rejected).payload.starts_with(invalid + "\n"));
    assert(!h.has(MessageType::prepare));
    h.report(4); h.effect(ActionType::back); h.report(0);
    // One in-flight proposal remains authoritative; a conflicting proposal is
    // rejected explicitly rather than invalidating a prepare acknowledgement.
    h.report(1);
    const auto first = h.propose(native_config);
    const auto second = h.propose("version: 1\nbindings: [{button: middle, trigger: click, action: forward}]\n");
    const auto rejected = h.take(MessageType::rejected).payload;
    assert(rejected.starts_with(second + "\n") && rejected.find("pending") != std::string::npos);
    assert(!h.has(MessageType::prepare));
    h.report(0); h.pump();
    assert(h.take(MessageType::prepare).payload == first);
    assert(h.helper.send(MessageType::prepared, first)); h.pump();
    assert(h.take(MessageType::activated).payload == first);
    h.report(4); h.buttons(4); assert(!h.has(MessageType::effect)); h.report(0);
}

void disconnect_during_gesture() {
    Harness h; h.connect(); h.activate(drag_config);
    h.report(5); h.buttons(1); // Native left plus pending consuming middle.
    h.report(5, 20); h.effect(ActionType::mission_control_spaces, Phase::begin);
    h.helper.close(); h.pump();
    h.report(5, 8, -9, 1); h.buttons(1);
    assert(h.packets.back()[6] == 1); // Future wheel falls back to native.
    h.report(1); h.buttons(1);
    h.report(0); h.buttons(0);
    h.report(4); h.buttons(4); // Suppression ends only after physical release.
    h.report(0); h.buttons(0);
}

void native_swap_and_collisions_survive_disconnect() {
    {
        Harness h; h.connect();
        h.activate("version: 1\nbuttons: {middle: {mode: button, target: front_side}, front_side: {mode: button, target: middle}}\nbindings: []\n");
        h.report(4); h.buttons(16);
        h.report(20); h.buttons(20);
        h.helper.close(); h.pump();
        h.report(20, 30); h.buttons(20);
        h.report(16); h.buttons(4);
        h.report(0); h.buttons(0);
    }
    {
        Harness h; h.connect();
        h.activate("version: 1\nbuttons: {rear_side: {mode: button, target: middle}, front_side: {mode: button, target: middle}}\nbindings: []\n");
        h.report(8); h.buttons(4); h.report(24); h.buttons(4);
        h.helper.close(); h.pump();
        h.report(16); h.buttons(4);
        h.report(20); h.buttons(4); // Unmapped physical middle collides too.
        h.report(4); h.buttons(4);
        h.report(0); h.buttons(0);
    }
}

void permission_loss_and_regrant() {
    Harness h; h.connect(); h.activate(drag_config);
    h.report(5); h.report(5, 20); h.effect(ActionType::mission_control_spaces, Phase::begin);
    h.context(0, false);
    h.effect(ActionType::mission_control_spaces, Phase::cancel);
    h.report(5); h.buttons(1);
    h.context(0, true); h.report(5, 2); h.buttons(1);
    h.report(1); h.buttons(1);
    h.report(0); h.buttons(0); h.pump();
    h.report(4); h.buttons(0);
    h.report(0); h.effect(ActionType::back);
}

void native_mapping_belongs_to_console_user() {
    constexpr std::string_view swap =
        "version: 1\nbuttons: {middle: {mode: button, target: front_side}, front_side: {mode: button, target: middle}}\nbindings: []\n";
    {
        Harness h; h.connect(); h.activate(swap);
        h.report(0);
        manual_authority = getuid() + 1;
        h.pump(.11);
        assert(!h.helper.connected());
        h.report(4); h.buttons(4); // A new user's middle uses identity output.
        h.report(0); h.buttons(0);
        h.report(16); h.buttons(16);
        h.report(0); h.buttons(0);
    }
    {
        Harness h; h.connect(); h.activate(swap);
        h.report(4); h.buttons(16); // Old user's middle holds native front-side.
        manual_authority = getuid() + 1;
        h.pump(.11);
        assert(!h.helper.connected());
        h.report(4, 10); h.buttons(16); // Preserve the existing target/drag.
        h.report(20); h.buttons(16); // New front-side press uses identity, ORs its hold.
        h.report(16); h.buttons(16); // Old source release cannot release the new source.
        h.report(0); h.buttons(0);
        h.report(4); h.buttons(4); // Released old source no longer retains its target.
        h.report(0); h.buttons(0);
    }
    {
        Harness h; h.connect(); h.activate(swap);
        h.report(4); h.buttons(16);
        h.helper.close(); h.pump(); // Same user's helper loss keeps native policy.
        h.report(0); h.buttons(0);
        h.report(4); h.buttons(16);
        h.report(0);
        manual_authority = getuid() + 1;
        h.pump(.11); // Ownership must survive disconnect so the switch is detected.
        h.report(4); h.buttons(4);
        h.report(0);
    }
}

void timeout_and_console_authority() {
    {
        Harness h; h.connect(); h.activate(click_config);
        h.report(1); h.buttons(1);
        h.pump(2.1);
        assert(!h.helper.connected());
        h.report(1); h.buttons(1); h.report(0); h.buttons(0);
        h.report(4); h.buttons(4); h.report(0);
    }
    {
        Harness h; h.connect(); h.activate(click_config);
        manual_authority = getuid() + 1;
        h.pump(.11);
        assert(!h.helper.connected());
        h.report(4); h.buttons(4);
        // Same filesystem owner cannot authenticate as the new console user.
        h.helper = LocalChannel::connect(h.path, getuid());
        assert(h.helper.connected()); h.pump(.11);
        assert(!h.helper.connected());
    }
}
} // namespace
int main() {
    @autoreleasepool {
        native_without_helper(); configuration_waits_for_physical_release();
        effects_scroll_and_modifiers(); disabled_scroll_enhancements_keep_native_wheel();
        invalid_update_keeps_active_and_busy_pending();
        disconnect_during_gesture(); native_swap_and_collisions_survive_disconnect();
        permission_loss_and_regrant(); native_mapping_belongs_to_console_user(); timeout_and_console_authority();
    }
    std::cout << "input service tests passed (real local IPC; fake pointer sink; no event injection)\n";
}
