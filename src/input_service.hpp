// SPDX-License-Identifier: MIT
#pragma once
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <sys/types.h>

namespace mc203se {
// Owned by the receiver's main queue. A missing/failed session helper leaves
// ordinary native forwarding available without opening another USB interface.
class InputService {
public:
    using Sink = bool (*)(const uint8_t *, size_t);
    struct Options {
        std::string socket_path;
        uid_t (*authority)() = nullptr;
        double (*clock)() = nullptr;
        void (*wake)() = nullptr; // Called on the main queue when the session has written.
    };
    explicit InputService(Sink sink);
    InputService(Sink sink, Options options);
    ~InputService();
    bool report(const uint8_t *bytes, size_t length);
    bool poll();
    void receiver_state(const char *state);
    void stop();
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace mc203se
