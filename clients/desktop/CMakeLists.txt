cmake_minimum_required(VERSION 3.24)

set(ALKEMIO_VERSION "0.0.1" CACHE STRING "Alkemio Messenger semantic release version (e.g. 0.0.1)")
string(REGEX REPLACE "^v" "" ALKEMIO_VERSION_CLEAN "${ALKEMIO_VERSION}")
if(NOT ALKEMIO_VERSION_CLEAN MATCHES "^([0-9]+)\\.([0-9]+)\\.([0-9]+)")
    message(FATAL_ERROR "ALKEMIO_VERSION must start with MAJOR.MINOR.PATCH (got '${ALKEMIO_VERSION}')")
endif()
set(ALKEMIO_VER_MAJOR "${CMAKE_MATCH_1}")
set(ALKEMIO_VER_MINOR "${CMAKE_MATCH_2}")
set(ALKEMIO_VER_PATCH "${CMAKE_MATCH_3}")

project(alkemio_desktop VERSION ${ALKEMIO_VER_MAJOR}.${ALKEMIO_VER_MINOR}.${ALKEMIO_VER_PATCH} LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)

find_package(Qt6 6.8 REQUIRED COMPONENTS
    Core
    Gui
    Widgets
    Quick
    QuickControls2
    Svg
    Multimedia
)
find_package(Qt6 6.8 QUIET COMPONENTS WebEngineQuick)
find_package(Qt6 6.8 QUIET COMPONENTS Pdf)

if(UNIX AND NOT APPLE)
    find_package(Qt6 6.8 REQUIRED COMPONENTS DBus)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(LIBSECRET REQUIRED IMPORTED_TARGET libsecret-1)
    pkg_check_modules(LIBPIPEWIRE IMPORTED_TARGET libpipewire-0.3)
endif()

option(ALKEMIO_DESKTOP_BUILD_TESTS "Build C++ and QML automated tests" ON)
option(ALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE "Fail configure if Rust alkemio-cpp-bridge is missing (fail-closed for Release packaging)" OFF)
if(ALKEMIO_DESKTOP_BUILD_TESTS)
    find_package(Qt6 6.8 REQUIRED COMPONENTS Test QuickTest)
    enable_testing()
endif()

qt_standard_project_setup(REQUIRES 6.8)

# Shared core library (bridge + models + platform shims) linked by app and C++/QML tests.
set(ALKEMIO_PLATFORM_SOURCES
    src/platform/DesktopCliOptions.h
    src/platform/PlatformShim.h
    src/platform/ScreenCaptureShim.h
    src/platform/ScreenCaptureShim.cpp
    src/platform/MediaDeviceManager.h
    src/platform/MediaDeviceManager.cpp
    src/calls/CallVideoSurface.h
    src/calls/CallVideoSurface.cpp
    src/calls/LocalCameraCapture.h
    src/calls/LocalCameraCapture.cpp
)
if(UNIX AND NOT APPLE)
    list(APPEND ALKEMIO_PLATFORM_SOURCES
        src/platform/linux/LinuxSecureStore.h
        src/platform/linux/LinuxSecureStore.cpp
        src/platform/linux/LinuxPlatformShim.h
        src/platform/linux/LinuxPlatformShim.cpp
    )
elseif(WIN32)
    list(APPEND ALKEMIO_PLATFORM_SOURCES
        src/platform/windows/WindowsPlatformShim.h
        src/platform/windows/WindowsPlatformShim.cpp
    )
endif()

