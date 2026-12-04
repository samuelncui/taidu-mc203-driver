// SPDX-License-Identifier: MIT
#pragma once

#include <cstdint>
#include <deque>
#include <string>
#include <string_view>
#include <sys/types.h>
#include <vector>

namespace mc203se {

// Local, versioned framing. No socket operation waits for its peer. The owner
// supplies the allowed uid; a pathname alone is never proof of peer identity.
struct Message { uint32_t type; std::string payload; };
class LocalChannel {
public:
    static constexpr size_t max_payload = 192 * 1024;
    static constexpr size_t max_queued = 256 * 1024;
    LocalChannel() = default;
    explicit LocalChannel(int fd);
    LocalChannel(LocalChannel &&other) noexcept;
    LocalChannel &operator=(LocalChannel &&other) noexcept;
    LocalChannel(const LocalChannel &) = delete;
    ~LocalChannel();
    bool connected() const { return fd_ >= 0; }
    int descriptor() const { return fd_; }
    bool send(uint32_t type, std::string_view payload);
    bool flush();
    bool receive(std::vector<Message> &messages);
    // Calls wake on the main queue while the peer has unread data, so the
    // owner's loop need not poll quickly. The descriptor then closes on the
    // main queue shortly after close(), not inside it.
    void wake_when_readable(void (*wake)());
    void close();
    bool peer(uid_t expected) const;
    static LocalChannel connect(const std::string &path, uid_t owner);
private:
    int fd_ = -1;
    void *wake_ = nullptr; // dispatch_source_t; this header is also compiled under ARC.
    std::deque<std::string> output_;
    size_t written_ = 0, queued_ = 0;
    std::string input_;
};

class LocalListener {
public:
    LocalListener(const std::string &path, mode_t mode);
    LocalListener(const LocalListener &) = delete;
    ~LocalListener();
    LocalChannel accept(uid_t allowed_uid);
private:
    int fd_ = -1;
    std::string path_;
};
} // namespace mc203se
