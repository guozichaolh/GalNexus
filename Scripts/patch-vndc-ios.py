#!/usr/bin/env python3
"""Idempotently patches chaoskagami/vndc for iOS SDL2 software framebuffer (no desktop GL/GLEW)."""

import re
import sys
from pathlib import Path

EXIT_RE = re.compile(r"(?<![A-Za-z0-9_.>])exit\s*\(")


def wrap_brace_block(text: str, signature_needle: str, replacement_stub: str, keep_signature: bool = False) -> str:
    idx = text.find(signature_needle)
    if idx == -1:
        return text
    brace_open = text.find("{", idx)
    if brace_open == -1:
        return text
    depth = 0
    end_pos = -1
    i = brace_open
    while i < len(text):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                end_pos = i + 1
                break
        i += 1
    if end_pos == -1:
        raise RuntimeError(f"Unbalanced braces for {signature_needle}")
    original_block = text[idx:end_pos]
    if keep_signature:
        return (
            text[:idx]
            + replacement_stub
            + "\n#ifndef GALNEXUS_DISABLE_DESKTOP_GL\n"
            + original_block
            + "\n#endif\n"
            + text[end_pos:]
        )
    return (
        text[:idx]
        + "#ifdef GALNEXUS_DISABLE_DESKTOP_GL\n"
        + replacement_stub
        + "\n#else\n"
        + original_block
        + "\n#endif"
        + text[end_pos:]
    )


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-vndc-ios.py <vndc-src-dir>", file=sys.stderr)
        sys.exit(1)

    vndc_dir = Path(sys.argv[1]).resolve()

    # 1. Zero.hpp: guard <GL/glew.h> and <SDL_opengl.h>, keep lightweight scalar typedefs for VertexController
    zero_hpp = vndc_dir / "platform" / "include" / "Zero.hpp"
    ztxt = zero_hpp.read_text(encoding="utf-8")
    if "GALNEXUS_DISABLE_DESKTOP_GL" not in ztxt:
        old_gl = "#include <GL/glew.h>\n#include <SDL_opengl.h>"
        new_gl = (
            "#ifndef GALNEXUS_DISABLE_DESKTOP_GL\n"
            "#include <GL/glew.h>\n"
            "#include <SDL_opengl.h>\n"
            "#else\n"
            "typedef float GLfloat;\n"
            "typedef unsigned int GLuint;\n"
            "typedef int GLint;\n"
            "typedef unsigned int GLenum;\n"
            "#endif"
        )
        if old_gl not in ztxt:
            raise RuntimeError("GL includes not found in Zero.hpp")
        zero_hpp.write_text(ztxt.replace(old_gl, new_gl, 1), encoding="utf-8")

    # 2. ContextManager.hpp: guard desktop GL members
    cm_hpp = vndc_dir / "platform" / "include" / "ContextManager.hpp"
    chtxt = cm_hpp.read_text(encoding="utf-8")
    if "GALNEXUS_DISABLE_DESKTOP_GL" not in chtxt:
        chtxt = chtxt.replace("SDL_GLContext glctx;", "#ifndef GALNEXUS_DISABLE_DESKTOP_GL\n            SDL_GLContext glctx;\n#endif", 1)
        chtxt = chtxt.replace("GLuint fg, bg, fg_tex, bg_tex;", "#ifndef GALNEXUS_DISABLE_DESKTOP_GL\n            GLuint fg, bg, fg_tex, bg_tex;\n#endif", 1)
        cm_hpp.write_text(chtxt, encoding="utf-8")

    # 3. ContextManager.cpp: exact brace-matched removal of desktop GL code under GALNEXUS_DISABLE_DESKTOP_GL
    cm_cpp = vndc_dir / "platform" / "src" / "ContextManager.cpp"
    cctxt = cm_cpp.read_text(encoding="utf-8")
    if "GALNEXUS_DISABLE_DESKTOP_GL_PATCHED" not in cctxt:
        cctxt = wrap_brace_block(
            cctxt,
            "void ContextManager::_InitWindowGL(",
            "void ContextManager::_InitWindowGL(int width, int height, bool fulls) {\n    _InitWindowSW(width, height, fulls);\n}",
        )
        cctxt = wrap_brace_block(
            cctxt,
            "void ContextManager::_InitWindowLogicalGL(",
            "void ContextManager::_InitWindowLogicalGL(int width_win, int height_win, int width_log, int height_log, bool fulls) {\n    _InitWindowLogicalSW(width_win, height_win, width_log, height_log, fulls);\n}",
        )
        cctxt = wrap_brace_block(
            cctxt,
            "void* ContextManager::GLTexImage(void* in)",
            "void* ContextManager::GLTexImage(void* in) {\n    return in;\n}",
        )
        # Wrap any remaining `else if (opengl_mode)` / `else if(opengl_mode)` blocks using brace balance
        for needle in ("else if (opengl_mode)", "else if(opengl_mode)"):
            while needle in cctxt:
                idx = cctxt.find(needle)
                brace_open = cctxt.find("{", idx)
                depth = 0
                end_pos = -1
                for j in range(brace_open, len(cctxt)):
                    if cctxt[j] == "{":
                        depth += 1
                    elif cctxt[j] == "}":
                        depth -= 1
                        if depth == 0:
                            end_pos = j + 1
                            break
                if end_pos == -1:
                    raise RuntimeError(f"Unbalanced opengl_mode block in ContextManager.cpp")
                block = cctxt[idx:end_pos]
                guard = (
                    "else if (0) { }\n#ifndef GALNEXUS_DISABLE_DESKTOP_GL\n"
                    + block.replace("opengl_mode", "opengl_mode_guarded_disabled", 1)
                    + "\n#endif"
                )
                cctxt = cctxt[:idx] + guard + cctxt[end_pos:]
        cctxt = cctxt.replace("opengl_mode_guarded_disabled", "opengl_mode")
        cm_cpp.write_text("#define GALNEXUS_DISABLE_DESKTOP_GL_PATCHED 1\n" + cctxt, encoding="utf-8")

    # 4. TextManager.cpp: allow GALNEXUS_DEFAULT_FONT fallback when default.ttf is missing
    tm_cpp = vndc_dir / "platform" / "src" / "TextManager.cpp"
    tmtxt = tm_cpp.read_text(encoding="utf-8")
    if "GALNEXUS_DEFAULT_FONT" not in tmtxt:
        old_open = 'if ( !(fonts[fonts_loaded - 1] = TTF_OpenFont(fname, size) ) ) {'
        new_open = (
            'const char *gal_fb_font = getenv("GALNEXUS_DEFAULT_FONT");\n'
            '    fonts[fonts_loaded - 1] = TTF_OpenFont(fname, size);\n'
            '    if (!fonts[fonts_loaded - 1] && gal_fb_font && gal_fb_font[0] != \'\\0\') {\n'
            '        fonts[fonts_loaded - 1] = TTF_OpenFont(gal_fb_font, size);\n'
            '    }\n'
            '    if (!fonts[fonts_loaded - 1]) {'
        )
        if old_open in tmtxt:
            tm_cpp.write_text(tmtxt.replace(old_open, new_open, 1), encoding="utf-8")

    # 5. Rewrite bare exit(...) calls cleanly to thread-safe gal_vnds_exit_trap(...)
    exit_decl = (
        "/* GALNEXUS_VNDS_EXIT_TRAP_PATCHED */\n"
        '#ifdef __cplusplus\nextern "C"\n#endif\n'
        "__attribute__((noreturn)) void gal_vnds_exit_trap(int code);\n"
    )
    for sub in ("src", "platform/src"):
        for cpp in (vndc_dir / sub).glob("*.cpp"):
            if cpp.name == "VNDC.cpp":
                continue
            raw = cpp.read_text(encoding="utf-8", errors="replace")
            if "GALNEXUS_VNDS_EXIT_TRAP_PATCHED" in raw:
                continue
            if EXIT_RE.search(raw):
                cpp.write_text(exit_decl + EXIT_RE.sub("gal_vnds_exit_trap(", raw), encoding="utf-8")

    print(f"[OK] Patched vndc for iOS at {vndc_dir}")


if __name__ == "__main__":
    main()
