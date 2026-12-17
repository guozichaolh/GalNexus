#!/usr/bin/env python3
"""Idempotently patches krkrsdl2 & krkrz for iOS GalCoreKiriKiri:
1. Fixes upstream SysInitImpl.cpp:1353 inverted `!found_dir.length()` bug.
2. Replaces bare exit() with safe gal_krkr_exit_trap() and exports state reset.
3. Disables forced fullscreen-desktop sizing when GALNEXUS_IOS_HOST is defined so
   the virtual SDL2 surface adopts the game's true logical resolution, and makes
   SDL_QUIT cleanly terminate without modal confirmation deadlocks.
4. Hooks PluginImpl.cpp to GalNexus native C++ plugin replacements and degrades
   gracefully on unsupported Windows DLLs instead of throwing.
5. Wires VideoOvlImpl.cpp (Open/Close/Play/Stop/Pause/Rewind/SetMode/getters)
   to GalNexus's FFmpeg media backend (overlay & vomLayer alpha support).
6. Adds CJK font fallback in krkrz FreeType.cpp so Windows font names cleanly
   resolve to iOS/user CJK fonts without TVPFontCannotBeUsed crashes.
"""

import re
import sys
from pathlib import Path

EXIT_RE = re.compile(r"(?<![A-Za-z0-9_.>])exit\s*\(")


def insert_after(text: str, anchor: str, addition: str, label: str) -> str:
    idx = text.find(anchor)
    if idx == -1:
        raise RuntimeError(f"Expected anchor not found ({label}): {anchor!r}")
    pos = idx + len(anchor)
    return text[:pos] + "\n" + addition + text[pos:]


def patch_sysinit(krkr_dir: Path) -> None:
    p = krkr_dir / "src" / "core" / "base" / "sdl2" / "SysInitImpl.cpp"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_SYSINIT_PATCHED */"
    if marker in text:
        return

    # Fix inverted condition from upstream `if (!found_dir.length())`
    pattern = re.compile(
        r"if\s*\(\s*!found_dir\.length\(\)\s*\)\s*(\r?\n\s*\{\s*\r?\n\s*TVPProjectDir\s*=\s*TVPNormalizeStorageName\(found_dir\);)"
    )
    if not pattern.search(text):
        raise RuntimeError("Expected SysInitImpl.cpp found_dir anchor not found")
    text = pattern.sub(r"if (found_dir.length())\1", text, count=1)

    decl = (
        f"{marker}\n"
        'extern "C" __attribute__((noreturn)) void gal_krkr_exit_trap(int code);\n'
    )
    text = decl + EXIT_RE.sub("gal_krkr_exit_trap(", text)
    text += (
        "\n"
        'extern "C" void gal_krkr_reset_sysinit_state(void) {\n'
        "    TVPProjectDirSelected = false;\n"
        "    TVPProjectDir.Clear();\n"
        "    TVPNativeProjectDir.clear();\n"
        "    TVPTerminated = false;\n"
        "    TVPTerminateCode = 0;\n"
        "}\n"
    )
    p.write_text(text, encoding="utf-8")


