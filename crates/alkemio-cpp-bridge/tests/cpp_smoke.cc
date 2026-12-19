#include "alkemio_cpp_bridge.h"

#include <cassert>
#include <filesystem>
#include <iostream>
#include <string>

int main() {
    namespace fs = std::filesystem;
    const fs::path tempDir = fs::temp_directory_path() / "alkemio-cpp-bridge-smoke";
    fs::remove_all(tempDir);
    fs::create_directories(tempDir);

    alkemio::cpp_bridge::CppEngineConfig cfg{};
    cfg.homeserver_url = "https://alkem.io";
    cfg.graphql_url = "https://alkem.io/graphql";
    cfg.server_name = "alkem.io";
    cfg.data_dir = tempDir.string();
    cfg.oauth_client_id = "alkemio-messenger";
    cfg.oauth_redirect_uri = "http://127.0.0.1/callback";

    auto store = alkemio::cpp_bridge::new_in_memory_secure_store();
    auto client = alkemio::cpp_bridge::create_client(cfg, std::move(store));

    auto restored = client->restore_session();
    assert(!restored.error.has_error);
    assert(!restored.value);

    auto convs = client->cached_conversations(alkemio::cpp_bridge::CppChatFilterKind::All, false);
    assert(convs.error.has_error);
    assert(convs.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    assert(convs.rooms.empty());

    auto bad = client->cached_timeline("invalid-uuid", 20);
    assert(bad.error.has_error);
    assert(bad.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);

    client->cancel_login();

    auto shut = client->shutdown();
    assert(!shut.error.has_error);

    auto evs = client->wait_next_events(2500);
    assert(evs.empty());

    fs::remove_all(tempDir);
    std::cout << "alkemio-cpp-bridge C++20 smoke PASS\n";
    return 0;
}
