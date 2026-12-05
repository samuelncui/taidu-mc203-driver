// Exercise the production session/response boundary with an in-memory sender.
// Never construct Backend: no dispatcher, socket, HID, USB or injected input.
#include "../src/virtual_mouse_backend.cpp"

#include <array>
#include <cstdlib>
#include <iostream>
#include <thread>

namespace {
unsigned checks = 0;
void check(bool condition, const char *message) {
  ++checks;
  if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}
using Frame = std::array<uint8_t, 8>;
Frame frame(unsigned buttons, int x = 0, int y = 0) {
  return {uint8_t(buttons), uint8_t(buttons >> 8), uint8_t(x), uint8_t(unsigned(x) >> 8),
          uint8_t(y), uint8_t(unsigned(y) >> 8), 0, 0};
}
struct FakeWire {
  struct Sent { Buffer bytes; Completion complete; };
  std::vector<Sent> sent;
  Send sender() { return [this](const Buffer &bytes, Completion complete) { sent.push_back({bytes, std::move(complete)}); }; }
  void respond(size_t index, const Buffer &bytes = {}) {
    auto callback = std::move(sent.at(index).complete);
    callback({}, std::make_shared<Buffer>(bytes));
  }
  Request command(size_t index) const { return Request(sent.at(index).bytes.at(2)); }
};
std::shared_ptr<State> connected() {
  auto state = std::make_shared<State>();
  state->connected = true;
  state->message_locked({uint8_t(Response::driver_activated), 1, uint8_t(Response::driver_connected), 1,
                         uint8_t(Response::driver_version_mismatched), 0});
  return state;
}
void ready(const std::shared_ptr<State> &state) {
  state->message_locked({uint8_t(Response::virtual_hid_pointing_ready), 1});
}
bool report(Session &session, const Frame &input) { return session.report(input.data(), input.size()); }
} // namespace

