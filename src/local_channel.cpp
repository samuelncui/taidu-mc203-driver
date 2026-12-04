// SPDX-License-Identifier: MIT
#include "local_channel.hpp"
#include <dispatch/dispatch.h>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <stdexcept>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <utility>

namespace mc203se {
namespace {
struct Header { uint32_t magic, version, type, size; };
constexpr uint32_t magic = 0x4d433253, version = 1;
sockaddr_un address(const std::string &path) {
    sockaddr_un result{};
    if (path.empty() || path.size() >= sizeof(result.sun_path))
        throw std::runtime_error("Local socket path is too long");
    result.sun_family = AF_UNIX;
    std::memcpy(result.sun_path, path.c_str(), path.size() + 1);
    return result;
}
bool setup(int fd) {
    const int flags = fcntl(fd, F_GETFL);
    int yes = 1;
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 &&
        fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 &&
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) == 0;
}
} // namespace

LocalChannel::LocalChannel(int fd) : fd_(fd) { if (fd_ >= 0 && !setup(fd_)) close(); }
LocalChannel::LocalChannel(LocalChannel &&other) noexcept { *this = std::move(other); }
LocalChannel &LocalChannel::operator=(LocalChannel &&other) noexcept {
    if (this == &other) return *this;
    close();
    fd_ = std::exchange(other.fd_, -1);
    wake_ = std::exchange(other.wake_, nullptr);
    output_ = std::move(other.output_);
    written_ = std::exchange(other.written_, 0);
    queued_ = std::exchange(other.queued_, 0);
    input_ = std::move(other.input_);
    return *this;
}
LocalChannel::~LocalChannel() { close(); }
void LocalChannel::wake_when_readable(void (*wake)()) {
    if (fd_ < 0 || wake_ || !wake) return;
    const int fd = fd_;
    const auto source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, uintptr_t(fd), 0, dispatch_get_main_queue());
    if (!source) return;
    dispatch_source_set_event_handler(source, ^{ wake(); });
    // Closing earlier could let a reused descriptor number lose its own registration.
    dispatch_source_set_cancel_handler(source, ^{ ::close(fd); });
    dispatch_resume(source);
    wake_ = source;
}
void LocalChannel::close() {
    if (wake_) {
        const auto source = static_cast<dispatch_source_t>(wake_);
        dispatch_source_cancel(source); dispatch_release(source);
        wake_ = nullptr;
    } else if (fd_ >= 0) ::close(fd_);
    fd_ = -1;
    input_.clear(); output_.clear(); written_ = queued_ = 0;
}
bool LocalChannel::peer(uid_t expected) const {
    uid_t uid; gid_t gid;
    return fd_ >= 0 && getpeereid(fd_, &uid, &gid) == 0 && uid == expected;
}
LocalChannel LocalChannel::connect(const std::string &path, uid_t owner) {
    struct stat state{};
    if (lstat(path.c_str(), &state) || !S_ISSOCK(state.st_mode) || state.st_uid != owner) return {};
    const auto addr = address(path);
    LocalChannel channel(socket(AF_UNIX, SOCK_STREAM, 0));
    if (!channel.connected()) return channel;
    // Local connections ordinarily complete immediately. EINPROGRESS is retried
    // by the caller rather than introducing a blocking wait into capture.
    if (::connect(channel.fd_, reinterpret_cast<const sockaddr *>(&addr), sizeof(addr)) != 0 ||
        !channel.peer(owner)) channel.close();
    return channel;
}
bool LocalChannel::send(uint32_t type, std::string_view payload) {
    if (!connected()) return false;
    if (!type || payload.size() > max_payload ||
        queued_ + sizeof(Header) + payload.size() > max_queued) { close(); return false; }
    Header header{magic, version, type, uint32_t(payload.size())};
    std::string frame(reinterpret_cast<const char *>(&header), sizeof(header));
    frame.append(payload);
    queued_ += frame.size();
    output_.push_back(std::move(frame));
    return flush();
}
bool LocalChannel::flush() {
    if (!connected()) return false;
    while (!output_.empty()) {
        const auto &front = output_.front();
        ssize_t count = ::send(fd_, front.data() + written_, front.size() - written_, 0);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return true;
        if (count <= 0) { close(); return false; }
        written_ += size_t(count); queued_ -= size_t(count);
        if (written_ == front.size()) { output_.pop_front(); written_ = 0; }
    }
    return true;
}
bool LocalChannel::receive(std::vector<Message> &messages) {
    if (!connected()) return false;
    // Bound work per turn, including a peer that continuously writes.
    char buffer[8192];
    for (unsigned reads = 0; reads < 32; ++reads) {
        const ssize_t size = recv(fd_, buffer, sizeof(buffer), 0);
        if (size < 0 && errno == EINTR) continue;
        if (size < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        if (size <= 0) { close(); return false; }
        input_.append(buffer, size_t(size));
        size_t consumed = 0;
        while (input_.size() - consumed >= sizeof(Header)) {
            Header header{};
            std::memcpy(&header, input_.data() + consumed, sizeof(header));
            if (header.magic != magic || header.version != version || !header.type || header.size > max_payload) {
                close(); return false;
            }
            if (input_.size() - consumed < sizeof(Header) + header.size) break;
            if (messages.size() == 1024) { close(); return false; }
            messages.push_back({header.type, input_.substr(consumed + sizeof(Header), header.size)});
            consumed += sizeof(Header) + header.size;
        }
        input_.erase(0, consumed);
        if (input_.size() > sizeof(Header) + max_payload) { close(); return false; }
    }
    return flush();
}

LocalListener::LocalListener(const std::string &path, mode_t mode) : path_(path) {
    const auto addr = address(path);
    struct stat state{};
    const auto parent = path.substr(0, path.find_last_of('/'));
    if (lstat(parent.c_str(), &state) || !S_ISDIR(state.st_mode) ||
        state.st_uid != geteuid() || (state.st_mode & 0022))
        throw std::runtime_error("Local socket directory must be owned and not writable by others");
    if (lstat(path.c_str(), &state) == 0) {
        if (!S_ISSOCK(state.st_mode) || state.st_uid != geteuid())
            throw std::runtime_error("Refusing to replace an unowned socket path");
        LocalChannel probe(socket(AF_UNIX, SOCK_STREAM, 0));
        if (!probe.connected()) throw std::runtime_error("Cannot check existing local socket");
        const int result = ::connect(probe.descriptor(), reinterpret_cast<const sockaddr *>(&addr), sizeof(addr));
        if (result == 0 || errno != ECONNREFUSED)
            throw std::runtime_error("Existing local socket is live or cannot be safely classified");
        if (unlink(path.c_str())) throw std::runtime_error("Cannot remove stale local socket");
    } else if (errno != ENOENT) throw std::runtime_error("Cannot inspect local socket");
    fd_ = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd_ < 0) throw std::runtime_error("Cannot create local socket");
    if (!setup(fd_) || bind(fd_, reinterpret_cast<const sockaddr *>(&addr), sizeof(addr)) != 0) {
        ::close(fd_); fd_ = -1;
        throw std::runtime_error("Cannot bind local socket");
    }
    if (chmod(path.c_str(), mode) != 0 || listen(fd_, 4) != 0) {
        ::close(fd_); fd_ = -1; unlink(path.c_str());
        throw std::runtime_error("Cannot listen on local socket");
    }
}
LocalListener::~LocalListener() {
    if (fd_ >= 0) { ::close(fd_); unlink(path_.c_str()); }
}
LocalChannel LocalListener::accept(uid_t allowed_uid) {
    LocalChannel channel(::accept(fd_, nullptr, nullptr));
    if (channel.connected() && !channel.peer(allowed_uid)) channel.close();
    return channel;
}
} // namespace mc203se
