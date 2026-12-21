cmake_minimum_required(VERSION 3.24)
project(lagrange LANGUAGES C OBJC)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_C_STANDARD 11)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
if(NOT OPENSSL_ROOT_DIR AND EXISTS /opt/homebrew/opt/openssl@3)
  set(OPENSSL_ROOT_DIR /opt/homebrew/opt/openssl@3)
endif()

find_package(OpenSSL 3 REQUIRED)
find_package(PkgConfig REQUIRED)
pkg_check_modules(OPUS REQUIRED IMPORTED_TARGET opus)

set(BUILD_SHARED_LIBS OFF)
add_subdirectory(vendor/moonlight-common-c EXCLUDE_FROM_ALL)

# The library requests 512 kbps stereo only when video is 15 Mbps or more.
# We want a tiny video stream with good audio, so we compile a copy of
# RtspConnection.c without that threshold. The submodule stays unmodified.
set(rtsp_in ${CMAKE_CURRENT_SOURCE_DIR}/vendor/moonlight-common-c/src/RtspConnection.c)
set(rtsp_out ${CMAKE_CURRENT_BINARY_DIR}/RtspConnection.c)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${rtsp_in})
file(READ ${rtsp_in} rtsp_text)
set(rtsp_find "StreamConfig.bitrate >= HIGH_AUDIO_BITRATE_THRESHOLD")
string(FIND "${rtsp_text}" "${rtsp_find}" rtsp_pos)
if(rtsp_pos EQUAL -1)
  message(FATAL_ERROR "RtspConnection.c changed upstream. Review the audio quality patch.")
endif()
string(REPLACE "${rtsp_find}" "true" rtsp_text "${rtsp_text}")
file(CONFIGURE OUTPUT ${rtsp_out} CONTENT "${rtsp_text}" @ONLY)
get_target_property(ml_sources moonlight-common-c SOURCES)
list(FILTER ml_sources EXCLUDE REGEX "RtspConnection\\.c$")
list(APPEND ml_sources ${rtsp_out})
set_target_properties(moonlight-common-c PROPERTIES SOURCES "${ml_sources}")

get_target_property(ml_includes moonlight-common-c INTERFACE_INCLUDE_DIRECTORIES)

# Our code builds with strict warnings, and every warning is an error.
option(SANITIZE "Check memory and undefined behavior at run time" OFF)
add_library(strict INTERFACE)
target_compile_options(strict INTERFACE -Wall -Wextra -Werror -Wshadow -Wconversion -Wstrict-prototypes
  $<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>)
target_include_directories(strict SYSTEM INTERFACE ${ml_includes} ${OPUS_INCLUDE_DIRS} ${OPENSSL_INCLUDE_DIR})
if(SANITIZE)
  target_compile_options(strict INTERFACE -fsanitize=address,undefined -fno-sanitize-recover=all)
  target_link_options(strict INTERFACE -fsanitize=address,undefined)
endif()

# The engine. It has no windows and knows nothing about the app.
add_library(core STATIC src/session.m src/host.m src/pairing.m src/input.m src/audio.c)
target_include_directories(core PUBLIC src)
target_link_libraries(core PRIVATE strict PUBLIC moonlight-common-c PkgConfig::OPUS OpenSSL::SSL OpenSSL::Crypto
  "-framework AppKit" "-framework AudioToolbox" "-framework CoreAudio" "-framework Carbon"
  "-framework ApplicationServices" "-framework ServiceManagement" "-framework Security")

add_executable(lagrange-cli src/main.m)
target_link_libraries(lagrange-cli PRIVATE strict core)

