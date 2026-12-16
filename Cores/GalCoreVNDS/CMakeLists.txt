cmake_minimum_required(VERSION 3.16)
project(GalCoreVNDS LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(VNDC_SRC_DIR "" CACHE PATH "Path to chaoskagami/vndc checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${VNDC_SRC_DIR}/src/Data.cpp")
    message(FATAL_ERROR "VNDC_SRC_DIR does not point to valid vndc source: ${VNDC_SRC_DIR}")
endif()

set(VNDC_UPSTREAM_SOURCES
    "${VNDC_SRC_DIR}/src/Data.cpp"
    "${VNDC_SRC_DIR}/src/Loop.cpp"
    "${VNDC_SRC_DIR}/src/Parse.cpp"
    "${VNDC_SRC_DIR}/src/op_bgload.cpp"
    "${VNDC_SRC_DIR}/src/op_choice.cpp"
    "${VNDC_SRC_DIR}/src/op_cleartext.cpp"
    "${VNDC_SRC_DIR}/src/op_delay.cpp"
    "${VNDC_SRC_DIR}/src/op_fi.cpp"
    "${VNDC_SRC_DIR}/src/op_goto.cpp"
    "${VNDC_SRC_DIR}/src/op_gsetvar.cpp"
    "${VNDC_SRC_DIR}/src/op_if.cpp"
    "${VNDC_SRC_DIR}/src/op_jump.cpp"
    "${VNDC_SRC_DIR}/src/op_music.cpp"
    "${VNDC_SRC_DIR}/src/op_random.cpp"
    "${VNDC_SRC_DIR}/src/op_save.cpp"
    "${VNDC_SRC_DIR}/src/op_setimg.cpp"
    "${VNDC_SRC_DIR}/src/op_setvar.cpp"
    "${VNDC_SRC_DIR}/src/op_sound.cpp"
    "${VNDC_SRC_DIR}/src/op_text.cpp"
    "${VNDC_SRC_DIR}/platform/src/AudioManager.cpp"
    "${VNDC_SRC_DIR}/platform/src/ContextManager.cpp"
    "${VNDC_SRC_DIR}/platform/src/TextManager.cpp"
    "${VNDC_SRC_DIR}/platform/src/UDisplayable.cpp"
    "${VNDC_SRC_DIR}/platform/src/VertexController.cpp"
)

add_library(GalCoreVNDS STATIC
    gal_core_vnds.cpp
    ${VNDC_UPSTREAM_SOURCES}
)

target_include_directories(GalCoreVNDS PRIVATE
    "${VNDC_SRC_DIR}/include"
    "${VNDC_SRC_DIR}/platform/include"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include/SDL2"
    "${GAL_SYSROOT}/include"
)

target_compile_definitions(GalCoreVNDS PRIVATE
    GALNEXUS_DISABLE_DESKTOP_GL
    GIT_REV="galnexus"
)

target_compile_options(GalCoreVNDS PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    -Wno-deprecated-declarations
    -Wno-writable-strings
)

install(TARGETS GalCoreVNDS
    ARCHIVE DESTINATION lib
)