def patch_sdl_application(krkr_dir: Path) -> None:
    p = krkr_dir / "src" / "core" / "sdl2" / "SDLApplication.cpp"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_SDLAPP_PATCHED */"
    if marker in text:
        return

    old_iphone_macro = "#if defined(__IPHONEOS__) || defined(__ANDROID__) || defined(__EMSCRIPTEN__) || defined(__vita__) || defined(__SWITCH__)"
    new_iphone_macro = "#if (defined(__IPHONEOS__) && !defined(GALNEXUS_IOS_HOST)) || defined(__ANDROID__) || defined(__EMSCRIPTEN__) || defined(__vita__) || defined(__SWITCH__)"
    if old_iphone_macro not in text:
        raise RuntimeError("Expected KRKRSDL2_WINDOW_SIZE_IS_LAYER_SIZE guard not found in SDLApplication.cpp")
    text = text.replace(old_iphone_macro, new_iphone_macro, 1)

    quit_pattern = re.compile(
        r"(case\s+SDL_QUIT\s*:\s*\r?\n\s*\{\s*\r?\n\s*)(TVPPostInputEvent\s*\(\s*new\s+tTVPOnCloseInputEvent\s*\(\s*this->TJSNativeInstance\s*\)\s*\)\s*;)"
    )
    if not quit_pattern.search(text):
        raise RuntimeError("Expected SDL_QUIT handler not found in SDLApplication.cpp")
    text = quit_pattern.sub(
        r"\1#ifdef GALNEXUS_IOS_HOST\n\t\t\t\t\tApplication->Terminate();\n\t\t\t\t\treturn;\n#else\n\t\t\t\t\t\2\n#endif",
        text,
        count=1,
    )

    old_cleanup_re = re.compile(
        r"void\s+krkrsdl2_cleanup\s*\(\s*void\s*\)\s*\r?\n\{\s*\r?\n"
        r"\s*// delete application and exit forcely\s*\r?\n"
        r"\s*// this prevents ugly exception message on exit\s*\r?\n"
        r"\s*delete\s+::Application;\s*\r?\n"
        r"\s*::Application\s*=\s*nullptr;\s*\r?\n\}"
    )
    if not old_cleanup_re.search(text):
        raise RuntimeError("Expected krkrsdl2_cleanup not found in SDLApplication.cpp")
    new_cleanup = (
        "void krkrsdl2_cleanup(void)\n"
        "{\n"
        "\t_lastWindowWindow = nullptr;\n"
        "\t_currentWindowWindow = nullptr;\n"
        "\tdelete ::Application;\n"
        "\t::Application = nullptr;\n"
        "\tif (g_gal_allocated_wargv && _wargv)\n"
        "\t{\n"
        "\t\tfor (int i = 0; i < _argc; ++i)\n"
        "\t\t{\n"
        "\t\t\tdelete[] _wargv[i];\n"
        "\t\t}\n"
        "\t\tdelete[] _wargv;\n"
        "\t\t_wargv = nullptr;\n"
        "\t\t_argc = 0;\n"
        "\t\tg_gal_allocated_wargv = false;\n"
        "\t}\n"
        "}\n"
        'extern "C" void gal_krkr_get_window_size(int *out_w, int *out_h)\n'
        "{\n"
        "\tint w = 1280;\n"
        "\tint h = 720;\n"
        "\tif (_currentWindowWindow)\n"
        "\t{\n"
        "\t\ttjs_int cw = _currentWindowWindow->GetWidth();\n"
        "\t\ttjs_int ch = _currentWindowWindow->GetHeight();\n"
        "\t\tif (cw > 0) w = (int)cw;\n"
        "\t\tif (ch > 0) h = (int)ch;\n"
        "\t}\n"
        "\tif (out_w) *out_w = w;\n"
        "\tif (out_h) *out_h = h;\n"
        "}"
    )
    text = old_cleanup_re.sub(new_cleanup, text, count=1)

    alloc_mark = "_wargv = new tjs_char*[argc];"
    if alloc_mark not in text:
        raise RuntimeError("Expected _wargv allocation anchor not found in SDLApplication.cpp")
    text = text.replace(alloc_mark, "g_gal_allocated_wargv = true;\n\t" + alloc_mark, 1)

    p.write_text(f"{marker}\nstatic bool g_gal_allocated_wargv = false;\n" + text, encoding="utf-8")


