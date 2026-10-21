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
    }

    void observe(uint64_t timestamp) { record(timestamp, true); }
    void confirm(uint64_t timestamp) { record(timestamp, false); }

    // The decision timestamp and epoch start are both inclusive.
    bool pending(uint64_t beforeTimestamp) const {
        if (!active_ || beforeTimestamp < start_) return false;
        if (lost_min_ && lost_min_ <= beforeTimestamp && lost_max_ >= start_) return true;
        for (std::size_t i = 0; i < size_; ++i) {
            const auto &value = records_[i];
            if (value.timestamp >= start_ && value.timestamp <= beforeTimestamp &&
                value.raw && !value.confirmed) return true;
        }
        return false;
    }

    // HID callbacks may already contain the next press's motion. Retire only
    // this release boundary, preserving later observations and confirmations.
    void end(uint64_t releasedTimestamp) {
        if (releasedTimestamp > released_) released_ = releasedTimestamp;
        std::size_t kept = 0;
        for (std::size_t i = 0; i < size_; ++i) {
            if (records_[i].timestamp > released_) records_[kept++] = records_[i];
        }
        size_ = kept;
        if (lost_max_ <= released_) lost_min_ = lost_max_ = 0;
        else if (lost_min_ <= released_) lost_min_ = released_ + 1;
        start_ = 0;
        active_ = false;
    }
    void clear() {
        size_ = 0;
        start_ = released_ = lost_min_ = lost_max_ = 0;
        active_ = false;
    }

private:
    struct Record {
        uint64_t timestamp;
        bool raw, confirmed;
    };
    std::array<Record, 64> records_{};
    std::size_t size_ = 0;
    uint64_t start_ = 0, released_ = 0;
    // The bounded interval may include gaps between lost timestamps. Exact
    // confirmations cannot reconstruct evicted records, so remain conservative
    // until the release boundary retires them. Track losses even while inactive.
    uint64_t lost_min_ = 0, lost_max_ = 0;
    bool active_ = false;

    void record(uint64_t timestamp, bool raw) {
        if (!timestamp || timestamp <= released_) return;
        for (std::size_t i = 0; i < size_; ++i) {
            auto &value = records_[i];
            if (value.timestamp != timestamp) continue;
            if (raw) value.raw = true;
            else value.confirmed = true;
            return;
        }
        if (size_ == records_.size()) {
            const auto &oldest = records_[0];
            if (oldest.raw && !oldest.confirmed) {
                if (!lost_min_ || oldest.timestamp < lost_min_) lost_min_ = oldest.timestamp;
                if (oldest.timestamp > lost_max_) lost_max_ = oldest.timestamp;
            }
            for (std::size_t i = 1; i < size_; ++i) records_[i - 1] = records_[i];
            --size_;
        }
        records_[size_++] = {timestamp, raw, !raw};
    }
};

} // namespace mc203se::input
