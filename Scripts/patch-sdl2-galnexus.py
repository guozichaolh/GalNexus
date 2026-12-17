#!/usr/bin/env python3
"""Idempotently injects GalNexus virtual video + pull-audio driver into SDL2 source tree."""

import shutil
import sys
from pathlib import Path


def insert_once(path: Path, anchor: str, addition: str, before: bool = True) -> None:
    text = path.read_text(encoding="utf-8")
    if addition.strip() in text:
        return
    if anchor not in text:
        raise RuntimeError(f"Anchor not found in {path}: {anchor!r}")
    replacement = (addition + anchor) if before else (anchor + addition)
    path.write_text(text.replace(anchor, replacement, 1), encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 3:
        print("Usage: patch-sdl2-galnexus.py <sdl2-src-dir> <repo-root>", file=sys.stderr)
        sys.exit(1)

    sdl_dir = Path(sys.argv[1]).resolve()
    repo_root = Path(sys.argv[2]).resolve()

    driver_src = repo_root / "CoreABI" / "sdl_driver" / "SDL_galnexus_driver.c"
    driver_dst_dir = sdl_dir / "src" / "video" / "galnexus"
    driver_dst_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(driver_src, driver_dst_dir / "SDL_galnexus_driver.c")

    insert_once(
        sdl_dir / "src" / "video" / "SDL_sysvideo.h",
        "extern VideoBootStrap DUMMY_bootstrap;",
        "extern VideoBootStrap GALNEXUS_bootstrap;\n",
        before=True,
    )
    insert_once(
        sdl_dir / "src" / "video" / "SDL_video.c",
        "#ifdef SDL_VIDEO_DRIVER_DUMMY",
        "    &GALNEXUS_bootstrap,\n",
        before=True,
    )
    insert_once(
        sdl_dir / "src" / "audio" / "SDL_sysaudio.h",
        "extern AudioBootStrap DUMMYAUDIO_bootstrap;",
        "extern AudioBootStrap GALNEXUSAUDIO_bootstrap;\n",
        before=True,
    )
    insert_once(
        sdl_dir / "src" / "audio" / "SDL_audio.c",
        "#ifdef SDL_AUDIO_DRIVER_DUMMY",
        "    &GALNEXUSAUDIO_bootstrap,\n",
        before=True,
    )

    cmake_path = sdl_dir / "CMakeLists.txt"
    cmake_text = cmake_path.read_text(encoding="utf-8")
    marker = "# GALNEXUS_SDL_DRIVER_PATCHED"
    angle_marker = "# GALNEXUS_ANGLE_EGL_PATCHED"
    if marker not in cmake_text:
        patch_block = (
            f"{marker}\n"
            f'list(APPEND SOURCE_FILES "${{SDL2_SOURCE_DIR}}/src/video/galnexus/SDL_galnexus_driver.c")\n'
            f'include_directories("${{GALNEXUS_COREABI_INCLUDE}}")\n'
            f"{angle_marker}\n"
            f'if(GALNEXUS_ANGLE_INCLUDE)\n'
            f'  include_directories("${{GALNEXUS_ANGLE_INCLUDE}}")\n'
            f'  add_definitions(-DGALNEXUS_HAVE_ANGLE_EGL=1)\n'
            f'endif()\n'
        )
        anchor = "if(SDL_VIDEO)\n  if(SDL_DUMMYVIDEO)"
        if anchor not in cmake_text:
            raise RuntimeError("Could not find SDL_VIDEO anchor in SDL2 CMakeLists.txt")
        cmake_text = cmake_text.replace(anchor, patch_block + anchor, 1)
        cmake_path.write_text(cmake_text, encoding="utf-8")
    elif angle_marker not in cmake_text:
        angle_block = (
            f"{angle_marker}\n"
            f'if(GALNEXUS_ANGLE_INCLUDE)\n'
            f'  include_directories("${{GALNEXUS_ANGLE_INCLUDE}}")\n'
            f'  add_definitions(-DGALNEXUS_HAVE_ANGLE_EGL=1)\n'
            f'endif()\n'
        )
        cmake_text = cmake_text.replace(f"{marker}\n", f"{marker}\n{angle_block}", 1)
        cmake_path.write_text(cmake_text, encoding="utf-8")

    print(f"[OK] Patched SDL2 with GalNexus virtual video/audio driver at {sdl_dir}")


if __name__ == "__main__":
    main()
