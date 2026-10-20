// SPDX-License-Identifier: MIT
#include "../src/receiver_state.hpp"

#include <cassert>
#include <cstdio>
#include <cstring>
#include <initializer_list>

using mc203se::ReceiverState;

static ReceiverState captured() {
    ReceiverState state;
    assert(state.begin(true));
    assert(state.acquired(7, 0, true));
    return state;
}

int main() {
    // Saved A8A5:2255 configuration, numeric USB descriptor metadata only.
    const uint8_t configuration[] = {
        0x09,0x02,0x69,0x00,0x03,0x01,0x00,0xa0,0x32,
        0x09,0x04,0x00,0x00,0x02,0x03,0x01,0x02,0x00,
        0x09,0x21,0x11,0x01,0x00,0x01,0x22,0x43,0x00,
        0x07,0x05,0x01,0x03,0x08,0x00,0x01,0x07,0x05,0x81,0x03,0x08,0x00,0x01,
        0x09,0x04,0x01,0x00,0x02,0x03,0x01,0x00,0x00,
        0x09,0x21,0x10,0x01,0x00,0x01,0x22,0x1b,0x00,
        0x07,0x05,0x02,0x03,0x40,0x00,0x01,0x07,0x05,0x82,0x03,0x40,0x00,0x01,
        0x09,0x04,0x02,0x00,0x02,0x03,0x01,0x01,0x00,
        0x09,0x21,0x10,0x01,0x00,0x01,0x22,0xbb,0x00,
        0x07,0x05,0x03,0x03,0x40,0x00,0x01,0x07,0x05,0x83,0x03,0x40,0x00,0x01
    };
    static_assert(sizeof(configuration) == 105);
    assert(!mc203se::check_receiver_configuration(configuration, sizeof(configuration)).failure);
    for (unsigned interface = 0; interface < 3; ++interface) {
        // The property may be a standalone allocation with unrelated adjacent data.
        uint8_t independent[18];
        std::memset(independent, 0xff, sizeof(independent));
        std::memcpy(independent, configuration + 9 + 32 * interface, 9);
        assert(mc203se::receiver_interface_matches(independent, 9, interface));
        independent[7] ^= 1;
        assert(!mc203se::receiver_interface_matches(independent, 9, interface));
    }
    for (std::size_t length = 0; length < sizeof(configuration); ++length)
        assert(mc203se::check_receiver_configuration(configuration, length).failure);
    assert(mc203se::check_receiver_configuration(nullptr, 105).failure);
    for (unsigned offset : {25u, 29u, 43u, 45u, 57u, 100u}) {
        uint8_t changed[sizeof(configuration)];
        std::memcpy(changed, configuration, sizeof(changed));
        changed[offset] ^= 1;
        assert(mc203se::check_receiver_configuration(changed, sizeof(changed)).failure);
    }
    for (unsigned offset : {9u,18u,27u,34u,41u,50u,59u,66u,73u,82u,91u,98u}) {
        for (unsigned length : {0u,1u,2u,255u}) {
            uint8_t changed[sizeof(configuration)];
            std::memcpy(changed, configuration, sizeof(changed));
            changed[offset] = uint8_t(length);
            assert(mc203se::check_receiver_configuration(changed, sizeof(changed)).failure);
        }
    }

    for (unsigned interface = 0; interface < 3; ++interface) {
        const unsigned packet = interface == 0 ? 8 : 64;
        mc203se::ReceiverEndpoints endpoints(interface);
        assert(endpoints.add(1 + interface, 3, packet, 1));
        assert(!endpoints.complete());
        assert(endpoints.add(0x81 + interface, 3, packet, 1));
        assert(endpoints.complete());
        assert(!endpoints.add(0x81 + interface, 3, packet, 1));
        assert(!endpoints.complete());
    }
    mc203se::ReceiverEndpoints missing_out(0);
    assert(missing_out.add(0x81, 3, 8, 1));
    assert(!missing_out.complete());
    mc203se::ReceiverEndpoints wrong_out(0);
    assert(!wrong_out.add(0x02, 3, 8, 1));
    mc203se::ReceiverEndpoints wrong_size(0);
    assert(!wrong_size.add(0x01, 3, 64, 1));
    mc203se::ReceiverEndpoints wrong_type(0);
    assert(!wrong_type.add(0x01, 2, 8, 1));
    mc203se::ReceiverEndpoints wrong_interval(0);
    assert(!wrong_interval.add(0x01, 3, 8, 2));

    uint8_t released[8] = {};
    uint8_t held[8] = {1};

    ReceiverState unavailable;
    assert(!unavailable.begin(false));
    assert(!unavailable.begin(true));

    for (unsigned mask = 0; mask < 7; ++mask) {
        ReceiverState partial;
        assert(partial.begin(true));
        assert(!partial.acquired(mask, 0, true));
        assert(partial.report(released, 8) == ReceiverState::Frame::fault);
    }
    for (unsigned hid = 1; hid < 8; ++hid) {
        ReceiverState bound;
        assert(bound.begin(true));
        assert(!bound.acquired(7, hid, true));
    }
    ReceiverState descriptor;
    assert(descriptor.begin(true));
    assert(!descriptor.acquired(7, 0, false));

    ReceiverState state = captured();
    assert(state.report(held, 8) == ReceiverState::Frame::discard);
    assert(state.report(held, 8) == ReceiverState::Frame::discard);
    assert(state.phase() == ReceiverState::Phase::awaiting_release);
    assert(state.report(released, 8) == ReceiverState::Frame::forward);
    assert(state.report(held, 8) == ReceiverState::Frame::forward);
    assert(state.report(released, 8) == ReceiverState::Frame::forward);
    state.stop();
    assert(state.report(held, 8) == ReceiverState::Frame::fault);
    assert(!state.begin(true));

    ReceiverState next = captured();
    assert(next.report(held, 8) == ReceiverState::Frame::discard);
    uint8_t extremes[8] = {0, 0, 0x00, 0x80, 0xff, 0x7f, 0x80, 0x7f};
    assert(next.report(extremes, 8) == ReceiverState::Frame::forward);
    uint8_t five_buttons[8] = {0x1f};
    assert(next.report(five_buttons, 8) == ReceiverState::Frame::forward);

    for (std::size_t length : {std::size_t(0), std::size_t(7), std::size_t(9)}) {
        ReceiverState bad = captured();
        assert(bad.report(released, length) == ReceiverState::Frame::fault);
        assert(bad.report(released, 8) == ReceiverState::Frame::fault);
    }
    for (unsigned bit = 5; bit < 16; ++bit) {
        ReceiverState bad = captured();
        uint8_t reserved[8] = {};
        reserved[bit / 8] = uint8_t(1u << (bit % 8));
        assert(bad.report(reserved, 8) == ReceiverState::Frame::fault);
    }
    ReceiverState null = captured();
    assert(null.report(nullptr, 8) == ReceiverState::Frame::fault);
    std::puts("receiver state tests passed");
}
