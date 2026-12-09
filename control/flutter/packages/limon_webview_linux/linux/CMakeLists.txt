cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "limon_webview_linux")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

# WebKitGTK 4.1：Flutter 的 Linux 端是 GTK 3，只能配 webkit2gtk-4.1（libsoup 3）
find_package(PkgConfig REQUIRED)
pkg_check_modules(WEBKIT REQUIRED IMPORTED_TARGET webkit2gtk-4.1)

add_library(${PLUGIN_NAME} SHARED "limon_webview_linux_plugin.cc")
apply_standard_settings(${PLUGIN_NAME})
# WebKitGTK 各版本陆续标记弃用的接口（不同发行版版本不一），不因弃用警告编译失败
target_compile_options(${PLUGIN_NAME} PRIVATE -Wno-deprecated-declarations)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK PkgConfig::WEBKIT)

set(limon_webview_linux_bundled_libraries "" PARENT_SCOPE)
