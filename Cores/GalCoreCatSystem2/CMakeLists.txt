cmake_minimum_required(VERSION 3.16)
project(GalCoreCatSystem2 LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)
set(CMAKE_C_VISIBILITY_PRESET hidden)

set(CS2_SRC_DIR "" CACHE PATH "Path to Enginehost-project/enginehost-catsystem2-plugin checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${CS2_SRC_DIR}/src/system.h")
    message(FATAL_ERROR "CS2_SRC_DIR does not point to valid CatSystem2 checkout: ${CS2_SRC_DIR}")
endif()

file(GLOB CS2_UPSTREAM_SRC "${CS2_SRC_DIR}/src/*.c")
list(FILTER CS2_UPSTREAM_SRC EXCLUDE REGEX "/main\\.c$")

add_library(GalCoreCatSystem2 STATIC
    gal_core_catsystem2.c
    ${CS2_UPSTREAM_SRC}
)

target_include_directories(GalCoreCatSystem2 PRIVATE
    "${CS2_SRC_DIR}/src"
    "${CS2_SRC_DIR}/third_party"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include"
)

target_compile_definitions(GalCoreCatSystem2 PRIVATE
    _DEFAULT_SOURCE
)

target_compile_options(GalCoreCatSystem2 PRIVATE
    -fvisibility=hidden
    -fno-common
    -Wno-unused-parameter
    -Wno-sign-compare
    -Wno-deprecated-declarations
)

install(TARGETS GalCoreCatSystem2
    ARCHIVE DESTINATION lib
)
