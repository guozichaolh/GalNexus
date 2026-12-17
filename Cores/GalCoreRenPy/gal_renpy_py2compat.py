#!/usr/bin/env python3
"""GalNexus Ren'Py 6/7 -> Python 3 compatibility layer.

Inspects external Ren'Py game directories and non-destructively translates Python 2
constructs inside `python:` blocks and `$ ...` statements into Python 3 overlays,
leaving all `.rpa`, image, video, and audio assets symlinked/zero-copy in place.
"""

import builtins
import hashlib
import os
import re
import sys
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

_PRINT_STMT_RE = re.compile(r"^print(?:\s+(?!\()(?P<body>.+))?$")
_EXCEPT_COMMA_RE = re.compile(
    r"^except\s+(?P<exc>.+?)\s*,\s*(?P<var>[A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?P<comment>#.*)?$"
)
_RAISE_TWO_RE = re.compile(
    r"^raise\s+(?P<exc>[A-Za-z_][A-Za-z0-9_.]*)\s*,\s*(?P<val>[^,#]+?)\s*(?P<comment>#.*)?$"
)
_OCTAL_RE = re.compile(r"\b0([0-7]{2,})\b")
_LONG_LIT_RE = re.compile(r"\b(\d+)[lL]\b")
_ITERS_RE = re.compile(r"\.(iter|view)(items|values|keys)\(\)")


def _rewrite_has_key(code: str) -> str:
    """Rewrites `recv.has_key(arg)` outside string literals into `(arg in recv)`."""
    out: List[str] = []
    i = 0
    n = len(code)
    in_quote: Optional[str] = None
    escaped = False

    while i < n:
        ch = code[i]
        if in_quote is not None:
            out.append(ch)
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == in_quote:
                in_quote = None
            i += 1
            continue

        if ch in ("'", '"'):
            in_quote = ch
            out.append(ch)
            i += 1
            continue

        if code.startswith(".has_key(", i):
            recv_chars: List[str] = []
            while out and (out[-1].isalnum() or out[-1] in ("_", ".")):
                recv_chars.append(out.pop())
            recv = "".join(reversed(recv_chars))
            if recv and (recv[0].isalpha() or recv[0] == "_"):
                j = i + len(".has_key(")
                depth = 1
                arg_quote: Optional[str] = None
                arg_esc = False
                while j < n and depth > 0:
                    c = code[j]
                    if arg_quote is not None:
                        if arg_esc:
                            arg_esc = False
                        elif c == "\\":
                            arg_esc = True
                        elif c == arg_quote:
                            arg_quote = None
                    else:
                        if c in ("'", '"'):
                            arg_quote = c
                        elif c == "(":
                            depth += 1
                        elif c == ")":
                            depth -= 1
                            if depth == 0:
                                break
                    j += 1
                if depth == 0:
                    arg = code[i + len(".has_key(") : j].strip()
                    out.append(f"({arg} in {recv})")
                    i = j + 1
                    continue
            out.append(recv)
            out.append(".has_key(")
            i += len(".has_key(")
            continue

        out.append(ch)
        i += 1

    return "".join(out)

_PY2_HEADER_START_RE = re.compile(
    r"^\s*(?:init(?:\s+-?\d+)?\s+)?python(?:\s+early|\s+hide|\s+in\s+[A-Za-z_][A-Za-z0-9_]*)?\s*:\s*(?:#.*)?$"
)


def install_py2_runtime_shims() -> None:
    """Exposes legacy Python 2 helper names safely in builtins when needed."""
    legacy_shims = {
        "xrange": range,
        "unicode": str,
        "basestring": (str, bytes),
        "long": int,
        "unichr": chr,
        "cmp": lambda a, b: (a > b) - (a < b),
    }
    for key, val in legacy_shims.items():
        if not hasattr(builtins, key):
            setattr(builtins, key, val)


def _split_code_and_comment(line: str) -> Tuple[str, str]:
    """Splits a Python source line into code and trailing `#` comment outside quotes."""
    in_quote: Optional[str] = None
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_quote:
            escaped = True
            continue
        if ch in ("'", '"'):
            if in_quote is None:
                in_quote = ch
            elif in_quote == ch:
                in_quote = None
            continue
        if ch == "#" and in_quote is None:
            return line[:idx].rstrip(), " " + line[idx:]
    return line.rstrip(), ""