add_library(alkemio_desktop_core STATIC
    src/bridge/BackendTypes.h
    src/bridge/UserFacingError.h
    src/bridge/UserFacingError.cpp
    src/bridge/AlkemioBackend.h
    src/bridge/MockAlkemioBackend.h
    src/bridge/MockAlkemioBackend.cpp
    src/bridge/LiveAlkemioBackend.h
    src/bridge/LiveAlkemioBackend.cpp
    src/bridge/RoomListModel.h
    src/bridge/RoomListModel.cpp
    src/bridge/FolderListModel.h
    src/bridge/FolderListModel.cpp
    src/bridge/QuickSwitcherModel.h
    src/bridge/QuickSwitcherModel.cpp
    src/bridge/NotificationFeedModel.h
    src/bridge/NotificationFeedModel.cpp
    src/bridge/MemoDocumentController.h
    src/bridge/MemoDocumentController.cpp
    src/bridge/WhiteboardDocumentController.h
    src/bridge/WhiteboardDocumentController.cpp
    src/bridge/WopiOriginPolicy.h
    src/bridge/WopiOriginPolicy.cpp
    src/bridge/WopiDocumentController.h
    src/bridge/WopiDocumentController.cpp
    src/bridge/PdfDocumentController.h
    src/bridge/PdfDocumentController.cpp
    src/bridge/PdfPageImageProvider.h
    src/bridge/PdfPageImageProvider.cpp
    src/bridge/DocumentDiscussionController.h
    src/bridge/DocumentDiscussionController.cpp
    src/board/AkdlDecoder.h
    src/board/AkdlDecoder.cpp
    src/board/WhiteboardCanvasItem.h
    src/board/WhiteboardCanvasItem.cpp
    src/bridge/SharedContentModel.h
    src/bridge/SharedContentModel.cpp
    src/bridge/RustCoreHelpers.h
    src/bridge/RustCoreHelpers.cpp
    src/bridge/SoundPlayer.h
    src/bridge/SoundPlayer.cpp
    src/bridge/SpellCheckHighlighter.h
    src/bridge/SpellCheckHighlighter.cpp
    src/bridge/TimelineModel.h
    src/bridge/TimelineModel.cpp
    src/bridge/MemberListModel.h
    src/bridge/MemberListModel.cpp
    src/bridge/MediaImageProvider.h
    src/bridge/MediaImageProvider.cpp
    src/bridge/LucideIconProvider.h
    src/bridge/LucideIconProvider.cpp
    src/bridge/AlkemioController.h
    src/bridge/AlkemioController.cpp
    ${ALKEMIO_PLATFORM_SOURCES}
)

