// SPDX-License-Identifier: MIT
#pragma once

#include <cstddef>
#include <cstdint>

namespace mc203se {

// Cached receiver configuration: one interrupt OUT/IN pair per interface.
// The input-only reader must still accept the device's unused OUT descriptor.
class ReceiverEndpoints {
public:
    explicit ReceiverEndpoints(unsigned interface) : interface_(interface) {}
    bool add(unsigned address, unsigned attributes, unsigned packet_size, unsigned interval) {
        if (interface_ > 2 || attributes != 3 || interval != 1 ||
            packet_size != (interface_ == 0 ? 8u : 64u)) return fail();
        unsigned bit = address == interface_ + 1 ? 1u :
            (address == (0x81u + interface_) ? 2u : 0u);
        if (!bit || (mask_ & bit)) return fail();
        mask_ |= bit;
        return true;
    }
    bool complete() const { return valid_ && mask_ == 3; }

private:
    bool fail() { valid_ = false; return false; }
    unsigned interface_;
    unsigned mask_ = 0;
    bool valid_ = true;
};

struct ConfigurationCheck {
    const char *failure = nullptr;
    std::size_t offset = 0;
    unsigned interface_number = 255;
    unsigned actual = 0;
};

inline bool receiver_interface_matches(const uint8_t *bytes, std::size_t length, unsigned expected) {
    const unsigned protocols[3] = {2, 0, 1};
    return bytes && length == 9 && expected < 3 && bytes[0] == 9 && bytes[1] == 4 &&
        bytes[2] == expected && bytes[3] == 0 && bytes[4] == 2 && bytes[5] == 3 &&
        bytes[6] == 1 && bytes[7] == protocols[expected];
}

// Walk only the configuration's own storage. An independently returned interface
// descriptor is not required to point into this allocation or have adjacent HID data.
inline ConfigurationCheck check_receiver_configuration(const uint8_t *bytes, std::size_t length) {
    if (!bytes || length != 105 || bytes[0] != 9 || bytes[1] != 2 ||
        (bytes[2] | (unsigned(bytes[3]) << 8)) != length || bytes[4] != 3 || bytes[5] != 1)
        return {"configuration-header", 0, 255, unsigned(length)};
    ReceiverEndpoints endpoints[3] = {ReceiverEndpoints(0), ReceiverEndpoints(1), ReceiverEndpoints(2)};
    const unsigned report_lengths[3] = {67, 27, 187};
    unsigned interfaces = 0, hid = 0, current = 255;
    for (std::size_t offset = 9; offset < length;) {
        if (offset + 2 > length || bytes[offset] < 2 || offset + bytes[offset] > length)
            return {"descriptor-bounds", offset, current, bytes[offset]};
        const uint8_t *item = bytes + offset;
        if (item[1] == 4) {
            if (item[0] != 9 || item[2] > 2 || !receiver_interface_matches(item, item[0], item[2]) ||
                (interfaces & (1u << item[2])))
                return {"interface-layout", offset, current, item[0] >= 3 ? item[2] : 0u};
            current = item[2];
            interfaces |= 1u << current;
        } else if (item[1] == 0x21) {
            if (current > 2 || item[0] != 9) return {"hid-layout", offset, current, item[0]};
            unsigned declared_length = item[7] | (unsigned(item[8]) << 8);
            if (item[5] != 1 || item[6] != 0x22 || declared_length != report_lengths[current] ||
                (hid & (1u << current))) return {"hid-report-length", offset, current, declared_length};
            hid |= 1u << current;
        } else if (item[1] == 5) {
            if (current > 2 || item[0] != 7 || !endpoints[current].add(
                item[2], item[3], item[4] | (unsigned(item[5]) << 8), item[6]))
                return {"endpoint-layout", offset, current, item[0] >= 3 ? item[2] : 0u};
        } else return {"descriptor-type", offset, current, item[1]};
        offset += item[0];
    }
    if (interfaces != 7 || hid != 7 || !endpoints[0].complete() ||
        !endpoints[1].complete() || !endpoints[2].complete()) return {"incomplete-layout", length, current, interfaces};
    return {};
}

// The receiver must own all interfaces before any raw frame reaches the backend.
// Each process handles one capture; a stopped session cannot be reused.
class ReceiverState {
public:
    enum class Phase { waiting, acquiring, awaiting_release, forwarding, stopped };
    enum class Frame { discard, forward, fault };

    bool begin(bool backend_ready) {
        if (phase_ != Phase::waiting || !backend_ready) return fail();
        phase_ = Phase::acquiring;
        return true;
    }

    bool acquired(unsigned held_mask, unsigned hid_mask, bool descriptors_valid) {
        if (phase_ != Phase::acquiring || held_mask != 7 || hid_mask != 0 || !descriptors_valid)
            return fail();
        phase_ = Phase::awaiting_release;
        return true;
    }

    Frame report(const uint8_t *bytes, std::size_t length) {
        if ((phase_ != Phase::awaiting_release && phase_ != Phase::forwarding) ||
            !bytes || length != 8) {
            fail();
            return Frame::fault;
        }
        const unsigned buttons = bytes[0] | (unsigned(bytes[1]) << 8);
        if (buttons & ~0x1fu) {
            fail();
            return Frame::fault;
        }
        if (phase_ == Phase::awaiting_release) {
            if (buttons) return Frame::discard;
            phase_ = Phase::forwarding;
        }
        return Frame::forward;
    }

    void stop() { phase_ = Phase::stopped; }
    Phase phase() const { return phase_; }

private:
    bool fail() { stop(); return false; }
    Phase phase_ = Phase::waiting;
};

} // namespace mc203se
