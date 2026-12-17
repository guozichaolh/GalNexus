#!/usr/bin/env python3
"""Idempotently patches OnscripterYuri for iOS: safe exit trap + FFmpeg video playback."""

import re
import sys
from pathlib import Path

EXIT_RE = re.compile(r"(?<![A-Za-z0-9_.>])exit\s*\(")


def patch_exit_traps(ons_src_dir: Path) -> None:
    decl = (
        "/* GALNEXUS_ONS_EXIT_TRAP_PATCHED */\n"
        '#ifdef __cplusplus\nextern "C"\n#endif\n'
        "__attribute__((noreturn)) void gal_ons_exit_trap(int code);\n"
    )
    for cpp in ons_src_dir.rglob("*.cpp"):
        if cpp.name == "onscripter_main.cpp":
            continue
        text = cpp.read_text(encoding="utf-8", errors="replace")
        if "GALNEXUS_ONS_EXIT_TRAP_PATCHED" in text:
            continue
        if EXIT_RE.search(text):
            patched = EXIT_RE.sub("gal_ons_exit_trap(", text)
            cpp.write_text(decl + patched, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-ons-ios.py <onsyuri-src-dir>", file=sys.stderr)
        sys.exit(1)

    ons_dir = Path(sys.argv[1]).resolve()
    ons_src = ons_dir / "src" / "onsyuri"
    snd_cpp = ons_src / "ONScripter_sound.cpp"
    text = snd_cpp.read_text(encoding="utf-8", errors="replace")

    marker = "/* GALNEXUS_ONS_FFMPEG_VIDEO_PATCHED */"
    if marker not in text:
        decl = (
            f"{marker}\n"
            "#ifdef GALNEXUS_ONS_FFMPEG_VIDEO\n"
            'extern "C" int gal_ons_play_archive_video(const char *archive_path, const char *filename, bool click_flag, bool loop_flag);\n'
            "#endif\n"
        )
        text = decl + text
        old_mpeg_else = 'utils::printError( "mpegplay command is disabled.\\n" );'
        new_mpeg_else = (
            "#ifdef GALNEXUS_ONS_FFMPEG_VIDEO\n"
            "    ret = gal_ons_play_archive_video(archive_path, filename, click_flag, loop_flag);\n"
            "#else\n"
            '    utils::printError( "mpegplay command is disabled.\\n" );\n'
            "#endif"
        )
        old_avi_else = 'utils::printError( "avi command is disabled.\\n" );'
        new_avi_else = (
            "#ifdef GALNEXUS_ONS_FFMPEG_VIDEO\n"
            "    ret = gal_ons_play_archive_video(archive_path, filename, click_flag, false);\n"
            "#else\n"
            '    utils::printError( "avi command is disabled.\\n" );\n'
            "#endif"
        )
        if old_mpeg_else in text:
            text = text.replace(old_mpeg_else, new_mpeg_else, 1)
        if old_avi_else in text:
            text = text.replace(old_avi_else, new_avi_else, 1)
        snd_cpp.write_text(text, encoding="utf-8")

    ons_cpp = ons_src / "ONScripter.cpp"
    octxt = ons_cpp.read_text(encoding="utf-8", errors="replace")
    tex_marker = "/* GALNEXUS_ONS_DEFAULT_TEXFMT */"
    if tex_marker not in octxt:
        anchor = "    is_script_read = false;\n"
        if anchor not in octxt:
            raise RuntimeError("Expected ONScripter ctor anchor not found in ONScripter.cpp")
        octxt = octxt.replace(
            anchor,
            anchor + f"    {tex_marker}\n    texture_format = SDL_PIXELFORMAT_ARGB8888;\n",
            1,
        )
        ons_cpp.write_text(octxt, encoding="utf-8")

    patch_exit_traps(ons_src)
    print(f"[OK] Patched OnscripterYuri for iOS (exit trap + FFmpeg video) at {ons_dir}")


if __name__ == "__main__":
    main()
