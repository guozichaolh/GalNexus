cmake_minimum_required(VERSION 3.16)
project(GalCoreEasyRPG LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(EASYRPG_SRC_DIR "" CACHE PATH "Path to EasyRPG/Player checkout")
set(LIBLCF_SRC_DIR "" CACHE PATH "Path to EasyRPG/liblcf checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${EASYRPG_SRC_DIR}/builds/libretro/libretro-common/include/libretro.h")
    message(FATAL_ERROR "EASYRPG_SRC_DIR missing libretro.h: ${EASYRPG_SRC_DIR}")
endif()

add_library(GalCoreEasyRPG STATIC
    gal_core_easyrpg.cpp
)

target_include_directories(GalCoreEasyRPG PRIVATE
    "${EASYRPG_SRC_DIR}/builds/libretro/libretro-common/include"
    "${LIBLCF_SRC_DIR}/src"
    "${LIBLCF_SRC_DIR}/src/generated"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include"
)

target_compile_options(GalCoreEasyRPG PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
)

install(TARGETS GalCoreEasyRPG
    ARCHIVE DESTINATION lib
)
