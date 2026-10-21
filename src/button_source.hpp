// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace mc203se::input {

// Match only the HID event's exact timestamp, zero-based button and direction.
// Each key occupies one record, so ambiguity survives duplicates and eviction
// cannot leave behind a falsely unique source. The owner clears lifecycle state.
class ButtonSource {
public:
    void observe(uint64_t timestamp, uint64_t source, unsigned button, bool down) {
        if (!timestamp || !source || button > 7) return;
        for (std::size_t i = 0; i < size_; ++i) {
            auto &record = records_[i];
            if (!record.matches(timestamp, button, down)) continue;
            if (record.source != source) record.source = 0;
            return;
        }
        if (size_ == records_.size()) erase(0);
        records_[size_++] = {timestamp, source, button, down};
    }

    uint64_t take(uint64_t timestamp, unsigned button, bool down) {
        if (!timestamp || button > 7) return 0;
        for (std::size_t i = 0; i < size_; ++i) {
            if (!records_[i].matches(timestamp, button, down)) continue;
            uint64_t source = records_[i].source;
            erase(i);
            return source;
        }
        return 0;
    }

    void clear() { size_ = 0; }

private:
    struct Record {
        uint64_t timestamp;
        uint64_t source; // Registry ID; zero means multiple sources share the key.
        unsigned button;
        bool down;

        bool matches(uint64_t time, unsigned number, bool pressed) const {
            return timestamp == time && button == number && down == pressed;
        }
    };
    std::array<Record, 64> records_{};
    std::size_t size_ = 0;

    void erase(std::size_t index) {
        for (std::size_t i = index + 1; i < size_; ++i) records_[i - 1] = records_[i];
        --size_;
    }
};

} // namespace mc203se::input
