cmake_minimum_required(VERSION 3.16)
project(GalCoreMkxpZ LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS dependency sysroot")
set(GAL_P5B_SYSROOT "" CACHE PATH "Path to Phase 5B isolated dependency sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI include dir")
set(MKXPZ_SRC_DIR "" CACHE PATH "Path to upstream mkxp-z source")

if(NOT MKXPZ_SRC_DIR)
    message(FATAL_ERROR "MKXPZ_SRC_DIR must be specified")
endif()

set(MKXPZ_CORE_SOURCES
    ${MKXPZ_SRC_DIR}/src/main.cpp
    ${MKXPZ_SRC_DIR}/src/config.cpp
    ${MKXPZ_SRC_DIR}/src/eventthread.cpp
    ${MKXPZ_SRC_DIR}/src/settingsmenu.cpp
    ${MKXPZ_SRC_DIR}/src/sharedstate.cpp
    ${MKXPZ_SRC_DIR}/src/audio/alstream.cpp
    ${MKXPZ_SRC_DIR}/src/audio/audio.cpp
    ${MKXPZ_SRC_DIR}/src/audio/audiostream.cpp
    ${MKXPZ_SRC_DIR}/src/audio/fluid-fun.cpp
    ${MKXPZ_SRC_DIR}/src/audio/midisource.cpp
    ${MKXPZ_SRC_DIR}/src/audio/sdlsoundsource.cpp
    ${MKXPZ_SRC_DIR}/src/audio/soundemitter.cpp
    ${MKXPZ_SRC_DIR}/src/audio/vorbissource.cpp
    ${MKXPZ_SRC_DIR}/src/crypto/rgssad.cpp
    ${MKXPZ_SRC_DIR}/src/display/autotiles.cpp
    ${MKXPZ_SRC_DIR}/src/display/autotilesvx.cpp
    ${MKXPZ_SRC_DIR}/src/display/bitmap.cpp
    ${MKXPZ_SRC_DIR}/src/display/font.cpp
    ${MKXPZ_SRC_DIR}/src/display/graphics.cpp
    ${MKXPZ_SRC_DIR}/src/display/plane.cpp
    ${MKXPZ_SRC_DIR}/src/display/sprite.cpp
    ${MKXPZ_SRC_DIR}/src/display/tilemap.cpp
    ${MKXPZ_SRC_DIR}/src/display/tilemapvx.cpp
    ${MKXPZ_SRC_DIR}/src/display/viewport.cpp
    ${MKXPZ_SRC_DIR}/src/display/window.cpp
    ${MKXPZ_SRC_DIR}/src/display/windowvx.cpp
    ${MKXPZ_SRC_DIR}/src/display/libnsgif/libnsgif.c
    ${MKXPZ_SRC_DIR}/src/display/libnsgif/lzw.c
    ${MKXPZ_SRC_DIR}/src/display/gl/gl-debug.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/gl-fun.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/gl-meta.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/glstate.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/scene.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/shader.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/texpool.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/tileatlas.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/tileatlasvx.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/tilequad.cpp
    ${MKXPZ_SRC_DIR}/src/display/gl/vertex.cpp
    ${MKXPZ_SRC_DIR}/src/util/iniconfig.cpp
    ${MKXPZ_SRC_DIR}/src/etc/etc.cpp
    ${MKXPZ_SRC_DIR}/src/etc/table.cpp
    ${MKXPZ_SRC_DIR}/src/filesystem/filesystem.cpp
    ${MKXPZ_SRC_DIR}/src/filesystem/filesystemImpl.cpp
    ${MKXPZ_SRC_DIR}/src/input/input.cpp
    ${MKXPZ_SRC_DIR}/src/input/keybindings.cpp
    ${MKXPZ_SRC_DIR}/src/net/LUrlParser.cpp
    ${MKXPZ_SRC_DIR}/src/net/net.cpp
    ${MKXPZ_SRC_DIR}/src/system/systemImpl.cpp
)

set(MKXPZ_BINDING_SOURCES
    ${MKXPZ_SRC_DIR}/binding/binding-mri.cpp
    ${MKXPZ_SRC_DIR}/binding/binding-util.cpp
    ${MKXPZ_SRC_DIR}/binding/table-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/etc-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/bitmap-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/font-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/graphics-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/input-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/sprite-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/viewport-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/plane-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/window-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/tilemap-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/audio-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/module_rpg.cpp
    ${MKXPZ_SRC_DIR}/binding/filesystem-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/windowvx-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/tilemapvx-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/http-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/miniffi-binding.cpp
    ${MKXPZ_SRC_DIR}/binding/miniffi.cpp
)

add_library(GalCoreMkxpZ STATIC
    gal_core_mkxpz.cpp
    ${MKXPZ_CORE_SOURCES}
    ${MKXPZ_BINDING_SOURCES}
)

target_include_directories(GalCoreMkxpZ PRIVATE
    ${GAL_COREABI_INCLUDE}
    ${GAL_P5B_SYSROOT}/include
    ${GAL_P5B_SYSROOT}/include/SDL2
    ${GAL_P5B_SYSROOT}/include/ruby-3.3.0
    ${GAL_P5B_SYSROOT}/include/ruby-3.3.0/aarch64-darwin
    ${GAL_P5B_SYSROOT}/include/AL
    ${GAL_SYSROOT}/include
    ${GAL_SYSROOT}/include/SDL2
    ${GAL_SYSROOT}/include/freetype2
    ${GAL_SYSROOT}/include/pixman-1
    ${MKXPZ_SRC_DIR}
    ${MKXPZ_SRC_DIR}/gal_gen
    ${MKXPZ_SRC_DIR}/src
    ${MKXPZ_SRC_DIR}/src/audio
    ${MKXPZ_SRC_DIR}/src/crypto
    ${MKXPZ_SRC_DIR}/src/display
    ${MKXPZ_SRC_DIR}/src/display/gl
    ${MKXPZ_SRC_DIR}/src/display/libnsgif
    ${MKXPZ_SRC_DIR}/src/display/libnsgif/utils
    ${MKXPZ_SRC_DIR}/src/etc
    ${MKXPZ_SRC_DIR}/src/filesystem
    ${MKXPZ_SRC_DIR}/src/filesystem/ghc
    ${MKXPZ_SRC_DIR}/src/input
    ${MKXPZ_SRC_DIR}/src/net
    ${MKXPZ_SRC_DIR}/src/system
    ${MKXPZ_SRC_DIR}/src/util
    ${MKXPZ_SRC_DIR}/src/util/sigslot
    ${MKXPZ_SRC_DIR}/src/util/sigslot/adapter
    ${MKXPZ_SRC_DIR}/binding
)

target_compile_definitions(GalCoreMkxpZ PRIVATE
    MKXPZ_USE_GLES_BY_DEFAULT=1
    MKXPZ_INIT_GL_LATER=1
    MKXPZ_CJK_FONT=1
    MKXPZ_TTF_FONT=TTF_Font
    MKXPZ_ALCDEVICE=ALCdevice
    MKXPZ_MINIFFI=1
    MKXPZ_SSL=1
    HAVE_NANOSLEEP=1
    "MKXPZ_VERSION=\"2.4.2\""
    "MKXPZ_FLUIDSYNTH_SONAME=\"libfluidsynth.dylib\""
    AL_LIBTYPE_STATIC=1
    SDL_MAIN_HANDLED=1
)

target_compile_options(GalCoreMkxpZ PRIVATE
    -fvisibility=hidden
    -fno-common
    -fdeclspec
    -Wno-non-virtual-dtor
    -Wno-reorder
    -Wno-uninitialized
    -Wno-unknown-pragmas
    -Wno-undefined-var-template
    -Wno-delete-non-abstract-non-virtual-dtor
    -Wno-unused-parameter
    -Wno-sign-compare
    -Wno-deprecated-declarations
)

install(TARGETS GalCoreMkxpZ
    ARCHIVE DESTINATION lib
)
