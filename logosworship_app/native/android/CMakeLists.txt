cmake_minimum_required(VERSION 3.22)
project(worship_android_output LANGUAGES CXX)

find_package(oboe CONFIG REQUIRED)
set(LW_BUILD_TESTS OFF CACHE BOOL "Build native DSP tests" FORCE)
add_subdirectory(../audio_engine audio_engine)
target_sources(worship_audio_engine PRIVATE oboe_output_adapter.cpp)
target_link_libraries(worship_audio_engine PRIVATE oboe::oboe)
if(ANDROID)
    target_link_options(worship_audio_engine PRIVATE "-Wl,-z,max-page-size=16384")
endif()

