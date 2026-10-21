#include "virtual_mouse_backend.h"
#include "report.hpp"
#include "log.hpp"

#include <pqrs/karabiner/driverkit/driver_version.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_driver.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_service/constants.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_service/request.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_service/response.hpp>
#include <pqrs/karabiner/driverkit/client_protocol_version.hpp>
#include <pqrs/dispatcher.hpp>
#include <pqrs/unix_domain_stream.hpp>

#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <unistd.h>

namespace {
namespace service = pqrs::karabiner::driverkit::virtual_hid_device_service;
using PointingReport = pqrs::karabiner::driverkit::virtual_hid_device_driver::hid_report::pointing_input;
using Request = service::request;
using Response = service::response;
using Clock = std::chrono::steady_clock;
using Buffer = std::vector<uint8_t>;
using Completion = pqrs::unix_domain_stream::async_request_callback;
using Send = std::function<void(const Buffer &, Completion)>;

static_assert(sizeof(PointingReport) == 8);
static_assert(type_safe::get(pqrs::karabiner::driverkit::client_protocol_version::embedded_client_protocol_version) == 7);
static_assert(type_safe::get(pqrs::karabiner::driverkit::driver_version::embedded_driver_version) == 10800);

// One maximum-sized frame is 259 fragments. Bound all unresolved daemon
// requests, including work waiting in the official dispatcher's/asio queues.
// Four reserved slots let shutdown submit zero + terminate even at capacity.
constexpr size_t max_pending = 512;
constexpr size_t cleanup_slots = 4;

struct State {
  std::mutex mutex;
  std::condition_variable condition;
  bool connected = false, ever_connected = false, failed = false, closing = false;
  bool initialized = false, ready = false, termination_acked = false;
  std::optional<bool> activated, driver_connected, mismatched, pointing;
  uint64_t pointing_updates = 0;
  size_t pending = 0, high_water = 0;
  uint64_t reports = 0, discarded = 0, packets = 0, split_reports = 0;
  uint64_t daemon_responses = 0, max_enqueue_ns = 0;
  unsigned max_fragments = 0;
  mc203se::InputGate gate{255};

  void fail_locked(const char *reason) {
    if (!failed) mc203se::log("BACKEND failed=%s", reason);
    failed = true;
    ready = false;
    condition.notify_all();
  }

  bool driver_ready_locked() const {
    return connected && activated == true && driver_connected == true && mismatched == false;
  }

  void update_ready_locked() {
    const bool current = driver_ready_locked() && initialized && pointing == true;
    if (ready && !current && !closing) fail_locked("driver-or-pointing-readiness-lost");
    if (!failed && !closing) ready = current;
    condition.notify_all();
  }

  // Same status pairs as the pinned upstream service client. Empty responses
  // acknowledge daemon request handling/enqueueing, never device consumption.
  void message_locked(const Buffer &bytes) {
    if (bytes.size() % 2) { fail_locked("invalid-daemon-status-length"); return; }
    for (size_t i = 0; i < bytes.size(); i += 2) {
      if (bytes[i + 1] > 1) { fail_locked("invalid-daemon-status-value"); return; }
      const bool value = bytes[i + 1];
      switch (Response(bytes[i])) {
      case Response::none: break;
      case Response::driver_activated: activated = value; break;
      case Response::driver_connected: driver_connected = value; break;
      case Response::driver_version_mismatched:
        mismatched = value;
        if (value && !closing) fail_locked("driver-version-mismatch");
        break;
      case Response::virtual_hid_keyboard_ready: break;
      case Response::virtual_hid_pointing_ready:
        pointing = value;
        ++pointing_updates;
        break;
      default: fail_locked("unknown-daemon-status"); return;
      }
    }
    update_ready_locked();
  }

  bool reserve_locked(size_t count, bool cleanup = false) {
    const size_t limit = max_pending + (cleanup ? cleanup_slots : 0);
    if (pending > limit || count > limit - pending) {
      fail_locked("outstanding-daemon-request-limit");
      return false;
    }
    pending += count;
    high_water = std::max(high_water, pending);
    return true;
  }
};

Buffer request_buffer(Request command, const PointingReport *report = nullptr) {
  const auto protocol = pqrs::karabiner::driverkit::client_protocol_version::embedded_client_protocol_version;
  Buffer bytes(sizeof(protocol) + sizeof(command) + (report ? sizeof(*report) : 0));
  std::memcpy(bytes.data(), &protocol, sizeof(protocol));
  std::memcpy(bytes.data() + sizeof(protocol), &command, sizeof(command));
  if (report) std::memcpy(bytes.data() + sizeof(protocol) + sizeof(command), report, sizeof(*report));
  return bytes;
}

// Small session core shared by production and offline transport-boundary tests.
// Report/close operations serialize; callbacks own only a weak state reference.
class Session {
public:
  Session(std::shared_ptr<State> state, Send send) : state_(std::move(state)), send_(std::move(send)) {}

