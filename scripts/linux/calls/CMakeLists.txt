# The call engine for Linux: tg_owt's WebRTC (its own CMakeLists builds macOS only; this one takes its source lists and
# swaps the Apple files for the Linux ones), tgcalls, and the C API libalkucalls.so. Run by build.sh.
cmake_minimum_required(VERSION 3.20)
project(alkucalls LANGUAGES C CXX ASM)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(owt ${CALLS_SRC}/tg_owt)
set(webrtc_loc ${owt}/src)
set(third_party_loc ${webrtc_loc}/third_party)
set(deps_loc ${owt}/deps)
set(shim_loc ${CMAKE_BINARY_DIR}/shim)
set(generated_loc ${CMAKE_BINARY_DIR}/generated)
if (CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(is_arm64 1)
else()
    set(is_x64 1)
endif()

function(shim_link link_path target_path)
    get_filename_component(parent "${shim_loc}/${link_path}" DIRECTORY)
    file(MAKE_DIRECTORY "${parent}")
    file(REMOVE "${shim_loc}/${link_path}")
    file(CREATE_LINK "${target_path}" "${shim_loc}/${link_path}" SYMBOLIC)
endfunction()
shim_link(third_party/opus/src/include ${CALLS_DEPS}/include/opus)
shim_link(third_party/libvpx/source/libvpx ${CALLS_DEPS}/include)
shim_link(third_party/openh264/src/codec/api ${CALLS_SRC}/openh264/third_party/openh264/src/codec/api)
shim_link(third_party/dav1d/libdav1d/include ${CALLS_DEPS}/include)

find_package(Python3 REQUIRED COMPONENTS Interpreter)
file(MAKE_DIRECTORY ${generated_loc}/experiments)
execute_process(COMMAND ${CMAKE_COMMAND} -E env PYTHONDONTWRITEBYTECODE=1 ${Python3_EXECUTABLE} -I ${webrtc_loc}/experiments/field_trials.py header
    --output ${generated_loc}/experiments/registered_field_trials.h RESULT_VARIABLE field_trials_result)
if (NOT field_trials_result EQUAL 0)
    message(FATAL_ERROR "Generating registered_field_trials.h failed.")
endif()

include(${owt}/cmake/sources.cmake)
include(${owt}/cmake/third_party.cmake)

# The Apple files out, the Linux ones in. Screen capture stays out for now.
list(FILTER webrtc_cpp_sources EXCLUDE REGEX "^sdk/objc/|^modules/desktop_capture/|/mac/|mac_ifaddrs_converter|_gcd\\.cc$|^modules/audio_device/dummy/file_audio_device\\.cc$")
list(FILTER webrtc_sse_sources EXCLUDE REGEX "^modules/desktop_capture/")
list(APPEND webrtc_cpp_sources
    api/task_queue/default_task_queue_factory_stdlib.cc
    rtc_base/task_queue_stdlib.cc
    modules/audio_device/linux/alsasymboltable_linux.cc
    modules/audio_device/linux/audio_device_alsa_linux.cc
    modules/audio_device/linux/audio_device_pulse_linux.cc
    modules/audio_device/linux/audio_mixer_manager_alsa_linux.cc
    modules/audio_device/linux/audio_mixer_manager_pulse_linux.cc
    modules/audio_device/linux/latebindingsymboltable_linux.cc
    modules/audio_device/linux/pulseaudiosymboltable_linux.cc
    modules/video_capture/linux/device_info_linux.cc
    modules/video_capture/linux/device_info_v4l2.cc
    modules/video_capture/linux/video_capture_linux.cc
    modules/video_capture/linux/video_capture_v4l2.cc
)
list(REMOVE_DUPLICATES webrtc_cpp_sources)

set(common_definitions
    WEBRTC_POSIX WEBRTC_LINUX _GNU_SOURCE NDEBUG HAVE_SCTP ABSL_ALLOCATOR_NOTHROW=1 DYNAMIC_ANNOTATIONS_ENABLED=0
    WEBRTC_ENABLE_PROTOBUF=0 WEBRTC_APM_DEBUG_DUMP=0 WEBRTC_USE_BUILTIN_ISAC_FLOAT WEBRTC_OPUS_VARIABLE_COMPLEXITY=0
    WEBRTC_OPUS_SUPPORT_120MS_PTIME=1 WEBRTC_INCLUDE_INTERNAL_AUDIO_DEVICE WEBRTC_USE_H264 WEBRTC_LIBRARY_IMPL
    WEBRTC_NON_STATIC_TRACE_EVENT_HANDLERS=1 WEBRTC_HAVE_DCSCTP WEBRTC_HAVE_SCTP WEBRTC_WITHOUT_RUST
    NO_MAIN_THREAD_WRAPPING HAVE_WEBRTC_VIDEO RTC_ENABLE_H265 RTC_ENABLE_VP9 RTC_DISABLE_TRACE_EVENTS
    BWE_TEST_LOGGING_COMPILE_TIME_ENABLE=0 HAVE_NETINET_IN_H WEBRTC_ENABLE_LINUX_ALSA WEBRTC_ENABLE_LINUX_PULSE
)
if (is_arm64)
    list(APPEND common_definitions WEBRTC_ARCH_ARM64 WEBRTC_HAS_NEON LIBYUV_NEON)
else()
    list(APPEND common_definitions WEBRTC_ENABLE_AVX2)
endif()
set(common_options -w -fno-strict-aliasing -fvisibility=hidden -fvisibility-inlines-hidden "$<$<COMPILE_LANGUAGE:CXX>:-stdlib=libc++>")
find_package(PkgConfig REQUIRED)
pkg_check_modules(FFMPEG REQUIRED libavcodec libavutil)
set(common_includes ${CMAKE_SOURCE_DIR}/src/shims
    ${deps_loc}/libyuv ${deps_loc}/libsrtp ${webrtc_loc} ${generated_loc} ${shim_loc} ${deps_loc}/abseil-cpp
    ${deps_loc}/libyuv/third_party/libyuv/include ${deps_loc}/crc32c/src/include
    ${deps_loc}/libsrtp/third_party/libsrtp/include ${deps_loc}/libsrtp/third_party/libsrtp/crypto/include
    ${third_party_loc}/sframe ${third_party_loc}/sframe/src/include ${CALLS_DEPS}/include ${FFMPEG_INCLUDE_DIRS}
)
foreach(list webrtc_cpp_sources webrtc_sse_sources webrtc_avx2_sources webrtc_neon_sources)
    list(TRANSFORM ${list} PREPEND ${webrtc_loc}/)
endforeach()
# The Mac client uses BoringSSL; tg_owt lists the files for OpenSSL.
set(owt_sources ${webrtc_cpp_sources} ${third_party_sources} ${webrtc_loc}/rtc_base/boringssl_identity.cc ${webrtc_loc}/rtc_base/boringssl_certificate.cc
    ${third_party_loc}/sframe/src/src/crypto_boringssl.cpp)
if (is_arm64)
    list(APPEND owt_sources ${webrtc_neon_sources} ${third_party_arm64_sources})
else()
    list(APPEND owt_sources ${webrtc_sse_sources} ${webrtc_avx2_sources} ${third_party_x64_sources})
    set_source_files_properties(${webrtc_avx2_sources} PROPERTIES COMPILE_OPTIONS "-mavx2;-mfma")
    set_source_files_properties(${third_party_sse42_sources} PROPERTIES COMPILE_OPTIONS "-msse4.2")
    set_source_files_properties(${deps_loc}/abseil-cpp/absl/random/internal/randen_hwaes.cc PROPERTIES COMPILE_OPTIONS "-maes;-msse4.1")
endif()
add_library(owt STATIC ${owt_sources})
target_compile_definitions(owt PRIVATE ${common_definitions})
target_compile_options(owt PRIVATE ${common_options})
target_include_directories(owt PRIVATE ${common_includes})
set_source_files_properties(${libsrtp_sources} PROPERTIES
    COMPILE_DEFINITIONS "HAVE_CONFIG_H=;GCM;LIBSRTP_HAVE_CRYPTEX;PACKAGE_STRING=\"\""
    INCLUDE_DIRECTORIES "${third_party_loc}/libsrtp_config;${deps_loc}/libsrtp/third_party/libsrtp")
set_source_files_properties(${sframe_sources} ${third_party_loc}/sframe/src/src/crypto_boringssl.cpp PROPERTIES COMPILE_DEFINITIONS "BORINGSSL")
set_source_files_properties(${libyuv_sources} PROPERTIES COMPILE_DEFINITIONS "HAVE_JPEG" COMPILE_OPTIONS "-ffp-contract=fast")

# openh264, the encoder side and what it shares (FFmpeg decodes).
set(h264 ${CALLS_SRC}/openh264/third_party/openh264/src/codec)
file(GLOB h264_sources ${h264}/common/src/*.cpp ${h264}/encoder/core/src/*.cpp ${h264}/encoder/plus/src/*.cpp)
list(FILTER h264_sources EXCLUDE REGEX "DllEntry")
file(GLOB_RECURSE h264_processing ${h264}/processing/src/*.cpp)
list(APPEND h264_sources ${h264_processing})
if (is_arm64)
    file(GLOB h264_asm ${h264}/common/arm64/*_neon.S ${h264}/encoder/core/arm64/*_neon.S ${h264}/processing/src/arm64/*_neon.S)
endif()
add_library(openh264 STATIC ${h264_sources} ${h264_asm})
target_include_directories(openh264 PRIVATE ${h264}/api/wels ${h264}/common/inc ${h264}/encoder/core/inc
    ${h264}/encoder/plus/inc ${h264}/processing/interface ${h264}/processing/src/common ${h264}/processing/src/adaptivequantization
    ${h264}/processing/src/downsample ${h264}/processing/src/scrolldetection ${h264}/processing/src/vaacalc ${h264}/common/arm64)
target_compile_options(openh264 PRIVATE -w -fvisibility=hidden "$<$<COMPILE_LANGUAGE:CXX>:-stdlib=libc++>")
if (is_arm64)
    target_compile_definitions(openh264 PRIVATE HAVE_NEON_AARCH64=1)
endif()

file(GLOB rnnoise_sources ${CALLS_SRC}/rnnoise/Sources/*.c)
add_library(rnnoise STATIC ${rnnoise_sources})
target_include_directories(rnnoise PUBLIC ${CALLS_SRC}/rnnoise/PublicHeaders)
target_compile_options(rnnoise PRIVATE -w -fvisibility=hidden)
foreach(name _celt_autocorr celt_fir celt_iir _celt_lpc celt_pitch_xcorr compute_band_corr compute_band_energy
        compute_dense compute_gru compute_rnn interp_band_gain opus_fft_alloc opus_fft_alloc_arch_c
        opus_fft_alloc_twiddles opus_fft_c opus_fft_free opus_fft_free_arch_c opus_fft_impl opus_ifft_c
        pitch_downsample pitch_filter pitch_search remove_doubling)
    target_compile_definitions(rnnoise PRIVATE ${name}=rnnoise_${name})
endforeach()

# tgcalls: what the Mac client compiles (its Package.swift), with the desktop camera files in place of Apple's.
set(tg ${CALLS_SRC}/tgcalls/tgcalls)
file(GLOB tg_sources ${tg}/*.cpp ${tg}/v2/*.cpp ${tg}/group/*.cpp ${tg}/utils/*.cpp ${tg}/third-party/*.cpp)
list(FILTER tg_sources EXCLUDE REGEX "Test\\.cpp$")
list(APPEND tg_sources ${tg}/platform/tdesktop/VideoCameraCapturer.cpp ${tg}/platform/tdesktop/VideoCapturerTrackSource.cpp)
add_library(tgcalls STATIC ${tg_sources})
target_compile_definitions(tgcalls PUBLIC ${common_definitions} TGCALLS_ENABLE_OPUS_DRED=1)
target_compile_options(tgcalls PUBLIC ${common_options})
target_include_directories(tgcalls PUBLIC ${tg} ${CALLS_SRC}/tgcalls ${common_includes} ${CALLS_SRC}/rnnoise/PublicHeaders)

add_library(alkucalls SHARED src/alkucalls.cpp src/alkucalls_group.cpp src/LinuxInterface.cpp)
target_include_directories(alkucalls PRIVATE ${CMAKE_SOURCE_DIR}/../../../Sources/CAlkuCalls/include)
target_link_options(alkucalls PRIVATE -fuse-ld=lld -nostdlib++ -Wl,--gc-sections -Wl,-Bsymbolic
    -Wl,--version-script=${CMAKE_SOURCE_DIR}/alkucalls.map -Wl,-z,defs)
target_link_libraries(alkucalls PRIVATE -Wl,--start-group tgcalls owt openh264 rnnoise
    ${CALLS_DEPS}/lib/libopus.a ${CALLS_DEPS}/lib/libvpx.a ${CALLS_DEPS}/lib/libdav1d.a
    ${CALLS_DEPS}/lib/libssl.a ${CALLS_DEPS}/lib/libcrypto.a -Wl,--end-group
    -Wl,-Bstatic -lc++ -lc++abi -Wl,-Bdynamic ${FFMPEG_LIBRARIES} -ljpeg -lz -lpthread -ldl -lm)

# Two instances in one process, joined to each other: what checks the engine without Telegram's servers.
add_executable(alkucalls-test src/loopback_test.c)
target_include_directories(alkucalls-test PRIVATE ${CMAKE_SOURCE_DIR}/../../../Sources/CAlkuCalls/include)
target_link_libraries(alkucalls-test PRIVATE alkucalls -lm -lpthread)

# Group calls, alone and through a small media server of the test's own (which needs WebRTC itself).
add_executable(alkucalls-group-test src/group_test.c src/test_server.cpp src/LinuxInterface.cpp)
target_include_directories(alkucalls-group-test PRIVATE ${CMAKE_SOURCE_DIR}/../../../Sources/CAlkuCalls/include)
target_link_options(alkucalls-group-test PRIVATE -fuse-ld=lld -nostdlib++ -Wl,--gc-sections)
target_link_libraries(alkucalls-group-test PRIVATE alkucalls -Wl,--start-group tgcalls owt openh264 rnnoise
    ${CALLS_DEPS}/lib/libopus.a ${CALLS_DEPS}/lib/libvpx.a ${CALLS_DEPS}/lib/libdav1d.a
    ${CALLS_DEPS}/lib/libssl.a ${CALLS_DEPS}/lib/libcrypto.a -Wl,--end-group
    -Wl,-Bstatic -lc++ -lc++abi -Wl,-Bdynamic ${FFMPEG_LIBRARIES} -ljpeg -lz -lpthread -ldl -lm)