int main() {
  if (getuid() == 0 || geteuid() == 0) { std::cerr << "Offline tests require an ordinary user.\n"; return 2; }
  check(!native_mouse_ready() && !native_mouse_report(nullptr, 8), "closed public API rejects input");
  check(!native_mouse_start(), "non-root open rejected without constructing transport");
  native_mouse_close();
  check(!native_mouse_start(), "closed/retried non-root open remains side-effect free");

  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    const auto now = Clock::now();
    session.initialize_if_needed(now);
    check(wire.sent.size() == 1, "driver availability starts asynchronous pointing initialization");
    wire.respond(0, {uint8_t(Response::virtual_hid_pointing_ready), 0});
    state->message_locked({uint8_t(Response::driver_connected), 0});
    session.initialize_if_needed(now + std::chrono::seconds(1));
    check(wire.sent.size() == 1, "driver unavailable does not submit initialization");
    state->message_locked({uint8_t(Response::driver_connected), 1});
    session.initialize_if_needed(now + std::chrono::seconds(1));
    check(wire.sent.size() == 2, "driver recovery retries incomplete initialization");
    session.initialize_if_needed(now + std::chrono::milliseconds(1500));
    check(wire.sent.size() == 2, "initialization retry is bounded to once per second");
    wire.respond(1, {uint8_t(Response::virtual_hid_pointing_ready), 1});
    session.initialize_if_needed(now + std::chrono::seconds(3));
    check(state->ready && wire.sent.size() == 2, "ready pointing device stops initialization retries");
  }

  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    check(!state->ready, "driver connection alone does not mean pointing ready");
    check(!report(session, frame(0)), "reports blocked before initialization/readiness");
    session.initialize();
    check(wire.command(0) == Request::virtual_hid_pointing_initialize, "only pointing initialized");
    wire.respond(0);
    check(!state->ready, "initialize enqueue response does not mean pointing ready");
    ready(state);
    check(state->ready, "all handshake status fields gate readiness");
    check(report(session, frame(31, -32768, 32767)), "first full-range held input submits immediately");
    check(wire.sent.size() == 260 && state->pending == 259, "worst frame has exactly259 packets");
    uint32_t buttons = 0;
    std::memcpy(&buttons, wire.sent[1].bytes.data() + 3, 4);
    check(buttons == 31, "pointing wire mask preserves five buttons");
    check(wire.sent[1].bytes[0] == 7 && wire.sent[1].bytes[1] == 0, "protocol7 prefix matches official ABI");
    for (size_t i = 1; i < wire.sent.size(); ++i) wire.respond(i);
    check(state->pending == 0 && state->daemon_responses == 260, "enqueue responses retire pending budget");
    check(report(session, frame(0)), "release after side buttons accepted");
    session.close(std::chrono::milliseconds(0));
    check(wire.command(wire.sent.size() - 1) == Request::virtual_hid_pointing_terminate, "close terminates only pointing");
    check(!report(session, frame(0)), "closed session cannot submit");
    const auto before = wire.sent.size();
    session.close(std::chrono::milliseconds(0));
    check(wire.sent.size() == before, "close idempotent");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    check(report(session, frame(0)), "button test accepts zero input"); wire.respond(1);
    check(report(session, frame(31, 128)), "all five buttons submit");
    uint32_t buttons = 0;
    std::memcpy(&buttons, wire.sent[2].bytes.data() + 3, 4);
    check(buttons == 31, "official pointing report preserves the five buttons");
    std::memcpy(&buttons, wire.sent[3].bytes.data() + 3, 4);
    check(buttons == 31, "split motion fragments retain all buttons");
    check(!report(session, frame(32)) && state->failed, "a sixth button fails the session");
    session.close(std::chrono::milliseconds(0));
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    check(report(session, frame(0)), "queue test accepts zero input"); wire.respond(1);
    check(report(session, frame(1, -32768)), "259 fragment frame fits budget");
    const auto before = wire.sent.size();
    check(!report(session, frame(0, 32767)), "whole next frame rejected when259 slots unavailable");
    check(wire.sent.size() == before && state->pending == 259, "overflow emits no partial frame or spurious release");
    session.close(std::chrono::milliseconds(0));
    check(wire.sent.size() == before + 2, "failed session reserves cleanup zero and terminate");
    PointingReport zero;
    check(std::memcmp(wire.sent[before].bytes.data() + 3, &zero, sizeof(zero)) == 0, "cleanup report releases every button");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    for (size_t i = 0; i < max_pending; ++i) check(report(session, frame(0)), "512 pending submissions bounded");
    check(!report(session, frame(0)), "513th unresolved request fails session");
    session.close(std::chrono::milliseconds(0));
    check(state->high_water == max_pending + 2, "cleanup available at exact queue capacity");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    check(report(session, frame(0)), "transport failure test accepts zero input");
    auto callback = std::move(wire.sent[1].complete);
    callback(asio::error::connection_reset, nullptr);
    check(state->failed && !state->ready && !report(session, frame(0)), "request failure permanently disables session");
  }
  {
    auto state = connected();
    unsigned calls = 0;
    bool fail = false;
    Session session(state, [&](const Buffer &, Completion callback) {
      ++calls;
      if (fail) callback(asio::error::connection_reset, nullptr);
      else callback({}, std::make_shared<Buffer>());
    });
    session.initialize(); ready(state);
    check(report(session, frame(0)), "synchronous callback does not deadlock session");
    fail = true;
    check(!report(session, frame(1, -32768)) && calls == 3,
          "transport failure during split stops remaining fragments");
  }
  {
    auto state = connected();
    Session session(state, [&](const Buffer &bytes, Completion callback) {
      Buffer response;
      if (Request(bytes.at(2)) == Request::virtual_hid_pointing_terminate)
        response = {uint8_t(Response::virtual_hid_pointing_ready), 0};
      callback({}, std::make_shared<Buffer>(response));
    });
    session.initialize(); ready(state);
    session.close(std::chrono::milliseconds(0));
    check(state->termination_acked && state->pointing == false,
          "close observes daemon response plus fresh not-ready update");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    check(!session.report(nullptr, 8) && state->failed, "bad raw frame permanently fails runtime session");
    session.close(std::chrono::milliseconds(0));
    check(wire.sent.size() == 3, "invalid raw frame still permits release and teardown");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize();
    session.close(std::chrono::milliseconds(0));
    for (auto &sent : wire.sent) sent.complete(asio::error::operation_aborted, nullptr);
    check(!state->failed && state->pending == 0,
          "shutdown request cancellation does not invent a runtime failure");
  }
  for (const Buffer &malformed : {Buffer{1}, Buffer{255, 1}, Buffer{1, 2}}) {
    auto state = connected();
    state->message_locked(malformed);
    check(state->failed, "malformed status rejected");
  }
  {
    auto state = connected();
    state->message_locked({uint8_t(Response::driver_version_mismatched), 1});
    check(state->failed && !state->ready, "mismatched driver never becomes ready");
  }
  {
    FakeWire wire;
    auto state = connected();
    {
      Session session(state, wire.sender());
      session.initialize();
    }
    state.reset();
    wire.respond(0);
    check(true, "late response after session/state destruction safely ignored");
  }
  {
    // Pause a report's sender, then concurrently request close. The production
    // operation mutex must keep cleanup after the complete split input.
    FakeWire wire;
    auto state = connected();
    std::mutex mutex;
    std::condition_variable condition;
    bool block = false, entered = false, proceed = false;
    Session session(state, [&](const Buffer &bytes, Completion callback) {
      std::unique_lock lock(mutex);
      if (block) {
        entered = true; condition.notify_all();
        condition.wait(lock, [&] { return proceed; });
      }
      wire.sent.push_back({bytes, std::move(callback)});
    });
    session.initialize(); wire.respond(0); ready(state);
    check(report(session, frame(0)), "concurrency session accepts zero input"); wire.respond(1);
    block = true;
    bool accepted = false;
    std::thread writer([&] { accepted = report(session, frame(1, 128)); });
    {
      std::unique_lock lock(mutex);
      check(condition.wait_for(lock, std::chrono::seconds(2), [&] { return entered; }),
            "concurrent writer reaches sender within deadline");
    }
    std::thread closer([&] { session.close(std::chrono::milliseconds(0)); });
    {
      std::lock_guard lock(mutex);
      proceed = true; condition.notify_all();
    }
    writer.join(); closer.join();
    check(accepted && wire.sent.size() == 6, "concurrent close follows both motion fragments");
    check(wire.command(5) == Request::virtual_hid_pointing_terminate && !state->ready, "concurrent close ends in terminate");
  }
  {
    FakeWire wire;
    auto state = connected();
    Session session(state, wire.sender());
    session.initialize(); wire.respond(0); ready(state);
    check(report(session, frame(1)), "fresh backend session accepts held input");
    check(wire.sent.size() == 2, "held input reaches transport without a prior zero");
    session.close(std::chrono::milliseconds(0));
    check(wire.sent.size() == 4 && wire.command(2) == Request::post_pointing_input_report &&
          wire.command(3) == Request::virtual_hid_pointing_terminate,
          "close alone sends one release before termination");
    const PointingReport zero;
    check(std::memcmp(wire.sent[2].bytes.data() + 3, &zero, sizeof(zero)) == 0,
          "close clears held buttons and movement without a caller release");
  }
  std::cout << "PASS " << checks << " backend checks; fake transport only, no client/device construction.\n";
}
