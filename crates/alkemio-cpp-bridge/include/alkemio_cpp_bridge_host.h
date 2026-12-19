#pragma once

#include "rust/cxx.h"
#include <memory>
#include <string>

namespace alkemio::cpp_bridge {

struct CppSecureStoreOpResult;

/// Pure C++20 encrypted credential-store host interface (zero Qt headers).
///
/// Desktop shells (`clients/desktop`) wrap their OS keyring (`LinuxSecureStore` /
/// `WindowsCredentialStore`) in a tiny subclass of `CppSecureStoreHost` and hand
/// ownership via `std::unique_ptr<CppSecureStoreHost>` to `create_client(...)`.
class CppSecureStoreHost {
public:
    virtual ~CppSecureStoreHost() = default;

    /// Returns `{ok, found, value, error_message}`.
    virtual bool get_value(const std::string &key,
                           bool &out_found,
                           std::string &out_value,
                           std::string &out_error) const = 0;

    /// Stores `value` under `key`; returns `false` and populates `out_error` on failure.
    virtual bool set_value(const std::string &key,
                           const std::string &value,
                           std::string &out_error) const = 0;

    /// Removes `key`; returns `false` and populates `out_error` on failure.
    virtual bool remove_value(const std::string &key,
                              std::string &out_error) const = 0;

    /// Stable namespace identifier passed to Rust `TokenManager::StoreWriterLease`
    /// (empty string when no cross-instance writer namespace applies).
    virtual std::string writer_scope_id() const = 0;
};

CppSecureStoreOpResult cpp_secure_store_get(const CppSecureStoreHost &host,
                                            rust::Str key);
CppSecureStoreOpResult cpp_secure_store_set(const CppSecureStoreHost &host,
                                            rust::Str key,
                                            rust::Str value);
CppSecureStoreOpResult cpp_secure_store_remove(const CppSecureStoreHost &host,
                                               rust::Str key);
rust::String cpp_secure_store_writer_scope_id(const CppSecureStoreHost &host);

/// Built-in in-memory secure store host for C++ unit tests and smoke binaries.
std::unique_ptr<CppSecureStoreHost> new_in_memory_secure_store();

} // namespace alkemio::cpp_bridge
