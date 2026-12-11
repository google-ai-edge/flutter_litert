cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "flutter_tflite")
project(${PROJECT_NAME} LANGUAGES CXX C)

set(PLUGIN_NAME "flutter_tflite_plugin")

list(APPEND PLUGIN_SOURCES
  "flutter_tflite_plugin.cc"
)

add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)

apply_standard_settings(${PLUGIN_NAME})

# Symbols are hidden by default to reduce the chance of accidental conflicts
# between plugins. Any symbols that should be exported must use FLUTTER_PLUGIN_EXPORT.
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)

# Build the TFLite custom ops library (e.g., Convolution2DTransposeBias for MediaPipe)
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../src" "${CMAKE_CURRENT_BINARY_DIR}/custom_ops")

# Every prebuilt library in linux/lib is x86_64 only, so they are bundled (and
# the accelerator downloaded) only for an x86_64 target. The Flutter tool
# always passes the target as FLUTTER_TARGET_PLATFORM (linux-x64, linux-arm64,
# linux-riscv64). It cross-builds by setting the compiler target, without a
# toolchain file, so CMAKE_SYSTEM_PROCESSOR is then the build host's processor
# and is used only when CMake is run without the Flutter tool.
if(NOT "${FLUTTER_TARGET_PLATFORM}" STREQUAL "")
  set(FLUTTER_LITERT_TARGET_ARCH "${FLUTTER_TARGET_PLATFORM}")
  if(FLUTTER_TARGET_PLATFORM STREQUAL "linux-x64")
    set(FLUTTER_LITERT_TARGET_IS_X86_64 TRUE)
  else()
    set(FLUTTER_LITERT_TARGET_IS_X86_64 FALSE)
  endif()
else()
  set(FLUTTER_LITERT_TARGET_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(FLUTTER_LITERT_TARGET_IS_X86_64 TRUE)
  else()
    set(FLUTTER_LITERT_TARGET_IS_X86_64 FALSE)
  endif()
endif()

# The custom ops library is built from source, so it is bundled for every
# architecture.
#
# LiteRT Next (libLiteRt.so and libLiteRtWebGpuAccelerator.so) is provided by
# package:litert's Dart build hook rather than bundled here.
set(flutter_litert_bundled_libraries
  "$<TARGET_FILE:tflite_custom_ops>"
)

if(FLUTTER_LITERT_TARGET_IS_X86_64)
  list(APPEND flutter_litert_bundled_libraries
    "${CMAKE_CURRENT_SOURCE_DIR}/lib/libtensorflowlite_c-linux.so"
  )
else()
  message(WARNING
    "flutter_litert: no prebuilt TensorFlow Lite C library (Interpreter) is "
    "available for ${FLUTTER_LITERT_TARGET_ARCH}. The app still builds; "
    "CompiledModel is provided by package:litert, while Interpreter throws "
    "UnsupportedError unless the app provides libtensorflowlite_c itself.")
endif()

# Flutter's generated_plugins.cmake references plugins by their directory name
# (flutter_litert), not by PROJECT_NAME (flutter_tflite). Set both to ensure
# the libraries get bundled.
set(flutter_tflite_bundled_libraries ${flutter_litert_bundled_libraries})

set(flutter_tflite_bundled_libraries ${flutter_tflite_bundled_libraries} PARENT_SCOPE)
set(flutter_litert_bundled_libraries ${flutter_litert_bundled_libraries} PARENT_SCOPE)

# === Tests ===
if (${include_${PROJECT_NAME}_tests})
if(${CMAKE_VERSION} VERSION_LESS "3.11.0")
message("Unit tests require CMake 3.11.0 or later")
else()
set(TEST_RUNNER "${PROJECT_NAME}_test")
enable_testing()

include(FetchContent)
FetchContent_Declare(
  googletest
  URL https://github.com/google/googletest/archive/release-1.11.0.zip
)
set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
set(INSTALL_GTEST OFF CACHE BOOL "Disable installation of googletest" FORCE)

FetchContent_MakeAvailable(googletest)

add_executable(${TEST_RUNNER}
  test/flutter_tflite_plugin_test.cc
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${TEST_RUNNER})
target_include_directories(${TEST_RUNNER} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(${TEST_RUNNER} PRIVATE flutter)
target_link_libraries(${TEST_RUNNER} PRIVATE PkgConfig::GTK)
target_link_libraries(${TEST_RUNNER} PRIVATE gtest_main gmock)

include(GoogleTest)
gtest_discover_tests(${TEST_RUNNER})

endif()  # CMake version check
endif()  # include_${PROJECT_NAME}_tests
