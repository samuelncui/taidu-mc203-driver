// SPDX-License-Identifier: MIT
#include "../src/local_channel.hpp"
#include "../src/input_wire.hpp"

#include <CoreFoundation/CoreFoundation.h>
#include <array>
#include <cassert>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <stdexcept>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

using mc203se::LocalChannel;
using mc203se::LocalListener;
using mc203se::Message;

namespace {
struct Header { uint32_t magic = 0x4d433253, version = 1, type = 1, size = 0; };
static_assert(sizeof(Header) == 16);

std::string frame(uint32_t type, std::string_view payload) {
    const Header header{0x4d433253, 1, type, uint32_t(payload.size())};
    std::string result(reinterpret_cast<const char *>(&header), sizeof(header));
    result.append(payload);
    return result;
}

struct Pair {
    LocalChannel receiver;
    int writer = -1;
    Pair() {
        int sockets[2];
        assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
        receiver = LocalChannel(sockets[0]);
        writer = sockets[1];
        assert(receiver.connected());
    }
    ~Pair() { if (writer >= 0) ::close(writer); }
    void write(std::string_view bytes) {
        size_t done = 0;
        while (done < bytes.size()) {
            const ssize_t count = ::write(writer, bytes.data() + done, bytes.size() - done);
            assert(count > 0);
            done += size_t(count);
        }
    }
};

struct Directory {
    std::string path;
    Directory() {
        char name[] = "/tmp/mc203se-channel-XXXXXX";
        char *created = mkdtemp(name);
        assert(created);
        path = created;
        assert(chmod(path.c_str(), 0700) == 0);
    }
    ~Directory() { assert(rmdir(path.c_str()) == 0); }
    std::string socket() const { return path + "/control.sock"; }
};

void expect_listener_failure(const std::string &path) {
    try { LocalListener duplicate(path, 0600); assert(false); }
    catch (const std::runtime_error &) {}
}

sockaddr_un address(const std::string &path) {
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    assert(path.size() < sizeof(addr.sun_path));
    std::memcpy(addr.sun_path, path.c_str(), path.size() + 1);
    return addr;
}
} // namespace

