// SPDX-License-Identifier: MIT
// Bounded process-cost benchmark. Real local framing; no USB, virtual driver,
// desktop effects, TCC prompt or event injection. Run as the ordinary user.
#import <Foundation/Foundation.h>
#include "../src/input_service.hpp"
#include "../src/input_wire.hpp"
#include "../src/local_channel.hpp"
#include "../src/report.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <iomanip>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>
#include <unistd.h>

using namespace mc203se;
using namespace mc203se::input;
namespace {
constexpr unsigned reports = 32768, rounds = 3, cadence = 8;
constexpr std::array<uint8_t, 8> buttons = {0, 3, 0, 4, 0, 8, 16, 0};
using Raw = std::array<uint8_t, 8>;
void check(bool value, const char *reason) { if (!value) throw std::runtime_error(reason); }
double manual_time = 1000;
double clock_now() { return manual_time; }
uid_t authority_now() { return getuid(); }
struct Totals {
    uint64_t frames = 0, packets = 0, buttons = 0;
    int64_t x = 0, y = 0, wheel = 0, pan = 0, weighted_x = 0, weighted_y = 0;
    int64_t weighted_wheel = 0, weighted_pan = 0;
};
struct Probe { InputGate gate; Totals totals; };
Probe *probe = nullptr;
// Both paths pay the same sink call boundary; splitting/checksumming is not
// inlined away from the direct baseline while remaining indirect in the service.
[[clang::noinline]] bool counting_sink(const uint8_t *data, size_t size) {
    SplitReport split;
    check(probe && probe->gate.convert(data, size, split) == FrameResult::send,
          "pointer sink rejected a frame");
    auto &t = probe->totals;
    ++t.frames;
    for (unsigned i = 0; i < split.count; ++i) {
        const auto p = split.packet(i);
        check(p.x >= -127 && p.x <= 127 && p.y >= -127 && p.y <= 127 &&
              p.wheel >= -127 && p.wheel <= 127 && p.pan >= -127 && p.pan <= 127,
              "fragment outside virtual-HID axis bounds");
        ++t.packets;
        t.buttons += p.buttons * t.packets;
        t.x += p.x; t.y += p.y; t.wheel += p.wheel; t.pan += p.pan;
        t.weighted_x += p.x * int64_t(t.packets);
        t.weighted_y += p.y * int64_t(t.packets);
        t.weighted_wheel += p.wheel * int64_t(t.packets);
        t.weighted_pan += p.pan * int64_t(t.packets);
    }
    return true;
}
enum class Mode { direct, no_helper, identity, swap, defaults };
const char *name(Mode mode) {
    switch (mode) {
    case Mode::direct: return "direct decoder/split";
    case Mode::no_helper: return "service/no helper";
    case Mode::identity: return "service/native identity";
    case Mode::swap: return "service/native swap";
    case Mode::defaults: return "service/default click+scroll";
    }
    throw std::runtime_error("unknown benchmark mode");
}
constexpr std::string_view native_scroll =
    "scroll: {smooth: false, reverse: false, horizontal_modifier: false, zoom_modifier: false}\n";
std::string configuration(Mode mode) {
    if (mode == Mode::defaults) return "version: 1\n";
    const char *mapping = mode == Mode::swap ?
        "buttons: {middle: {mode: button, target: front_side}, front_side: {mode: button, target: middle}}\n" :
        "buttons: {rear_side: {mode: passthrough}, front_side: {mode: passthrough}}\n";
    return "version: 1\n" + std::string(mapping) + "bindings: []\n" + std::string(native_scroll);
}
struct Messages {
    uint64_t back = 0, forward = 0, scroll = 0, status = 0;
    int64_t vertical = 0, horizontal = 0;
};
struct Harness {
    std::string directory;
    Probe output;
    std::unique_ptr<InputService> service;
    LocalChannel helper;
    Messages messages;
    std::string prepare_revision;
    bool activated = false;
    explicit Harness(Mode mode) {
        check(!probe, "benchmark sinks must run sequentially");
        probe = &output;
        manual_time = 1000;
        try {
            if (mode == Mode::direct) return;
            char path[] = "/tmp/mc203se-benchmark-XXXXXX";
            const char *created = mkdtemp(path);
            check(created, "cannot create private benchmark directory");
            directory = created;
            const auto socket = directory + "/control.sock";
            service = std::make_unique<InputService>(counting_sink,
                InputService::Options{socket, authority_now, clock_now});
            if (mode == Mode::no_helper) return;
            helper = LocalChannel::connect(socket, getuid());
            check(helper.connected(), "cannot connect benchmark helper");
            pump();
            check(messages.status >= 1, "helper authentication/status exchange failed");
            context(0);
            check(helper.send(MessageType::configure, configuration(mode)), "configuration send failed");
            pump();
            check(!prepare_revision.empty(), "configuration prepare acknowledgement missing");
            check(helper.send(MessageType::prepared, prepare_revision), "configuration commit send failed");
            pump();
            check(activated, "configuration activation acknowledgement missing");
            messages = {};
        } catch (...) { cleanup(); throw; }
    }
    ~Harness() { cleanup(); }
    void cleanup() {
        helper.close(); service.reset(); probe = nullptr;
        if (!directory.empty() && rmdir(directory.c_str())) std::abort();
    }
    void context(uint32_t modifiers) {
        check(helper.send(MessageType::context, bytes(ContextWire{modifiers, 1})), "context send failed");
    }
    void drain() {
        if (!helper.connected()) return;
        std::vector<Message> incoming;
        check(helper.receive(incoming), "benchmark helper disconnected");
        for (const auto &message : incoming) {
            switch (message.type) {
            case MessageType::status: ++messages.status; break;
            case MessageType::prepare: prepare_revision = message.payload; break;
            case MessageType::activated:
                check(message.payload == prepare_revision, "activation revision mismatch");
                activated = true; break;
            case MessageType::effect: {
                Effect value;
                check(unpack_effect(message.payload, value) && value.phase == Phase::once,
                      "invalid effect framing/phase");
                if (value.action.type == ActionType::back && value.button == Button::rear_side) ++messages.back;
                else if (value.action.type == ActionType::forward && value.button == Button::front_side) ++messages.forward;
                else check(false, "unexpected desktop action");
                break;
            }
            case MessageType::scroll: {
                ScrollWire value{};
                check(unpack(message.payload, value), "invalid scroll framing");
                check((value.vertical == 1 && value.horizontal == 0) ||
                      (value.vertical == -1 && value.horizontal == 1), "unexpected scroll contents");
                ++messages.scroll;
                messages.vertical += value.vertical; messages.horizontal += value.horizontal;
                break;
            }
            default: check(false, "unexpected helper message");
            }
        }
    }
    void pump() {
        @autoreleasepool {
            check(service->poll(), "input-service poll failed");
            drain();
        }
    }
};
std::vector<Raw> stream(bool large) {
    std::vector<Raw> result;
    result.reserve(reports);
    const int x = large ? 32767 : 13, y = large ? -32768 : -9;
    for (unsigned i = 0; i < reports; ++i) {
        const unsigned phase = i % buttons.size();
        const int wheel = phase == 2 ? 1 : phase == 7 ? -1 : 0;
        result.push_back({buttons[phase], 0, uint8_t(x), uint8_t(x >> 8),
            uint8_t(y), uint8_t(y >> 8), uint8_t(wheel), uint8_t(phase == 7)});
    }
    return result;
}
uint8_t expected_buttons(uint8_t physical, Mode mode) {
    if (mode == Mode::defaults) return physical & uint8_t(~(8u | 16u));
    if (mode == Mode::swap) return uint8_t((physical & ~(4u | 16u)) |
        ((physical & 4u) << 2) | ((physical & 16u) >> 2));
    return physical;
}
void validate(const Harness &h, Mode mode, bool large, const Totals *baseline) {
    const auto &t = h.output.totals;
    const uint64_t fragments = large ? 259 : 1, cycles = reports / buttons.size();
    check(t.frames == reports && t.packets == reports * fragments, "frame/fragment count mismatch");
    check(t.x == int64_t(reports) * (large ? 32767 : 13) &&
          t.y == int64_t(reports) * (large ? -32768 : -9), "displacement was lost");
    uint64_t button_checksum = 0;
    int64_t wheel_checksum = 0, pan_checksum = 0;
    for (uint64_t i = 0; i < reports; ++i) {
        const unsigned phase = i % buttons.size();
        const uint64_t weights = fragments * (2 * i * fragments + fragments + 1) / 2;
        button_checksum += expected_buttons(buttons[phase], mode) * weights;
        // +/-1 wheel/pan steps occur in the last fragment of a balanced split.
        if (mode != Mode::defaults) {
            if (phase == 2) wheel_checksum += int64_t((i + 1) * fragments);
            if (phase == 7) {
                wheel_checksum -= int64_t((i + 1) * fragments);
                pan_checksum += int64_t((i + 1) * fragments);
            }
        }
    }
    check(t.buttons == button_checksum, "native button checksum mismatch");
    check(t.wheel == 0 && t.pan == (mode == Mode::defaults ? 0 : int64_t(cycles)) &&
          t.weighted_wheel == wheel_checksum && t.weighted_pan == pan_checksum,
          "native wheel/pan checksum mismatch");
    if (baseline) check(t.weighted_x == baseline->weighted_x && t.weighted_y == baseline->weighted_y,
                        "movement fragments differ from the direct path");
    check(h.messages.back == (mode == Mode::defaults ? cycles : 0) &&
          h.messages.forward == (mode == Mode::defaults ? cycles : 0) &&
          h.messages.scroll == (mode == Mode::defaults ? 2 * cycles : 0), "helper message count mismatch");
    check(h.messages.vertical == 0 && h.messages.horizontal == (mode == Mode::defaults ? int64_t(cycles) : 0),
          "helper scroll displacement mismatch");
}
struct Sample { double nanoseconds; Totals output; Messages messages; };
Sample measure(Mode mode, bool large, const std::vector<Raw> &input, const Totals *baseline) {
    Harness harness(mode);
    const auto start = std::chrono::steady_clock::now();
    for (unsigned i = 0; i < input.size(); ++i) {
        const auto &raw = input[i];
        if (mode == Mode::direct) {
            check(counting_sink(raw.data(), raw.size()), "direct sink failed");
            continue;
        }
        manual_time = 1000 + double(i + 1) / 1000;
        if (harness.helper.connected() && i % 500 == 0)
            harness.context((i / 500) & 1 ? command : shift);
        check(harness.service->report(raw.data(), raw.size()), "input-service report failed");
        // Match a 1 kHz synthetic report stream with a 125 Hz control/helper
        // pump. Context refreshes, status serialization and draining are timed.
        if ((i + 1) % cadence == 0) harness.pump();
    }
    const auto end = std::chrono::steady_clock::now();
    validate(harness, mode, large, baseline);
    return {std::chrono::duration<double, std::nano>(end - start).count(),
            harness.output.totals, harness.messages};
}
} // namespace
int main() {
    @autoreleasepool {
        try {
            check(getuid() != 0, "run the benchmark as an ordinary user, without sudo");
            std::cout << "Process cost only: " << reports << " reports/round, " << rounds
                << " measured rounds after one warmup per case; wall-time median shown. Fake clock/console; real local sockets/framing.\n"
                << "Includes common InputGate/SplitReport counting sink and 125 Hz service/helper pump;\n"
                << "excludes setup/configuration, USB, Karabiner, real console/clock queries, desktop effects,\n"
                << "OS event delivery and application delivery. Scheduling noise remains in wall time.\n"
                << "This is not end-to-end input latency.\n";
            std::cout << "movement,case,ns/report,vs-direct,fragments,effects,scroll-messages\n";
            for (bool large : {false, true}) {
                const auto input = stream(large);
                Totals baseline;
                double direct_ns = 0;
                for (auto mode : {Mode::direct, Mode::no_helper, Mode::identity, Mode::swap, Mode::defaults}) {
                    (void)measure(mode, large, input, mode == Mode::direct ? nullptr : &baseline);
                    std::array<Sample, rounds> samples;
                    for (auto &sample : samples) sample = measure(mode, large, input, mode == Mode::direct ? nullptr : &baseline);
                    std::sort(samples.begin(), samples.end(), [](const Sample &a, const Sample &b) {
                        return a.nanoseconds < b.nanoseconds;
                    });
                    const auto &median = samples[rounds / 2];
                    if (mode == Mode::direct) { baseline = median.output; direct_ns = median.nanoseconds; }
                    std::cout << (large ? "signed16-extremes" : "ordinary") << ',' << name(mode) << ','
                        << std::fixed << std::setprecision(2) << median.nanoseconds / reports << ','
                        << median.nanoseconds / direct_ns << ',' << median.output.packets << ','
                        << median.messages.back + median.messages.forward << ',' << median.messages.scroll << '\n';
                }
            }
            std::cout << "All report counts, displacement totals, fragment checksums and helper message counts passed.\n";
        } catch (const std::exception &error) {
            std::cerr << "benchmark failed: " << error.what() << '\n'; return 1;
        }
    }
}
