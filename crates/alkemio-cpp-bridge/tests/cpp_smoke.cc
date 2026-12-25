#include "alkemio_cpp_bridge.h"
#include "rust/cxx.h"

#include <cassert>
#include <filesystem>
#include <future>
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

    auto badThread = client->cached_thread("invalid-uuid", "invalid-uuid", 20);
    assert(badThread.error.has_error);
    assert(badThread.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);

    auto documentEvents = client->subscribe_document_events();
    assert(!documentEvents.error.has_error);
    auto change = client->wait_document_change(*documentEvents.events, 0);
    assert(!change.session.has_value && !change.refresh_all && !change.closed);

    alkemio::cpp_bridge::CppCollabIdentity identity{};
    identity.name = "Fixture";
    identity.color = "#112233";
    auto invalidMemo = client->open_memo("invalid-uuid", alkemio::cpp_bridge::CppDocumentIntent::Edit,
                                        std::move(identity));
    assert(invalidMemo.error.has_error);
    assert(invalidMemo.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    assert(invalidMemo.memo->status().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    auto invalidBoard = client->open_whiteboard("invalid-uuid", alkemio::cpp_bridge::CppDocumentIntent::View);
    assert(invalidBoard.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    assert(invalidBoard.board->status().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->take_frame({}).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->discard_local_edits().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->reload_saved().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->close().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->minimap().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->find_text("needle").error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(invalidBoard.board->fit_element("target").error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    alkemio::cpp_bridge::CppBoardUiState boardUi{};
    assert(boardUi.selected_ids.empty());
    assert(!boardUi.selected_image_id.has_value);
    assert(!boardUi.selected_image_crop.has_value);
    assert(!boardUi.selected_elbow_id.has_value);
    assert(boardUi.selected_elbow_interior_segments.empty());
    assert(boardUi.selected_elbow_pinned_segments.empty());
    alkemio::cpp_bridge::CppBoardCommand crop{};
    crop.kind = alkemio::cpp_bridge::CppBoardCommandKind::SetImageCrop;
    crop.has_crop = true;
    crop.crop = {1, 2, 10, 20, 100, 100};
    assert(invalidBoard.board->command(std::move(crop)).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    alkemio::cpp_bridge::CppBoardCommand pin{};
    pin.kind = alkemio::cpp_bridge::CppBoardCommandKind::PinElbowSegment;
    pin.segment_index = 2;
    pin.pinned = true;
    assert(invalidBoard.board->command(std::move(pin)).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    auto editBoard = client->open_whiteboard("00000000-0000-0000-0000-000000000001", alkemio::cpp_bridge::CppDocumentIntent::Edit);
    assert(editBoard.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    alkemio::cpp_bridge::CppBoardCommand selectAll{};
    selectAll.kind = alkemio::cpp_bridge::CppBoardCommandKind::SelectAll;
    assert(editBoard.board->command(std::move(selectAll)).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->pointer_batch({}, {}).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->send_reaction("👍", 0, 0).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->start_timer(1).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->cancel_timer().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->upload_board_image({}).error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    assert(editBoard.board->export_excalidraw_json().error.kind == alkemio::cpp_bridge::CppErrorKind::Unavailable);
    auto unresolvedDocument = client->resolve_document_link("https://example.test/memos/sample");
    assert(!unresolvedDocument.error.has_error && !unresolvedDocument.value.found);

    alkemio::cpp_bridge::CppAlkemioNotificationItem notifSample{};
    notifSample.has_document_target = true;
    notifSample.document_id = "00000000-0000-0000-0000-000000000001";
    notifSample.document_kind = alkemio::cpp_bridge::CppDocumentKind::Memo;
    notifSample.document_title = "Sample Memo";
    notifSample.document_url = "https://alkem.io/hub/demo/memos/sample";
    notifSample.target_room_id = "00000000-0000-0000-0000-000000000002";
    notifSample.target_message_id = "00000000-0000-0000-0000-000000000003";
    notifSample.target_space_id = "00000000-0000-0000-0000-000000000004";
    notifSample.target_post_id = "00000000-0000-0000-0000-000000000005";
    notifSample.target_request_id = "00000000-0000-0000-0000-000000000006";
    assert(notifSample.has_document_target &&
           notifSample.document_kind == alkemio::cpp_bridge::CppDocumentKind::Memo);

    // WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & Collabora WOPI smoke checks
    auto badInterest = client->acquire_room_interest(
        "00000000-0000-0000-0000-000000000001", alkemio::cpp_bridge::CppRoomKind::Direct);
    assert(badInterest.error.has_error);
    assert(badInterest.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    auto unauthInterest = client->acquire_room_interest(
        "00000000-0000-0000-0000-000000000001", alkemio::cpp_bridge::CppRoomKind::Comments);
    assert(unauthInterest.error.has_error);
    assert(unauthInterest.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    assert(!client->release_room_interest(999).error.has_error);
    auto badCtx = client->fetch_room_message_context("invalid-uuid", "invalid-uuid", 20);
    assert(badCtx.error.has_error);
    assert(badCtx.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    auto unauthSpaces = client->cached_spaces_json();
    assert(unauthSpaces.error.has_error);
    assert(unauthSpaces.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto badWopi = client->open_wopi_document("invalid-uuid");
    assert(badWopi.error.has_error);
    assert(badWopi.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    auto unauthWopi = client->open_wopi_document("00000000-0000-0000-0000-000000000001");
    assert(unauthWopi.error.has_error);
    assert(unauthWopi.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);

    // WP-M7-1c: Unified link router, PDF fetch, named RoomInterest slots & DRY helpers
    assert(!client->set_room_interest_slot("main", "", alkemio::cpp_bridge::CppRoomKind::Comments).error.has_error);
    assert(!client->clear_all_room_interest_slots().error.has_error);
    auto extLink = client->resolve_alkemio_link_json("https://example.org/docs");
    assert(!extLink.error.has_error);
    assert(std::string(extLink.value).find("\"external_url\"") != std::string::npos);
    auto chatLink = client->resolve_alkemio_link_json("https://alkem.io/?chat=00000000-0000-0000-0000-000000000001");
    assert(!chatLink.error.has_error);
    assert(std::string(chatLink.value).find("\"chat\"") != std::string::npos);
    auto unauthPdf = client->fetch_document_pdf_json("00000000-0000-0000-0000-000000000001");
    assert(unauthPdf.error.has_error);
    assert(unauthPdf.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto pollEval = alkemio::cpp_bridge::evaluate_poll_selection(2, 0, true, 3);
    assert(pollEval.can_submit && pollEval.effective_max == 0 &&
           pollEval.hint_kind == alkemio::cpp_bridge::CppPollChoiceHintKind::AtLeast);
    assert(alkemio::cpp_bridge::evaluate_wopi_navigation(
               "https://office.alkem.io/cool.html",
               "https://office.alkem.io/frame",
               true,
               false) == alkemio::cpp_bridge::CppWopiNavigationDecision::AllowInFrame);
    assert(alkemio::cpp_bridge::compute_wopi_refresh_delay_ms(3'600'000, 0) == 2'400'000);
    assert(alkemio::cpp_bridge::safe_wopi_browser_url(
               "https://alkem.io/coastal/doc",
               "https://office.alkem.io/cool.html") == "https://alkem.io/coastal/doc");
    alkemio::cpp_bridge::CppAlkemioNotificationItem notif{};
    notif.id = "00000000-0000-0000-0000-000000000010";
    notif.category = "SPACES";
    notif.kind = "callout_opened";
    notif.is_read = true;
    rust::Vec<rust::String> emptyIds;
    rust::Slice<const rust::String> emptySlice(emptyIds.data(), emptyIds.size());
    assert(alkemio::cpp_bridge::classify_activity_briefing_section(
               notif, emptySlice, emptySlice, emptySlice) ==
           alkemio::cpp_bridge::CppActivityBriefingSection::StillOpen);
    rust::Vec<rust::String> doneIds;
    doneIds.push_back(notif.id);
    rust::Slice<const rust::String> doneSlice(doneIds.data(), doneIds.size());
    assert(alkemio::cpp_bridge::classify_activity_briefing_section(
               notif, emptySlice, emptySlice, doneSlice) ==
           alkemio::cpp_bridge::CppActivityBriefingSection::Earlier);

    // WP-M7-1d: grouped Activity reply cards, reload PDF & Space-leave eviction smoke
    alkemio::cpp_bridge::CppAlkemioNotificationItem c1{};
    c1.id = "00000000-0000-0000-0000-000000000021";
    c1.category = "SPACES";
    c1.kind = "comment_created";
    c1.title = "Proposal";
    c1.actor_name = "Maya Lin";
    c1.target_post_id = "00000000-0000-0000-0000-000000000099";
    c1.is_read = false;
    c1.created_at_ms = 2000;
    alkemio::cpp_bridge::CppAlkemioNotificationItem c2 = c1;
    c2.id = "00000000-0000-0000-0000-000000000022";
    c2.actor_name = "Alex Mercer";
    c2.created_at_ms = 1000;
    rust::Vec<alkemio::cpp_bridge::CppAlkemioNotificationItem> commentItems;
    commentItems.push_back(c1);
    commentItems.push_back(c2);
    rust::Slice<const alkemio::cpp_bridge::CppAlkemioNotificationItem> commentSlice(
        commentItems.data(), commentItems.size());
    auto grouped = alkemio::cpp_bridge::group_activity_briefing_items(
        commentSlice, emptySlice, emptySlice, emptySlice);
    assert(grouped.size() == 1);
    assert(grouped[0].is_grouped);
    assert(grouped[0].total_count == 2);
    assert(grouped[0].actor_names.size() == 2);
    auto reloadUnauth = client->reload_document_pdf_json("00000000-0000-0000-0000-000000000001");
    assert(reloadUnauth.error.has_error);
    assert(reloadUnauth.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto evictOk = client->evict_space_local_state(
        "00000000-0000-0000-0000-000000000055", emptySlice);
    assert(!evictOk.error.has_error);

    // WP-M7-2: Phase 2 Contribute, Watch, Search, Forum, Live Context & mention helper smoke
    assert(alkemio::cpp_bridge::is_personal_mention_notification("user_mentioned"));
    assert(!alkemio::cpp_bridge::is_personal_mention_notification("organization_mention"));
    assert(alkemio::cpp_bridge::resolve_activity_feed_tap(
               alkemio::cpp_bridge::CppActivityFeedTapInput{false, false, true, true, false}) ==
           alkemio::cpp_bridge::CppActivityFeedTapAction::SelectOrPushDetail);
    assert(alkemio::cpp_bridge::resolve_activity_feed_tap(
               alkemio::cpp_bridge::CppActivityFeedTapInput{true, false, true, true, false}) ==
           alkemio::cpp_bridge::CppActivityFeedTapAction::OpenDocument);
    assert(alkemio::cpp_bridge::resolve_activity_feed_tap(
               alkemio::cpp_bridge::CppActivityFeedTapInput{false, false, false, false, true}) ==
           alkemio::cpp_bridge::CppActivityFeedTapAction::SelectOrPushDetail);
    assert(alkemio::cpp_bridge::resolve_activity_open_target(
               alkemio::cpp_bridge::CppActivityOpenTargetInput{
                   true, false, true, true, true, false, false, false}) ==
           alkemio::cpp_bridge::CppActivityOpenTargetAction::OpenDocument);
    assert(alkemio::cpp_bridge::resolve_activity_open_target(
               alkemio::cpp_bridge::CppActivityOpenTargetInput{
                   false, false, true, true, true, false, false, false}) ==
           alkemio::cpp_bridge::CppActivityOpenTargetAction::OpenBrowser);
    auto liveCtxOk = client->set_live_context("", "", "");
    assert(!liveCtxOk.error.has_error);
    auto spaceLiveEvents = client->subscribe_space_live_events();
    assert(!spaceLiveEvents.error.has_error);
    auto livePoll = client->wait_space_live_event(*spaceLiveEvents.events, 0);
    assert(!livePoll.event_json.has_value && !livePoll.refresh_all && !livePoll.closed);
    auto forumUnauth = client->get_platform_forum_json();
    assert(forumUnauth.error.has_error);
    assert(forumUnauth.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto reactUnauth = client->react_to_post_json("00000000-0000-0000-0000-000000000001", "👍");
    assert(reactUnauth.error.has_error);
    assert(reactUnauth.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto applyUnauth = client->apply_to_space_json("00000000-0000-0000-0000-000000000001", "[]");
    assert(applyUnauth.error.has_error);
    assert(applyUnauth.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);
    auto openedUnauth = client->list_opened_activity_item_ids_json();
    assert(openedUnauth.error.has_error);
    assert(openedUnauth.error.kind == alkemio::cpp_bridge::CppErrorKind::Unauthenticated);

    client->cancel_login();
    auto wait = std::async(std::launch::async, [&] {
        return client->wait_document_change(*documentEvents.events, 5000);
    });
    auto waitLive = std::async(std::launch::async, [&] {
        return client->wait_space_live_event(*spaceLiveEvents.events, 5000);
    });
    auto shut = client->shutdown();
    assert(!shut.error.has_error);
    assert(wait.wait_for(std::chrono::seconds(1)) == std::future_status::ready);
    assert(wait.get().closed);
    assert(waitLive.wait_for(std::chrono::seconds(1)) == std::future_status::ready);
    assert(waitLive.get().closed);

    auto evs = client->wait_next_events(2500);
    assert(evs.empty());

    // Slice 6 shared Rust helpers over C++20 bridge
    auto cats = alkemio::cpp_bridge::emoji_categories();
    assert(cats.size() == 9);
    auto joys = alkemio::cpp_bridge::search_emojis(":joy", 5);
    assert(!joys.empty());
    auto sc = alkemio::cpp_bridge::trailing_emoji_shortcode_query("hi :roc");
    assert(sc.has_query && sc.query == "roc");
    auto mq = alkemio::cpp_bridge::trailing_mention_query("Hello @May");
    assert(mq.has_query && mq.query == "May");
    assert(alkemio::cpp_bridge::normalize_call_participant_name("You (You)", true) == "You");
    assert(alkemio::cpp_bridge::normalize_call_participant_name("Maya (You)", false) == "Maya");
    assert(alkemio::cpp_bridge::resolve_call_surface(true, false) ==
           alkemio::cpp_bridge::CppCallSurfaceMode::MinimizedCard);
    auto shareStarted = alkemio::cpp_bridge::reconcile_call_layout_for_screen_share(
        alkemio::cpp_bridge::CppCallLayoutMode::Grid,
        false,
        alkemio::cpp_bridge::CppCallLayoutMode::Grid,
        false,
        true,
        true);
    assert(shareStarted.layout_mode == alkemio::cpp_bridge::CppCallLayoutMode::ShareFocus);
    assert(shareStarted.has_pre_share_layout);
    assert(shareStarted.pre_share_layout == alkemio::cpp_bridge::CppCallLayoutMode::Grid);
    auto shareEnded = alkemio::cpp_bridge::reconcile_call_layout_for_screen_share(
        shareStarted.layout_mode,
        shareStarted.has_pre_share_layout,
        shareStarted.pre_share_layout,
        true,
        false,
        false);
    assert(shareEnded.layout_mode == alkemio::cpp_bridge::CppCallLayoutMode::Grid);
    assert(!shareEnded.has_pre_share_layout);
    assert(!alkemio::cpp_bridge::can_start_call_in_room(
        alkemio::cpp_bridge::CppRoomKind::Direct, true));
    assert(alkemio::cpp_bridge::format_call_elapsed_duration(65) == "01:05");
    assert(alkemio::cpp_bridge::infer_mime_type_from_filename("spec.pdf") == "application/pdf");

    // WP-M7-1e: docked Memo breakpoints & poll result visibility over C++20 bridge
    assert(alkemio::cpp_bridge::resolve_docked_memo_layout(1640) ==
           alkemio::cpp_bridge::CppDockedMemoLayoutMode::FullWorkbench);
    assert(alkemio::cpp_bridge::resolve_docked_memo_layout(1340) ==
           alkemio::cpp_bridge::CppDockedMemoLayoutMode::AutoHideSidebar);
    assert(alkemio::cpp_bridge::resolve_docked_memo_layout(1000) ==
           alkemio::cpp_bridge::CppDockedMemoLayoutMode::ReferenceStripSideDiscussion);
    assert(alkemio::cpp_bridge::resolve_docked_memo_layout(900) ==
           alkemio::cpp_bridge::CppDockedMemoLayoutMode::ReferenceStripOverlayDrawer);
    assert(alkemio::cpp_bridge::should_show_poll_results(
        false, alkemio::cpp_bridge::CppPollResultsVisibility::Visible, true));
    assert(!alkemio::cpp_bridge::should_show_poll_results(
        false, alkemio::cpp_bridge::CppPollResultsVisibility::Hidden, true));
    assert(alkemio::cpp_bridge::should_show_poll_results(
        true, alkemio::cpp_bridge::CppPollResultsVisibility::Hidden, true));
    assert(alkemio::cpp_bridge::should_show_poll_total(
        false, alkemio::cpp_bridge::CppPollResultsVisibility::TotalOnly, true));
    assert(!alkemio::cpp_bridge::should_show_poll_total(
        false, alkemio::cpp_bridge::CppPollResultsVisibility::Hidden, true));

    // WP-M6: MatrixRTC signaling + LiveKit WebRTC media bridge smoke checks
    auto badJoin = client->join_call("invalid-uuid", "call-1");
    assert(badJoin.error.has_error);
    assert(badJoin.error.kind == alkemio::cpp_bridge::CppErrorKind::InvalidArgument);
    auto snap = client->call_media_snapshot();
    assert(snap.connection_state == alkemio::cpp_bridge::CppCallConnectionState::Disconnected);
    assert(snap.participants.empty());
    auto frames = client->call_media_poll_video_frames();
    assert(frames.empty());
    auto disc = client->call_media_disconnect();
    assert(!disc.error.has_error);

    fs::remove_all(tempDir);
    std::cout << "alkemio-cpp-bridge C++20 smoke PASS\n";
    return 0;
}