# The window, in Swift. CMake cannot build Swift with Makefiles, so call the compiler.
execute_process(COMMAND xcrun --find swiftc OUTPUT_VARIABLE swiftc OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND xcrun --show-sdk-path OUTPUT_VARIABLE sdk OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
set(swift_flags -swift-version 6 -warnings-as-errors -parse-as-library -O -whole-module-optimization
  -sdk ${sdk} -target ${CMAKE_HOST_SYSTEM_PROCESSOR}-apple-macos14.0)
set(ui ${CMAKE_CURRENT_SOURCE_DIR}/src/ui)
set(views ${ui}/Screen.swift ${ui}/MainView.swift ${ui}/Spheres.swift ${ui}/LevelMeter.swift)
set(ui_header_dir ${CMAKE_CURRENT_BINARY_DIR}/ui)
file(MAKE_DIRECTORY ${ui_header_dir})
file(GLOB core_headers ${CMAKE_CURRENT_SOURCE_DIR}/src/*.h)
add_custom_command(OUTPUT ${ui_header_dir}/ui.o ${ui_header_dir}/LagrangeUI-Swift.h
  COMMAND ${swiftc} ${swift_flags} -module-name LagrangeUI -emit-object -o ${ui_header_dir}/ui.o
    -emit-objc-header-path ${ui_header_dir}/LagrangeUI-Swift.h -import-objc-header ${ui}/bridge.h
    -I ${CMAKE_CURRENT_SOURCE_DIR}/src -I ${CMAKE_CURRENT_SOURCE_DIR}/vendor/moonlight-common-c/src
    ${views} ${ui}/MainWindow.swift ${ui}/QuitApp.swift
  DEPENDS ${views} ${ui}/MainWindow.swift ${ui}/QuitApp.swift ${ui}/bridge.h ${core_headers} VERBATIM)

# The app.
set(resources assets/Lagrange.icns assets/MenuAudio.svg assets/MenuControl.svg)
set_source_files_properties(${resources} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
add_executable(Lagrange MACOSX_BUNDLE src/app.m ${ui_header_dir}/ui.o ${ui_header_dir}/LagrangeUI-Swift.h ${resources})
set_source_files_properties(${ui_header_dir}/ui.o PROPERTIES EXTERNAL_OBJECT TRUE GENERATED TRUE)
target_include_directories(Lagrange SYSTEM PRIVATE ${ui_header_dir} ${ui})
get_filename_component(swift_lib ${swiftc} DIRECTORY)
target_link_directories(Lagrange PRIVATE ${sdk}/usr/lib/swift ${swift_lib}/../lib/swift/macosx)
target_link_options(Lagrange PRIVATE LINKER:-rpath,/usr/lib/swift)
target_link_libraries(Lagrange PRIVATE strict core)
# Link again when a resource changes, because signing runs after linking.
list(TRANSFORM resources PREPEND ${CMAKE_CURRENT_SOURCE_DIR}/ OUTPUT_VARIABLE resource_paths)
set_property(TARGET Lagrange PROPERTY LINK_DEPENDS ${resource_paths} ${CMAKE_CURRENT_SOURCE_DIR}/src/Info.plist.in)
set_target_properties(Lagrange PROPERTIES MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/src/Info.plist.in)

# macOS ties the Accessibility and keychain permissions to the signature. With "-"
# (ad hoc), you must grant them again after each build. A real identity keeps them.
set(SIGN_IDENTITY "-" CACHE STRING "Code signing identity")
add_custom_command(TARGET Lagrange POST_BUILD
  COMMAND codesign --force --sign "${SIGN_IDENTITY}" "$<TARGET_BUNDLE_DIR:Lagrange>" VERBATIM)

# Tests. Run them all with: cmake --build build --target check
enable_testing()
add_executable(audio-test EXCLUDE_FROM_ALL tests/audio_test.c)
target_link_libraries(audio-test PRIVATE strict PkgConfig::OPUS "-framework AudioToolbox" "-framework CoreAudio" "-framework CoreFoundation")
add_executable(input-test EXCLUDE_FROM_ALL tests/input_test.m)
target_link_libraries(input-test PRIVATE strict "-framework AppKit" "-framework Carbon" "-framework ApplicationServices")
add_executable(pairing-test EXCLUDE_FROM_ALL tests/pairing_test.m src/pairing.m src/host.m)
target_compile_definitions(pairing-test PRIVATE "PAIRING_SERVICE=@\"app.lagrange.test\"")
target_link_libraries(pairing-test PRIVATE strict OpenSSL::SSL OpenSSL::Crypto "-framework Foundation" "-framework Security")
set(screen_test ${CMAKE_CURRENT_SOURCE_DIR}/tests/screen_test.swift)
add_custom_command(OUTPUT screen-test
  COMMAND ${swiftc} ${swift_flags} -module-name ScreenTest ${views} ${screen_test} -o screen-test
  DEPENDS ${views} ${screen_test} VERBATIM)
add_custom_target(screen-test-build DEPENDS screen-test)

find_program(OPENSSL_TOOL openssl REQUIRED)
add_custom_command(OUTPUT fake.crt fake.key
  COMMAND ${OPENSSL_TOOL} req -x509 -newkey rsa:2048 -nodes -keyout fake.key -out fake.crt -days 3650 -subj /CN=test 2> /dev/null)
add_custom_target(fake-identity DEPENDS fake.crt fake.key)

add_test(NAME audio COMMAND audio-test)
add_test(NAME input COMMAND input-test)
add_test(NAME pairing COMMAND pairing-test fake.crt fake.key)
add_test(NAME screens COMMAND screen-test screens)
add_custom_target(check COMMAND ${CMAKE_CTEST_COMMAND} --output-on-failure -j4
  DEPENDS audio-test input-test pairing-test screen-test-build fake-identity)