  void initialize() {
    std::lock_guard operation(operation_mutex_);
    {
      std::lock_guard lock(state_->mutex);
      if (!state_->reserve_locked(1)) return;
      state_->initialized = true;
    }
    submit(Request::virtual_hid_pointing_initialize);
  }

  bool report(const uint8_t *bytes, size_t length) {
    std::lock_guard operation(operation_mutex_);
    const auto started = Clock::now();
    mc203se::SplitReport split;
    {
      std::lock_guard lock(state_->mutex);
      if (!state_->ready || state_->failed || state_->closing) return false;
      ++state_->reports;
      const auto result = state_->gate.convert(bytes, length, split);
      if (result == mc203se::FrameResult::invalid) {
        state_->fail_locked(state_->gate.error);
        return false;
      }
      if (result == mc203se::FrameResult::waiting_for_release) {
        ++state_->discarded;
        return true;
      }
      // Reserve the entire frame before submitting any fragment. No partial
      // frame is silently dropped because a queue limit was reached.
      if (!state_->reserve_locked(split.count)) return false;
      if (split.count > 1) ++state_->split_reports;
      state_->max_fragments = std::max(state_->max_fragments, split.count);
    }
    for (unsigned index = 0; index < split.count; ++index) {
      {
        std::lock_guard lock(state_->mutex);
        if (state_->failed) return false;
      }
      const auto packet = split.packet(index);
      PointingReport report;
      for (unsigned bit = 0; bit < 8; ++bit)
        if (packet.buttons & (1U << bit)) report.buttons.insert(uint8_t(bit + 1));
      report.x = uint8_t(packet.x);
      report.y = uint8_t(packet.y);
      report.vertical_wheel = uint8_t(packet.wheel);
      report.horizontal_wheel = uint8_t(packet.pan);
      if (!submit(Request::post_pointing_input_report, &report)) return false;
      std::lock_guard lock(state_->mutex);
      ++state_->packets;
    }
    const auto elapsed = std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now() - started).count();
    std::lock_guard lock(state_->mutex);
    state_->max_enqueue_ns = std::max(state_->max_enqueue_ns, uint64_t(elapsed));
    return !state_->failed;
  }

  void close(std::chrono::milliseconds timeout = std::chrono::milliseconds(1000)) {
    std::lock_guard operation(operation_mutex_);
    uint64_t updates_before = 0;
    bool send_cleanup = false;
    {
      std::lock_guard lock(state_->mutex);
      if (state_->closing) return;
      state_->closing = true;
      state_->ready = false;
      updates_before = state_->pointing_updates;
      send_cleanup = state_->connected && state_->initialized && state_->reserve_locked(2, true);
    }
    if (send_cleanup) {
      const PointingReport zero;
      submit(Request::post_pointing_input_report, &zero);
      submit(Request::virtual_hid_pointing_terminate);
      std::unique_lock lock(state_->mutex);
      state_->condition.wait_for(lock, timeout, [&] {
        return !state_->connected || (state_->termination_acked &&
            state_->pointing_updates > updates_before && state_->pointing == false);
      });
    }
    std::lock_guard lock(state_->mutex);
    mc203se::log(
        "BACKEND summary reports=%llu discardedHeld=%llu packets=%llu splitReports=%llu "
        "maxFragments=%u pendingHighWater=%zu daemonResponses=%llu maxEnqueueUs=%.3f "
        "terminateResponse=%d pointingNotReady=%d osDeliveryAck=UNAVAILABLE",
        (unsigned long long)state_->reports, (unsigned long long)state_->discarded,
        (unsigned long long)state_->packets, (unsigned long long)state_->split_reports,
        state_->max_fragments, state_->high_water, (unsigned long long)state_->daemon_responses,
        double(state_->max_enqueue_ns) / 1000, state_->termination_acked,
        state_->pointing_updates > updates_before && state_->pointing == false);
  }

private:
  bool submit(Request command, const PointingReport *report = nullptr) {
    std::weak_ptr<State> weak = state_;
    try {
      send_(request_buffer(command, report), [weak, command](const auto &error, auto response) {
        const auto state = weak.lock();
        if (!state) return;
        std::lock_guard lock(state->mutex);
        if (state->pending) --state->pending;
        if (error || !response) {
          // Closing the official transport cancels pending requests. That is
          // expected during teardown; the summary still reports unverified
          // release/termination rather than inventing a delivery success.
          if (!state->closing) state->fail_locked("daemon-request-failed");
          state->condition.notify_all();
          return;
        }
        ++state->daemon_responses;
        if (command == Request::virtual_hid_pointing_terminate) state->termination_acked = true;
        state->message_locked(*response);
        state->condition.notify_all();
      });
      return true;
    } catch (...) {
      std::lock_guard lock(state_->mutex);
      state_->fail_locked("daemon-submit-exception");
      return false;
    }
  }

  std::shared_ptr<State> state_;
  Send send_;
  std::mutex operation_mutex_;
};

