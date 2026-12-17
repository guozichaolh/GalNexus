cmake_minimum_required(VERSION 3.16)
project(GalCoreArtemis LANGUAGES C CXX OBJCXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OBJCXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(ARTEMIS_SRC_DIR "" CACHE PATH "Path to SIRENA-Core/artemis-compat checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${ARTEMIS_SRC_DIR}/src/core/engine_context.h")
    message(FATAL_ERROR "ARTEMIS_SRC_DIR does not point to valid artemis-compat checkout: ${ARTEMIS_SRC_DIR}")
endif()

add_library(gal_angle_gles INTERFACE)
target_include_directories(gal_angle_gles INTERFACE
    "${GAL_SYSROOT}/include"
)

set(ARTC_BUILD_CLI OFF CACHE BOOL "" FORCE)
set(ARTC_BUILD_JNI OFF CACHE BOOL "" FORCE)
set(ARTC_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(ARTC_BUILD_MAC_HOST OFF CACHE BOOL "" FORCE)
set(ARTC_TEST_GLES OFF CACHE BOOL "" FORCE)
set(ARTC_GRAPHICS_BACKEND "GLES" CACHE STRING "" FORCE)
set(ARTC_GLES_TARGET "gal_angle_gles" CACHE STRING "" FORCE)
set(ARTC_AUDIO_BACKEND "APPLE" CACHE STRING "" FORCE)
set(ARTC_ENABLE_FFMPEG ON CACHE BOOL "" FORCE)
set(FFMPEG_FOUND TRUE CACHE BOOL "" FORCE)
set(FFMPEG_INCLUDE_DIRS "${GAL_SYSROOT}/include" CACHE STRING "" FORCE)
set(FFMPEG_LIBRARIES "" CACHE STRING "" FORCE)
set(ARTC_USE_EXTERNAL_LUA ON CACHE BOOL "" FORCE)
set(ARTC_EXTERNAL_LUA_INCLUDE_DIR "${GAL_SYSROOT}/include/luajit-2.1" CACHE PATH "" FORCE)
set(ARTC_EXTERNAL_LUA_LIBRARY "" CACHE FILEPATH "" FORCE)
set(ZLIB_INCLUDE_DIR "${GAL_SYSROOT}/include" CACHE PATH "" FORCE)
set(ZLIB_LIBRARY "${GAL_SYSROOT}/lib/libGalSharedDeps.a" CACHE FILEPATH "" FORCE)

add_subdirectory("${ARTEMIS_SRC_DIR}" artemis-build EXCLUDE_FROM_ALL)

add_library(GalCoreArtemis STATIC
    gal_core_artemis.cpp
)

target_link_libraries(GalCoreArtemis PRIVATE artemis::core)

target_include_directories(GalCoreArtemis PRIVATE
    "${ARTEMIS_SRC_DIR}/src"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include"
    "${GAL_SYSROOT}/include/luajit-2.1"
)

target_compile_definitions(GalCoreArtemis PRIVATE
    ARTC_HAS_GLES=1
)

target_compile_options(GalCoreArtemis PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    -fno-common
    -Wno-unused-parameter
    -Wno-deprecated-declarations
)

install(TARGETS GalCoreArtemis
    ARCHIVE DESTINATION lib
)
