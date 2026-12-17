#!/usr/bin/env python3
"""Idempotently patches pygame_sdl2 and Ren'Py 8 for iOS GalCoreRenPy static build.

1. Patches `pygame_sdl2/setup.py` to emit `gen3/gal_pygame_sdl2_manifest.json` on
   `setup.py generate` without calling `pkg-config` or `sdl2-config`.
2. Patches `renpy/setup.py` to exclude desktop-only `_renpytfd` and C++ `assimp`,
   and emit `tmp/gen3/gal_renpy_manifest.json` right after Cython generation.
3. Adds a lightweight Python fallback module `renpy/gl2/assimp.py` so `gl2.assimp.*`
   references in `defaultstore.py`, `display/im.py`, `display/predict.py`, and
   `display/core.py` work seamlessly without bundling desktop Assimp.
4. Guards optional desktop modules in `renpy/__init__.py` and prevents fullscreen
   window churn inside `renpy/display/swdraw.py` under `GALNEXUS`.
"""

import re
import sys
from pathlib import Path

MARKER = "# GALNEXUS_RENPY_PATCHED"


def patch_pygame_sdl2(pg_dir: Path) -> None:
    setup_py = pg_dir / "setup.py"
    text = setup_py.read_text(encoding="utf-8", errors="replace")
    if MARKER in text:
        return

    anchor = '    setup(\n        "pygame_sdl2",'
    idx = text.find(anchor)
    if idx == -1:
        raise RuntimeError("Expected setup(\"pygame_sdl2\", ...) anchor not found in pygame_sdl2/setup.py")

    dump_snippet = (
        f"\n    {MARKER}\n"
        '    if len(sys.argv) >= 2 and sys.argv[1] == "generate":\n'
        "        import json\n"
        '        out_dir = os.path.join(os.path.dirname(__file__), setuplib.gen)\n'
        "        os.makedirs(out_dir, exist_ok=True)\n"
        "        manifest = []\n"
        "        for ext in setuplib.extensions:\n"
        "            manifest.append({\n"
        '                "name": ext.name,\n'
        '                "sources": list(ext.sources),\n'
        '                "define_macros": [[k, "" if v is None else str(v)] for (k, v) in ext.define_macros],\n'
        "            })\n"
        '        with open(os.path.join(out_dir, "gal_pygame_sdl2_manifest.json"), "w", encoding="utf-8") as mf:\n'
        "            json.dump(manifest, mf, indent=2)\n"
        "        sys.exit(0)\n\n"
    )
    text = text[:idx] + dump_snippet + text[idx:]
    setup_py.write_text(text, encoding="utf-8")


def patch_renpy_setup(renpy_dir: Path) -> None:
    setup_py = renpy_dir / "setup.py"
    text = setup_py.read_text(encoding="utf-8", errors="replace")
    if MARKER in text:
        return

    # Comment out desktop `_renpytfd` and `assimp` extensions for iOS static build.
    tfd_re = re.compile(r'cython\s*\(\s*"_renpytfd"[^\)]*\)')
    if not tfd_re.search(text):
        raise RuntimeError("Expected _renpytfd entry not found in renpy/setup.py")
    text = tfd_re.sub("# disabled for iOS: _renpytfd", text, count=1)

    text = text.replace('pkgconfig_packages = "assimp\\n" + pkgconfig_packages', "# assimp excluded for iOS")
    text = text.replace('library("assimp")', '# library("assimp") excluded for iOS')

    assimp_re = re.compile(r'cython\s*\(\s*"renpy\.gl2\.assimp"[^\)]*\)')
    if not assimp_re.search(text):
        raise RuntimeError("Expected renpy.gl2.assimp entry not found in renpy/setup.py")
    text = assimp_re.sub("# disabled for iOS: renpy.gl2.assimp", text, count=1)

    anchor = "    pkgconfig_packages = pkgconfig_packages.replace("
    idx = text.find(anchor)
    if idx == -1:
        raise RuntimeError("Expected pkgconfig_packages anchor not found in renpy/setup.py")

    dump_snippet = (
        f"    {MARKER}\n"
        '    if len(sys.argv) >= 2 and sys.argv[1] == "generate":\n'
        "        import json\n"
        "        os.makedirs(setuplib.gen, exist_ok=True)\n"
        "        manifest = []\n"
        "        for ext in setuplib.extensions:\n"
        "            manifest.append({\n"
        '                "name": ext.name,\n'
        '                "sources": list(ext.sources),\n'
        '                "language": getattr(ext, "language", "c") or "c",\n'
        '                "define_macros": [[k, "" if v is None else str(v)] for (k, v) in ext.define_macros],\n'
        "            })\n"
        '        with open(os.path.join(setuplib.gen, "gal_renpy_manifest.json"), "w", encoding="utf-8") as mf:\n'
        "            json.dump(manifest, mf, indent=2)\n"
        "        return\n\n"
    )
    text = text[:idx] + dump_snippet + text[idx:]
    setup_py.write_text(text, encoding="utf-8")