def patch_plugin_impl(krkr_dir: Path) -> None:
    p = krkr_dir / "src" / "core" / "base" / "sdl2" / "PluginImpl.cpp"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_PLUGINIMPL_PATCHED */"
    if marker in text:
        return

    decl = (
        f"{marker}\n"
        "#ifdef GALNEXUS_IOS_HOST\n"
        "extern bool gal_krkr_try_load_builtin_plugin(const ttstr &name);\n"
        "extern void gal_krkr_log_plugin_warning(const ttstr &name, const char *detail);\n"
        "static std::vector<tjs_string> g_gal_builtin_plugins;\n"
        "void gal_krkr_clear_loaded_plugins(void) { g_gal_builtin_plugins.clear(); }\n"
        "#endif\n"
    )
    text = insert_after(text, '#include "SysInitImpl.h"', decl, "PluginImpl includes")

    load_re = re.compile(
        r"(void\s+TVPLoadPlugin\s*\(\s*const\s+ttstr\s*&\s*name\s*\)\s*\r?\n\{\s*\r?\n#ifdef\s+KRKRSDL2_ENABLE_PLUGINS)"
    )
    if not load_re.search(text):
        raise RuntimeError("Expected TVPLoadPlugin anchor not found in PluginImpl.cpp")
    text = load_re.sub(
        r"\1\n#ifdef GALNEXUS_IOS_HOST\n"
        "\tfor (const auto &loaded : g_gal_builtin_plugins) {\n"
        "\t\tif (loaded == name.AsStdString()) return;\n"
        "\t}\n"
        "\tif (gal_krkr_try_load_builtin_plugin(name)) {\n"
        "\t\tg_gal_builtin_plugins.push_back(name.AsStdString());\n"
        "\t\treturn;\n"
        "\t}\n"
        "#endif",
        text,
        count=1,
    )

    catch_re = re.compile(
        r"catch\s*\(\s*\.\.\.\s*\)\s*\r?\n\s*\{\s*\r?\n\s*TVPPluginLoading\s*=\s*false;\s*\r?\n\s*throw;\s*\r?\n\s*\}"
    )
    if not catch_re.search(text):
        raise RuntimeError("Expected TVPLoadPlugin catch/throw anchor not found in PluginImpl.cpp")
    text = catch_re.sub(
        "catch(...)\n\t{\n\t\tTVPPluginLoading = false;\n#ifdef GALNEXUS_IOS_HOST\n"
        '\t\tgal_krkr_log_plugin_warning(name, "Unsupported Windows DLL plugin; gracefully degraded");\n'
        "\t\treturn;\n#else\n\t\tthrow;\n#endif\n\t}",
        text,
        count=1,
    )

    unload_re = re.compile(
        r"(bool\s+TVPUnloadPlugin\s*\(\s*const\s+ttstr\s*&\s*name\s*\)\s*\r?\n\{\s*\r?\n[^\n]*\r?\n\s*\r?\n#ifdef\s+KRKRSDL2_ENABLE_PLUGINS)"
    )
    if unload_re.search(text):
        text = unload_re.sub(
            r"\1\n#ifdef GALNEXUS_IOS_HOST\n"
            "\tfor (auto it = g_gal_builtin_plugins.begin(); it != g_gal_builtin_plugins.end(); ++it) {\n"
            "\t\tif (*it == name.AsStdString()) {\n"
            "\t\t\tg_gal_builtin_plugins.erase(it);\n"
            "\t\t\treturn true;\n"
            "\t\t}\n"
            "\t}\n"
            "#endif",
            text,
            count=1,
        )

    not_loaded_re = re.compile(
        r"(TVPThrowExceptionMessage\s*\(\s*TVPNotLoadedPlugin\s*,\s*name\s*\)\s*;\s*\r?\n\s*return\s+false\s*;)"
    )
    text = not_loaded_re.sub(
        r"#ifdef GALNEXUS_IOS_HOST\n\treturn false;\n#else\n\t\1\n#endif",
        text,
    )

    getlist_re = re.compile(
        r"(array->PropSetByNum\(\s*TJS_MEMBERENSURE,\s*idx\+\+,\s*&val,\s*array\s*\);\s*\r?\n\s*\})"
    )
    if not getlist_re.search(text):
        raise RuntimeError("Expected Plugins.getList loop not found in PluginImpl.cpp")
    text = getlist_re.sub(
        r"\1\n#ifdef GALNEXUS_IOS_HOST\n"
        "\t\tfor (const auto &bn : g_gal_builtin_plugins) {\n"
        "\t\t\ttTJSVariant val = bn.c_str();\n"
        "\t\t\tarray->PropSetByNum(TJS_MEMBERENSURE, idx++, &val, array);\n"
        "\t\t}\n"
        "#endif",
        text,
        count=1,
    )

    p.write_text(text, encoding="utf-8")