def _replace_outside_strings(code: str, pattern: re.Pattern, repl) -> str:
    """Applies a regex replacement only outside single/double-quoted string literals."""
    out: List[str] = []
    pos = 0
    in_quote: Optional[str] = None
    escaped = False
    chunk_start = 0

    while pos < len(code):
        ch = code[pos]
        if escaped:
            escaped = False
            pos += 1
            continue
        if ch == "\\" and in_quote is not None:
            escaped = True
            pos += 1
            continue
        if ch in ("'", '"'):
            if in_quote is None:
                out.append(pattern.sub(repl, code[chunk_start:pos]))
                chunk_start = pos
                in_quote = ch
            elif in_quote == ch:
                out.append(code[chunk_start : pos + 1])
                chunk_start = pos + 1
                in_quote = None
        pos += 1

    if chunk_start < len(code):
        tail = code[chunk_start:]
        out.append(tail if in_quote is not None else pattern.sub(repl, tail))
    return "".join(out)


def translate_python_line(stmt: str) -> str:
    """Translates a single Python 2 statement body (without indentation) to Python 3."""
    code, comment = _split_code_and_comment(stmt)
    stripped = code.strip()
    if not stripped:
        return stmt

    if stripped == "print":
        return "print()" + comment

    m_print = _PRINT_STMT_RE.match(stripped)
    if m_print and m_print.group("body") is not None:
        body = m_print.group("body").strip()
        if not body.startswith(">>"):
            trailing_comma = body.endswith(",")
            if trailing_comma:
                body = body[:-1].strip()
                converted = f"print({body}, end=' ')" if body else "print(end=' ')"
            else:
                converted = f"print({body})"
            code = converted
        else:
            # `print >>sys.stderr, x`
            parts = body[2:].split(",", 1)
            target = parts[0].strip()
            rest = parts[1].strip() if len(parts) > 1 else ""
            code = f"print({rest}, file={target})" if rest else f"print(file={target})"

    m_exc = _EXCEPT_COMMA_RE.match(code.strip())
    if m_exc:
        code = f"except {m_exc.group('exc').strip()} as {m_exc.group('var')}:"

    m_raise = _RAISE_TWO_RE.match(code.strip())
    if m_raise:
        code = f"raise {m_raise.group('exc')}({m_raise.group('val').strip()})"

    code = _replace_outside_strings(code, re.compile(r"<>"), "!=")
    code = _replace_outside_strings(
        code,
        _ITERS_RE,
        lambda m: "." + m.group(2) + "()",
    )
    code = _rewrite_has_key(code)
    code = _replace_outside_strings(code, re.compile(r"\bxrange\b"), "range")
    code = _replace_outside_strings(code, re.compile(r"\bunicode\b"), "str")
    code = _replace_outside_strings(code, re.compile(r"\bbasestring\b"), "(str, bytes)")
    code = _replace_outside_strings(code, _LONG_LIT_RE, r"\1")
    code = _replace_outside_strings(code, _OCTAL_RE, r"0o\1")

    return code + comment


def translate_rpy_script(source: str) -> Tuple[str, int]:
    """Translates Python 2 idioms in a `.rpy` script, leaving Ren'Py DSL untouched.

    Returns `(converted_source, num_changed_lines)`.
    """
    lines = source.splitlines(keepends=True)
    out: List[str] = []
    changed = 0
    in_py_block = False
    py_header_indent = 0

    for line in lines:
        raw = line.rstrip("\r\n")
        eol = line[len(raw) :]
        stripped = raw.lstrip(" \t")
        indent_len = len(raw) - len(stripped)

        if in_py_block:
            if stripped and not stripped.startswith("#") and indent_len <= py_header_indent:
                in_py_block = False
            else:
                if stripped and not stripped.startswith("#"):
                    updated = translate_python_line(stripped)
                    if updated != stripped:
                        changed += 1
                        out.append(raw[:indent_len] + updated + eol)
                        continue
                out.append(line)
                continue

        if _PY2_HEADER_START_RE.match(raw):
            in_py_block = True
            py_header_indent = indent_len
            out.append(line)
            continue

        if stripped.startswith("$ "):
            expr = stripped[2:]
            updated = translate_python_line(expr)
            if updated != expr:
                changed += 1
                out.append(raw[:indent_len] + "$ " + updated + eol)
                continue

        out.append(line)

    return "".join(out), changed


