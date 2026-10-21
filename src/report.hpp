#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>

namespace mc203se {

struct Packet {
  uint8_t buttons;
  int x, y, wheel, pan;
};

// One raw report needs at most ceil(32768 / 127) = 259 packets.
struct SplitReport {
  uint8_t buttons = 0;
  int x = 0, y = 0, wheel = 0, pan = 0;
  unsigned count = 1;

  static int part(int value, unsigned index, unsigned count) {
    const int magnitude = value < 0 ? -value : value;
    const int segment = magnitude * int(index + 1) / int(count) -
                        magnitude * int(index) / int(count);
    return value < 0 ? -segment : segment;
  }

  Packet packet(unsigned index) const {
    return {buttons, part(x, index, count), part(y, index, count),
            part(wheel, index, count), part(pan, index, count)};
  }
};

enum class FrameResult { invalid, waiting_for_release, send };

struct InputGate {
  // Physical reports default to five buttons. The internal virtual output
  // additionally carries ordered helper markers in buttons 6..8.
  explicit InputGate(unsigned allowed_buttons = 31) : allowed_buttons(allowed_buttons) {}
  unsigned allowed_buttons;
  bool armed = false;
  bool failed = false;
  const char *error = nullptr;

  FrameResult convert(const uint8_t *bytes, size_t length, SplitReport &output) {
    if (failed) return FrameResult::invalid;
    if (!bytes || length != 8) return reject("input-must-be-eight-bytes");
    const unsigned buttons = bytes[0] | (unsigned(bytes[1]) << 8);
    if (buttons & ~allowed_buttons) return reject("reserved-button-bits");
    if (!armed && buttons) return FrameResult::waiting_for_release;

    const auto signed16 = [](const uint8_t *p) {
      const int value = p[0] | (int(p[1]) << 8);
      return value >= 32768 ? value - 65536 : value;
    };
    const auto signed8 = [](uint8_t value) { return value >= 128 ? int(value) - 256 : int(value); };
    const auto magnitude = [](int value) { return value < 0 ? -value : value; };
    output = {uint8_t(buttons), signed16(bytes + 2), signed16(bytes + 4),
              signed8(bytes[6]), signed8(bytes[7]), 1};
    const int largest = std::max({magnitude(output.x), magnitude(output.y),
                                  magnitude(output.wheel), magnitude(output.pan)});
    output.count = unsigned(std::max(1, (largest + 126) / 127));
    armed = true;
    return FrameResult::send;
  }

private:
  FrameResult reject(const char *reason) {
    failed = true;
    error = reason;
    return FrameResult::invalid;
  }
};
} // namespace mc203se
