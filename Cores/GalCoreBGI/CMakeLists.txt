cmake_minimum_required(VERSION 3.16)
project(GalCoreBGI LANGUAGES C)

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)
set(CMAKE_C_VISIBILITY_PRESET hidden)

set(OPENBGI_SRC_DIR "" CACHE PATH "Path to Cytlan/openbgi checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${OPENBGI_SRC_DIR}/include/openbgi.h")
    message(FATAL_ERROR "OPENBGI_SRC_DIR does not point to valid openbgi checkout: ${OPENBGI_SRC_DIR}")
endif()

# Match Makefile:736-757 ENGINE_SRC (excluding stb_vorbis.c and dbg/ under BGI_NO_DEBUGGER) + ffmovie.c
file(GLOB BGI_BASE_SRC "${OPENBGI_SRC_DIR}/src/base/*.c")
file(GLOB BGI_FS_SRC "${OPENBGI_SRC_DIR}/src/fs/*.c")
file(GLOB BGI_CORE_SRC "${OPENBGI_SRC_DIR}/src/core/*.c")
file(GLOB BGI_ASM_SRC "${OPENBGI_SRC_DIR}/src/asm/*.c")
file(GLOB BGI_SCN_SRC "${OPENBGI_SRC_DIR}/src/scn/*.c")
file(GLOB BGI_BPC_SRC "${OPENBGI_SRC_DIR}/src/bpc/*.c")
file(GLOB BGI_VM_SRC "${OPENBGI_SRC_DIR}/src/vm/*.c")
file(GLOB BGI_WAIT_SRC "${OPENBGI_SRC_DIR}/src/wait/*.c")
file(GLOB BGI_SYS_SRC
    "${OPENBGI_SRC_DIR}/src/sys/*.c"
    "${OPENBGI_SRC_DIR}/src/sys/install/*.c"
    "${OPENBGI_SRC_DIR}/src/sysobj/*.c"
)
file(GLOB BGI_GFX_SRC
    "${OPENBGI_SRC_DIR}/src/gfx/*.c"
    "${OPENBGI_SRC_DIR}/src/gfx/background/*.c"
    "${OPENBGI_SRC_DIR}/src/gfx/mgr/*.c"
    "${OPENBGI_SRC_DIR}/src/gfx/particle/*.c"
    "${OPENBGI_SRC_DIR}/src/gfx/window/*.c"
    "${OPENBGI_SRC_DIR}/src/gfx/text/*.c"
)
file(GLOB BGI_SND_SRC
    "${OPENBGI_SRC_DIR}/src/snd/*.c"
    "${OPENBGI_SRC_DIR}/src/snd/bw/*.c"
    "${OPENBGI_SRC_DIR}/src/snd/wm/*.c"
)
list(FILTER BGI_SND_SRC EXCLUDE REGEX "/stb_vorbis\\.c$")
file(GLOB BGI_UI_SRC "${OPENBGI_SRC_DIR}/src/ui/*.c")

set(BGI_MOVIE_SRC "${OPENBGI_SRC_DIR}/src/movie/ffmovie.c")

add_library(GalCoreBGI STATIC
    gal_core_bgi.c
    gal_bgi_nofonts.c
    ${BGI_BASE_SRC}
    ${BGI_FS_SRC}
    ${BGI_CORE_SRC}
    ${BGI_ASM_SRC}
    ${BGI_SCN_SRC}
    ${BGI_BPC_SRC}
    ${BGI_VM_SRC}
    ${BGI_WAIT_SRC}
    ${BGI_SYS_SRC}
    ${BGI_GFX_SRC}
    ${BGI_SND_SRC}
    ${BGI_UI_SRC}
    ${BGI_MOVIE_SRC}
)

target_include_directories(GalCoreBGI PRIVATE
    "${OPENBGI_SRC_DIR}/include"
    "${OPENBGI_SRC_DIR}/src/include"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include"
    "${GAL_SYSROOT}/include/freetype2"
)

target_compile_definitions(GalCoreBGI PRIVATE
    BGI_NO_DEBUGGER
    BGI_HAVE_FREETYPE
    BGI_HAVE_VORBISFILE
    BGI_HAVE_FFMPEG
    _POSIX_C_SOURCE=200809L
)

target_compile_options(GalCoreBGI PRIVATE
    -fvisibility=hidden
    -fno-common
    -Wno-unused-parameter
    -Wno-deprecated-declarations
    -Wno-sign-compare
)

install(TARGETS GalCoreBGI
    ARCHIVE DESTINATION lib
)
