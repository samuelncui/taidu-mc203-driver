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
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

using namespace mc203se;
using namespace mc203se::input;
namespace {
double manual_time = 1000;
uid_t manual_authority = 0;
std::vector<std::array<uint8_t, 8>> *captured = nullptr;
bool output_available = true;
double clock_now() { return manual_time; }
uid_t authority_now() { return manual_authority; }
bool sink(const uint8_t *data, size_t size) {
    assert(captured && size == 8);
    if (!output_available) return false;
    std::array<uint8_t, 8> packet;
    std::copy_n(data, size, packet.begin());
    captured->push_back(packet);
    return true;
}
constexpr std::string_view native_config = "version: 1\nbindings: []\nscroll: {smooth: false, reverse: false, horizontal_modifier: false, zoom_modifier: false}\napplications: []\n";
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
        output_available = true;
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
        telemetry_only(false);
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
    void context(bool ready = true) {
        assert(helper.send(MessageType::context, bytes(ContextWire{ready ? 1u : 0u})));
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
        telemetry_only(false);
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
    TargetReportWire target() {
        TargetReportWire packet{};
        assert(unpack(take(MessageType::target_report).payload, packet));
        assert(packet[1] == 0);
        return packet;
    }
    void telemetry_only(bool allow_reports = true) {
        read();
        for (const auto &message : messages) {
            if (message.type == MessageType::status) continue;
            assert(allow_reports && message.type == MessageType::target_report);
            TargetReportWire packet{};
            assert(unpack(message.payload, packet) && packet[1] == 0);
            // Every interleaved report must be an actual, complete sink frame.
            assert(std::find(packets.begin(), packets.end(), packet) != packets.end());
        }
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
    const auto before = h.packets.size();
    for (uint8_t bits : {uint8_t(32),uint8_t(64),uint8_t(128),uint8_t(255)}) {
        const uint8_t invalid[] = {bits, 0, 0, 0, 0, 0, 0, 0};
        assert(!h.service->report(invalid, sizeof(invalid)) && h.packets.size() == before);
    }
    const uint8_t padding[] = {0, 1, 0, 0, 0, 0, 0, 0};
    assert(!h.service->report(padding, sizeof(padding)) && h.packets.size() == before);
    assert(!h.service->report(padding, 7) && h.packets.size() == before);
    assert(!h.service->report(nullptr, 0));
}

void target_reports_preserve_bytes_and_skip_ordinary_motion() {
    Harness h; h.connect(); h.activate(native_config);
    h.report(0, -32768, 32767, -128, 127);
    const TargetReportWire extrema = {0, 0, 0, 128, 255, 127, 128, 127};
    assert(h.target() == extrema && h.packets.back() == extrema);
    h.report(0, 32767, -32768, 127, -128);
    h.report(0, 1, 1); h.report(0, 0, 0, 1, -1);
    assert(!h.has(MessageType::target_report));
    for (uint8_t buttons : {uint8_t(1), uint8_t(3), uint8_t(2), uint8_t(0)}) {
        h.report(buttons, 123, -456, 2, -3);
        assert(h.target() == h.packets.back());
        h.report(buttons, 50, -20, 1, 1);
        assert(!h.has(MessageType::target_report)); // Native hold motion is ordinary.
    }
    h.telemetry_only(false);
    // Readiness loss and a new enable both reset the baseline, even at idle.
    h.context(false); h.context(true);
    h.report(0); assert(h.target() == h.packets.back());
    h.report(0); assert(!h.has(MessageType::target_report));
}

void target_reports_use_mapped_buttons_and_marker_motion() {
    Harness h; h.connect();
    h.activate("version: 1\nbuttons: {front_side: {mode: button, target: middle}}\nbindings: [{button: middle, trigger: drag, action: mission_control_spaces}]\n");
    h.report(20, -32768, 32767, -128, 127);
    const TargetReportWire mapped = {36, 0, 0, 128, 255, 127, 128, 127};
    assert(h.target() == mapped && h.packets.back() == mapped);
    h.report(20, 32767, -32768, 127, -128);
    assert(h.target() == h.packets.back());
    h.report(20, 0, 0, 1, -1); h.report(20);
    assert(!h.has(MessageType::target_report));
    h.report(16); assert(h.target() == h.packets.back()); h.buttons(4);
    h.report(16, 1, 1); assert(!h.has(MessageType::target_report));
    h.report(0); assert(h.target() == h.packets.back());
    h.telemetry_only(false);
}

void system_pointer_reports_only_baseline_and_button_edges() {
    Harness h; h.connect();
    h.activate(std::string(drag_config) + "gestures: {motion_source: system_pointer}\n");
    const auto before = h.packets.size();
    h.report(0); assert(h.target() == h.packets.back()); // Baseline is required even at idle.
    h.report(4); assert(h.target() == h.packets.back()); h.buttons(32);
    for (unsigned i = 0; i < 1000; ++i) {
        const int x = int(i) - 500, y = 500 - int(i);
        const int wheel = i % 2 ? 127 : -128, pan = i % 2 ? -128 : 127;
        h.report(4, x, y, wheel, pan);
        const TargetReportWire native = {32, 0, uint8_t(x), uint8_t(x >> 8),
            uint8_t(y), uint8_t(y >> 8), uint8_t(wheel), uint8_t(pan)};
        assert(h.packets.back() == native);
        assert(h.packets.size() == before + 3 + i); // Every complete HID frame is forwarded.
        assert(!h.has(MessageType::target_report));
    }
    h.report(5, 10, -20); assert(h.target() == h.packets.back()); h.buttons(33);
    h.report(5, 20, -30); assert(!h.has(MessageType::target_report));
    h.report(4, 30, -40); assert(h.target() == h.packets.back()); h.buttons(32);
    h.report(0); assert(h.target() == h.packets.back()); h.buttons(0);
    assert(h.packets.size() == before + 1006);
    h.telemetry_only(false);
}

void target_reports_share_configuration_ordering() {
    Harness h; h.connect(); h.context();
    const auto first = h.propose(click_config);
    assert(h.take(MessageType::prepare).payload == first);
    assert(h.helper.send(MessageType::prepared, first)); h.pump();
    h.report(4); // Keep activated queued to verify its position before the frame.
    std::vector<uint32_t> ordered;
    for (const auto &message : h.messages) {
        if (message.type != MessageType::status) ordered.push_back(message.type);
    }
    assert((ordered == std::vector<uint32_t>{MessageType::activated, MessageType::target_report}));
    assert(h.take(MessageType::activated).payload == first);
    assert(h.target() == h.packets.back());
    const auto second = h.propose(native_config);
    assert(!h.has(MessageType::prepare));
    h.report(0); h.pump();
    ordered.clear();
    for (const auto &message : h.messages) {
        if (message.type != MessageType::status) ordered.push_back(message.type);
    }
    assert((ordered == std::vector<uint32_t>{MessageType::target_report, MessageType::prepare}));
    assert(h.target() == h.packets.back());
    assert(h.take(MessageType::prepare).payload == second);
    h.report(1); h.report(0); // Prepared pause sends no target reports.
    assert(!h.has(MessageType::target_report));
    assert(h.helper.send(MessageType::prepared, second)); h.pump();
    assert(h.take(MessageType::activated).payload == second);
    h.report(0); // New activation resets the already-zero output baseline.
    assert(h.target() == h.packets.back());
    h.telemetry_only(false);
}

void target_send_failure_recomputes_before_native_output() {
    {
        Harness h; h.connect(); h.activate(click_config);
        h.helper.close(); // No poll: the first report discovers EPIPE itself.
        h.report(5, -32768, 32767, -128, 127); h.buttons(1);
        assert(h.packets.size() == 1 && h.packets.back()[2] == 0 && h.packets.back()[3] == 128);
        assert(h.packets.back()[6] == 128 && h.packets.back()[7] == 127);
        h.report(5); h.buttons(1); // Newly swallowed middle cannot become native.
        h.report(4); h.buttons(0); // Left release remains balanced.
        h.report(0); h.report(4); h.buttons(4);
    }
    {
        Harness h; h.connect(); h.activate(drag_config);
        h.report(5); h.buttons(33); h.helper.close();
        const auto before = h.packets.size();
        h.report(5, 77, -88, 2, -3);
        assert(h.packets.size() == before + 2); // Immediate marker cleanup, then current motion.
        assert(h.packets[before][0] == 1); h.buttons(1);
        assert(h.packets.back()[2] == 77 && h.packets.back()[4] == uint8_t(-88));
        h.report(1); h.buttons(1); h.report(0); h.buttons(0);
    }
    {
        Harness h; h.connect();
        h.activate("version: 1\nbuttons: {front_side: {mode: button, target: middle}}\nbindings: [{button: middle, trigger: drag, action: mission_control_spaces}]\n");
        h.report(20); h.buttons(36); h.helper.close();
        h.report(20, 1); h.buttons(4); // Mapped native target holds through failed send.
        h.report(4); h.buttons(0); // Its source release ends only that native hold.
        h.report(0); h.report(16); h.buttons(4); // Same user's native mapping persists.
    }
}

void target_queue_exhaustion_preserves_native_holds() {
    Harness h; h.connect(); h.activate(drag_config);
    const int receive_bytes = 1024;
    assert(setsockopt(h.helper.descriptor(), SOL_SOCKET, SO_RCVBUF, &receive_bytes, sizeof(receive_bytes)) == 0);
    // Do not drain the helper. Both the kernel socket and LocalChannel's queue
    // are bounded; a slow helper must disable markers without delaying HID.
    const uint8_t held[] = {5, 0, 1, 0, 0, 0, 0, 0};
    bool failed_closed = false;
    for (unsigned i = 0; i < 100000; ++i) {
        assert(h.service->report(held, sizeof(held)));
        if (h.packets.back()[0] == 1) { failed_closed = true; break; }
        assert(h.packets.back()[0] == 33);
    }
    assert(failed_closed && h.packets.size() > 2);
    assert(h.packets[h.packets.size() - 2][0] == 1); // Marker cleanup preserves left.
    const uint8_t left[] = {1, 0, 0, 0, 0, 0, 0, 0};
    const uint8_t released[] = {0, 0, 0, 0, 0, 0, 0, 0};
    assert(h.service->report(left, sizeof(left))); h.buttons(1);
    assert(h.service->report(released, sizeof(released))); h.buttons(0);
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
    h.report(4); h.buttons(32); h.telemetry_only();
    h.report(0); h.telemetry_only();
}

void ordered_markers_motion_and_wheel() {
    Harness h; h.connect();
    h.activate("version: 1\nbindings:\n"
        "- {button: middle, trigger: click, action: back}\n"
        "- {button: middle, trigger: click, modifiers: [command], action: forward}\n");
    h.context();
    h.report(4, 100, -100, 2, -1); h.buttons(32);
    const auto &packet = h.packets.back();
    assert(packet[2] == 100 && packet[4] == uint8_t(-100));
    assert(packet[6] == 2 && packet[7] == uint8_t(-1));
    h.telemetry_only();
    h.report(0); h.context();
    h.report(4); h.buttons(32); h.report(0);
    const auto count = h.packets.size();
    h.messages.clear(); h.pump(.3);
    assert(h.packets.size() == count);
    h.telemetry_only();
}

void marker_sources_and_native_collisions() {
    {
        Harness h; h.connect();
        h.activate("version: 1\nbuttons: {front_side: {mode: button, target: middle}}\nbindings: [{button: middle, trigger: click, action: back}]\n");
        h.report(20); h.buttons(36); // Native middle target plus distinct marker 6.
        const auto count = h.packets.size();
        h.helper.close(); h.pump();
        assert(h.packets.size() == count + 1); h.buttons(4);
        h.report(20); h.buttons(4); // Marker release preserves the colliding native target.
        h.report(16); h.buttons(4);
        h.report(0); h.buttons(0); h.telemetry_only();
    }
    {
        Harness h; h.connect();
        h.activate("version: 1\nbindings: [{button: front_side, trigger: click, held: [{button: middle}, {button: rear_side}], action: back}]\n");
        h.report(28, -32768, 32767, -128, 127); h.buttons(224);
        h.report(12); h.buttons(96);
        h.report(8); h.buttons(64);
        h.report(0); h.buttons(0); h.telemetry_only();
    }
    {
        Harness h; h.connect();
        h.activate("version: 1\nbuttons: {middle: {mode: remap}}\nbindings: []\n");
        h.report(28); h.buttons(28); // Empty bindings leave unclaimed remap sources native.
        h.report(0); h.telemetry_only();
    }
}

void context_version_and_ready_gate_markers() {
    {
        Harness h; h.connect();
        const uint32_t malformed_context[] = {1};
        assert(h.helper.send(MessageType::configure, click_config));
        assert(h.helper.send(MessageType::context,
            std::string_view(reinterpret_cast<const char *>(malformed_context), sizeof(malformed_context))));
        h.pump();
        assert(!h.helper.connected() && !h.has(MessageType::prepare) && !h.has(MessageType::activated));
        h.report(4); h.buttons(4);
    }
    for (const auto invalid : {ContextWire{1, 1}, ContextWire{1, 2}, ContextWire{2, 3}}) {
        Harness h; h.connect();
        assert(h.helper.send(MessageType::context, bytes(invalid)));
        h.pump(); assert(!h.helper.connected());
        h.report(4); h.buttons(4);
    }
    {
        Harness h; h.connect(); h.activate(click_config);
        h.report(5); h.buttons(33);
        const TargetReportWire forged = {255, 0, 0, 0, 0, 0, 0, 0};
        assert(h.helper.send(MessageType::target_report, bytes(forged)));
        h.pump(); assert(!h.helper.connected()); h.buttons(1);
        h.report(5); h.buttons(1); // Target reports are receiver-to-helper only.
    }
    {
        Harness h; h.connect(); h.context(false);
        const auto revision = h.propose(click_config);
        assert(!h.has(MessageType::prepare));
        h.report(4); h.buttons(4); h.report(0);
        h.context(); assert(h.take(MessageType::prepare).payload == revision);
        h.report(4); h.buttons(4); // Prepared exchange alone cannot emit markers.
        h.report(0);
        assert(h.helper.send(MessageType::prepared, revision)); h.pump();
        assert(h.take(MessageType::activated).payload == revision);
        h.report(4); h.buttons(32); h.telemetry_only();
    }
}

void disabled_scroll_enhancements_keep_native_wheel() {
    Harness h; h.connect();
    h.activate(native_config);
    h.context();
    h.report(4, 19, -23, 3, -2); h.buttons(4);
    const auto &packet = h.packets.back();
    assert(packet[6] == 3 && packet[7] == uint8_t(-2));
    h.telemetry_only();
    h.report(0);
}

void invalid_update_keeps_active_and_busy_pending() {
    Harness h; h.connect(); h.activate(click_config);
    const auto invalid = h.propose("version: 1\nscroll: {pixels_per_step: 999}\n");
    assert(h.take(MessageType::rejected).payload.starts_with(invalid + "\n"));
    assert(!h.has(MessageType::prepare));
    h.report(4); h.buttons(32); h.telemetry_only(); h.report(0);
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
    h.report(4); h.buttons(4); h.telemetry_only(); h.report(0);
}

void directional_conflict_keeps_active() {
    Harness h; h.connect(); h.activate(native_config);
    const auto revision = h.propose(
        "version: 1\nbindings:\n"
        "- {button: middle, trigger: drag, action: mission_control_spaces}\n"
        "- {button: middle, trigger: drag, direction: up, action: mission_control}\n");
    const auto rejected = h.take(MessageType::rejected).payload;
    assert(rejected.starts_with(revision + "\n"));
    assert(rejected.find("$.bindings[0]") != std::string::npos);
    assert(rejected.find("$.bindings[1]") != std::string::npos);
    assert(!h.has(MessageType::prepare) && !h.has(MessageType::activated));
    // Native middle remains native, rather than becoming a remap marker.
    h.report(4); h.buttons(4); h.telemetry_only();
    h.report(0); h.buttons(0);
}

void disconnect_during_gesture() {
    Harness h; h.connect(); h.activate(drag_config);
    h.report(5); h.buttons(33); // Native left plus marker for consuming middle.
    h.report(5, 20); h.buttons(33); h.telemetry_only();
    const auto count = h.packets.size();
    h.helper.close(); h.pump();
    assert(h.packets.size() == count + 1); h.buttons(1); // Immediate marker release.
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

void stop_immediately_clears_markers() {
    Harness h; h.connect(); h.activate(click_config);
    h.report(5, 7, -8, 1, -1); h.buttons(33);
    const auto count = h.packets.size();
    h.service->stop(); h.read();
    assert(h.packets.size() == count + 1); h.buttons(1);
    for (size_t i = 1; i < 8; ++i) assert(h.packets.back()[i] == 0);
    h.report(5); h.buttons(1);
    h.report(0); h.report(4); h.buttons(4);
    h.telemetry_only();
}

void permission_loss_and_regrant() {
    Harness h; h.connect(); h.activate(drag_config);
    h.report(5); h.report(5, 20); h.buttons(33);
    const auto count = h.packets.size();
    h.context(false);
    assert(h.packets.size() == count + 1); h.buttons(1); h.telemetry_only();
    h.report(5); h.buttons(1);
    h.context(true); h.report(5, 2); h.buttons(1);
    h.report(1); h.buttons(1);
    h.report(0); h.buttons(0); h.pump();
    h.report(4); h.buttons(32);
    h.report(0); h.telemetry_only();
}
void marker_cleanup_output_failure_is_terminal() {
    Harness h; h.connect(); h.activate(click_config);
    h.report(5); h.buttons(33);
    output_available = false;
    h.helper.close();
    assert(!h.service->poll());
    const uint8_t release[] = {0, 0, 0, 0, 0, 0, 0, 0};
    assert(!h.service->report(release,sizeof(release)));
    output_available = true;
    assert(!h.service->poll());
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
        h.report(5); h.buttons(33);
        const auto count = h.packets.size();
        h.pump(2.1);
        assert(!h.helper.connected() && h.packets.size() == count + 1); h.buttons(1);
        h.report(5); h.buttons(1); h.report(0); h.buttons(0);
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
void control_socket_is_retried_without_output() {
    Harness h;
    h.service.reset();
    assert(chmod(h.directory.c_str(), 0777) == 0); // The listener refuses a shared directory.
    h.service = std::make_unique<InputService>(sink, InputService::Options{h.path, authority_now, clock_now});
    assert(chmod(h.directory.c_str(), 0700) == 0);
    h.pump(.5);
    assert(!LocalChannel::connect(h.path, getuid()).connected());
    h.pump(.6); // Retried about once a second; output never fails meanwhile.
    h.helper = LocalChannel::connect(h.path, getuid());
    assert(h.helper.connected());
    h.pump(.11);
    assert(h.has(MessageType::status) && h.packets.empty());
    h.report(1); h.buttons(1);
}
} // namespace
int main() {
    @autoreleasepool {
        native_without_helper(); configuration_waits_for_physical_release();
        target_reports_preserve_bytes_and_skip_ordinary_motion();
        target_reports_use_mapped_buttons_and_marker_motion();
        system_pointer_reports_only_baseline_and_button_edges();
        target_reports_share_configuration_ordering();
        target_send_failure_recomputes_before_native_output();
        target_queue_exhaustion_preserves_native_holds();
        ordered_markers_motion_and_wheel(); marker_sources_and_native_collisions();
        context_version_and_ready_gate_markers(); disabled_scroll_enhancements_keep_native_wheel();
        invalid_update_keeps_active_and_busy_pending(); directional_conflict_keeps_active();
        disconnect_during_gesture(); native_swap_and_collisions_survive_disconnect();
        stop_immediately_clears_markers(); permission_loss_and_regrant();
        marker_cleanup_output_failure_is_terminal();
        native_mapping_belongs_to_console_user(); timeout_and_console_authority();
        control_socket_is_retried_without_output();
    }
    std::cout << "input service tests passed (real local IPC; fake pointer sink; no event injection)\n";
}
