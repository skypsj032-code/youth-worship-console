cmake_minimum_required(VERSION 3.22)
project(worship_ios_output LANGUAGES CXX OBJCXX)

set(LW_BUILD_TESTS OFF CACHE BOOL "Build native DSP tests" FORCE)
add_subdirectory(../audio_engine audio_engine)
target_sources(worship_audio_engine PRIVATE av_audio_output_adapter.mm)
target_compile_options(worship_audio_engine PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_link_libraries(worship_audio_engine PRIVATE "-framework AVFoundation" "-framework Foundation")
set_target_properties(worship_audio_engine PROPERTIES
    FRAMEWORK TRUE
    MACOSX_FRAMEWORK_IDENTIFIER org.logosworship.audio
    OBJCXX_STANDARD 17
    OBJCXX_STANDARD_REQUIRED YES
    PUBLIC_HEADER "${CMAKE_CURRENT_SOURCE_DIR}/av_audio_output_adapter.h;${CMAKE_CURRENT_SOURCE_DIR}/../audio_engine/include/worship_audio_engine.h")