def patch_video_overlay(krkr_dir: Path) -> None:
    p = krkr_dir / "src" / "core" / "visual" / "sdl2" / "VideoOvlImpl.cpp"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_VIDEO_PATCHED */"
    if marker in text:
        return

    decl = (
        f"{marker}\n"
        "#ifdef GALNEXUS_IOS_HOST\n"
        "bool gal_krkr_video_open(tTJSNI_VideoOverlay *owner, const ttstr &name, tTVPVideoOverlayMode mode, tTJSNI_BaseLayer *layer1, tTJSNI_BaseLayer *layer2, bool loop, NativeEventQueueImplement *evq);\n"
        "void gal_krkr_video_close(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_play(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_stop(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_pause(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_rewind(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_set_visible(tTJSNI_VideoOverlay *owner, bool visible);\n"
        "void gal_krkr_video_get_size(tTJSNI_VideoOverlay *owner, tjs_int *w, tjs_int *h);\n"
        "bool gal_krkr_video_pop_layer_frame(tTJSNI_VideoOverlay *owner, tTJSNI_BaseLayer *layer1, tTJSNI_BaseLayer *layer2, tjs_int *out_frame);\n"
        "tjs_int64 gal_krkr_video_get_total_time(tTJSNI_VideoOverlay *owner);\n"
        "tjs_real gal_krkr_video_get_fps(tTJSNI_VideoOverlay *owner);\n"
        "tjs_int gal_krkr_video_get_frame_count(tTJSNI_VideoOverlay *owner);\n"
        "tjs_int gal_krkr_video_get_current_frame(tTJSNI_VideoOverlay *owner);\n"
        "void gal_krkr_video_set_time_pos(tTJSNI_VideoOverlay *owner, tjs_uint64 ms);\n"
        "tjs_uint64 gal_krkr_video_get_time_pos(tTJSNI_VideoOverlay *owner);\n"
        "#endif\n"
    )
    text = insert_after(text, '#include "VideoOvlImpl.h"', decl, "VideoOvlImpl includes")

    win32_guard = "#if defined(_WIN32) && defined(KRKRSDL2_USE_WIN32_EVENT_QUEUE) && defined(KRKRSDL2_ENABLE_VIDEOOVERLAY)"

    def replace_method_body(src: str, sig: str, ios_body: str) -> str:
        idx = src.find(sig)
        if idx == -1:
            raise RuntimeError(f"VideoOvlImpl method not found: {sig}")
        guard_start = src.find(win32_guard, idx)
        endif_pos = src.find("#endif", guard_start)
        if guard_start == -1 or endif_pos == -1 or guard_start - idx > 220:
            raise RuntimeError(f"Expected guard not found inside {sig}")
        orig_guard_block = src[guard_start : endif_pos + len("#endif")]
        patched_block = (
            orig_guard_block[:-len("#endif")]
            + "#elif defined(GALNEXUS_IOS_HOST)\n"
            + ios_body.rstrip()
            + "\n#endif"
        )
        return src[:guard_start] + patched_block + src[endif_pos + len("#endif"):]

    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Open(const ttstr &_name)",
        "Close();\n"
        "if (gal_krkr_video_open(this, _name, Mode, Layer1, Layer2, Loop, &EventQueue)) {\n"
        "\tSetStatus(tTVPVideoOverlayStatus::Stop);\n"
        "} else {\n"
        "\tSetStatus(tTVPVideoOverlayStatus::Unload);\n"
        "}"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Close()",
        "gal_krkr_video_close(this);\n"
        "SetStatus(tTVPVideoOverlayStatus::Unload);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Shutdown()",
        "bool c = CanDeliverEvents;\n"
        "CanDeliverEvents = false;\n"
        "gal_krkr_video_close(this);\n"
        "SetStatus(tTVPVideoOverlayStatus::Unload);\n"
        "CanDeliverEvents = c;"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Play()",
        "gal_krkr_video_play(this);\n"
        "SetStatus(tTVPVideoOverlayStatus::Play);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Stop()",
        "gal_krkr_video_stop(this);\n"
        "SetStatus(tTVPVideoOverlayStatus::Stop);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Pause()",
        "gal_krkr_video_pause(this);\n"
        "SetStatus(tTVPVideoOverlayStatus::Pause);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Rewind()",
        "gal_krkr_video_rewind(this);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::Prepare()",
        "if (Mode == vomLayer) {\n"
        "\tIsPrepare = true;\n"
        "\tgal_krkr_video_rewind(this);\n"
        "}"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::SetVisible(bool b)",
        "if (Mode == vomLayer) {\n"
        "\tif (Layer1 != NULL) Layer1->SetVisible(Visible);\n"
        "\tif (Layer2 != NULL) Layer2->SetVisible(Visible);\n"
        "}\n"
        "gal_krkr_video_set_visible(this, Visible);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::SetTimePosition( tjs_uint64 p )",
        "gal_krkr_video_set_time_pos(this, p);"
    )
    text = replace_method_body(
        text,
        "tjs_uint64 tTJSNI_VideoOverlay::GetTimePosition()",
        "result = gal_krkr_video_get_time_pos(this);"
    )
    text = replace_method_body(
        text,
        "tjs_int tTJSNI_VideoOverlay::GetFrame()",
        "result = gal_krkr_video_get_current_frame(this);"
    )
    text = replace_method_body(
        text,
        "tjs_real tTJSNI_VideoOverlay::GetFPS()",
        "result = gal_krkr_video_get_fps(this);"
    )
    text = replace_method_body(
        text,
        "tjs_int tTJSNI_VideoOverlay::GetNumberOfFrame()",
        "result = gal_krkr_video_get_frame_count(this);"
    )
    text = replace_method_body(
        text,
        "tjs_int64 tTJSNI_VideoOverlay::GetTotalTime()",
        "result = gal_krkr_video_get_total_time(this);"
    )
    text = replace_method_body(
        text,
        "void tTJSNI_VideoOverlay::SetMode( tTVPVideoOverlayMode m )",
        "Mode = m;"
    )

    wndproc_re = re.compile(
        r"(void\s+tTJSNI_VideoOverlay::WndProc\(\s*NativeEvent&\s*ev\s*\)[\s\S]*?EventQueue\.HandlerDefault\(ev\);\s*\r?\n)#endif"
    )
    if not wndproc_re.search(text):
        raise RuntimeError("Expected WndProc end #endif not found in VideoOvlImpl.cpp")
    text = wndproc_re.sub(
        r"\1#elif defined(GALNEXUS_IOS_HOST)\n"
        "\tif (ev.Message == 0x7001) {\n"
        "\t\ttjs_int frame = 0;\n"
        "\t\tif (Mode == vomLayer && Status == tTVPVideoOverlayStatus::Play && gal_krkr_video_pop_layer_frame(this, Layer1, Layer2, &frame)) {\n"
        "\t\t\tFireFrameUpdateEvent(frame);\n"
        "\t\t}\n"
        "\t\treturn;\n"
        "\t}\n"
        "\tif (ev.Message == 0x7002) {\n"
        "\t\tif (Status == tTVPVideoOverlayStatus::Play) {\n"
        "\t\t\tif (Loop) {\n"
        "\t\t\t\tRewind();\n"
        "\t\t\t\tPlay();\n"
        "\t\t\t\tFirePeriodEvent(perLoop);\n"
        "\t\t\t} else {\n"
        "\t\t\t\tgal_krkr_video_stop(this);\n"
        "\t\t\t\tSetStatus(tTVPVideoOverlayStatus::Stop);\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "\t\treturn;\n"
        "\t}\n"
        "#endif",
        text,
        count=1,
    )

    # Replace `#else\n\twidth = 0;\n#endif` inside GetOriginalWidth
    ow_re = re.compile(
        r"(tjs_int\s+tTJSNI_VideoOverlay::GetOriginalWidth\(\)[\s\S]*?)#else\s*\r?\n\s*width\s*=\s*0\s*;\s*\r?\n#endif"
    )
    if not ow_re.search(text):
        raise RuntimeError("Expected GetOriginalWidth #else branch not found in VideoOvlImpl.cpp")
    text = ow_re.sub(
        r"\1#elif defined(GALNEXUS_IOS_HOST)\n\ttjs_int gw = 0, gh = 0;\n\tgal_krkr_video_get_size(this, &gw, &gh);\n\twidth = gw;\n#else\n\twidth = 0;\n#endif",
        text,
        count=1,
    )

    oh_re = re.compile(
        r"(tjs_int\s+tTJSNI_VideoOverlay::GetOriginalHeight\(\)[\s\S]*?)#else\s*\r?\n\s*height\s*=\s*0\s*;\s*\r?\n#endif"
    )
    if not oh_re.search(text):
        raise RuntimeError("Expected GetOriginalHeight #else branch not found in VideoOvlImpl.cpp")
    text = oh_re.sub(
        r"\1#elif defined(GALNEXUS_IOS_HOST)\n\ttjs_int gw = 0, gh = 0;\n\tgal_krkr_video_get_size(this, &gw, &gh);\n\theight = gh;\n#else\n\theight = 0;\n#endif",
        text,
        count=1,
    )

    p.write_text(text, encoding="utf-8")