def install_assimp_fallback(renpy_dir: Path) -> None:
    """Provides pure-Python `renpy.gl2.assimp` fallback since desktop Assimp is excluded."""
    gl2_dir = renpy_dir / "renpy" / "gl2"
    pyx_path = gl2_dir / "assimp.pyx"
    if pyx_path.exists():
        pyx_path.unlink()

    py_path = gl2_dir / "assimp.py"
    py_path.write_text(
        f'{MARKER}\n'
        'from __future__ import division, absolute_import, with_statement, print_function, unicode_literals\n'
        'import threading\n'
        '\n'
        'loader = None\n'
        'loader_lock = threading.RLock()\n'
        '\n'
        '\n'
        'def preload():\n'
        '    return None\n'
        '\n'
        '\n'
        'def finish_predict():\n'
        '    return None\n'
        '\n'
        '\n'
        'def free_memory():\n'
        '    return None\n'
        '\n'
        '\n'
        'class GLTFModel(object):\n'
        '    def __init__(self, *args, **kwargs):\n'
        '        raise RuntimeError("GLTFModel (Assimp 3D) is disabled in GalNexus iOS runtime.")\n',
        encoding="utf-8",
    )


def patch_renpy_runtime_files(renpy_dir: Path) -> None:
    sw_path = renpy_dir / "renpy" / "display" / "swdraw.py"
    sw_text = sw_path.read_text(encoding="utf-8", errors="replace")
    if MARKER not in sw_text:
        old_line = 'screen_width = self.display_info.current_w # type: ignore\n        screen_height = self.display_info.current_h # type: ignore'
        if old_line in sw_text:
            new_line = (
                f"        {MARKER}\n"
                "        screen_width = max(width, getattr(self.display_info, 'current_w', 0) or width)\n"
                "        screen_height = max(height, getattr(self.display_info, 'current_h', 0) or height)"
            )
            sw_text = sw_text.replace(old_line, new_line, 1)
            sw_path.write_text(sw_text, encoding="utf-8")

    # Guard `_renpytfd` import if present in renpy/__init__.py
    init_path = renpy_dir / "renpy" / "__init__.py"
    init_text = init_path.read_text(encoding="utf-8", errors="replace")
    if MARKER not in init_text:
        init_text = init_text.replace(
            "    import _renpytfd",
            f"    {MARKER}\n    try:\n        import _renpytfd\n    except ImportError:\n        _renpytfd = None",
        )
        init_path.write_text(init_text, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 3:
        print("Usage: patch-renpy-ios.py <pygame_sdl2-src-dir> <renpy-src-dir>", file=sys.stderr)
        sys.exit(1)

    pg_dir = Path(sys.argv[1]).resolve()
    renpy_dir = Path(sys.argv[2]).resolve()
    if not (pg_dir / "setup.py").exists():
        raise RuntimeError(f"Invalid pygame_sdl2 directory: {pg_dir}")
    if not (renpy_dir / "setup.py").exists():
        raise RuntimeError(f"Invalid renpy directory: {renpy_dir}")

    patch_pygame_sdl2(pg_dir)
    patch_renpy_setup(renpy_dir)
    install_assimp_fallback(renpy_dir)
    patch_renpy_runtime_files(renpy_dir)
    print(f"[OK] Patched pygame_sdl2 ({pg_dir}) and Ren'Py 8 ({renpy_dir}) for iOS")


if __name__ == "__main__":
    main()
