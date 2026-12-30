# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "weft")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "com.bostrot.weft")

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

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# ONNX Runtime for flutter_onnxruntime, from NuGet rather than the GitHub
# release the plugin would fetch; see onnxruntime.cmake. Before the plugins,
# because it puts the library where the plugin looks.
include(onnxruntime.cmake)

# media_kit_libs_linux would download mimalloc from GitHub and build it on
# every build, for media_kit_video's allocator override. Sennit only plays
# audio (just_audio_media_kit), which needs none of it: libmpv is the
# system's, loaded when the first voice message plays.
set(MIMALLOC_USE_STATIC_LIBS OFF)

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# The plugins are installed as plain files, so CMake never swaps the RUNPATH
# they were built with, and they would look for their libraries in directories
# of the build machine. They sit next to those libraries in lib/.
foreach(plugin ${FLUTTER_PLUGIN_LIST})
  set_target_properties(${plugin}_plugin PROPERTIES
    BUILD_WITH_INSTALL_RPATH TRUE
    INSTALL_RPATH "$ORIGIN")
  # The linker follows a plugin to the libraries it needs, which are not next
  # to it before the install step. webcrypto names its library by a
  # generator expression, which has no directory yet. An empty -rpath-link takes
  # the linker's next argument as its value: with CMake 3.28 that is the object
  # file with main().
  foreach(library ${${plugin}_bundled_libraries})
    get_filename_component(directory "${library}" DIRECTORY)
    if(NOT "${directory}" STREQUAL "")
      target_link_options(${BINARY_NAME} PRIVATE
        "LINKER:-rpath-link,${directory}")
    endif()
  endforeach(library)
endforeach(plugin)

# FFmpeg's libraries change their names with every major version, and an app
# linked to one does not start where another is installed. Only the video
# thumbnail plugin uses them, and a video without a thumbnail still sends and
# plays, so the app does not link to that plugin: runner/video_thumbnails.cc
# loads it if its libraries are there.
get_target_property(_weft_links ${BINARY_NAME} LINK_LIBRARIES)
list(REMOVE_ITEM _weft_links fc_native_video_thumbnail_plugin)
set_target_properties(${BINARY_NAME} PROPERTIES LINK_LIBRARIES "${_weft_links}")
add_dependencies(${BINARY_NAME} fc_native_video_thumbnail_plugin)
target_include_directories(${BINARY_NAME} PRIVATE
  "$<TARGET_PROPERTY:fc_native_video_thumbnail_plugin,INTERFACE_INCLUDE_DIRECTORIES>")
target_link_libraries(${BINARY_NAME} PRIVATE ${CMAKE_DL_LIBS})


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

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# flutter_onnxruntime bundles lib/libonnxruntime.so, which is a symlink; the
# library itself goes in under the name the loader asks for.
install(FILES "${WEFT_ONNXRUNTIME_LIBRARY}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "libonnxruntime.so.1"
  COMPONENT Runtime)

# The video thumbnail plugin's libjpeg, under the name the loader asks for. It
# is libjpeg.so.8 on Ubuntu and libjpeg.so.62 on Debian and Fedora, so the
# system the app runs on may not have the one it was built with.
find_library(WEFT_JPEG_LIBRARY NAMES jpeg REQUIRED)
get_filename_component(_weft_jpeg_dir "${WEFT_JPEG_LIBRARY}" DIRECTORY)
file(GLOB _weft_jpeg_names RELATIVE "${_weft_jpeg_dir}"
  "${_weft_jpeg_dir}/libjpeg.so.*")
foreach(name ${_weft_jpeg_names})
  if(name MATCHES "^libjpeg\\.so\\.[0-9]+$")
    file(REAL_PATH "${_weft_jpeg_dir}/${name}" _weft_jpeg_file)
    install(FILES "${_weft_jpeg_file}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
      RENAME "${name}" COMPONENT Runtime)
  endif()
endforeach(name)
# Its licence asks for the notice to come along; Debian and Ubuntu keep it here.
file(GLOB _weft_jpeg_notice "/usr/share/doc/libjpeg-turbo8/copyright"
  "/usr/share/doc/libjpeg62-turbo/copyright")
if(_weft_jpeg_notice)
  install(FILES ${_weft_jpeg_notice} DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    RENAME "libjpeg.LICENSE" COMPONENT Runtime)
endif()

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
