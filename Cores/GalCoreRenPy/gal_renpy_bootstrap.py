"""GalNexus single-shell Ren'Py 8 bootstrap, JIT/memory controller & lifecycle manager."""

import gc
import os
import sys
import zipfile
from pathlib import Path
from typing import Any, Dict, Optional

import _galnexus_renpy
import gal_renpy_py2compat


_active_config: Dict[str, Any] = {}


def _log(level: int, msg: str) -> None:
    _galnexus_renpy.log(level, msg)


def _find_runtime_zip(cache_dir: str) -> Optional[str]:
    env_zip = os.environ.get("GALNEXUS_RENPY_RUNTIME_ZIP", "").strip()
    if env_zip and os.path.isfile(env_zip):
        return env_zip
    for entry in sys.path:
        if entry.endswith(".zip") and os.path.isfile(entry):
            return entry
    candidate = os.path.join(cache_dir, "renpy_runtime.zip")
    if os.path.isfile(candidate):
        return candidate
    return None


def ensure_common_dir(cache_dir: str) -> str:
    """Extracts `renpy/common/` from `renpy_runtime.zip` lazily once for Ren'Py bootstrap."""
    base_root = Path(cache_dir) / "renpy_base_runtime"
    common_dir = base_root / "renpy" / "common"
    stamp = base_root / ".common_ready"
    if stamp.exists() and common_dir.is_dir():
        return str(base_root)

    runtime_zip = _find_runtime_zip(cache_dir)
    if not runtime_zip:
        base_root.mkdir(parents=True, exist_ok=True)
        return str(base_root)

    common_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(runtime_zip, "r") as zf:
        for info in zf.infolist():
            if not info.filename.startswith("renpy/common/") or info.is_dir():
                continue
            target = base_root / info.filename
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, open(target, "wb") as dst:
                dst.write(src.read())

    stamp.write_text("ok", encoding="utf-8")
    return str(base_root)


def _normalize_rapt_x_tree(src_root: Path, cache_dir: str) -> Path:
    """Maps Android RAPT `assets/x-game` layout to standard `<dir>/game/` if needed."""
    if (src_root / "game").is_dir():
        return src_root
    x_game = src_root / "x-game"
    if not x_game.is_dir():
        assets_x = src_root / "assets" / "x-game"
        if assets_x.is_dir():
            x_game = assets_x
        else:
            return src_root

    dest = Path(cache_dir) / f"renpy_rapt_{abs(hash(str(src_root))) & 0xffffffff:08x}"
    dest_game = dest / "game"
    dest_game.mkdir(parents=True, exist_ok=True)

    for root_dir, _, files in os.walk(x_game):
        rel = Path(root_dir).relative_to(x_game)
        clean_parts = [p[2:] if p.startswith("x-") else p for p in rel.parts]
        out_dir = dest_game.joinpath(*clean_parts) if clean_parts else dest_game
        out_dir.mkdir(parents=True, exist_ok=True)
        for fn in files:
            clean_fn = fn[2:] if fn.startswith("x-") else fn
            src_file = Path(root_dir) / fn
            dst_file = out_dir / clean_fn
            if not dst_file.exists():
                try:
                    dst_file.symlink_to(src_file)
                except OSError:
                    dst_file.write_bytes(src_file.read_bytes())

    return dest


def resolve_basedir(raw_game_path: str, cache_dir: str) -> str:
    p = Path(raw_game_path)
    if p.is_file():
        p = p.parent
    if p.name in ("game", "x-game") and p.parent.exists():
        p = p.parent
    macos_autorun = p / "Contents" / "Resources" / "autorun"
    if (macos_autorun / "game").is_dir():
        p = macos_autorun
    assets_game = p / "assets" / "game"
    if assets_game.is_dir():
        p = p / "assets"
    p = _normalize_rapt_x_tree(p, cache_dir)
    return str(p)


def _gal_say_filter(text: str) -> str:
    if text:
        _galnexus_renpy.publish_text("", str(text))
    return text


