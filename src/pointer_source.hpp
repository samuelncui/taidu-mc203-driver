// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace mc203se::input {

// Exact identity evidence only: this does not authorize a wheel correlation or
// promise that another source cannot arrive later with the same key.
class PointerSource {
public:
    enum class Kind { button, motion, wheel };
    enum class Axis { vertical, horizontal };
    enum class State { missing, unique, ambiguous, consumed };
    struct Key {
        uint64_t timestamp;
        Kind kind;
        unsigned detail;
        bool down;

        static Key button(uint64_t timestamp, unsigned number, bool down) {
            return {timestamp, Kind::button, number, down};
        }
        static Key motion(uint64_t timestamp) {
            return {timestamp, Kind::motion, 0, false};
        }
        static Key wheel(uint64_t timestamp, Axis axis) {
            return {timestamp, Kind::wheel, unsigned(axis), false};
        }
        bool valid() const {
            if (!timestamp) return false;
            switch (kind) {
            case Kind::button: return detail < 8;
            case Kind::motion: return detail == 0 && !down;
            case Kind::wheel: return detail <= unsigned(Axis::horizontal) && !down;
            }
            return false;
        }
        bool operator==(const Key &) const = default;
    };
    struct Match {
        State state = State::missing;
        // Zero means conflicting observed sources. A consumed match retains
        // this evidence, including conflicts discovered after consumption.
        uint64_t source = 0;
        bool target_seen = false;
    };

    // The owner supplies one stable, nonzero target per lifecycle and clears
    // records when it changes. Same-device aliases are duplicate evidence.
    Match observe(Key key, uint64_t source, uint64_t target) {
        if (!key.valid() || !source || !target) return {};
        for (std::size_t i = 0; i < size_; ++i) {
            auto &record = records_[i];
            if (record.key != key) continue;
            record.target_seen |= source == target;
            if (record.source != source) record.source = 0;
            return record.match();
        }
        if (size_ == records_.size()) {
            for (std::size_t i = 1; i < size_; ++i) records_[i - 1] = records_[i];
            --size_;
        }
        records_[size_++] = {key, source, source == target, false};
        return records_[size_ - 1].match();
    }

    Match take(Key key) {
        if (!key.valid()) return {};
        for (std::size_t i = 0; i < size_; ++i) {
            auto &record = records_[i];
            if (record.key != key) continue;
            const auto match = record.match();
            record.consumed = true;
            return match;
        }
        return {};
    }

    void clear() { size_ = 0; }

private:
    struct Record {
        Key key;
        uint64_t source;
        bool target_seen, consumed;

        Match match() const {
            const auto state = consumed ? State::consumed :
                source ? State::unique : State::ambiguous;
            return {state, source, target_seen};
        }
    };
    std::array<Record, 64> records_{};
    std::size_t size_ = 0;
};

} // namespace mc203se::input
