# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# flutter_webrtc 1.5.2's bundled libwebrtc headers use fixed-width integer
# types without including <cstdint>. Force the standard header into native
# translation units so Linux builds remain reproducible across toolchains.
add_compile_options("$<$<COMPILE_LANGUAGE:CXX>:-include>" "$<$<COMPILE_LANGUAGE:CXX>:cstdint>")

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "Yappa")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
# This legacy ID is also the Linux preferences and secret-storage namespace.
# Keep it stable so updates retain saved nodes and sessions.
set(APPLICATION_ID "com.example.Yappa")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Build the pinned native MLS bridge as part of every desktop client build.
find_program(CARGO_EXECUTABLE cargo REQUIRED)
set(YAPPA_MLS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../native/yappa_mls")
set(YAPPA_MLS_TARGET_DIR "${CMAKE_BINARY_DIR}/yappa_mls")
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
  set(YAPPA_MLS_CARGO_PROFILE dev)
  set(YAPPA_MLS_PROFILE_DIR debug)
else()
  set(YAPPA_MLS_CARGO_PROFILE release)
  set(YAPPA_MLS_PROFILE_DIR release)
endif()
file(GLOB_RECURSE YAPPA_MLS_SOURCES CONFIGURE_DEPENDS
  "${YAPPA_MLS_DIR}/src/*.rs"
  "${YAPPA_MLS_DIR}/vendor/hpke-rs/src/*.rs"
)
add_custom_command(
  OUTPUT "${YAPPA_MLS_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_mls.so"
  # Rust panic/location strings otherwise retain the builder's home directory
  # through registry source paths. Keep diagnostics useful without identifying
  # the release builder.
  COMMAND "${CMAKE_COMMAND}" -E env
    "RUSTFLAGS=--remap-path-prefix=$ENV{HOME}=/_yappa_build_home"
    "${CARGO_EXECUTABLE}" build --locked
    --profile "${YAPPA_MLS_CARGO_PROFILE}"
    --manifest-path "${YAPPA_MLS_DIR}/Cargo.toml"
    --target-dir "${YAPPA_MLS_TARGET_DIR}"
  DEPENDS
    "${YAPPA_MLS_DIR}/Cargo.toml"
    "${YAPPA_MLS_DIR}/Cargo.lock"
    "${YAPPA_MLS_DIR}/vendor/hpke-rs/Cargo.toml"
    ${YAPPA_MLS_SOURCES}
  WORKING_DIRECTORY "${YAPPA_MLS_DIR}"
  VERBATIM
)
add_custom_target(yappa_mls_native ALL
  DEPENDS "${YAPPA_MLS_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_mls.so"
)
add_dependencies(${BINARY_NAME} yappa_mls_native)

# Build the native microphone noise suppressor (DeepFilterNet3). The WebRTC
# plugin loads it at run time from the bundle's lib directory.
set(YAPPA_DENOISE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../native/yappa_denoise")
set(YAPPA_DENOISE_TARGET_DIR "${CMAKE_BINARY_DIR}/yappa_denoise")
file(GLOB_RECURSE YAPPA_DENOISE_SOURCES CONFIGURE_DEPENDS
  "${YAPPA_DENOISE_DIR}/src/*.rs"
)
add_custom_command(
  OUTPUT
    "${YAPPA_DENOISE_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_denoise.so"
  COMMAND "${CMAKE_COMMAND}" -E env
    "RUSTFLAGS=--remap-path-prefix=$ENV{HOME}=/_yappa_build_home"
    "${CARGO_EXECUTABLE}" build --locked
    --profile "${YAPPA_MLS_CARGO_PROFILE}"
    --manifest-path "${YAPPA_DENOISE_DIR}/Cargo.toml"
    --target-dir "${YAPPA_DENOISE_TARGET_DIR}"
  DEPENDS
    "${YAPPA_DENOISE_DIR}/Cargo.toml"
    "${YAPPA_DENOISE_DIR}/Cargo.lock"
    ${YAPPA_DENOISE_SOURCES}
  WORKING_DIRECTORY "${YAPPA_DENOISE_DIR}"
  VERBATIM
)
add_custom_target(yappa_denoise_native ALL
  DEPENDS
    "${YAPPA_DENOISE_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_denoise.so"
)
add_dependencies(${BINARY_NAME} yappa_denoise_native)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# Flutter installs plugin target files by copying their build outputs, so CMake
# does not get an install-time relink opportunity for them. Force every plugin
# to use only its eventual bundle directory for Flutter/plugin dependencies.
# This prevents release artifacts from leaking builder paths or accidentally
# relying on libraries outside the bundle.
foreach(plugin ${FLUTTER_PLUGIN_LIST})
  set_target_properties(${plugin}_plugin PROPERTIES
    BUILD_WITH_INSTALL_RPATH TRUE
    BUILD_RPATH "\$ORIGIN"
    INSTALL_RPATH "\$ORIGIN"
    INSTALL_RPATH_USE_LINK_PATH FALSE
  )
endforeach(plugin)

# The application link still needs to resolve flutter_webrtc_plugin's
# transitive libwebrtc dependency while build outputs use their final
# bundle-relative RPATH. rpath-link affects only the linker search and is not
# written into the release artifact.
target_link_options(${BINARY_NAME} PRIVATE
  "-Wl,-rpath-link,${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/flutter_webrtc/third_party/libwebrtc/lib"
)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(
  FILES "${YAPPA_MLS_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_mls.so"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime
)

install(
  FILES
    "${YAPPA_DENOISE_TARGET_DIR}/${YAPPA_MLS_PROFILE_DIR}/libyappa_denoise.so"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime
)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