class Backend {
public:
  bool open(double timeout_seconds) {
    pqrs::dispatcher::extra::initialize_shared_dispatcher();
    dispatcher_started_ = true;
    const auto options = pqrs::unix_domain_stream::client_options(
        {.max_message_size = service::constants::unix_domain_stream_max_message_size,
         .max_send_queue_size = max_pending + cleanup_slots + 16,
         .heartbeat_timeout = std::chrono::milliseconds(30000),
         .read_timeout = std::chrono::milliseconds(15000),
         .write_timeout = std::chrono::milliseconds(1000)},
        {.reconnect_interval = std::chrono::milliseconds(1000)});
    client_ = std::make_shared<pqrs::unix_domain_stream::client>(
        pqrs::dispatcher::extra::get_shared_dispatcher(),
        service::constants::get_server_socket_file_path(), options);
    std::weak_ptr<pqrs::unix_domain_stream::client> weak_client = client_;
    const auto state = state_;
    session_ = std::make_unique<Session>(state, [weak_client](const Buffer &bytes, Completion callback) {
      const auto client = weak_client.lock();
      if (!client) throw std::runtime_error("closed client");
      client->async_request(bytes, std::chrono::milliseconds(1000), std::move(callback));
    });
    client_->connected.connect([state](const auto &) {
      std::lock_guard lock(state->mutex);
      if (state->ever_connected) { state->fail_locked("unexpected-reconnection"); return; }
      state->ever_connected = true;
      state->connected = true;
      state->condition.notify_all();
    });
    const auto failed = [state, weak_client] {
      {
        std::lock_guard lock(state->mutex);
        state->connected = false;
        if (!state->closing) state->fail_locked("daemon-connection-lost");
        state->condition.notify_all();
      }
      if (const auto client = weak_client.lock()) client->async_stop();
    };
    client_->connect_failed.connect([failed](const auto &) { failed(); });
    client_->error_occurred.connect([failed](const auto &) { failed(); });
    client_->peer_verification_failed.connect([failed](const auto &) { failed(); });
    client_->closed.connect(failed);
    client_->request_received.connect([state, weak_client](auto request_id, auto bytes) {
      {
        std::lock_guard lock(state->mutex);
        state->message_locked(*bytes);
      }
      if (const auto client = weak_client.lock()) client->async_respond(request_id, {});
    });
    client_->received.connect([state](auto) {
      std::lock_guard lock(state->mutex);
      state->fail_locked("unexpected-daemon-data");
    });
    client_->async_start();

    const auto deadline = Clock::now() + std::chrono::duration<double>(timeout_seconds);
    std::unique_lock lock(state->mutex);
    if (!state->condition.wait_until(lock, deadline, [&] { return state->driver_ready_locked() || state->failed; }))
      state->fail_locked("driver-open-timeout");
    if (state->failed) return false;
    lock.unlock();
    session_->initialize();
    lock.lock();
    if (!state->condition.wait_until(lock, deadline, [&] { return state->ready || state->failed; }))
      state->fail_locked("pointing-open-timeout");
    mc203se::log("BACKEND open=%s protocol=7 compiledDriver=1.8.0 pendingLimit=%zu "
                         "initialButtons=wait-for-zero daemonResponse=ENQUEUE_ONLY",
                 state->ready && !state->failed ? "ready" : "failed", max_pending);
    return state->ready && !state->failed;
  }

  bool ready() {
    std::lock_guard lock(state_->mutex);
    return state_->ready && !state_->failed && !state_->closing;
  }
  bool report(const uint8_t *bytes, size_t length) { return session_ && session_->report(bytes, length); }
  void close() {
    if (session_) session_->close();
    // Callbacks capture State/weak client, never this. Client shutdown is joined
    // by dispatcher termination before another capture session is constructed.
    client_.reset();
    if (dispatcher_started_) {
      pqrs::dispatcher::extra::terminate_shared_dispatcher();
      dispatcher_started_ = false;
    }
    session_.reset();
  }

private:
  std::shared_ptr<State> state_ = std::make_shared<State>();
  std::shared_ptr<pqrs::unix_domain_stream::client> client_;
  std::unique_ptr<Session> session_;
  bool dispatcher_started_ = false;
};

std::mutex api_mutex;
std::unique_ptr<Backend> backend;
} // namespace

extern "C" int native_mouse_open(double timeout_seconds) {
  std::lock_guard lock(api_mutex);
  if (getuid() != 0 || geteuid() != 0 || backend || !std::isfinite(timeout_seconds) ||
      timeout_seconds <= 0 || timeout_seconds > 30) return 0;
  try {
    backend = std::make_unique<Backend>();
    if (backend->open(timeout_seconds)) return 1;
  } catch (const std::exception &) {
    mc203se::log("BACKEND failed=open-exception");
  }
  if (backend) backend->close();
  backend.reset();
  return 0;
}
extern "C" int native_mouse_ready(void) {
  std::lock_guard lock(api_mutex);
  return backend && backend->ready();
}
extern "C" int native_mouse_report(const uint8_t *bytes, size_t length) {
  std::lock_guard lock(api_mutex);
  return backend && backend->report(bytes, length);
}
extern "C" void native_mouse_close(void) {
  std::lock_guard lock(api_mutex);
  if (backend) backend->close();
  backend.reset();
}