def _gal_periodic() -> None:
    renpy_mod = sys.modules.get("renpy")
    if renpy_mod is None:
        return
    sig = _galnexus_renpy.poll_signals()
    if not sig:
        return
    mem_pressure = sig.get("memory_pressure", 0)
    if mem_pressure >= 2:
        renpy_mod.free_memory()
        if hasattr(renpy_mod.display, "im") and hasattr(renpy_mod.display.im, "cache"):
            renpy_mod.display.im.cache.clear()
        gc.collect()
    elif mem_pressure == 1:
        renpy_mod.free_memory()

    save_req = sig.get("save_slot", -1)
    if save_req >= 0:
        try:
            renpy_mod.save(f"galnexus-{save_req}", extra_info="GalNexus QuickSave")
            _galnexus_renpy.notify_save(save_req)
        except Exception as exc:
            _log(2, f"Ren'Py save_state failed: {exc}")

    load_req = sig.get("load_slot", -1)
    if load_req >= 0:
        try:
            renpy_mod.load(f"galnexus-{load_req}")
        except Exception as exc:
            _log(2, f"Ren'Py load_state failed: {exc}")

    if sig.get("quit_requested", False):
        renpy_mod.exports.quit(relaunch=False, status=0, save=False)


def _install_font_and_memory_config(
    renpy_mod,
    save_dir: str,
    font_dir: str,
    tex_limit_mb: int,
    custom_font_path: str = "",
) -> None:
    import renpy.config  # type: ignore

    cfg = renpy_mod.config
    cfg.save_directory = save_dir
    if tex_limit_mb <= 512:
        # Enforce strict 4GB Jetsam cache budget for large Ren'Py CG sheets
        cfg.image_cache_size_mb = max(96, min(220, tex_limit_mb // 2))
        cfg.predict_statements = 8
    else:
        cfg.image_cache_size_mb = min(400, tex_limit_mb // 2)

    # Prefer user custom fonts, otherwise bind iOS CJK fallback fonts if bundled
    fonts = []
    if custom_font_path and os.path.isfile(custom_font_path):
        fonts.append(custom_font_path)
    if font_dir and os.path.isdir(font_dir):
        fonts.extend(
            sorted(
                str(fp)
                for fp in Path(font_dir).iterdir()
                if fp.suffix.lower() in (".ttf", ".otf", ".ttc")
            )
        )
    if fonts:
        cfg.font_replacement_map["DejaVuSans.ttf"] = (fonts[0], False, False)

    # Dialogue hook -> CoreABI text_hook_cb
    cfg.say_menu_text_filter = _gal_say_filter

    # Host signal handler inside Ren'Py's periodic callback loop
    if _gal_periodic not in cfg.periodic_callbacks:
        cfg.periodic_callbacks.append(_gal_periodic)


def query_cpython_jit_status() -> bool:
    """Safely probes experimental CPython 3.13+ JIT state without throwing on 3.12."""
    jit_mod = getattr(sys, "_jit", None)
    if jit_mod is None:
        return False
    is_enabled = getattr(jit_mod, "is_enabled", None)
    if callable(is_enabled):
        return bool(is_enabled())
    return False


def launch_game(config_dict: Dict[str, Any]) -> None:
    global _active_config
    _active_config = dict(config_dict)

    save_dir = config_dict.get("save_dir_path") or "/tmp"
    cache_dir = config_dict.get("cache_dir_path") or "/tmp"
    font_dir = config_dict.get("font_dir_path") or ""
    custom_font_path = config_dict.get("custom_font_path") or ""
    tex_limit_mb = int(config_dict.get("texture_cache_limit_mb", 384))
    force_py2 = bool(config_dict.get("force_py2", False))
    raw_game_path = config_dict.get("game_path") or ""

    os.environ["SDL_VIDEODRIVER"] = "galnexus"
    os.environ["SDL_AUDIODRIVER"] = "galnexus"
    os.environ["RENPY_RENDERER"] = "sw"
    os.environ["RENPY_SCALE_FACTOR"] = "1.0"
    os.environ["RENPY_DISABLE_FULLSCREEN"] = "1"
    os.environ["RENPY_MULTIPERSISTENT"] = "0"

    Path(save_dir).mkdir(parents=True, exist_ok=True)
    Path(cache_dir).mkdir(parents=True, exist_ok=True)

    renpy_base = ensure_common_dir(cache_dir)
    basedir = resolve_basedir(raw_game_path, cache_dir)
    basedir, compat_stats = gal_renpy_py2compat.prepare_game_overlay(
        basedir,
        cache_dir,
        force_py2=force_py2,
        log_fn=lambda m: _log(1, m),
    )
    _log(
        1,
        f"Launching Ren'Py basedir={basedir} (JIT={query_cpython_jit_status()}, "
        f"Py2Compat={compat_stats})",
    )

    import pygame_sdl2  # type: ignore
    if "pygame" not in sys.modules:
        pygame_sdl2.import_as_pygame()
    import renpy  # type: ignore
    import renpy.bootstrap  # type: ignore
    import renpy.config  # type: ignore

    # Force single-shell external game save isolation inside iOS sandbox
    def _gal_path_to_saves(gamedir: str, save_directory: Optional[str] = None) -> str:
        return save_dir

    def _gal_predefined_searchpath(commondir: Optional[str]) -> list:
        paths = [renpy.config.gamedir]
        if commondir and os.path.isdir(commondir):
            paths.append(commondir)
        return paths

    renpy.__main__ = sys.modules.get("renpy.__main__", sys.modules[__name__])
    renpy.__main__.path_to_gamedir = lambda base, _name: os.path.join(base, "game")  # type: ignore
    renpy.__main__.path_to_saves = _gal_path_to_saves  # type: ignore
    renpy.__main__.path_to_common = lambda base: os.path.join(renpy_base, "renpy", "common")  # type: ignore
    renpy.__main__.path_to_logdir = lambda base: cache_dir  # type: ignore
    renpy.__main__.predefined_searchpath = _gal_predefined_searchpath  # type: ignore

    _install_font_and_memory_config(renpy, save_dir, font_dir, tex_limit_mb, custom_font_path=custom_font_path)

    sys.argv = ["GalNexusRenPy", "--basedir", basedir]
    try:
        renpy.bootstrap.bootstrap(renpy_base)
    except SystemExit as exc:
        _log(1, f"Ren'Py exited cleanly with code {exc.code}")
    finally:
        cleanup_game()


def run_selftest(config_dict: Dict[str, Any]) -> Dict[str, Any]:
    """Deterministic unit-test entry exercising embedded CPython, pygame_sdl2, renpy, Py2 compat & memory relief."""
    cache_dir = config_dict.get("cache_dir_path") or "/tmp"
    raw_game_path = config_dict.get("game_path") or ""
    basedir = resolve_basedir(raw_game_path, cache_dir) if raw_game_path else cache_dir

    overlay, stats = gal_renpy_py2compat.prepare_game_overlay(
        basedir, cache_dir, force_py2=bool(config_dict.get("force_py2", False))
    )

    import pygame_sdl2  # type: ignore
    if "pygame" not in sys.modules:
        pygame_sdl2.import_as_pygame()
    import renpy  # type: ignore
    import renpy.bootstrap  # type: ignore
    if not hasattr(renpy, "object"):
        renpy.import_all()
    import renpy.display.swdraw  # type: ignore

    # Test high-res CG allocation & explicit memory release
    pygame_sdl2.init()
    surf = pygame_sdl2.Surface((1920, 1080), pygame_sdl2.SRCALPHA, 32)
    surf.fill((18, 22, 34, 255))
    del surf
    pygame_sdl2.quit()

    _galnexus_renpy.publish_text("Sakura", "Ren'Py 8 CPython VM Ready")
    jit_enabled = query_cpython_jit_status()
    cleanup_game()

    return {
        "python_version": sys.version.split()[0],
        "renpy_version": getattr(renpy, "version", "8.x"),
        "jit_active": jit_enabled,
        "overlay": overlay,
        "compat_stats": stats,
    }


def cleanup_game() -> None:
    """Releases Ren'Py caches and Python objects after teardown so memory returns to baseline."""
    _active_config.clear()
    renpy_mod = sys.modules.get("renpy")
    if renpy_mod is not None:
        try:
            if hasattr(renpy_mod, "free_memory"):
                renpy_mod.free_memory()
            if hasattr(renpy_mod, "display") and hasattr(renpy_mod.display, "im"):
                im_cache = getattr(renpy_mod.display.im, "cache", None)
                if im_cache is not None and hasattr(im_cache, "clear"):
                    im_cache.clear()
        except Exception:
            pass
    for _ in range(3):
        gc.collect()
