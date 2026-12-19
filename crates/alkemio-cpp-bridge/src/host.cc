#include "alkemio_cpp_bridge_host.h"
#include "alkemio-cpp-bridge/src/lib.rs.h"

#include <mutex>
#include <unordered_map>

namespace alkemio::cpp_bridge {

CppSecureStoreOpResult cpp_secure_store_get(const CppSecureStoreHost &host,
                                            rust::Str key) {
    CppSecureStoreOpResult res{};
    bool found = false;
    std::string value;
    std::string error;
    res.ok = host.get_value(std::string(key.data(), key.size()), found, value, error);
    res.found = found;
    res.value = rust::String::lossy(value);
    res.error_message = rust::String::lossy(error);
    return res;
}

CppSecureStoreOpResult cpp_secure_store_set(const CppSecureStoreHost &host,
                                            rust::Str key,
                                            rust::Str value) {
    CppSecureStoreOpResult res{};
    std::string error;
    res.ok = host.set_value(std::string(key.data(), key.size()),
                            std::string(value.data(), value.size()),
                            error);
    res.found = false;
    res.error_message = rust::String::lossy(error);
    return res;
}

CppSecureStoreOpResult cpp_secure_store_remove(const CppSecureStoreHost &host,
                                               rust::Str key) {
    CppSecureStoreOpResult res{};
    std::string error;
    res.ok = host.remove_value(std::string(key.data(), key.size()), error);
    res.found = false;
    res.error_message = rust::String::lossy(error);
    return res;
}

rust::String cpp_secure_store_writer_scope_id(const CppSecureStoreHost &host) {
    return rust::String::lossy(host.writer_scope_id());
}

namespace {

class InMemoryCppSecureStore final : public CppSecureStoreHost {
public:
    bool get_value(const std::string &key,
                   bool &out_found,
                   std::string &out_value,
                   std::string &out_error) const override {
        std::lock_guard<std::mutex> lock(m_mutex);
        auto it = m_values.find(key);
        if (it == m_values.end()) {
            out_found = false;
            out_value.clear();
        } else {
            out_found = true;
            out_value = it->second;
        }
        out_error.clear();
        return true;
    }

    bool set_value(const std::string &key,
                   const std::string &value,
                   std::string &out_error) const override {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_values[key] = value;
        out_error.clear();
        return true;
    }

    bool remove_value(const std::string &key,
                      std::string &out_error) const override {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_values.erase(key);
        out_error.clear();
        return true;
    }

    std::string writer_scope_id() const override { return {}; }

private:
    mutable std::mutex m_mutex;
    mutable std::unordered_map<std::string, std::string> m_values;
};

} // namespace

std::unique_ptr<CppSecureStoreHost> new_in_memory_secure_store() {
    return std::make_unique<InMemoryCppSecureStore>();
}

} // namespace alkemio::cpp_bridge
