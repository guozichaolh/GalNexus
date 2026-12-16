cmake_minimum_required(VERSION 3.16)
project(GalCoreONS LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(ONS_SRC_DIR "" CACHE PATH "Path to YuriSizuku/OnscripterYuri checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${ONS_SRC_DIR}/src/onsyuri/ONScripter.cpp")
    message(FATAL_ERROR "ONS_SRC_DIR does not point to valid OnscripterYuri source: ${ONS_SRC_DIR}")
endif()

set(ONS_UPSTREAM_SOURCES
    "${ONS_SRC_DIR}/src/onsyuri/AnimationInfo.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/coding2utf16.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/DirectReader.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/DirtyRect.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/FontInfo.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/gbk2utf16.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/LUAHandler.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/NsaReader.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_animation.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_command.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_effect.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_effect_breakup.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_event.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_file.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_file2.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_image.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_lut.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_rmenu.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_sound.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ONScripter_text.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/Parallel.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/resize_image.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/SarReader.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ScriptHandler.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ScriptParser.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/ScriptParser_command.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/sjis2utf16.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/renderer/gles_renderer.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/builtin_dll/layer_oldmovie.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/builtin_dll/layer_snow.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/builtin_dll/ONScripter_effect_cascade.cpp"
    "${ONS_SRC_DIR}/src/onsyuri/builtin_dll/ONScripter_effect_trig.cpp"
)

add_library(GalCoreONS STATIC
    gal_core_ons.cpp
    ${ONS_UPSTREAM_SOURCES}
)

target_include_directories(GalCoreONS PRIVATE
    "${ONS_SRC_DIR}/src/onsyuri"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include"
    "${GAL_SYSROOT}/include/luajit-2.1"
    "${GAL_SYSROOT}/include/SDL2"
)

target_compile_definitions(GalCoreONS PRIVATE
    USE_LUA
    USE_BUILTIN_LAYER_EFFECTS
    ENABLE_1BYTE_CHAR
    LINUX
    UTF8_FILESYSTEM
    GALNEXUS_ONS_FFMPEG_VIDEO
)

target_compile_options(GalCoreONS PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    -Wno-deprecated-declarations
    -Wno-invalid-source-encoding
    -Wno-writable-strings
)

install(TARGETS GalCoreONS
    ARCHIVE DESTINATION lib
)
