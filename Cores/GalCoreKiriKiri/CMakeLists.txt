cmake_minimum_required(VERSION 3.16)
project(GalCoreKiriKiri LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(KRKR_SRC_DIR "" CACHE PATH "Path to krkrsdl2/krkrsdl2 checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${KRKR_SRC_DIR}/src/core/sdl2/SDLApplication.cpp")
    message(FATAL_ERROR "KRKR_SRC_DIR does not point to valid krkrsdl2 source: ${KRKR_SRC_DIR}")
endif()

# Provide "zlib/zlib.h" shim forwarding to shared GalSharedDeps <zlib.h>
set(GAL_ZLIB_SHIM_DIR "${CMAKE_CURRENT_BINARY_DIR}/gal_shim_inc")
file(MAKE_DIRECTORY "${GAL_ZLIB_SHIM_DIR}/zlib")
file(WRITE "${GAL_ZLIB_SHIM_DIR}/zlib/zlib.h" "#pragma once\n#include <zlib.h>\n")

file(STRINGS "${KRKR_SRC_DIR}/src/config/src_list/kirikirisdl2/sources.txt" KRKR_REL_SRC)
file(STRINGS "${KRKR_SRC_DIR}/src/config/src_list/kirikirisdl2/sources_sse2.txt" KRKR_REL_SSE2_SRC)
file(STRINGS "${KRKR_SRC_DIR}/src/config/src_list/kirikirisdl2/sources_avx2.txt" KRKR_REL_AVX2_SRC)
file(STRINGS "${KRKR_SRC_DIR}/src/config/src_list/kirikirisdl2/includes.txt" KRKR_REL_INC)

set(KRKR_UPSTREAM_SOURCES "")
foreach(item IN LISTS KRKR_REL_SRC KRKR_REL_SSE2_SRC KRKR_REL_AVX2_SRC)
    string(STRIP "${item}" clean_item)
    if(clean_item STREQUAL "")
        continue()
    endif()
    if(clean_item MATCHES "^external/zlib/")
        continue()
    endif()
    if(clean_item MATCHES "SDLEntrypoint\\.cpp$")
        continue()
    endif()
    list(APPEND KRKR_UPSTREAM_SOURCES "${KRKR_SRC_DIR}/${clean_item}")
endforeach()
list(APPEND KRKR_UPSTREAM_SOURCES "${KRKR_SRC_DIR}/src/support/roundevenf.c")

set(KRKR_OPUS_SOURCES "")
foreach(src IN LISTS KRKR_UPSTREAM_SOURCES)
    if(src MATCHES "external/krkrz/external/opus")
        list(APPEND KRKR_OPUS_SOURCES "${src}")
    endif()
endforeach()
set_source_files_properties(${KRKR_OPUS_SOURCES} PROPERTIES
    INCLUDE_DIRECTORIES "${KRKR_SRC_DIR}/external/krkrz/external/opus/silk;${KRKR_SRC_DIR}/external/krkrz/external/opus/silk/fixed;${KRKR_SRC_DIR}/external/krkrz/external/opus/silk/float"
)

set(FAUDIO_SOURCES
    "${KRKR_SRC_DIR}/external/FAudio/src/F3DAudio.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FACT.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FACT3D.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FACT_internal.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOBase.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOFX.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOFX_echo.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOFX_eq.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOFX_masteringlimiter.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAPOFX_reverb.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudio.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudioFX_reverb.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudioFX_volumemeter.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudio_internal.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudio_internal_simd.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudio_operationset.c"
    "${KRKR_SRC_DIR}/external/FAudio/src/FAudio_platform_sdl2.c"
)

set(KRKR_UPSTREAM_INCLUDES "")
foreach(inc IN LISTS KRKR_REL_INC)
    string(STRIP "${inc}" clean_inc)
    if(clean_inc STREQUAL "" OR clean_inc STREQUAL "external/zlib")
        continue()
    endif()
    list(APPEND KRKR_UPSTREAM_INCLUDES "${KRKR_SRC_DIR}/${clean_inc}")
endforeach()
list(APPEND KRKR_UPSTREAM_INCLUDES
    "${KRKR_SRC_DIR}/external/FAudio/include"
    "${KRKR_SRC_DIR}/external/FAudio/src"
)

add_library(GalCoreKiriKiri STATIC
    gal_core_kirikiri.cpp
    gal_krkr_plugins.cpp
    ${KRKR_UPSTREAM_SOURCES}
    ${FAUDIO_SOURCES}
)

# Order matters: vendored krkrz headers before GAL_SYSROOT/include, with zlib shim in between.
target_include_directories(GalCoreKiriKiri PRIVATE
    ${KRKR_UPSTREAM_INCLUDES}
    "${GAL_ZLIB_SHIM_DIR}"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include/SDL2"
    "${GAL_SYSROOT}/include"
)

target_compile_definitions(GalCoreKiriKiri PRIVATE
    TVP_COMPILING_KRKRSDL2
    TVP_OPUS_DECODER_IMPLEMENT
    TVP_FAUDIO_IMPLEMENT
    TVP_LOG_TO_COMMANDLINE_CONSOLE
    KRKRSDL2_ENABLE_ASYNC_IMAGE_LOAD
    KRKRSDL2_ENABLE_PLUGINS
    HAVE_CONFIG_H
    FT2_BUILD_LIBRARY
    FT_CONFIG_OPTION_SYSTEM_ZLIB
    USE_ALLOCA
    OPUS_BUILD
    HAVE_LRINTF
    HAVE_LRINT
    FLOAT_APPROX
    PNG_ARM_NEON_OPT=0
    DISABLE_XNASONG
    FAUDIO_DISABLE_DEBUGCONFIGURATION
    GALNEXUS_IOS_HOST
)

target_compile_options(GalCoreKiriKiri PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    $<$<COMPILE_LANGUAGE:C>:-fno-common>
    $<$<COMPILE_LANGUAGE:CXX>:-fno-delete-null-pointer-checks>
)

set_source_files_properties(${KRKR_UPSTREAM_SOURCES} ${FAUDIO_SOURCES} PROPERTIES
    COMPILE_OPTIONS "-Wno-everything"
)

target_compile_options(GalCoreKiriKiri PRIVATE
    -Wno-deprecated-declarations
)

install(TARGETS GalCoreKiriKiri
    ARCHIVE DESTINATION lib
)