def patch_freetype(krkr_dir: Path) -> None:
    p = krkr_dir / "external" / "krkrz" / "visual" / "FreeType.cpp"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_FREETYPE_PATCHED */"
    if marker in text:
        return

    old_decl = "tBaseFreeTypeFace* GetFace( const tjs_string& facename, tjs_uint32 options ) const;"
    new_decl = old_decl + "\n\ttBaseFreeTypeFace* GetAnyFace( tjs_uint32 options ) const;"
    if old_decl not in text:
        raise RuntimeError("Expected GetFace declaration not found in FreeType.cpp")
    text = text.replace(old_decl, new_decl, 1)

    idx_gf = text.find("bool tTVPFreeTypeFaceList::CheckFaceFlag(")
    if idx_gf == -1:
        raise RuntimeError("Expected CheckFaceFlag anchor not found in FreeType.cpp")
    get_any_face_impl = (
        "tBaseFreeTypeFace* tTVPFreeTypeFaceList::GetAnyFace( tjs_uint32 options ) const {\n"
        "\tif (!faces_.empty()) {\n"
        "\t\tFontInfo* font = faces_.front();\n"
        "\t\treturn new tGenericFreeTypeFace( ttstr( font->filename ), TVP_FACE_OPTIONS_FACE_INDEX( font->index ), font->file.get() );\n"
        "\t}\n"
        "\tif (!systemfaces_.empty()) {\n"
        "\t\tFontInfo* font = systemfaces_.front();\n"
        "\t\treturn new tGenericFreeTypeFace( font->path, ttstr( font->facename ), font->index );\n"
        "\t}\n"
        "\treturn nullptr;\n"
        "}\n"
        "//---------------------------------------------------------------------------\n"
    )
    text = text[:idx_gf] + get_any_face_impl + text[idx_gf:]

    fallback_re = re.compile(
        r"(\s*if\s*\(\s*Faces\[i\]->Face\s*==\s*nullptr\s*\)\s*\r?\n\s*\{\s*\r?\n\s*TVPThrowExceptionMessage\s*\(\s*TVPFontCannotBeUsed\s*,\s*fontname\[i\]\s*\)\s*;\s*\r?\n\s*\})"
    )
    if not fallback_re.search(text):
        raise RuntimeError("Expected TVPFontCannotBeUsed anchor not found in FreeType.cpp")
    fallback_prefix = (
        "\n#ifdef GALNEXUS_IOS_HOST\n"
        "\t\tif( Faces[i]->Face == nullptr )\n"
        "\t\t{\n"
        "\t\t\textern const tjs_char *TVPGetDefaultFontName();\n"
        "\t\t\tconst tjs_char *defFont = TVPGetDefaultFontName();\n"
        "\t\t\tif (defFont && defFont[0] != 0) {\n"
        "\t\t\t\tFaces[i]->Face.reset( FreeTypeFaceList->GetFace( tjs_string(defFont), options ) );\n"
        "\t\t\t}\n"
        "\t\t\tif( Faces[i]->Face == nullptr )\n"
        "\t\t\t{\n"
        "\t\t\t\tFaces[i]->Face.reset( FreeTypeFaceList->GetAnyFace( options ) );\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "#endif"
    )
    text = fallback_re.sub(fallback_prefix + r"\1", text, count=1)

    p.write_text(f"{marker}\n" + text, encoding="utf-8")