int main() {
    {
        Pair pair;
        assert(pair.receiver.peer(geteuid()));
        assert(!pair.receiver.peer(uid_t(geteuid() + 1)));
        assert(fcntl(pair.receiver.descriptor(), F_GETFL) & O_NONBLOCK);
        assert(fcntl(pair.receiver.descriptor(), F_GETFD) & FD_CLOEXEC);
        // Split header and payload at every boundary, including UTF-8 bytes.
        const std::string payload = "hello \xc3\xa9";
        const std::string encoded = frame(42, payload);
        for (size_t i = 0; i < encoded.size(); ++i) {
            pair.write(std::string_view(encoded).substr(i, 1));
            std::vector<Message> messages;
            assert(pair.receiver.receive(messages));
            assert(messages.size() == (i + 1 == encoded.size() ? 1 : 0));
            if (!messages.empty()) assert(messages[0].type == 42 && messages[0].payload == payload);
        }
        pair.write(frame(1, "") + frame(2, "two") + frame(3, "three"));
        std::vector<Message> messages;
        assert(pair.receiver.receive(messages) && messages.size() == 3);
        assert(messages[0].payload.empty() && messages[1].payload == "two" && messages[2].payload == "three");
        LocalChannel moved = std::move(pair.receiver);
        assert(!pair.receiver.connected() && moved.connected() && moved.peer(geteuid()));
        assert(moved.send(5, "reply"));
        std::array<char, 128> buffer{};
        const ssize_t count = ::read(pair.writer, buffer.data(), buffer.size());
        assert(count == ssize_t(frame(5, "reply").size()));
        assert(std::string_view(buffer.data(), size_t(count)) == frame(5, "reply"));
    }
    for (unsigned bad = 0; bad < 4; ++bad) {
        Pair pair;
        Header header;
        if (bad == 0) header.magic ^= 1;
        if (bad == 1) header.version = 2;
        if (bad == 2) header.type = 0;
        if (bad == 3) header.size = uint32_t(LocalChannel::max_payload + 1);
        pair.write({reinterpret_cast<const char *>(&header), sizeof(header)});
        std::vector<Message> messages;
        assert(!pair.receiver.receive(messages) && !pair.receiver.connected() && messages.empty());
    }
    {
        Pair pair;
        // Exact payload bound, received through many partial reads.
        const std::string payload(LocalChannel::max_payload, 'p');
        const std::string encoded = frame(7, payload);
        std::vector<Message> messages;
        for (size_t offset = 0; offset < encoded.size(); offset += 4096) {
            pair.write(std::string_view(encoded).substr(offset, 4096));
            assert(pair.receiver.receive(messages));
        }
        assert(messages.size() == 1 && messages[0].payload == payload);
    }
    {
        Pair pair;
        std::vector<Message> messages;
        for (unsigned batch = 0; batch < 4; ++batch) {
            std::string encoded;
            for (unsigned i = 0; i < 256; ++i) encoded += frame(1, "");
            pair.write(encoded);
            assert(pair.receiver.receive(messages));
        }
        pair.write(frame(1, ""));
        assert(!pair.receiver.receive(messages) && !pair.receiver.connected());
        assert(messages.size() == 1024);
    }
    {
        Pair pair;
        pair.write(frame(1, "truncated").substr(0, 18));
        std::vector<Message> messages;
        assert(pair.receiver.receive(messages) && messages.empty());
        ::close(pair.writer); pair.writer = -1;
        assert(!pair.receiver.receive(messages) && !pair.receiver.connected() && messages.empty());
    }
    {
        Pair pair;
        ::close(pair.writer); pair.writer = -1;
        assert(!pair.receiver.send(1, "closed peer") && !pair.receiver.connected());
    }
    {
        Pair pair;
        assert(!pair.receiver.send(1, std::string(LocalChannel::max_payload + 1, 'x')));
        assert(!pair.receiver.connected());
    }
    {
        Pair pair;
        assert(!pair.receiver.send(0, "") && !pair.receiver.connected());
    }
    {
        Pair pair;
        int capacity = 1024;
        assert(setsockopt(pair.receiver.descriptor(), SOL_SOCKET, SO_SNDBUF, &capacity, sizeof(capacity)) == 0);
        const std::string payload(32768, 'q');
        unsigned accepted = 0;
        while (pair.receiver.send(1, payload)) {
            ++accepted;
            assert(accepted < 100); // A blocked peer cannot grow an unbounded queue.
        }
        assert(accepted > 0 && !pair.receiver.connected());
    }
    {
        Pair pair;
        int capacity = 1024;
        assert(setsockopt(pair.receiver.descriptor(), SOL_SOCKET, SO_SNDBUF, &capacity, sizeof(capacity)) == 0);
        LocalChannel receiving(pair.writer);
        pair.writer = -1;
        // Three large frames force partial writes, then survive moving the
        // sender while its output queue still contains unsent payload bytes.
        for (unsigned i = 0; i < 3; ++i) assert(pair.receiver.send(i + 1, std::string(60000, char('a' + i))));
        LocalChannel sending = std::move(pair.receiver);
        std::vector<Message> messages;
        for (unsigned turn = 0; messages.size() < 3 && turn < 512; ++turn) {
            assert(receiving.receive(messages));
            assert(sending.flush());
        }
        assert(messages.size() == 3);
        for (unsigned i = 0; i < 3; ++i)
            assert(messages[i].type == i + 1 && messages[i].payload == std::string(60000, char('a' + i)));
    }
    {
        Directory directory;
        const std::string path = directory.socket();
        assert(!LocalChannel::connect(path, geteuid()).connected());
        {
            LocalListener listener(path, 0600);
            struct stat state{};
            assert(lstat(path.c_str(), &state) == 0 && S_ISSOCK(state.st_mode));
            assert((state.st_mode & 0777) == 0600 && state.st_uid == geteuid());
            assert(!listener.accept(geteuid()).connected()); // Nonblocking empty accept.
            assert(!LocalChannel::connect(path, uid_t(geteuid() + 1)).connected());
            auto client = LocalChannel::connect(path, geteuid());
            assert(client.connected() && client.peer(geteuid()));
            auto server = listener.accept(geteuid());
            assert(server.connected() && server.peer(geteuid()));
            assert(client.send(91, "authorized"));
            std::vector<Message> messages;
            assert(server.receive(messages) && messages.size() == 1 && messages[0].payload == "authorized");
            // Live-path detection must not replace the original listener.
            expect_listener_failure(path);
            // The probe has already closed; peer credential lookup may reject
            // that closed connection. Draining it must preserve the listener.
            auto probe = listener.accept(geteuid());
            auto still_live = LocalChannel::connect(path, geteuid());
            assert(still_live.connected());
            auto still_accepting = listener.accept(geteuid());
            assert(still_accepting.connected());
            auto denied_client = LocalChannel::connect(path, geteuid());
            assert(denied_client.connected());
            auto denied_server = listener.accept(uid_t(geteuid() + 1));
            assert(!denied_server.connected());
            messages.clear();
            assert(!denied_client.receive(messages));
        }
        assert(access(path.c_str(), F_OK) != 0 && errno == ENOENT);
        // A bound socket with no listener is stale and can be replaced.
        int stale = socket(AF_UNIX, SOCK_STREAM, 0);
        assert(stale >= 0);
        const auto addr = address(path);
        assert(bind(stale, reinterpret_cast<const sockaddr *>(&addr), sizeof(addr)) == 0);
        ::close(stale);
        { LocalListener replacement(path, 0600); }
        // Ordinary files and symlinks are preserved, even when owned by us.
        int file = open(path.c_str(), O_CREAT | O_WRONLY | O_EXCL, 0600);
        assert(file >= 0); ::close(file);
        expect_listener_failure(path);
        assert(unlink(path.c_str()) == 0);
        assert(symlink("does-not-exist", path.c_str()) == 0);
        expect_listener_failure(path);
        assert(!LocalChannel::connect(path, geteuid()).connected());
        assert(unlink(path.c_str()) == 0);
        assert(chmod(directory.path.c_str(), 0777) == 0);
        expect_listener_failure(path);
        assert(chmod(directory.path.c_str(), 0700) == 0);
    }
    {
        // A watched channel wakes the main run loop only for unread data, and
        // its descriptor closes from the main queue after close().
        Pair pair;
        static int wakes;
        pair.receiver.wake_when_readable(+[] { ++wakes; CFRunLoopStop(CFRunLoopGetMain()); });
        assert(CFRunLoopRunInMode(kCFRunLoopDefaultMode, .05, false) == kCFRunLoopRunTimedOut && wakes == 0);
        pair.write(frame(7, "x"));
        assert(CFRunLoopRunInMode(kCFRunLoopDefaultMode, 2, false) == kCFRunLoopRunStopped && wakes > 0);
        std::vector<Message> messages;
        assert(pair.receiver.receive(messages) && messages.size() == 1 && messages[0].type == 7);
        // One wake may already be queued from before the read; then it is quiet.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, .05, false);
        wakes = 0;
        assert(CFRunLoopRunInMode(kCFRunLoopDefaultMode, .05, false) == kCFRunLoopRunTimedOut && wakes == 0);
        LocalChannel moved = std::move(pair.receiver);
        pair.write(frame(8, ""));
        assert(CFRunLoopRunInMode(kCFRunLoopDefaultMode, 2, false) == kCFRunLoopRunStopped && wakes > 0);
        moved.close();
        assert(!moved.connected());
        char byte;
        assert(fcntl(pair.writer, F_SETFL, O_NONBLOCK) == 0);
        assert(read(pair.writer, &byte, 1) < 0 && errno == EAGAIN);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, .05, false);
        assert(read(pair.writer, &byte, 1) == 0);
    }
    {
        using namespace mc203se::input;
        const ContextWire original{1};
        ContextWire decoded{};
        assert(unpack(bytes(original), decoded));
        assert(decoded.ready == original.ready && decoded.version == original.version);
        assert(!unpack(bytes(original).substr(1), decoded));
    }
    std::puts("local channel and input wire tests passed");
}
