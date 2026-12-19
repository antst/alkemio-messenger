cmake_minimum_required(VERSION 3.24)
project(alkemio_desktop VERSION 0.1.0 LANGUAGES CXX)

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

if(UNIX AND NOT APPLE)
    find_package(Qt6 6.8 REQUIRED COMPONENTS DBus)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(LIBSECRET REQUIRED IMPORTED_TARGET libsecret-1)
endif()

option(ALKEMIO_DESKTOP_BUILD_TESTS "Build C++ and QML automated tests" ON)
if(ALKEMIO_DESKTOP_BUILD_TESTS)
    find_package(Qt6 6.8 REQUIRED COMPONENTS Test QuickTest)
    enable_testing()
endif()

qt_standard_project_setup(REQUIRES 6.8)

# Shared core library (bridge + models + platform shims) linked by app and C++/QML tests.
set(ALKEMIO_PLATFORM_SOURCES
    src/platform/PlatformShim.h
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
    src/bridge/RoomListModel.h
    src/bridge/RoomListModel.cpp
    src/bridge/TimelineModel.h
    src/bridge/TimelineModel.cpp
    src/bridge/MemberListModel.h
    src/bridge/MemberListModel.cpp
    src/bridge/MediaImageProvider.h
    src/bridge/MediaImageProvider.cpp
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

if(UNIX AND NOT APPLE)
    target_link_libraries(alkemio_desktop_core PUBLIC
        Qt6::DBus
        PkgConfig::LIBSECRET
    )
elseif(WIN32)
    target_link_libraries(alkemio_desktop_core PUBLIC
        advapi32
        shell32
    )
endif()

if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(alkemio_desktop_core PRIVATE
        -Wall -Wextra -Wpedantic -Wno-missing-field-initializers -Werror=switch -Werror=return-type
    )
elseif(MSVC)
    target_compile_options(alkemio_desktop_core PRIVATE /W4 /we4062)
endif()

# Singletons inside Alkemio.Clarity QML module (replaced 1:1 by scripts/gen-design-assets.py).
set_source_files_properties(
    qml/Clarity/Clarity.qml
    qml/Clarity/Strings.qml
    qml/Clarity/Commands.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)

qt_add_qml_module(alkemio_clarity_qml
    URI Alkemio.Clarity
    VERSION 1.0
    STATIC
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/qml/Alkemio/Clarity"
    QML_FILES
        qml/Clarity/Clarity.qml
        qml/Clarity/Strings.qml
        qml/Clarity/Commands.qml
        qml/Clarity/ClarityIcon.qml
        qml/Clarity/ClarityAvatar.qml
        qml/Clarity/ClarityButton.qml
        qml/Clarity/ClarityPill.qml
        qml/Clarity/ClarityBadge.qml
        qml/Clarity/ClarityCard.qml
        qml/Clarity/ClarityFlyout.qml
        qml/Clarity/ClarityDialog.qml
    RESOURCES
        resources/branding/alkemio-icon-512.png
)

target_link_libraries(alkemio_clarity_qml PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Svg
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
        qml/Timeline/HoverToolbar.qml
        qml/Timeline/ReactorFlyout.qml
        qml/Timeline/MediaLightboxOverlay.qml
)

target_link_libraries(alkemio_app_qml PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Quick
    Qt6::QuickControls2
    alkemio_clarity_qmlplugin
)

qt_add_executable(alkemio-desktop
    src/main.cpp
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
endif()

install(TARGETS alkemio-desktop RUNTIME DESTINATION bin)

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
endif()
