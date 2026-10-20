// SPDX-License-Identifier: MIT
#pragma once

#include <os/log.h>
#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstring>

namespace mc203se {

// Status text only: callers must not pass reports, device strings or private paths.
// Keep foreground lines and mirror bounded, public text to macOS unified logging.
inline void log(const char *format, ...) __attribute__((format(printf, 1, 2)));
inline void log(const char *format, ...) {
    const int saved_errno = errno;
    char message[1024];
    va_list arguments;
    va_start(arguments, format);
    int written = std::vsnprintf(message, sizeof(message) - 1, format, arguments);
    va_end(arguments);
    if (written >= 0) {
        std::size_t length = std::strlen(message);
        if (!length || message[length - 1] != '\n') message[length++] = '\n';
        message[length] = 0;
        std::fputs(message, stdout);
        message[length - 1] = 0;
        static os_log_t runtime = os_log_create("org.mc203se.adapter", "runtime");
        os_log_with_type(runtime, OS_LOG_TYPE_DEFAULT, "%{public}s", message);
    }
    errno = saved_errno;
}

} // namespace mc203se
