cmake_minimum_required(VERSION 3.16)
project(GalCoreABI LANGUAGES C)

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS dependency sysroot")

add_library(GalCoreABI STATIC
    src/gal_core_registry.c
    src/gal_jit_probe.c
    src/gal_memory_monitor.c
    src/gal_encoding.c
    src/gal_archive.c
    src/gal_mmap.c
    src/gal_sdl_host.c
    src/gal_wasm_host.c
    src/gal_media.c
    src/gal_win32_bridge.c
)

target_include_directories(GalCoreABI PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

if(GAL_SYSROOT)
    target_include_directories(GalCoreABI PRIVATE
        ${GAL_SYSROOT}/include
    )
endif()

target_compile_options(GalCoreABI PRIVATE
    -fvisibility=hidden
    -Wall
    -Wextra
)

install(TARGETS GalCoreABI
    ARCHIVE DESTINATION lib
)
install(DIRECTORY include/
    DESTINATION include
)