target_include_directories(alkemio_desktop_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_link_libraries(alkemio_desktop_core PUBLIC
    Qt6::Core
    Qt6::Gui
    Qt6::Widgets
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Svg
    Qt6::Multimedia
)

if(Qt6WebEngineQuick_FOUND)
    message(STATUS "Enabling isolated Collabora WOPI QtWebEngineQuick host")
    target_compile_definitions(alkemio_desktop_core PUBLIC ALKEMIO_HAS_QT_WEBENGINE=1)
    target_link_libraries(alkemio_desktop_core PUBLIC Qt6::WebEngineQuick)
else()
    message(STATUS "Qt6WebEngineQuick not found; building Collabora WOPI fallback host (with live attached Discussion drawer)")
endif()

if(Qt6Pdf_FOUND)
    message(STATUS "Enabling Qt6::Pdf native PDF page renderer")
    target_compile_definitions(alkemio_desktop_core PUBLIC ALKEMIO_HAS_QT_PDF=1)
    target_link_libraries(alkemio_desktop_core PUBLIC Qt6::Pdf)
else()
    message(STATUS "Qt6::Pdf not found; building native PDF viewer with Poppler/fallback page renderer")
endif()

if(UNIX AND NOT APPLE)
    target_link_libraries(alkemio_desktop_core PUBLIC
        Qt6::DBus
        PkgConfig::LIBSECRET
    )
    if(TARGET PkgConfig::LIBPIPEWIRE)
        message(STATUS "Enabling Linux Wayland PipeWire screen-share stream consumer (libpipewire-0.3)")
        target_compile_definitions(alkemio_desktop_core PUBLIC ALKEMIO_HAS_PIPEWIRE=1)
        target_link_libraries(alkemio_desktop_core PUBLIC PkgConfig::LIBPIPEWIRE)
    endif()
elseif(WIN32)
    target_compile_definitions(alkemio_desktop_core PUBLIC
        NOMINMAX
        WIN32_LEAN_AND_MEAN
    )
    target_link_libraries(alkemio_desktop_core PUBLIC
        advapi32
        dwmapi
        ole32
        shell32
    )
endif()

# Link the shared Rust core (`crates/alkemio-cpp-bridge` via `make bindings-cpp`) when present.
set(ALKEMIO_WORKSPACE_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../..")
set(ALKEMIO_CPP_BRIDGE_INCLUDE_DIR "${ALKEMIO_WORKSPACE_ROOT}/target/cpp-bridge/include"
    CACHE PATH "Path to generated alkemio-cpp-bridge C++ headers")
if(WIN32)
    set(_bridge_lib_name "alkemio_cpp_bridge.lib")
else()
    set(_bridge_lib_name "libalkemio_cpp_bridge.a")
endif()
if(CMAKE_BUILD_TYPE STREQUAL "Release" AND EXISTS "${ALKEMIO_WORKSPACE_ROOT}/target/release/${_bridge_lib_name}")
    set(_default_bridge_lib "${ALKEMIO_WORKSPACE_ROOT}/target/release/${_bridge_lib_name}")
else()
    set(_default_bridge_lib "${ALKEMIO_WORKSPACE_ROOT}/target/debug/${_bridge_lib_name}")
endif()
set(ALKEMIO_CPP_BRIDGE_LIB "${_default_bridge_lib}"
    CACHE FILEPATH "Path to compiled alkemio-cpp-bridge static library")

if(EXISTS "${ALKEMIO_CPP_BRIDGE_INCLUDE_DIR}/alkemio_cpp_bridge.h" AND EXISTS "${ALKEMIO_CPP_BRIDGE_LIB}")
    message(STATUS "Linking Alkemio Rust C++ bridge: ${ALKEMIO_CPP_BRIDGE_LIB}")
    target_compile_definitions(alkemio_desktop_core PUBLIC ALKEMIO_HAS_CPP_BRIDGE=1)
    target_include_directories(alkemio_desktop_core PUBLIC "${ALKEMIO_CPP_BRIDGE_INCLUDE_DIR}")
    target_link_libraries(alkemio_desktop_core PUBLIC "${ALKEMIO_CPP_BRIDGE_LIB}")
    if(UNIX AND NOT APPLE)
        find_package(PkgConfig REQUIRED)
        pkg_check_modules(ALKEMIO_WEBRTC_GLIB REQUIRED IMPORTED_TARGET gio-2.0 gobject-2.0 glib-2.0)
        pkg_check_modules(ALKEMIO_WEBRTC_XTST IMPORTED_TARGET xtst)
        target_link_libraries(alkemio_desktop_core PUBLIC
            PkgConfig::ALKEMIO_WEBRTC_GLIB
            pthread dl m rt
        )
        if(TARGET PkgConfig::ALKEMIO_WEBRTC_XTST)
            target_link_libraries(alkemio_desktop_core PUBLIC PkgConfig::ALKEMIO_WEBRTC_XTST)
        else()
            target_link_libraries(alkemio_desktop_core PUBLIC "-l:libXtst.so.6")
        endif()
    elseif(WIN32)
        # LiveKit WebRTC (`/MT`) lives isolated inside `alkemio_calls.dll`, so `alkemio_cpp_bridge.lib`
        # stays 100% `/MD` (matching Qt 6.8) and only needs Rust std / TLS Windows system libraries.
        target_link_libraries(alkemio_desktop_core PUBLIC
            crypt32 secur32 ws2_32 userenv bcrypt ntdll
        )
    endif()
else()
    if(ALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE)
        message(FATAL_ERROR
            "ALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE=ON but Rust C++ bridge was not found "
            "(header: ${ALKEMIO_CPP_BRIDGE_INCLUDE_DIR}/alkemio_cpp_bridge.h, lib: ${ALKEMIO_CPP_BRIDGE_LIB}). "
            "Run `make bindings-cpp` or `cargo build --release -p alkemio-cpp-bridge` first.")
    endif()
    message(STATUS "Rust C++ bridge not found (run `make bindings-cpp` at repo root to enable live core); building mock-only shell.")
endif()

if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(alkemio_desktop_core PRIVATE
        -Wall -Wextra -Wpedantic -Wno-missing-field-initializers -Werror=switch -Werror=return-type
    )
elseif(MSVC)
    target_compile_options(alkemio_desktop_core PRIVATE /W4 /we4062)
endif()

# Canonical generated QML singletons from `design/generated/qml/` (single source of truth).
set(ALKEMIO_DESIGN_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../design")
set(ALKEMIO_GEN_QML_SRC "${ALKEMIO_DESIGN_ROOT}/generated/qml")
set(ALKEMIO_GEN_QML_STAGE "${CMAKE_CURRENT_BINARY_DIR}/generated_qml")

set(ALKEMIO_GENERATED_SINGLETONS "")
foreach(qml_name ClarityTokens.qml ClarityStrings.qml ClarityCommands.qml ClarityIcons.qml)
    set(_src "${ALKEMIO_GEN_QML_SRC}/${qml_name}")
    set(_dst "${ALKEMIO_GEN_QML_STAGE}/${qml_name}")
    configure_file("${_src}" "${_dst}" COPYONLY)
    set_source_files_properties("${_dst}" PROPERTIES
        QT_QML_SINGLETON_TYPE TRUE
        QT_RESOURCE_ALIAS "qml/Clarity/${qml_name}"
    )
    list(APPEND ALKEMIO_GENERATED_SINGLETONS "${_dst}")
endforeach()

set_source_files_properties(
    qml/Clarity/Clarity.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)

qt_add_qml_module(alkemio_clarity_qml
    URI Alkemio.Clarity
    VERSION 1.0
    STATIC
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/qml/Alkemio/Clarity"
    QML_FILES
        ${ALKEMIO_GENERATED_SINGLETONS}
        qml/Clarity/Clarity.qml
        qml/Clarity/ClarityIcon.qml
        qml/Clarity/ClarityAvatar.qml
        qml/Clarity/ClarityButton.qml
        qml/Clarity/ClarityPill.qml
        qml/Clarity/ClarityBadge.qml
        qml/Clarity/ClarityCard.qml
        qml/Clarity/ClarityFlyout.qml
        qml/Clarity/ClarityDialog.qml
        qml/Clarity/ClarityLinkText.qml
        qml/Clarity/ClaritySpellCheck.qml
    RESOURCES
        resources/branding/alkemio-icon-512.png
        resources/branding/clarity-preview-card.svg
)

# Bundle all canonical Lucide MIT/ISC SVGs at `qrc:/Alkemio/icons/lucide/<name>.svg`
# matching `ClarityIcons.basePath` directly with zero hand-copied icons.
file(GLOB ALKEMIO_LUCIDE_SVGS CONFIGURE_DEPENDS "${ALKEMIO_DESIGN_ROOT}/icons/lucide/*.svg")
qt_add_resources(alkemio_clarity_qml "alkemio_lucide_icons"
    PREFIX "/Alkemio/icons/lucide"
    BASE "${ALKEMIO_DESIGN_ROOT}/icons/lucide"
    FILES ${ALKEMIO_LUCIDE_SVGS}
)

target_link_libraries(alkemio_clarity_qml PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Svg
)

set_source_files_properties(
    qml/Timeline/MediaPlaybackController.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)

# Stage conditional WopiWebHost.qml cleanly (WebEngineQuick when present, fallback otherwise)
if(Qt6WebEngineQuick_FOUND)
    set(_wopi_host_src "${CMAKE_CURRENT_SOURCE_DIR}/qml/Documents/WopiWebHostWebEngine.qml")
else()
    set(_wopi_host_src "${CMAKE_CURRENT_SOURCE_DIR}/qml/Documents/WopiWebHostFallback.qml")
endif()
set(ALKEMIO_WOPI_HOST_QML "${ALKEMIO_GEN_QML_STAGE}/WopiWebHost.qml")
configure_file("${_wopi_host_src}" "${ALKEMIO_WOPI_HOST_QML}" COPYONLY)
set_source_files_properties("${ALKEMIO_WOPI_HOST_QML}" PROPERTIES
    QT_RESOURCE_ALIAS "qml/Documents/WopiWebHost.qml"
)

qt_add_qml_module(alkemio_app_qml
    URI Alkemio.App
    VERSION 1.0
    STATIC
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/qml/Alkemio/App"
    QML_FILES
        qml/Auth/SignInView.qml
        qml/Shell/Main.qml
        qml/Shell/MessengerShell.qml
        qml/Shell/QuickSwitcherOverlay.qml
        qml/Sidebar/FolderStrip.qml
        qml/Sidebar/FolderEditorDialog.qml
        qml/Inspector/ChatInfoInspector.qml
        qml/Inspector/ThreadInspector.qml
        qml/Calls/CallStage.qml
        qml/Calls/CallWindow.qml
        qml/Calls/InCallChatPane.qml
        qml/Calls/MinimizedCallCard.qml
        qml/Calls/IncomingCallCard.qml
        qml/Calls/ScreenSharePickerDialog.qml
        qml/Settings/SettingsDialog.qml
        qml/Settings/ProfileEditorDialog.qml
        qml/Notifications/NotificationsFeedPane.qml
        qml/Notifications/ActivityDetailPane.qml
        qml/Spaces/SpacesSidebarPane.qml
        qml/Spaces/SpaceWorkCanvas.qml
        qml/Spaces/SpaceDiscussionDrawer.qml
        qml/Spaces/SpaceOutlineDrawer.qml
        qml/Spaces/SpaceWelcomeDialog.qml
        qml/Spaces/SpacePostComposerDialog.qml
        qml/Spaces/SpaceSearchDialog.qml
        qml/Spaces/SpaceApplyDialog.qml
        qml/Documents/DocumentWindow.qml
        qml/Documents/MemoEditorView.qml
        qml/Documents/WhiteboardWindow.qml
        qml/Documents/WopiDocumentWindow.qml
        qml/Documents/PdfDocumentWindow.qml
        ${ALKEMIO_WOPI_HOST_QML}
        qml/Timeline/ComposerBar.qml
        qml/Timeline/EmojiPickerPopover.qml
        qml/Timeline/HoverToolbar.qml
        qml/Timeline/ReactorFlyout.qml
        qml/Timeline/ReadByPopover.qml
        qml/Timeline/MediaLightboxOverlay.qml
        qml/Timeline/MediaPlaybackController.qml
        qml/Timeline/MediaCard.qml
)

target_link_libraries(alkemio_app_qml PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Multimedia
    alkemio_clarity_qmlplugin
)

set(ALKEMIO_APP_SOURCES src/main.cpp)
if(WIN32)
    list(APPEND ALKEMIO_APP_SOURCES packaging/windows/alkemio-desktop.rc)
endif()

qt_add_executable(alkemio-desktop
    ${ALKEMIO_APP_SOURCES}
)

target_compile_definitions(alkemio-desktop PRIVATE
    ALKEMIO_DESKTOP_VERSION="${PROJECT_VERSION}"
    ALKEMIO_VER_MAJOR=${ALKEMIO_VER_MAJOR}
    ALKEMIO_VER_MINOR=${ALKEMIO_VER_MINOR}
    ALKEMIO_VER_PATCH=${ALKEMIO_VER_PATCH}
    ALKEMIO_VERSION_STR="${PROJECT_VERSION}.0"
)

target_link_libraries(alkemio-desktop PRIVATE
    alkemio_desktop_core
    alkemio_clarity_qmlplugin
    alkemio_app_qmlplugin
    Qt6::Core
    Qt6::Gui
    Qt6::Widgets
    Qt6::Quick
    Qt6::QuickControls2
)

if(WIN32)
    set_target_properties(alkemio-desktop PROPERTIES WIN32_EXECUTABLE TRUE)
    if(MSVC)
        # `packaging/windows/alkemio-desktop.rc` already embeds `1 RT_MANIFEST "alkemio.manifest"`.
        target_link_options(alkemio-desktop PRIVATE /MANIFEST:NO)
    endif()
endif()

include(GNUInstallDirs)
install(TARGETS alkemio-desktop RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
if(UNIX AND NOT APPLE)
    install(FILES packaging/flatpak/io.alkem.Messenger.desktop
        DESTINATION "${CMAKE_INSTALL_DATADIR}/applications")
    install(FILES packaging/flatpak/io.alkem.Messenger.metainfo.xml
        DESTINATION "${CMAKE_INSTALL_DATADIR}/metainfo")
    install(FILES resources/branding/alkemio-icon-512.png
        DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/512x512/apps"
        RENAME io.alkem.Messenger.png)
endif()

# CPack configuration (Linux DEB + Windows WiX/NSIS/ZIP)
set(CPACK_PACKAGE_NAME "alkemio-desktop")
set(CPACK_PACKAGE_VENDOR "Alkemio")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Fast, calm native desktop messenger for Alkemio")
set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
set(CPACK_PACKAGE_HOMEPAGE_URL "https://alkem.io")
set(CPACK_PACKAGE_CONTACT "Alkemio Engineering <dev@alkem.io>")
set(CPACK_DEBIAN_PACKAGE_SECTION "net")
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)
if(Qt6Pdf_FOUND)
    # `CPACK_DEBIAN_PACKAGE_SHLIBDEPS` automatically resolves the linked `libqt6pdf6` runtime dependency.
    set(CPACK_DEBIAN_PACKAGE_RECOMMENDS "poppler-utils")
else()
    set(CPACK_DEBIAN_PACKAGE_DEPENDS "poppler-utils")
endif()
set(CPACK_WIX_UPGRADE_GUID "4D1A5F3E-8E94-4F6B-9B7C-A9F5C2D1E801")
set(CPACK_PACKAGE_INSTALL_DIRECTORY "Alkemio Messenger")
set(CPACK_NSIS_PACKAGE_NAME "Alkemio Messenger")
set(CPACK_NSIS_DISPLAY_NAME "Alkemio Messenger")
set(CPACK_NSIS_ENABLE_UNINSTALL_BEFORE_INSTALL ON)
include(CPack)

if(ALKEMIO_DESKTOP_BUILD_TESTS)
    add_executable(alkemio_desktop_cpp_tests
        tests/cpp/test_desktop_bridge.cpp
    )
    target_link_libraries(alkemio_desktop_cpp_tests PRIVATE
        alkemio_desktop_core
        Qt6::Test
    )
    add_test(NAME desktop_cpp_tests COMMAND alkemio_desktop_cpp_tests)
    set_tests_properties(desktop_cpp_tests PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
    )

    add_executable(alkemio_desktop_qml_tests
        tests/qml/tst_main.cpp
    )
    target_link_libraries(alkemio_desktop_qml_tests PRIVATE
        alkemio_desktop_core
        alkemio_clarity_qmlplugin
        alkemio_app_qmlplugin
        Qt6::QuickTest
        Qt6::QuickControls2
    )
    target_compile_definitions(alkemio_desktop_qml_tests PRIVATE
        QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/qml"
    )
    add_test(NAME desktop_qml_tests COMMAND alkemio_desktop_qml_tests -input "${CMAKE_CURRENT_SOURCE_DIR}/tests/qml")
    set_tests_properties(desktop_qml_tests PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;LIBGL_ALWAYS_SOFTWARE=1"
    )

    # Offscreen Visual QA PNG capture target (Light & Dark scenes for visual inspection)
    set(ALKEMIO_QA_OUT_DIR "${CMAKE_CURRENT_BINARY_DIR}/visual-qa")
    add_custom_target(visual-qa
        COMMAND ${CMAKE_COMMAND} -E make_directory "${ALKEMIO_QA_OUT_DIR}"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene signin --theme light --capture "${ALKEMIO_QA_OUT_DIR}/signin-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene signin --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/signin-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene shell --theme light --capture "${ALKEMIO_QA_OUT_DIR}/shell-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene shell --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/shell-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene lightbox --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/lightbox-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene media --theme light --capture "${ALKEMIO_QA_OUT_DIR}/media-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene media --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/media-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene reactor --theme light --capture "${ALKEMIO_QA_OUT_DIR}/reactor-hover-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene reactor --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/reactor-hover-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene quickswitcher --theme light --capture "${ALKEMIO_QA_OUT_DIR}/quick-switcher-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene quickswitcher --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/quick-switcher-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene foldereditor --theme light --capture "${ALKEMIO_QA_OUT_DIR}/folder-editor-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene folders --theme light --capture "${ALKEMIO_QA_OUT_DIR}/folders-custom-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene folders --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/folders-custom-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene foldereditor --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/folder-editor-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-general --theme light --capture "${ALKEMIO_QA_OUT_DIR}/settings-general-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-general --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/settings-general-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-notifications --theme light --capture "${ALKEMIO_QA_OUT_DIR}/settings-notifications-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-notifications --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/settings-notifications-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene notifications-feed --theme light --capture "${ALKEMIO_QA_OUT_DIR}/notifications-feed-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene notifications-feed --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/notifications-feed-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene contact-info --theme light --capture "${ALKEMIO_QA_OUT_DIR}/contact-info-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene contact-info --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/contact-info-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene group-info --theme light --capture "${ALKEMIO_QA_OUT_DIR}/group-info-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene group-info --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/group-info-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene wide-timeline --theme light --width 1800 --height 920 --capture "${ALKEMIO_QA_OUT_DIR}/wide-timeline-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene wide-timeline --theme dark --width 1800 --height 920 --capture "${ALKEMIO_QA_OUT_DIR}/wide-timeline-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene profile-edit-avatar --theme light --capture "${ALKEMIO_QA_OUT_DIR}/profile-edit-avatar-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene profile-edit-avatar --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/profile-edit-avatar-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-privacy-account --theme light --capture "${ALKEMIO_QA_OUT_DIR}/settings-privacy-account-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene settings-privacy-account --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/settings-privacy-account-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-shared-media --theme light --capture "${ALKEMIO_QA_OUT_DIR}/inspector-shared-media-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-shared-media --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/inspector-shared-media-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-shared-links --theme light --capture "${ALKEMIO_QA_OUT_DIR}/inspector-shared-links-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-shared-links --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/inspector-shared-links-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene call-stage-grid --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/call-stage-grid-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene call-stage-share-focus --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/call-stage-share-focus-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene call-minimized-incoming --theme light --capture "${ALKEMIO_QA_OUT_DIR}/call-minimized-incoming-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene call-minimized-incoming --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/call-minimized-incoming-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-rich-thread --theme light --capture "${ALKEMIO_QA_OUT_DIR}/inspector-rich-thread-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene inspector-rich-thread --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/inspector-rich-thread-dark.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene composer-emoji-mentions --theme light --capture "${ALKEMIO_QA_OUT_DIR}/composer-emoji-mentions-light.png"
        COMMAND ${CMAKE_COMMAND} -E env QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1
            $<TARGET_FILE:alkemio-desktop> --demo --scene composer-emoji-mentions --theme dark --capture "${ALKEMIO_QA_OUT_DIR}/composer-emoji-mentions-dark.png"
        DEPENDS alkemio-desktop
        COMMENT "Rendering offscreen Alkemio Clarity Visual QA PNGs into ${ALKEMIO_QA_OUT_DIR}"
    )
endif()
