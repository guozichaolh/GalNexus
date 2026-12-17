#!/usr/bin/env python3
"""Idempotently patch SIRENA-Core/artemis-compat for static iOS + shared LuaJIT builds."""

from __future__ import annotations

import pathlib
import sys


LUA_BLOCK_OLD = """# ---- vendored Lua 5.1.5 (static, no standalone interpreters) ----
file(GLOB LUA_SOURCES ${CMAKE_CURRENT_SOURCE_DIR}/third_party/lua-5.1.5/src/*.c)
list(FILTER LUA_SOURCES EXCLUDE REGEX "/lua\\\\.c$|/luac\\\\.c$")
add_library(lua51 STATIC ${LUA_SOURCES})
set_target_properties(lua51 PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(lua51 PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/third_party/lua-5.1.5/src)
if(UNIX)
    target_compile_definitions(lua51 PRIVATE LUA_USE_POSIX)
endif()
# NDK r28 defaults to _FORTIFY_SOURCE=3, which false-positives inside Lua 5.1's
# GC sweep (strchr FORTIFY abort in luaC_step during luaL_openlibs). Lua 5.1
# predates FORTIFY hardening; disable it for this vendored build on Android.
if(ANDROID OR OHOS)
    target_compile_options(lua51 PRIVATE -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0)
endif()"""

LUA_BLOCK_NEW = """# ---- Lua 5.1 / shared LuaJIT option ----
option(ARTC_USE_EXTERNAL_LUA "Use external Lua 5.1 / LuaJIT library instead of vendored lua-5.1.5" OFF)
set(ARTC_EXTERNAL_LUA_INCLUDE_DIR "" CACHE PATH "Include directory for external Lua 5.1 / LuaJIT headers")
set(ARTC_EXTERNAL_LUA_LIBRARY "" CACHE FILEPATH "Optional library path for external Lua 5.1 / LuaJIT")
if(ARTC_USE_EXTERNAL_LUA)
    add_library(lua51 INTERFACE)
    if(ARTC_EXTERNAL_LUA_INCLUDE_DIR)
        target_include_directories(lua51 INTERFACE "${ARTC_EXTERNAL_LUA_INCLUDE_DIR}")
    endif()
    if(ARTC_EXTERNAL_LUA_LIBRARY)
        target_link_libraries(lua51 INTERFACE "${ARTC_EXTERNAL_LUA_LIBRARY}")
    endif()
else()
    file(GLOB LUA_SOURCES ${CMAKE_CURRENT_SOURCE_DIR}/third_party/lua-5.1.5/src/*.c)
    list(FILTER LUA_SOURCES EXCLUDE REGEX "/lua\\\\.c$|/luac\\\\.c$")
    add_library(lua51 STATIC ${LUA_SOURCES})
    set_target_properties(lua51 PROPERTIES POSITION_INDEPENDENT_CODE ON)
    target_include_directories(lua51 PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/third_party/lua-5.1.5/src)
    if(UNIX)
        target_compile_definitions(lua51 PRIVATE LUA_USE_POSIX)
    endif()
    if(ANDROID OR OHOS)
        target_compile_options(lua51 PRIVATE -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0)
    endif()
endif()"""

AUDIO_APPLE_OLD = """    set_source_files_properties(
        "${CMAKE_CURRENT_SOURCE_DIR}/src/platform/apple/audio_apple.mm"
        PROPERTIES LANGUAGE OBJCXX)"""

AUDIO_APPLE_NEW = """    set_source_files_properties(
        "${CMAKE_CURRENT_SOURCE_DIR}/src/platform/apple/audio_apple.mm"
        PROPERTIES LANGUAGE OBJCXX COMPILE_OPTIONS "-fobjc-arc;-fvisibility=hidden")"""

CORE_OPTIONS_OLD = """set_target_properties(artemis_core PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_features(artemis_core PUBLIC cxx_std_17)
target_compile_options(artemis_core PRIVATE -Wall -Wextra)"""

CORE_OPTIONS_NEW = """set_target_properties(artemis_core PROPERTIES
    POSITION_INDEPENDENT_CODE ON
    C_VISIBILITY_PRESET hidden
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON
)
target_compile_features(artemis_core PUBLIC cxx_std_17)
target_compile_options(artemis_core PRIVATE -Wall -Wextra -fvisibility=hidden -fvisibility-inlines-hidden -fno-common)"""


def patch_artemis(src_dir: pathlib.Path) -> None:
    cm_path = src_dir / "CMakeLists.txt"
    if not cm_path.is_file():
        raise SystemExit(f"Missing artemis-compat CMakeLists.txt at {cm_path}")

    text = cm_path.read_text(encoding="utf-8")
    updated = False

    if "option(ARTC_USE_EXTERNAL_LUA" not in text:
        if LUA_BLOCK_OLD not in text:
            raise SystemExit("Could not locate expected Lua block in artemis-compat CMakeLists.txt")
        text = text.replace(LUA_BLOCK_OLD, LUA_BLOCK_NEW, 1)
        updated = True

    if "-fobjc-arc" not in text:
        if AUDIO_APPLE_OLD not in text:
            raise SystemExit("Could not locate audio_apple.mm properties block in artemis-compat CMakeLists.txt")
        text = text.replace(AUDIO_APPLE_OLD, AUDIO_APPLE_NEW, 1)
        updated = True

    if "VISIBILITY_INLINES_HIDDEN ON" not in text:
        if CORE_OPTIONS_OLD not in text:
            raise SystemExit("Could not locate artemis_core options block in artemis-compat CMakeLists.txt")
        text = text.replace(CORE_OPTIONS_OLD, CORE_OPTIONS_NEW, 1)
        updated = True

    if updated:
        cm_path.write_text(text, encoding="utf-8")
        print(f"[patch-artemis-ios] Patched {cm_path}")
    else:
        print(f"[patch-artemis-ios] Already up-to-date: {cm_path}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: patch-artemis-ios.py <artemis_compat_src_dir>")
    patch_artemis(pathlib.Path(sys.argv[1]))
