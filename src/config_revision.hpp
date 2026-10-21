// SPDX-License-Identifier: MIT
#pragma once
#include <CommonCrypto/CommonDigest.h>
#include <string>
#include <string_view>

namespace mc203se::input {
inline std::string config_revision(std::string_view source) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(source.data(), CC_LONG(source.size()), digest);
    const char hex[] = "0123456789abcdef";
    std::string result;
    result.reserve(64);
    for (unsigned char byte : digest) { result += hex[byte >> 4]; result += hex[byte & 15]; }
    return result;
}
} // namespace mc203se::input