def patch_lpng(krkr_dir: Path) -> None:
    """Use <math.h> instead of Carbon <fp.h> when TARGET_OS_MAC is set by Apple SDKs."""
    p = krkr_dir / "external" / "krkrz" / "external" / "lpng" / "pngpriv.h"
    text = p.read_text(encoding="utf-8", errors="replace")
    marker = "/* GALNEXUS_KRKR_LPNG_PATCHED */"
    if marker in text:
        return

    old_guard = "defined(THINK_C) || defined(__SC__) || defined(TARGET_OS_MAC)"
    new_guard = "defined(THINK_C) || defined(__SC__) || (defined(TARGET_OS_MAC) && !defined(__APPLE__))"
    if old_guard not in text:
        raise RuntimeError("Expected TARGET_OS_MAC <fp.h> guard not found in lpng/pngpriv.h")
    text = text.replace(old_guard, new_guard, 1)
    p.write_text(f"{marker}\n" + text, encoding="utf-8")


def patch_faudio(krkr_dir: Path) -> None:
    """Align #pragma pack(1) static curve structs in FAudio for Xcode 26 ld (FAudio#362)."""
    marker = "/* GALNEXUS_KRKR_FAUDIO_PATCHED */"
    specs = (
        (
            krkr_dir / "external" / "FAudio" / "src" / "F3DAudio.c",
            (
                (
                    "static F3DAUDIO_DISTANCE_CURVE_POINT name##Points[2] =",
                    "static F3DAUDIO_DISTANCE_CURVE_POINT __attribute__((aligned(4))) name##Points[2] =",
                ),
                (
                    "static F3DAUDIO_DISTANCE_CURVE name##Default =",
                    "static F3DAUDIO_DISTANCE_CURVE __attribute__((aligned(8))) name##Default =",
                ),
            ),
        ),
        (
            krkr_dir / "external" / "FAudio" / "src" / "FACT3D.c",
            (
                (
                    "static F3DAUDIO_DISTANCE_CURVE_POINT DefaultCurvePoints[2] =",
                    "static F3DAUDIO_DISTANCE_CURVE_POINT __attribute__((aligned(4))) DefaultCurvePoints[2] =",
                ),
                (
                    "static F3DAUDIO_DISTANCE_CURVE DefaultCurve =",
                    "static F3DAUDIO_DISTANCE_CURVE __attribute__((aligned(8))) DefaultCurve =",
                ),
            ),
        ),
    )

    for path, replacements in specs:
        text = path.read_text(encoding="utf-8", errors="replace")
        if marker in text:
            continue
        for old_str, new_str in replacements:
            if old_str not in text:
                raise RuntimeError(f"Expected FAudio alignment anchor not found in {path.name}: {old_str!r}")
            text = text.replace(old_str, new_str, 1)
        path.write_text(f"{marker}\n" + text, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-krkr-ios.py <krkrsdl2-src-dir>", file=sys.stderr)
        sys.exit(1)

    krkr_dir = Path(sys.argv[1]).resolve()
    if not (krkr_dir / "src" / "core" / "sdl2" / "SDLApplication.cpp").exists():
        raise RuntimeError(f"Invalid krkrsdl2 source directory: {krkr_dir}")

    patch_sysinit(krkr_dir)
    patch_sdl_application(krkr_dir)
    patch_plugin_impl(krkr_dir)
    patch_video_overlay(krkr_dir)
    patch_freetype(krkr_dir)
    patch_lpng(krkr_dir)
    patch_faudio(krkr_dir)
    print(f"[OK] Patched krkrsdl2 for iOS at {krkr_dir}")


if __name__ == "__main__":
    main()
