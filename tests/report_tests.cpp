#include "../src/report.hpp"

#include <array>
#include <cstdlib>
#include <iostream>

namespace {
using Frame = std::array<uint8_t, 8>;
uint64_t checks = 0;
void check(bool condition, const char *message) {
  ++checks;
  if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}
Frame frame(unsigned buttons, int x, int y, int wheel = 0, int pan = 0) {
  return {uint8_t(buttons), uint8_t(buttons >> 8), uint8_t(x), uint8_t(unsigned(x) >> 8),
          uint8_t(y), uint8_t(unsigned(y) >> 8), uint8_t(wheel), uint8_t(pan)};
}
void verify(const mc203se::SplitReport &split, unsigned buttons, int x, int y, int wheel, int pan, unsigned count) {
  check(split.count == count, "minimal fragment count");
  int sum[4] = {}, minimum[4] = {128, 128, 128, 128}, maximum[4] = {-128, -128, -128, -128};
  for (unsigned i = 0; i < split.count; ++i) {
    const auto packet = split.packet(i);
    check(packet.buttons == buttons, "all fragments preserve button state");
    const int axes[] = {packet.x, packet.y, packet.wheel, packet.pan};
    for (unsigned axis = 0; axis < 4; ++axis) {
      check(axes[axis] >= -127 && axes[axis] <= 127, "each segment representable");
      sum[axis] += axes[axis];
      minimum[axis] = std::min(minimum[axis], axes[axis]);
      maximum[axis] = std::max(maximum[axis], axes[axis]);
    }
  }
  const int expected[] = {x, y, wheel, pan};
  for (unsigned axis = 0; axis < 4; ++axis) {
    check(sum[axis] == expected[axis], "axis sum conserved");
    check(maximum[axis] - minimum[axis] <= 1, "balanced segments differ at most one");
  }
}
} // namespace

int main() {
  mc203se::InputGate gate;
  mc203se::SplitReport split;
  auto input = frame(31, -32768, 32767, -128, 127);
  check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::waiting_for_release,
        "initial held input discarded even at full motion range");
  check(!gate.armed && !gate.failed, "held input waits without failing");
  input = frame(0, 0, 0);
  check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::send, "zero arms gate");
  for (unsigned buttons = 0; buttons < 32; ++buttons) {
    input = frame(buttons, -32768, 32767, -128, -128);
    check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::send, "all five buttons valid");
    verify(split, buttons, -32768, 32767, -128, -128, 259);
  }
  const std::array values = {-32768, -32767, -255, -254, -253, -128, -127, -1, 0, 1, 127, 128, 253, 254, 255, 32767};
  for (int x : values) for (int y : values) {
    input = frame(0, x, y, -128, 127);
    check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::send, "boundary axes valid");
    const int largest = std::max({std::abs(x), std::abs(y), 128});
    verify(split, 0, x, y, -128, 127, unsigned((largest + 126) / 127));
  }
  // Exhaust every signed16 value in both axes, including sign extension and
  // conservation across the complete split. No hardware/library dependency.
  for (int value = -32768; value <= 32767; ++value) {
    const int other = -1 - value;
    input = frame(0, value, other);
    check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::send, "full signed16 domain valid");
    const int largest = std::max(std::abs(value), std::abs(other));
    verify(split, 0, value, other, 0, 0, unsigned(std::max(1, (largest + 126) / 127)));
  }
  for (int wheel = -128; wheel <= 127; ++wheel) {
    input = frame(0, 0, 0, wheel, wheel);
    check(gate.convert(input.data(), input.size(), split) == mc203se::FrameResult::send, "full signed8 wheels valid");
    verify(split, 0, 0, 0, wheel, wheel, wheel == -128 ? 2 : 1);
  }
  input = frame(0, 128, -128);
  gate.convert(input.data(), input.size(), split);
  check(split.packet(0).x == 64 && split.packet(1).x == 64 && split.packet(0).y == -64,
        "balanced 128 motion regression");
  mc203se::InputGate output_gate{255};
  input = frame(224, 0, 0);
  check(output_gate.convert(input.data(), 8, split) == mc203se::FrameResult::waiting_for_release,
        "marker holds also wait for initial release");
  input = frame(0, 0, 0);
  check(output_gate.convert(input.data(), 8, split) == mc203se::FrameResult::send, "internal output gate arms");
  for (unsigned buttons = 32; buttons <= 255; ++buttons) {
    input = frame(buttons, 128, -128, 1, -1);
    check(output_gate.convert(input.data(), 8, split) == mc203se::FrameResult::send, "internal marker masks accepted");
    verify(split, buttons, 128, -128, 1, -1, 2);
  }
  input = frame(256, 0, 0);
  check(output_gate.convert(input.data(), 8, split) == mc203se::FrameResult::invalid,
        "internal output still rejects high-byte reserved bits");
  for (unsigned mask : {32U, 256U, 0x8000U}) {
    mc203se::InputGate invalid;
    input = frame(mask, 0, 0);
    check(invalid.convert(input.data(), 8, split) == mc203se::FrameResult::invalid, "reserved button bits rejected");
    input = frame(0, 0, 0);
    check(invalid.convert(input.data(), 8, split) == mc203se::FrameResult::invalid, "invalid frame is permanent");
  }
  for (size_t length : {size_t(0), size_t(7), size_t(9)}) {
    mc203se::InputGate invalid;
    check(invalid.convert(input.data(), length, split) == mc203se::FrameResult::invalid, "bad length rejected");
  }
  mc203se::InputGate invalid;
  check(invalid.convert(nullptr, 8, split) == mc203se::FrameResult::invalid, "null input rejected");
  std::cout << "PASS " << checks << " report checks; full signed16 and signed8 domains, no I/O.\n";
}
