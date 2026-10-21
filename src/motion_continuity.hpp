// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace mc203se::input {

// A conservative gate for already-observed target motion gaps. It does not
// establish cross-callback ordering: earlier raw input may still arrive later.
// Coalescing may leave raw timestamps unconfirmed and conservatively cancel an
// otherwise normal interaction. Only confirmed system CG motion supplies deltas.
class MotionContinuity {
public:
    void begin(uint64_t timestamp) {
        if (active_ || !timestamp) return;
        active_ = true;
        start_ = timestamp;
        lost_evidence_ = false;
    }

    void observe(uint64_t timestamp) { record(timestamp, true); }
    void confirm(uint64_t timestamp) { record(timestamp, false); }

    // The decision timestamp and epoch start are both inclusive.
    bool pending(uint64_t beforeTimestamp) const {
        if (!active_) return false;
        if (lost_evidence_) return true;
        for (std::size_t i = 0; i < size_; ++i) {
            const auto &value = records_[i];
            if (value.timestamp >= start_ && value.timestamp <= beforeTimestamp &&
                value.raw && !value.confirmed) return true;
        }
        return false;
    }

    void end() { clear(); }
    void clear() {
        size_ = 0;
        start_ = 0;
        active_ = lost_evidence_ = false;
    }

private:
    struct Record {
        uint64_t timestamp;
        bool raw, confirmed;
    };
    std::array<Record, 64> records_{};
    std::size_t size_ = 0;
    uint64_t start_ = 0;
    bool active_ = false, lost_evidence_ = false;

    void record(uint64_t timestamp, bool raw) {
        if (!timestamp) return;
        for (std::size_t i = 0; i < size_; ++i) {
            auto &value = records_[i];
            if (value.timestamp != timestamp) continue;
            if (raw) value.raw = true;
            else value.confirmed = true;
            return;
        }
        if (size_ == records_.size()) {
            const auto &oldest = records_[0];
            if (active_ && oldest.timestamp >= start_ && oldest.raw && !oldest.confirmed)
                lost_evidence_ = true;
            for (std::size_t i = 1; i < size_; ++i) records_[i - 1] = records_[i];
            --size_;
        }
        records_[size_++] = {timestamp, raw, !raw};
    }
};

} // namespace mc203se::input