def looks_like_legacy_renpy(game_root: Path) -> bool:
    """Detects Ren'Py 6/7 markers via script_version or unbundled Ren'Py version metadata."""
    sv = game_root / "game" / "script_version.txt"
    if sv.exists():
        ver = sv.read_text(encoding="utf-8", errors="replace").strip()
        if ver.startswith(("6.", "7.")):
            return True

    ver_py = game_root / "renpy" / "__init__.py"
    if ver_py.exists():
        head = ver_py.read_text(encoding="utf-8", errors="replace")[:4096]
        if re.search(r"version_tuple\s*=\s*\(\s*[67]\s*,", head):
            return True

    return False


def _symlink_or_copy(src: Path, dst: Path) -> None:
    if dst.exists() or dst.is_symlink():
        return
    try:
        dst.symlink_to(src, target_is_directory=src.is_dir())
    except OSError:
        if src.is_file():
            dst.write_bytes(src.read_bytes())
        else:
            dst.mkdir(parents=True, exist_ok=True)
            for child in src.iterdir():
                _symlink_or_copy(child, dst / child.name)


def prepare_game_overlay(
    basedir: str,
    cache_dir: str,
    force_py2: bool = False,
    log_fn: Optional[Callable[[str], None]] = None,
) -> Tuple[str, Dict[str, int]]:
    """Checks `.rpy` scripts for Python 2 syntax and creates a non-destructive overlay when needed."""
    root = Path(basedir)
    game_dir = root / "game"
    stats = {"scanned": 0, "converted_files": 0, "converted_lines": 0, "legacy_detected": 0}

    if not game_dir.is_dir():
        return basedir, stats

    legacy = force_py2 or looks_like_legacy_renpy(root)
    pending_writes: Dict[Path, str] = {}

    for rpy in game_dir.rglob("*.rpy"):
        stats["scanned"] += 1
        try:
            orig = rpy.read_text(encoding="utf-8", errors="surrogateescape")
        except OSError:
            continue
        converted, count = translate_rpy_script(orig)
        if count > 0:
            legacy = True
            pending_writes[rpy.relative_to(root)] = converted
            stats["converted_files"] += 1
            stats["converted_lines"] += count

    if legacy:
        install_py2_runtime_shims()
        stats["legacy_detected"] = 1

    if not pending_writes:
        if legacy and log_fn:
            log_fn("[Py2Compat] Installed Python 2 runtime builtin shims (no .rpy edits needed).")
        return basedir, stats

    digest = hashlib.sha256(str(root.resolve()).encode("utf-8")).hexdigest()[:12]
    overlay_root = Path(cache_dir) / f"py2compat_{digest}"
    overlay_game = overlay_root / "game"
    overlay_game.mkdir(parents=True, exist_ok=True)

    for item in root.iterdir():
        if item.name == "game":
            continue
        _symlink_or_copy(item, overlay_root / item.name)

    for rel, content in pending_writes.items():
        dest = overlay_root / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(content, encoding="utf-8", errors="surrogateescape")

    # Symlink remaining unmodified files/dirs inside game/ cleanly
    for item in game_dir.rglob("*"):
        rel = item.relative_to(root)
        dest = overlay_root / rel
        if item.is_dir():
            dest.mkdir(parents=True, exist_ok=True)
        elif rel not in pending_writes:
            dest.parent.mkdir(parents=True, exist_ok=True)
            _symlink_or_copy(item, dest)

    if log_fn:
        log_fn(
            f"[Py2Compat] Translated {stats['converted_lines']} line(s) across "
            f"{stats['converted_files']} legacy script(s) into {overlay_root}."
        )
    return str(overlay_root), stats


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--selftest":
        sample = (
            'init python:\n'
            '    print "hello py2"\n'
            '    for i in xrange(4):\n'
            '        d = {"k": i}\n'
            '        for k, v in d.iteritems():\n'
            '            pass\n'
            '    try:\n'
            '        if 1 <> 2:\n'
            '            raise ValueError, "bad"\n'
            '    except ValueError, e:\n'
            '        x = 0755\n'
            '        ok = d.sub.has_key("a")\n'
            'label start:\n'
            '    $ print "inline"\n'
            '    "Dialogue: print <> xrange"\n'
        )
        out_src, n = translate_rpy_script(sample)
        assert n >= 7, f"Expected >= 7 converted lines, got {n}"
        assert '("a" in d.sub)' in out_src
        assert '"Dialogue: print <> xrange"' in out_src
        # Extract converted python block and verify valid Python 3 AST compilation
        py_block = "\n".join(line[4:] for line in out_src.splitlines()[1:12])
        compile(py_block, "<py2compat_selftest>", "exec")
        print(f"OK ({n} lines converted)")
