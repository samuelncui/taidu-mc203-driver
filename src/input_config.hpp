// SPDX-License-Identifier: MIT
#pragma once

#include "input_types.hpp"

#include <stdexcept>
#include <string_view>

namespace mc203se::input {

inline constexpr size_t config_max_bytes = 128 * 1024;
inline constexpr size_t config_max_bindings = 256;
inline constexpr size_t config_max_applications = 128;

class ConfigError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

Config default_config();
// Parses one YAML document. Explicit bindings replace the default bindings.
// A binding implies remap for its trigger and held buttons unless their mode
// is explicitly set; explicit passthrough/button cannot also consume that input.
Config parse_config(std::string_view yaml);

} // namespace mc203se::input
