cmake_minimum_required(VERSION 3.16)
project(GalCoreRenPy LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(PYGAME_SDL2_SRC_DIR "" CACHE PATH "Path to renpy/pygame_sdl2 checkout")
set(PYGAME_SDL2_GEN_DIR "" CACHE PATH "Path to generated pygame_sdl2 Cython sources")
set(RENPY_SRC_DIR "" CACHE PATH "Path to renpy/renpy checkout")
set(RENPY_GEN_DIR "" CACHE PATH "Path to generated Ren'Py Cython sources")
set(RENPY_INC_DIR "" CACHE PATH "Path to staged pygame_sdl2 headers")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${PYGAME_SDL2_GEN_DIR}/gal_pygame_sdl2_manifest.json")
    message(FATAL_ERROR "Missing pygame_sdl2 manifest: ${PYGAME_SDL2_GEN_DIR}/gal_pygame_sdl2_manifest.json")
endif()
if(NOT EXISTS "${RENPY_GEN_DIR}/gal_renpy_manifest.json")
    message(FATAL_ERROR "Missing Ren'Py manifest: ${RENPY_GEN_DIR}/gal_renpy_manifest.json")
endif()
if(NOT EXISTS "${GAL_SYSROOT}/include/python3.12/Python.h")
    message(FATAL_ERROR "Missing Python 3.12 headers in GAL_SYSROOT=${GAL_SYSROOT}")
endif()

find_package(Python3 COMPONENTS Interpreter REQUIRED)

set(GAL_GEN_CMAKE "${CMAKE_CURRENT_BINARY_DIR}/gal_renpy_generated.cmake")
set(GAL_INITTAB_C "${CMAKE_CURRENT_BINARY_DIR}/gal_renpy_inittab.c")

execute_process(
    COMMAND "${Python3_EXECUTABLE}" -c
    "import json, pathlib, sys
pg_src, pg_gen, rp_src, rp_gen, out_cmake, out_c = sys.argv[1:]
pg_items = json.loads(pathlib.Path(pg_gen, 'gal_pygame_sdl2_manifest.json').read_text(encoding='utf-8'))
rp_items = json.loads(pathlib.Path(rp_gen, 'gal_renpy_manifest.json').read_text(encoding='utf-8'))

def resolve_file(base_src, file_rel):
    p = pathlib.Path(file_rel)
    if p.is_absolute():
        return str(p)
    cand = pathlib.Path(base_src, file_rel)
    if cand.exists():
        return str(cand)
    raise RuntimeError(f'Missing generated source {cand}')

seen_sources = set()
all_sources = []
per_file_defs = []
modules = []

def ingest(base_src, items, is_pygame):
    for item in items:
        mod = item['name']
        modules.append(mod)
        short = mod.split('.')[-1]
        mangled = mod.replace('.', '_')
        base_macros = []
        if is_pygame:
            base_macros.append('SDL_MAIN_HANDLED=1')
        for k, v in item.get('define_macros', []):
            base_macros.append(f'{k}={v}' if v else k)
        for src in item['sources']:
            full = resolve_file(base_src, src)
            if full not in seen_sources:
                seen_sources.add(full)
                all_sources.append(full)
                file_macros = list(base_macros)
                if short != mangled:
                    src_txt = pathlib.Path(full).read_text(encoding='utf-8', errors='replace')
                    if f'PyInit_{mangled}' not in src_txt and f'PyInit_{short}' in src_txt:
                        file_macros.insert(0, f'PyInit_{short}=PyInit_{mangled}')
                per_file_defs.append((full, file_macros))

ingest(pg_src, pg_items, True)
ingest(rp_src, rp_items, False)

lines = ['set(GAL_RENPY_EXT_SOURCES']
for s in all_sources:
    lines.append('    \"' + s.replace('\\\\', '/') + '\"')
lines.append(')')
lines.append('set_source_files_properties(${GAL_RENPY_EXT_SOURCES} PROPERTIES COMPILE_OPTIONS \"-Wno-everything\")')
for full, defs in per_file_defs:
    joined = ';'.join(defs)
    lines.append('set_source_files_properties(\"' + full.replace('\\\\', '/') + '\" PROPERTIES COMPILE_DEFINITIONS \"' + joined + '\")')
pathlib.Path(out_cmake).write_text('\\n'.join(lines) + '\\n', encoding='utf-8')

c_lines = ['#include <Python.h>', '']
for m in modules:
    sym = 'PyInit_' + m.replace('.', '_')
    c_lines.append(f'extern PyObject *{sym}(void);')
c_lines.append('')
c_lines.append('static struct _inittab g_gal_renpy_inittab[] = {')
for m in modules:
    sym = 'PyInit_' + m.replace('.', '_')
    c_lines.append(f'    {{\"{m}\", {sym}}},')
c_lines.append('    {NULL, NULL}')
c_lines.append('};')
c_lines.append('')
c_lines.append('void gal_renpy_register_static_inittab(void) {')
c_lines.append('    PyImport_ExtendInittab(g_gal_renpy_inittab);')
c_lines.append('}')
pathlib.Path(out_c).write_text('\\n'.join(c_lines) + '\\n', encoding='utf-8')
print(f'Generated {len(all_sources)} RenPy/pygame_sdl2 sources across {len(modules)} static modules')
"
    "${PYGAME_SDL2_SRC_DIR}"
    "${PYGAME_SDL2_GEN_DIR}"
    "${RENPY_SRC_DIR}"
    "${RENPY_GEN_DIR}"
    "${GAL_GEN_CMAKE}"
    "${GAL_INITTAB_C}"
    RESULT_VARIABLE GEN_RC
)
if(NOT GEN_RC EQUAL 0)
    message(FATAL_ERROR "Failed to generate Ren'Py source manifest cmake")
endif()

include("${GAL_GEN_CMAKE}")

add_library(GalCoreRenPy STATIC
    gal_core_renpy.cpp
    "${GAL_INITTAB_C}"
    ${GAL_RENPY_EXT_SOURCES}
)

target_include_directories(GalCoreRenPy PRIVATE
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include/python3.12"
    "${GAL_SYSROOT}/include/SDL2"
    "${GAL_SYSROOT}/include/freetype2"
    "${GAL_SYSROOT}/include/harfbuzz"
    "${GAL_SYSROOT}/include/fribidi"
    "${GAL_SYSROOT}/include"
    "${RENPY_INC_DIR}"
    "${RENPY_SRC_DIR}"
    "${RENPY_SRC_DIR}/src"
    "${RENPY_GEN_DIR}"
    "${PYGAME_SDL2_SRC_DIR}"
    "${PYGAME_SDL2_SRC_DIR}/include"
    "${PYGAME_SDL2_SRC_DIR}/src"
    "${PYGAME_SDL2_GEN_DIR}"
)

target_compile_definitions(GalCoreRenPy PRIVATE
    SDL_MAIN_HANDLED=1
)

target_compile_options(GalCoreRenPy PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    $<$<COMPILE_LANGUAGE:C>:-fno-common>
    -Wno-deprecated-declarations
)

install(TARGETS GalCoreRenPy
    ARCHIVE DESTINATION lib
)
