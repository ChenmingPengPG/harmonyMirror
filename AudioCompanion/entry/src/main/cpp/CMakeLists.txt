cmake_minimum_required(VERSION 3.5)
project(hmcast LANGUAGES CXX)

add_library(hmcast SHARED hmcast.cpp)
target_compile_features(hmcast PRIVATE cxx_std_17)
target_compile_options(hmcast PRIVATE -fexceptions -Wall -Wextra)
target_link_libraries(hmcast PRIVATE
    ace_napi.z native_avscreen_capture native_window
    native_media_venc native_media_codecbase native_media_core)
