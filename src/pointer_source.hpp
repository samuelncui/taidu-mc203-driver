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
        // Native CG delivery order, including edges seen before HID identity.
        // This permits late bookkeeping, never retroactive event rewriting.
        uint64_t cg_order = 0;
        bool cg_first = false;
    };

    // The owner supplies one stable, nonzero target per lifecycle and clears
    // records when it changes. Same-device aliases are duplicate evidence.
    Match observe(Key key, uint64_t source, uint64_t target) {
        if (!key.valid() || !source || !target) return {};
        auto &cache = key.kind == Kind::button ? buttons_ : axes_;
        for (std::size_t i = 0; i < cache.size; ++i) {
            auto &record = cache.records[i];
            if (record.key != key) continue;
            record.target_seen |= source == target;
            if (!record.has_identity) { record.source = source; record.has_identity = true; }
            else if (record.source != source) record.source = 0;
            return record.match();
        }
        return append(cache,{key,source,source == target,false,true,0,false}).match();
    }

    Match take(Key key) {
        if (!key.valid()) return {};
        auto &cache = key.kind == Kind::button ? buttons_ : axes_;
        for (std::size_t i = 0; i < cache.size; ++i) {
            auto &record = cache.records[i];
            if (record.key != key) continue;
            if (key.kind == Kind::button && key.detail < 5 && !record.cg_order)
                record.cg_order = ++next_order_;
            const auto match = record.match();
            record.consumed = true;
            return match;
        }
        // Native CG edges can be delivered before their HID callbacks. Keep
        // their exact keys so late identity is already-consumed history, not
        // a pending transition. Missing private markers cannot be consumed:
        // their origin must be established before remap recognition.
        if (key.kind == Kind::button && key.detail < 5)
            append(cache,{key,0,false,true,false,++next_order_,true});
        return {};
    }

    // Losing a pending target transition can strand a rewritten button hold.
    // The owner must stop enhancements and balance its output, not guess input.
    bool lost_button_evidence() const { return lost_button_evidence_; }
    // Keep delivery order monotonic even when an observer invalidates identity.
    void clear() { buttons_.size = axes_.size = 0; lost_button_evidence_ = false; }

private:
    struct Record {
        Key key;
        uint64_t source;
        bool target_seen, consumed, has_identity;
        uint64_t cg_order;
        bool cg_first;

        Match match() const {
            if (!has_identity) return {State::missing,0,false,cg_order,cg_first};
            const auto state = consumed ? State::consumed :
                source ? State::unique : State::ambiguous;
            return {state, source, target_seen, cg_order, cg_first};
        }
    };
    struct Cache {
        std::array<Record, 64> records{};
        std::size_t size = 0;
    };
    Record &append(Cache &cache, Record value) {
        if (cache.size == cache.records.size()) {
            const auto &oldest = cache.records[0];
            if (oldest.key.kind == Kind::button && oldest.target_seen && !oldest.consumed)
                lost_button_evidence_ = true;
            for (std::size_t i = 1; i < cache.size; ++i) cache.records[i - 1] = cache.records[i];
            --cache.size;
        }
        cache.records[cache.size++] = value;
        return cache.records[cache.size - 1];
    }
    // Axis traffic must never evict pending button transitions. Both caches
    // retain consumed entries until FIFO eviction to reject late aliases.
    Cache buttons_, axes_;
    uint64_t next_order_ = 0;
    bool lost_button_evidence_ = false;
};

} // namespace mc203se::input
