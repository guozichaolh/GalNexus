#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT_DIR}/deps/deps-manifest.json"
WORK_DIR="${ROOT_DIR}/.deps-work"
PREBUILT_DIR="${ROOT_DIR}/prebuilt"
XCF_DIR="${PREBUILT_DIR}/xcframeworks"
TP_CACHE_DIR="${GAL_THIRDPARTY_CACHE_DIR:-}"
TP_P4_CACHE_DIR="${GAL_THIRDPARTY_P4_CACHE_DIR:-}"

rm -rf "${PREBUILT_DIR}"
mkdir -p "${WORK_DIR}/src" "${XCF_DIR}" "${PREBUILT_DIR}/resources"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
HOST_ARCH="$(uname -m)"

clone_dep() {
  local name="$1"
  local url="$2"
  local ref="$3"
  local dest="${WORK_DIR}/src/${name}"
  if [[ -d "${dest}/.git" ]]; then
    echo "==> Using existing source for ${name}"
    return
  fi
  echo "==> Fetching ${name} (${url} @ ${ref})"
  git init -q "${dest}"
  git -C "${dest}" remote add origin "${url}"
  if ! git -C "${dest}" fetch --depth 1 origin "${ref}" 2>/dev/null; then
    rm -rf "${dest}"
    git clone -q "${url}" "${dest}"
    git -C "${dest}" checkout -q "${ref}"
  else
    git -C "${dest}" checkout -q FETCH_HEAD
  fi
}

read_manifest_sources() {
  python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
shared_targets = {
    "zlib", "zstd", "xz", "libarchive", "uchardet",
    "libpng", "libjpeg-turbo", "libwebp", "FreeType",
    "libogg", "libvorbis", "opus",
    "SDL2", "SDL2_image", "SDL2_ttf", "SDL2_mixer",
    "LuaJIT", "WAMR", "FFmpeg",
    "openssl", "harfbuzz"
}
for item in data["shared_dependencies"]:
    if item["name"] in shared_targets and item.get("ref_type") != "tarball":
        print(item["name"])
        print(item["repo"])
        print(item["ref"])

engine_targets = {"onscripter_yuri", "vnds", "krkrsdl2", "renpy"}
for eng in data["engines"]:
    if eng["id"] in engine_targets:
        print(eng["id"])
        print(eng["upstream_reference"])
        print(eng["ref"])
        for comp in eng.get("companion_repos", []):
            if comp.get("name") in {"pygame_sdl2", "cpython"}:
                print(comp["name"])
                print(comp["repo"])
                print(comp["ref"])
PY
}

fetch_tarball_dep() {
  local name="$1"
  local marker="$2"
  local dest="${WORK_DIR}/src/${name}"
  if [[ -f "${dest}/${marker}" ]]; then
    echo "==> Using existing tarball source for ${name}"
    return
  fi
  local url
  url="$(python3 - "$MANIFEST" "$name" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for item in data["shared_dependencies"]:
    if item["name"] == sys.argv[2]:
        print(item["repo"])
        sys.exit(0)
raise SystemExit(f"Tarball dependency not found: {sys.argv[2]}")
PY
)"
  echo "==> Fetching tarball ${name} (${url})"
  rm -rf "${dest}"
  mkdir -p "${dest}"
  local tmp_tar="${WORK_DIR}/${name}.tar.xz"
  curl -fsSL -L "${url}" -o "${tmp_tar}"
  tar -xJf "${tmp_tar}" --strip-components=1 -C "${dest}"
  rm -f "${tmp_tar}"
}

init_krkr_submodules() {
  local krkr_dir="${WORK_DIR}/src/krkrsdl2"
  local subs=("external/krkrz" "external/simde" "external/FAudio")
  for sub in "${subs[@]}"; do
    if [[ ! -f "${krkr_dir}/${sub}/.git" && ! -d "${krkr_dir}/${sub}/.git" ]]; then
      echo "==> Initializing krkrsdl2 submodule ${sub}"
      git -C "${krkr_dir}" submodule update --init --depth 1 "${sub}" 2>/dev/null || \
        git -C "${krkr_dir}" submodule update --init "${sub}"
    fi
  done

  local krkrz_dir="${krkr_dir}/external/krkrz"
  local zsubs=(
    "external/freetype"
    "external/libjpeg-turbo"
    "external/lpng"
    "external/onig"
    "external/jxrlib"
    "external/libogg"
    "external/opus"
    "external/opusfile"
  )
  for zsub in "${zsubs[@]}"; do
    if [[ ! -f "${krkrz_dir}/${zsub}/.git" && ! -d "${krkrz_dir}/${zsub}/.git" ]]; then
      echo "==> Initializing krkrz submodule ${zsub}"
      git -C "${krkrz_dir}" submodule update --init --depth 1 "${zsub}" 2>/dev/null || \
        git -C "${krkrz_dir}" submodule update --init "${zsub}"
    fi
  done
}

while IFS= read -r dep && IFS= read -r repo && IFS= read -r ref; do
  clone_dep "$dep" "$repo" "$ref"
done < <(read_manifest_sources)

init_krkr_submodules
fetch_tarball_dep "fribidi" "configure"

echo "==> Applying GalNexus iOS compatibility patches to upstream sources"
python3 "${ROOT_DIR}/Scripts/patch-sdl2-galnexus.py" "${WORK_DIR}/src/SDL2" "${ROOT_DIR}"
python3 "${ROOT_DIR}/Scripts/patch-luajit-ios.py" "${WORK_DIR}/src/LuaJIT"
python3 "${ROOT_DIR}/Scripts/patch-ons-ios.py" "${WORK_DIR}/src/onscripter_yuri"
python3 "${ROOT_DIR}/Scripts/patch-vndc-ios.py" "${WORK_DIR}/src/vnds"
python3 "${ROOT_DIR}/Scripts/patch-krkr-ios.py" "${WORK_DIR}/src/krkrsdl2"
python3 "${ROOT_DIR}/Scripts/patch-cpython-ios.py" "${WORK_DIR}/src/cpython"
python3 "${ROOT_DIR}/Scripts/patch-renpy-ios.py" "${WORK_DIR}/src/pygame_sdl2" "${WORK_DIR}/src/renpy"

find_build_python312() {
  for cand in "$(command -v python3.12 2>/dev/null || true)" "$(command -v python3 2>/dev/null || true)"; do
    if [[ -n "${cand}" && -x "${cand}" ]]; then
      echo "${cand}"
      return
    fi
  done
  if command -v brew >/dev/null 2>&1; then
    local bp
    bp="$(brew --prefix python@3.12 2>/dev/null || true)"
    if [[ -n "${bp}" && -x "${bp}/bin/python3.12" ]]; then
      echo "${bp}/bin/python3.12"
      return
    fi
  fi
  echo "ERROR: No host python3 binary found" >&2
  exit 1
}

BUILD_PYTHON="$(find_build_python312)"
echo "==> Host build Python: ${BUILD_PYTHON} ($("${BUILD_PYTHON}" --version))"

CYTHON_VENV="${WORK_DIR}/venv-cython"
if [[ ! -x "${CYTHON_VENV}/bin/cython" ]]; then
  echo "==> Setting up host Cython 3.0.12 venv for Ren'Py & pygame_sdl2 generation"
  rm -rf "${CYTHON_VENV}"
  "${BUILD_PYTHON}" -m venv "${CYTHON_VENV}"
  "${CYTHON_VENV}/bin/pip" install --quiet --upgrade pip
  "${CYTHON_VENV}/bin/pip" install --quiet "cython==3.0.12" "setuptools<75"
fi

RENPY_PYDEPS_DIR="${WORK_DIR}/renpy-pydeps"
if [[ ! -f "${RENPY_PYDEPS_DIR}/.ready" ]]; then
  echo "==> Installing pure-Python runtime dependencies for renpy_runtime.zip"
  rm -rf "${RENPY_PYDEPS_DIR}"
  mkdir -p "${RENPY_PYDEPS_DIR}"
  "${CYTHON_VENV}/bin/pip" install --quiet --no-compile --target "${RENPY_PYDEPS_DIR}" \
    "six==1.17.0" \
    "ecdsa==0.19.1" \
    "future==1.0.0" \
    "requests==2.32.3" \
    "urllib3==2.2.3" \
    "certifi>=2024.8.30" \
    "charset-normalizer==3.4.0" \
    "idna==3.10" \
    "rsa==4.9" \
    "pyasn1==0.6.1" \
    "PySocks==1.7.1" \
    "pefile==2024.8.26" \
    "websockets==14.1" \
    "truststore==0.10.0"
  touch "${RENPY_PYDEPS_DIR}/.ready"
fi

echo "==> Generating pygame_sdl2 Cython sources & staging headers"
(
  cd "${WORK_DIR}/src/pygame_sdl2"
  PYGAME_SDL2_IOS=1 \
  PYGAME_SDL2_STATIC=1 \
  PATH="${CYTHON_VENV}/bin:${PATH}" \
  "${CYTHON_VENV}/bin/python" setup.py generate
)
rm -rf "${WORK_DIR}/renpy-inc"
mkdir -p "${WORK_DIR}/renpy-inc/pygame_sdl2"
cp -f "${WORK_DIR}/src/pygame_sdl2/src/pygame_sdl2/pygame_sdl2.h" "${WORK_DIR}/renpy-inc/pygame_sdl2/"
cp -f "${WORK_DIR}/src/pygame_sdl2/gen3-static/"*_api.h "${WORK_DIR}/renpy-inc/pygame_sdl2/"

echo "==> Generating Ren'Py 8 styles & Cython C sources"
(
  cd "${WORK_DIR}/src/renpy"
  RENPY_STATIC=1 \
  RENPY_CYTHON="${CYTHON_VENV}/bin/cython" \
  PATH="${CYTHON_VENV}/bin:${PATH}" \
  "${CYTHON_VENV}/bin/python" setup.py generate
  "${CYTHON_VENV}/bin/python" -m renpy.versions || true
)
if [[ ! -f "${WORK_DIR}/src/renpy/renpy/vc_version.py" ]]; then
  cat > "${WORK_DIR}/src/renpy/renpy/vc_version.py" <<'PY'
branch = 'main'
nightly = False
official = False
version = '8.4.0.25050000'
version_name = 'GalNexus-RenPy'
PY
fi

merge_static_archives() {
  local out_archive="$1"
  local tmp_merge_dir="$2"
  shift 2
  local inputs=("$@")

  if ! /usr/bin/libtool -static -o "${out_archive}" "${inputs[@]}"; then
    echo "WARNING: libtool -static failed; falling back to BSD ar unpack/repack"
    rm -rf "${tmp_merge_dir}"
    mkdir -p "${tmp_merge_dir}"
    python3 - "${tmp_merge_dir}" "${inputs[@]}" <<'PY'
import os, sys

out_dir = sys.argv[1]
idx = 0
for lib_path in sys.argv[2:]:
    with open(lib_path, "rb") as f:
        magic = f.read(8)
        if magic != b"!<arch>\n":
            raise RuntimeError(f"Unexpected archive header in {lib_path}: {magic!r}")
        while True:
            hdr = f.read(60)
            if not hdr:
                break
            if len(hdr) < 60:
                raise RuntimeError(f"Truncated ar header in {lib_path}")
            raw_name = hdr[0:16].decode("ascii", errors="replace").rstrip(" ")
            size = int(hdr[48:58].decode("ascii").strip())
            payload = f.read(size)
            if size % 2 == 1:
                f.read(1)
            name = raw_name.rstrip("/")
            if name.startswith("#1/"):
                ext_len = int(name[3:])
                name = payload[:ext_len].rstrip(b"\x00").decode("utf-8", errors="replace")
                payload = payload[ext_len:]
            if name in ("__.SYMDEF", "__.SYMDEF SORTED", "__.SYMDEF_64", "__.SYMDEF_64 SORTED", "/", "//"):
                continue
            safe_base = os.path.basename(name).replace("/", "_")
            if not safe_base.endswith(".o"):
                continue
            idx += 1
            out_path = os.path.join(out_dir, f"{idx:05d}_{safe_base}")
            with open(out_path, "wb") as out:
                out.write(payload)
print(f"Extracted {idx} object files for archive merge")
PY
    rm -f "${out_archive}"
    find "${tmp_merge_dir}" -name '*.o' -print0 | xargs -0 xcrun ar -rcs "${out_archive}"
    xcrun ranlib "${out_archive}"
  fi
}

localize_core_archive() {
  local sdk="$1"
  local lib_path="$2"
  local work_dir="$3"
  shift 3
  local export_syms=("$@")

  rm -rf "${work_dir}"
  mkdir -p "${work_dir}"
  local master_o="${work_dir}/master.o"
  local syms_file="${work_dir}/exports.txt"
  printf '%s\n' "${export_syms[@]}" > "${syms_file}"

  local plat_name="ios"
  if [[ "${sdk}" == "iphonesimulator" ]]; then
    plat_name="ios-simulator"
  fi
  local sdk_ver
  sdk_ver="$(xcrun --sdk "${sdk}" --show-sdk-version)"

  # Single-object prelink resolves all intra-core C++ cross-TU calls and drops
  # -fvisibility=hidden symbols (-fno-common prevents unallocated Mach-O common symbols).
  xcrun ld -r -arch arm64 \
    -platform_version "${plat_name}" 16.0 "${sdk_ver}" \
    -force_load "${lib_path}" \
    -o "${master_o}"

  # Explicitly demote any remaining non-allowlisted defined globals to static local.
  xcrun nmedit -s "${syms_file}" "${master_o}"

  rm -f "${lib_path}"
  xcrun ar -rcs "${lib_path}" "${master_o}"
  xcrun ranlib "${lib_path}"
}

check_exported_symbols() {
  local lib_path="$1"
  local tmp_out="$2"
  local mode="$3"
  shift 3
  local allowed_prefixes=("$@")

  xcrun nm -m -gU "${lib_path}" > "${tmp_out}"
  python3 - "${tmp_out}" "${lib_path}" "${mode}" "${allowed_prefixes[@]}" <<'PY'
import re
import sys

nm_file = sys.argv[1]
lib_path = sys.argv[2]
mode = sys.argv[3]
allowed = tuple(sys.argv[4:])
weak_runtime_prefixes = (
    "__ZNSt",
    "__ZNKSt",
    "__ZSt",
    "__ZTVSt",
    "__ZTISt",
    "__ZTSSt",
    "__ZTVNSt",
    "__ZTINSt",
    "__ZTSNSt",
    "__ZTVN10__cxxabiv1",
    "___clang_call_terminate",
)
bad = []
strong_found = []
weak_runtime_count = 0

with open(nm_file, "r", encoding="utf-8", errors="replace") as f:
    for raw_line in f:
        line = raw_line.strip()
        if not line or line.endswith(":"):
            continue
        rparen = line.find(")")
        if rparen == -1:
            continue
        rest = re.sub(r"\s*\[[^\]]+\]", "", line[rparen + 1:]).strip()
        parts = rest.split()
        if len(parts) < 2:
            continue
        sym = parts[-1]
        qual = " ".join(parts[:-1])
        is_private = "private external" in qual
        is_weak = "weak" in qual

        if is_weak and not is_private and sym.startswith(weak_runtime_prefixes):
            weak_runtime_count += 1
            continue

        if is_private and not sym.startswith(allowed):
            bad.append(line)
            continue

        if not sym.startswith(allowed):
            bad.append(line)
            continue

        if not is_weak and not is_private:
            strong_found.append(sym)

if bad:
    print(f"ERROR: Unexpected exported symbols in {lib_path}:", file=sys.stderr)
    for item in bad[:40]:
        print(" ", item, file=sys.stderr)
    sys.exit(1)

if mode == "require_any" and not strong_found:
    print(f"ERROR: No strong exported symbols matching {allowed} found in {lib_path}", file=sys.stderr)
    sys.exit(1)

print(
    f"Symbol visibility check PASSED for {lib_path} "
    f"(strong_exported={len(strong_found)}, weak_runtime={weak_runtime_count})."
)
PY
}

build_thirdparty_for_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="$3"
  local bdir="$4"

  if [[ -n "${TP_CACHE_DIR}" && -f "${TP_CACHE_DIR}/${slice_name}/lib/libGalSharedDeps.a" && -d "${TP_CACHE_DIR}/${slice_name}/include/SDL2" ]]; then
    echo "========================================"
    echo "Restoring cached third-party sysroot for ${slice_name}"
    echo "========================================"
    mkdir -p "${sysroot}"
    cp -R "${TP_CACHE_DIR}/${slice_name}/." "${sysroot}/"
    return
  fi

  local sdk_path cc_bin cxx_bin min_flag
  sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  cc_bin="$(xcrun --sdk "${sdk}" --find clang)"
  cxx_bin="$(xcrun --sdk "${sdk}" --find clang++)"
  if [[ "${sdk}" == "iphonesimulator" ]]; then
    min_flag="-mios-simulator-version-min=16.0"
  else
    min_flag="-miphoneos-version-min=16.0"
  fi

  local common_cmake=(
    -G Ninja
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_SYSTEM_PROCESSOR=arm64
    -DCMAKE_OSX_SYSROOT="${sdk}"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_INSTALL_PREFIX="${sysroot}"
    -DCMAKE_PREFIX_PATH="${sysroot}"
    -DCMAKE_FIND_ROOT_PATH="${sysroot}"
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
  )

  echo "========================================"
  echo "Building Third-Party Deps for ${sdk} (${slice_name})"
  echo "========================================"

  # ---- Stage 1: Compression & Encoding ----
  cmake -S "${WORK_DIR}/src/zlib" -B "${bdir}/zlib" \
    "${common_cmake[@]}" \
    -DZLIB_BUILD_TESTING=OFF \
    -DZLIB_BUILD_SHARED=OFF \
    -DZLIB_BUILD_STATIC=ON \
    -DZLIB_INSTALL=ON
  cmake --build "${bdir}/zlib" -j "${NCPU}"
  cmake --install "${bdir}/zlib"

  cmake -S "${WORK_DIR}/src/zstd/build/cmake" -B "${bdir}/zstd" \
    "${common_cmake[@]}" \
    -DZSTD_BUILD_PROGRAMS=OFF \
    -DZSTD_BUILD_SHARED=OFF \
    -DZSTD_BUILD_STATIC=ON \
    -DZSTD_BUILD_TESTS=OFF \
    -DZSTD_LEGACY_SUPPORT=ON
  cmake --build "${bdir}/zstd" -j "${NCPU}"
  cmake --install "${bdir}/zstd"

  cmake -S "${WORK_DIR}/src/xz" -B "${bdir}/xz" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DXZ_TOOL_XZ=OFF \
    -DXZ_TOOL_XZDEC=OFF \
    -DXZ_TOOL_LZMADEC=OFF \
    -DXZ_TOOL_LZMAINFO=OFF \
    -DXZ_TOOL_SCRIPTS=OFF \
    -DXZ_DOC=OFF \
    -DXZ_NLS=OFF \
    -DBUILD_TESTING=OFF
  cmake --build "${bdir}/xz" -j "${NCPU}"
  cmake --install "${bdir}/xz"

  cmake -S "${WORK_DIR}/src/libarchive" -B "${bdir}/libarchive" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DENABLE_ZLIB=ON \
    -DENABLE_ZSTD=ON \
    -DENABLE_LZMA=ON \
    -DENABLE_BZip2=OFF \
    -DENABLE_OPENSSL=OFF \
    -DENABLE_MBEDTLS=OFF \
    -DENABLE_NETTLE=OFF \
    -DENABLE_CNG=OFF \
    -DENABLE_ICONV=OFF \
    -DENABLE_ACL=OFF \
    -DENABLE_XATTR=OFF \
    -DENABLE_TEST=OFF \
    -DENABLE_TAR=OFF \
    -DENABLE_CPIO=OFF \
    -DENABLE_CAT=OFF \
    -DENABLE_UNZIP=OFF \
    -DENABLE_LIBXML2=OFF \
    -DENABLE_EXPAT=OFF \
    -DENABLE_LZ4=OFF \
    -DENABLE_LZO=OFF \
    -DENABLE_LIBB2=OFF \
    -DENABLE_PCREPOSIX=OFF \
    -DENABLE_PCRE2POSIX=OFF \
    -DENABLE_WERROR=OFF \
    -DHAVE_FORK=0 \
    -DHAVE_VFORK=0 \
    -DHAVE_POSIX_SPAWNP=0 \
    -DHAVE_POSIX_SPAWN=0 \
    -DHAVE_SPAWN_H=0 \
    -DHAVE_PIPE=0 \
    -DHAVE_FUTIMESAT=0 \
    -DHAVE_CHROOT=0 \
    -DHAVE_WAITPID=0 \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${sysroot}/lib/libz.a" \
    -DLIBLZMA_INCLUDE_DIR="${sysroot}/include" \
    -DLIBLZMA_LIBRARY="${sysroot}/lib/liblzma.a" \
    -DZSTD_INCLUDE_DIR="${sysroot}/include" \
    -DZSTD_LIBRARY="${sysroot}/lib/libzstd.a"
  cmake --build "${bdir}/libarchive" --target archive_static -j "${NCPU}"
  cmake --install "${bdir}/libarchive"

  cmake -S "${WORK_DIR}/src/uchardet" -B "${bdir}/uchardet" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC=OFF \
    -DBUILD_BINARY=OFF \
    -DBUILD_TESTING=OFF
  cmake --build "${bdir}/uchardet" --target libuchardet -j "${NCPU}"
  local uchardet_lib
  uchardet_lib="$(find "${bdir}/uchardet" -name 'libuchardet.a' -print -quit)"
  cp "${uchardet_lib}" "${sysroot}/lib/libuchardet.a"
  mkdir -p "${sysroot}/include/uchardet"
  cp "${WORK_DIR}/src/uchardet/src/uchardet.h" "${sysroot}/include/uchardet.h"
  cp "${WORK_DIR}/src/uchardet/src/uchardet.h" "${sysroot}/include/uchardet/uchardet.h"

  # ---- Stage 2: Images, Fonts, Audio Codecs ----
  cmake -S "${WORK_DIR}/src/libpng" -B "${bdir}/libpng" \
    "${common_cmake[@]}" \
    -DPNG_SHARED=OFF \
    -DPNG_STATIC=ON \
    -DPNG_FRAMEWORK=OFF \
    -DPNG_TESTS=OFF \
    -DPNG_TOOLS=OFF \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${sysroot}/lib/libz.a"
  cmake --build "${bdir}/libpng" -j "${NCPU}"
  cmake --install "${bdir}/libpng"
  if [[ ! -f "${sysroot}/lib/libpng.a" && -f "${sysroot}/lib/libpng16.a" ]]; then
    cp "${sysroot}/lib/libpng16.a" "${sysroot}/lib/libpng.a"
  fi

  cmake -S "${WORK_DIR}/src/libjpeg-turbo" -B "${bdir}/libjpeg-turbo" \
    "${common_cmake[@]}" \
    -DENABLE_SHARED=OFF \
    -DENABLE_STATIC=ON \
    -DWITH_TURBOJPEG=OFF
  cmake --build "${bdir}/libjpeg-turbo" -j "${NCPU}"
  cmake --install "${bdir}/libjpeg-turbo"

  cmake -S "${WORK_DIR}/src/libwebp" -B "${bdir}/libwebp" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DWEBP_BUILD_ANIM_UTILS=OFF \
    -DWEBP_BUILD_CWEBP=OFF \
    -DWEBP_BUILD_DWEBP=OFF \
    -DWEBP_BUILD_GIF2WEBP=OFF \
    -DWEBP_BUILD_IMG2WEBP=OFF \
    -DWEBP_BUILD_VWEBP=OFF \
    -DWEBP_BUILD_WEBPINFO=OFF \
    -DWEBP_BUILD_WEBPMUX=OFF \
    -DWEBP_BUILD_EXTRAS=OFF \
    -DWEBP_BUILD_LIBWEBPMUX=ON
  cmake --build "${bdir}/libwebp" -j "${NCPU}"
  cmake --install "${bdir}/libwebp"

  cmake -S "${WORK_DIR}/src/FreeType" -B "${bdir}/FreeType" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DFT_DISABLE_HARFBUZZ=ON \
    -DFT_DISABLE_BZIP2=ON \
    -DFT_DISABLE_BROTLI=ON \
    -DFT_REQUIRE_ZLIB=ON \
    -DFT_REQUIRE_PNG=ON \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${sysroot}/lib/libz.a" \
    -DPNG_PNG_INCLUDE_DIR="${sysroot}/include" \
    -DPNG_LIBRARY="${sysroot}/lib/libpng16.a"
  cmake --build "${bdir}/FreeType" -j "${NCPU}"
  cmake --install "${bdir}/FreeType"

  cmake -S "${WORK_DIR}/src/libogg" -B "${bdir}/libogg" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTING=OFF \
    -DINSTALL_DOCS=OFF
  cmake --build "${bdir}/libogg" -j "${NCPU}"
  cmake --install "${bdir}/libogg"

  cmake -S "${WORK_DIR}/src/libvorbis" -B "${bdir}/libvorbis" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DOGG_INCLUDE_DIR="${sysroot}/include" \
    -DOGG_LIBRARY="${sysroot}/lib/libogg.a"
  cmake --build "${bdir}/libvorbis" -j "${NCPU}"
  cmake --install "${bdir}/libvorbis"

  cmake -S "${WORK_DIR}/src/opus" -B "${bdir}/opus" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DOPUS_BUILD_PROGRAMS=OFF \
    -DOPUS_BUILD_TESTING=OFF
  cmake --build "${bdir}/opus" -j "${NCPU}"
  cmake --install "${bdir}/opus"

  # ---- Stage 3: SDL2 + Satellites ----
  cmake -S "${WORK_DIR}/src/SDL2" -B "${bdir}/SDL2" \
    "${common_cmake[@]}" \
    -DSDL_SHARED=OFF \
    -DSDL_STATIC=ON \
    -DSDL_TEST=OFF \
    -DSDL_TESTS=OFF \
    -DSDL_HIDAPI=OFF \
    -DGALNEXUS_COREABI_INCLUDE="${ROOT_DIR}/CoreABI/include"
  cmake --build "${bdir}/SDL2" -j "${NCPU}"
  cmake --install "${bdir}/SDL2"

  cmake -S "${WORK_DIR}/src/SDL2_image" -B "${bdir}/SDL2_image" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DSDL2IMAGE_DEPS_SHARED=OFF \
    -DSDL2IMAGE_VENDORED=OFF \
    -DSDL2IMAGE_BACKEND_IMAGEIO=OFF \
    -DSDL2IMAGE_BACKEND_STB=OFF \
    -DSDL2IMAGE_PNG=ON \
    -DSDL2IMAGE_JPG=ON \
    -DSDL2IMAGE_WEBP=ON \
    -DSDL2IMAGE_AVIF=OFF \
    -DSDL2IMAGE_TIF=OFF \
    -DSDL2IMAGE_JXL=OFF \
    -DSDL2IMAGE_SVG=OFF \
    -DSDL2IMAGE_SAMPLES=OFF \
    -DSDL2IMAGE_TESTS=OFF \
    -DSDL2IMAGE_INSTALL=ON \
    -DSDL2_DIR="${sysroot}/lib/cmake/SDL2" \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${sysroot}/lib/libz.a" \
    -DPNG_PNG_INCLUDE_DIR="${sysroot}/include" \
    -DPNG_LIBRARY="${sysroot}/lib/libpng16.a" \
    -DJPEG_INCLUDE_DIR="${sysroot}/include" \
    -DJPEG_LIBRARY="${sysroot}/lib/libjpeg.a" \
    -Dwebp_INCLUDE_PATH="${sysroot}/include" \
    -Dwebp_LIBRARY="${sysroot}/lib/libwebp.a" \
    -Dwebpdemux_INCLUDE_PATH="${sysroot}/include" \
    -Dwebpdemux_LIBRARY="${sysroot}/lib/libwebpdemux.a"
  cmake --build "${bdir}/SDL2_image" -j "${NCPU}"
  cmake --install "${bdir}/SDL2_image"

  cmake -S "${WORK_DIR}/src/SDL2_ttf" -B "${bdir}/SDL2_ttf" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DSDL2TTF_VENDORED=OFF \
    -DSDL2TTF_HARFBUZZ=OFF \
    -DSDL2TTF_SAMPLES=OFF \
    -DSDL2TTF_INSTALL=ON \
    -DSDL2_DIR="${sysroot}/lib/cmake/SDL2" \
    -DFREETYPE_LIBRARY="${sysroot}/lib/libfreetype.a" \
    -DFREETYPE_INCLUDE_DIRS="${sysroot}/include/freetype2"
  cmake --build "${bdir}/SDL2_ttf" -j "${NCPU}"
  cmake --install "${bdir}/SDL2_ttf"

  cmake -S "${WORK_DIR}/src/SDL2_mixer" -B "${bdir}/SDL2_mixer" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DSDL2MIXER_DEPS_SHARED=OFF \
    -DSDL2MIXER_VENDORED=OFF \
    -DSDL2MIXER_SAMPLES=OFF \
    -DSDL2MIXER_INSTALL=ON \
    -DSDL2MIXER_CMD=OFF \
    -DSDL2MIXER_MOD=OFF \
    -DSDL2MIXER_MIDI=OFF \
    -DSDL2MIXER_WAVPACK=OFF \
    -DSDL2MIXER_OPUS=OFF \
    -DSDL2MIXER_FLAC=ON \
    -DSDL2MIXER_FLAC_LIBFLAC=OFF \
    -DSDL2MIXER_FLAC_DRFLAC=ON \
    -DSDL2MIXER_MP3=ON \
    -DSDL2MIXER_MP3_MPG123=OFF \
    -DSDL2MIXER_MP3_MINIMP3=ON \
    -DSDL2MIXER_VORBIS=VORBISFILE \
    -DSDL2_DIR="${sysroot}/lib/cmake/SDL2" \
    -DVorbis_vorbisfile_LIBRARY="${sysroot}/lib/libvorbisfile.a" \
    -DVorbis_vorbisfile_INCLUDE_PATH="${sysroot}/include"
  cmake --build "${bdir}/SDL2_mixer" -j "${NCPU}"
  cmake --install "${bdir}/SDL2_mixer"

  # Ensure both <SDL2/SDL_*.h> and <SDL_*.h> paths exist consistently
  for hdr in "${sysroot}/include/SDL2/"*.h; do
    cp -f "$hdr" "${sysroot}/include/$(basename "$hdr")"
  done

  # ---- Stage 4: LuaJIT, WAMR, FFmpeg ----
  echo "==> Building LuaJIT (iOS arm64 static, JIT + ASM interpreter) for ${slice_name}"
  local luajit_work="${bdir}/LuaJIT"
  rm -rf "${luajit_work}"
  cp -R "${WORK_DIR}/src/LuaJIT" "${luajit_work}"
  make -C "${luajit_work}/src" -j "${NCPU}" \
    libluajit.a luajit.h \
    HOST_CC="xcrun --sdk macosx clang -arch ${HOST_ARCH}" \
    TARGET_SYS=iOS \
    STATIC_CC="${cc_bin}" \
    DYNAMIC_CC="${cc_bin} -fPIC" \
    TARGET_LD="${cc_bin}" \
    TARGET_AR="$(xcrun --sdk "${sdk}" --find ar) rcus" \
    TARGET_STRIP="$(xcrun --sdk "${sdk}" --find strip)" \
    XCFLAGS="-DLUAJIT_ENABLE_JIT=1" \
    TARGET_FLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    BUILDMODE=static
  cp "${luajit_work}/src/libluajit.a" "${sysroot}/lib/libluajit.a"
  mkdir -p "${sysroot}/include/luajit-2.1"
  cp "${luajit_work}/src/"{lua.h,lualib.h,lauxlib.h,luaconf.h,lua.hpp,luajit.h} "${sysroot}/include/luajit-2.1/"
  cp "${luajit_work}/src/"{lua.h,lualib.h,lauxlib.h,luaconf.h,lua.hpp,luajit.h} "${sysroot}/include/"

  echo "==> Building WAMR 2.4.6 (AArch64 Interp + AOT)"
  cmake -S "${WORK_DIR}/src/WAMR" -B "${bdir}/WAMR" \
    "${common_cmake[@]}" \
    -DCMAKE_C_FLAGS="-UWASM_DISABLE_HW_BOUND_CHECK -DWASM_DISABLE_HW_BOUND_CHECK=1 -UWASM_DISABLE_STACK_HW_BOUND_CHECK -DWASM_DISABLE_STACK_HW_BOUND_CHECK=1" \
    -DBUILD_SHARED_LIBS=OFF \
    -DWAMR_BUILD_PLATFORM=darwin \
    -DWAMR_BUILD_TARGET=AARCH64 \
    -DWAMR_BUILD_INTERP=1 \
    -DWAMR_BUILD_FAST_INTERP=1 \
    -DWAMR_BUILD_AOT=1 \
    -DWAMR_BUILD_JIT=0 \
    -DWAMR_BUILD_FAST_JIT=0 \
    -DWAMR_BUILD_LIBC_BUILTIN=1 \
    -DWAMR_BUILD_LIBC_WASI=0 \
    -DWAMR_BUILD_SIMD=0
  cmake --build "${bdir}/WAMR" --target vmlib -j "${NCPU}"
  local wamr_lib
  wamr_lib="$(find "${bdir}/WAMR" \( -name 'libiwasm.a' -o -name 'libvmlib.a' \) -print -quit)"
  if [[ -z "${wamr_lib}" || ! -f "${wamr_lib}" ]]; then
    echo "ERROR: WAMR static library not found after build" >&2
    exit 1
  fi
  cp "${wamr_lib}" "${sysroot}/lib/libiwasm.a"
  cp "${WORK_DIR}/src/WAMR/core/iwasm/include/"{wasm_export.h,wasm_c_api.h,lib_export.h} "${sysroot}/include/"

  echo "==> Building trimmed LGPL FFmpeg n7.1.6 for ${slice_name}"
  mkdir -p "${bdir}/ffmpeg"
  (
    cd "${bdir}/ffmpeg"
    "${WORK_DIR}/src/FFmpeg/configure" \
      --prefix="${sysroot}" \
      --enable-cross-compile \
      --target-os=darwin \
      --arch=arm64 \
      --cc="${cc_bin}" \
      --cxx="${cxx_bin}" \
      --ar="$(xcrun --sdk "${sdk}" --find ar)" \
      --ranlib="$(xcrun --sdk "${sdk}" --find ranlib)" \
      --strip="$(xcrun --sdk "${sdk}" --find strip)" \
      --sysroot="${sdk_path}" \
      --extra-cflags="-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden -DPIC" \
      --extra-ldflags="-arch arm64 -isysroot ${sdk_path} ${min_flag}" \
      --enable-pic \
      --enable-static \
      --disable-shared \
      --disable-gpl \
      --disable-nonfree \
      --disable-autodetect \
      --disable-programs \
      --disable-doc \
      --disable-network \
      --disable-debug \
      --disable-avdevice \
      --disable-postproc \
      --disable-avfilter \
      --disable-everything \
      --enable-decoder=mpeg1video,mpeg2video,mpeg4,wmv1,wmv2,wmv3,vc1,vp8,vp9,theora,h264,hevc,vorbis,opus,aac,mp3,wmav1,wmav2,adpcm_ms,adpcm_ima_wav,pcm_s16le,pcm_f32le,mjpeg \
      --enable-demuxer=mpegps,mpegts,asf,matroska,ogg,mov,avi,wav,mp3,flac \
      --enable-parser=mpegvideo,mpeg4video,h264,hevc,vp8,vp9,aac,mpegaudio,vorbis,opus \
      --enable-protocol=file
    make -j "${NCPU}"
    make install
  )

  # ---- Merge Shared Static Libraries into libGalSharedDeps.a ----
  echo "==> Merging shared third-party static libraries for ${slice_name}"
  local candidate_libs=(
    libz.a libzstd.a liblzma.a libarchive.a libuchardet.a
    libpng16.a libjpeg.a libwebp.a libwebpdemux.a libwebpmux.a libsharpyuv.a
    libfreetype.a libogg.a libvorbis.a libvorbisfile.a libopus.a
    libSDL2.a libSDL2_image.a libSDL2_ttf.a libSDL2_mixer.a
    libluajit.a libiwasm.a
    libavformat.a libavcodec.a libswscale.a libswresample.a libavutil.a
  )
  local shared_inputs=()
  for lib_name in "${candidate_libs[@]}"; do
    if [[ -f "${sysroot}/lib/${lib_name}" ]]; then
      shared_inputs+=("${sysroot}/lib/${lib_name}")
    fi
  done

  echo "==> Verifying Mach-O target platforms before merging (${slice_name})"
  python3 - "${sdk}" "${shared_inputs[@]}" <<'PY'
import re, subprocess, sys
sdk = sys.argv[1]
allowed = {"2", "IOS"} if sdk == "iphoneos" else {"7", "IOSSIMULATOR"}
for lib in sys.argv[2:]:
    out = subprocess.check_output(["xcrun", "otool", "-l", lib], text=True, errors="replace")
    found = set(re.findall(r"^\s*platform\s+(\S+)", out, flags=re.M))
    bad = found - allowed
    if bad:
        print(f"ERROR: Archive {lib} has wrong Mach-O platform(s) {sorted(bad)} for sdk={sdk} (expected {sorted(allowed)})", file=sys.stderr)
        sys.exit(1)
print(f"Platform audit PASSED for {len(sys.argv)-2} archives ({sdk}).")
PY

  merge_static_archives "${sysroot}/lib/libGalSharedDeps.a" "${bdir}/merge_objs" "${shared_inputs[@]}"

  if [[ -n "${TP_CACHE_DIR}" ]]; then
    echo "==> Storing third-party cache snapshot for ${slice_name}"
    rm -rf "${TP_CACHE_DIR}/${slice_name}"
    mkdir -p "${TP_CACHE_DIR}/${slice_name}/lib" "${TP_CACHE_DIR}/${slice_name}/include"
    cp "${sysroot}/lib/libGalSharedDeps.a" "${TP_CACHE_DIR}/${slice_name}/lib/"
    cp -R "${sysroot}/include/." "${TP_CACHE_DIR}/${slice_name}/include/"
  fi
}

build_phase4_thirdparty_for_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="$3"
  local bdir="$4"
  local p4_stage="${bdir}/p4_stage"

  local p4_cache_ok=0
  if [[ -n "${TP_P4_CACHE_DIR}" \
     && -f "${TP_P4_CACHE_DIR}/${slice_name}/lib/libpython3.12.a" \
     && -f "${TP_P4_CACHE_DIR}/${slice_name}/lib/libssl.a" \
     && -f "${TP_P4_CACHE_DIR}/${slice_name}/lib/libcrypto.a" \
     && -f "${TP_P4_CACHE_DIR}/${slice_name}/lib/libharfbuzz.a" \
     && -f "${TP_P4_CACHE_DIR}/${slice_name}/lib/libfribidi.a" ]]; then
    xcrun nm "${TP_P4_CACHE_DIR}/${slice_name}/lib/libpython3.12.a" > "${bdir}/cached_py_nm.txt" 2>/dev/null || true
    if grep -q 'PyInit_zlib' "${bdir}/cached_py_nm.txt" && grep -q 'PyInit__posixsubprocess' "${bdir}/cached_py_nm.txt"; then
      p4_cache_ok=1
    fi
  fi
  if [[ "${p4_cache_ok}" -eq 1 ]]; then
    echo "========================================"
    echo "Restoring cached Phase 4 sysroot for ${slice_name}"
    echo "========================================"
    cp -R "${TP_P4_CACHE_DIR}/${slice_name}/lib/." "${sysroot}/lib/"
    cp -R "${TP_P4_CACHE_DIR}/${slice_name}/include/." "${sysroot}/include/"
  else
    local sdk_path cc_bin cxx_bin ar_bin ranlib_bin min_flag
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    cc_bin="$(xcrun --sdk "${sdk}" --find clang)"
    cxx_bin="$(xcrun --sdk "${sdk}" --find clang++)"
    ar_bin="$(xcrun --sdk "${sdk}" --find ar)"
    ranlib_bin="$(xcrun --sdk "${sdk}" --find ranlib)"
    if [[ "${sdk}" == "iphonesimulator" ]]; then
      min_flag="-mios-simulator-version-min=16.0"
    else
      min_flag="-miphoneos-version-min=16.0"
    fi

    rm -rf "${p4_stage}"
    mkdir -p "${p4_stage}/lib" "${p4_stage}/include"

    # Provide shim archive names pointing to libGalSharedDeps.a when base cache restored only merged archive.
    local shim_lib="${bdir}/p4_shim_lib"
    mkdir -p "${shim_lib}"
    for base_a in libz.a liblzma.a libfreetype.a libpng16.a; do
      if [[ -f "${sysroot}/lib/${base_a}" ]]; then
        cp -f "${sysroot}/lib/${base_a}" "${shim_lib}/${base_a}"
      else
        ln -sf "${sysroot}/lib/libGalSharedDeps.a" "${shim_lib}/${base_a}"
      fi
    done

    echo "========================================"
    echo "Building Phase 4 Deps (OpenSSL, HarfBuzz, FriBidi, CPython 3.12) for ${slice_name}"
    echo "========================================"

    # 1. OpenSSL 3.5.10
    local ssl_bdir="${bdir}/openssl"
    rm -rf "${ssl_bdir}"
    cp -R "${WORK_DIR}/src/openssl" "${ssl_bdir}"
    (
      cd "${ssl_bdir}"
      AR="${ar_bin}" \
      RANLIB="${ranlib_bin}" \
      CC="${cc_bin}" \
      CFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden -fno-common" \
      ./Configure cc no-shared no-asm no-engine no-apps no-tests threads -lpthread --libdir=lib --prefix="${p4_stage}"
      make -j "${NCPU}" build_libs
      make install_dev
    )
    if [[ ! -f "${p4_stage}/lib/libssl.a" && -f "${p4_stage}/lib64/libssl.a" ]]; then
      cp -f "${p4_stage}/lib64/"*.a "${p4_stage}/lib/"
    fi

    # 2. HarfBuzz 10.4.0
    cmake -S "${WORK_DIR}/src/harfbuzz" -B "${bdir}/harfbuzz" \
      -G Ninja \
      -DCMAKE_SYSTEM_NAME=iOS \
      -DCMAKE_SYSTEM_PROCESSOR=arm64 \
      -DCMAKE_OSX_SYSROOT="${sdk}" \
      -DCMAKE_OSX_ARCHITECTURES=arm64 \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_C_VISIBILITY_PRESET=hidden \
      -DCMAKE_CXX_VISIBILITY_PRESET=hidden \
      -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
      -DCMAKE_C_FLAGS="-fno-common" \
      -DCMAKE_INSTALL_PREFIX="${p4_stage}" \
      -DCMAKE_FIND_ROOT_PATH="${sysroot}" \
      -DBUILD_SHARED_LIBS=OFF \
      -DBUILD_FRAMEWORK=OFF \
      -DHB_HAVE_FREETYPE=ON \
      -DHB_HAVE_CORETEXT=OFF \
      -DHB_HAVE_CAIRO=OFF \
      -DHB_HAVE_GRAPHITE2=OFF \
      -DHB_HAVE_GLIB=OFF \
      -DHB_HAVE_GOBJECT=OFF \
      -DHB_HAVE_ICU=OFF \
      -DHB_HAVE_INTROSPECTION=OFF \
      -DHB_BUILD_UTILS=OFF \
      -DHB_BUILD_SUBSET=OFF \
      -DFREETYPE_LIBRARY="${shim_lib}/libfreetype.a" \
      -DFREETYPE_INCLUDE_DIRS="${sysroot}/include/freetype2"
    cmake --build "${bdir}/harfbuzz" -j "${NCPU}"
    cmake --install "${bdir}/harfbuzz"

    # 3. FriBidi 1.0.18
    local fribidi_bdir="${bdir}/fribidi"
    mkdir -p "${fribidi_bdir}"
    (
      cd "${fribidi_bdir}"
      CC_FOR_BUILD="xcrun --sdk macosx clang -arch ${HOST_ARCH}" \
      CC="${cc_bin}" \
      AR="${ar_bin}" \
      RANLIB="${ranlib_bin}" \
      CFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden -fno-common" \
      LDFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag}" \
      "${WORK_DIR}/src/fribidi/configure" \
        --host=aarch64-apple-darwin \
        --build="${HOST_ARCH}-apple-darwin" \
        --prefix="${p4_stage}" \
        --enable-static \
        --disable-shared \
        --disable-docs
      make -j "${NCPU}" -C lib
      make -C lib install
      mkdir -p "${p4_stage}/include/fribidi"
      cp -f "${WORK_DIR}/src/fribidi/lib/"*.h "${p4_stage}/include/fribidi/"
      if [[ -f "${fribidi_bdir}/lib/fribidi-config.h" ]]; then
        cp -f "${fribidi_bdir}/lib/fribidi-config.h" "${p4_stage}/include/fribidi/"
      fi
    )

    # 4. CPython 3.12.8 static cross-compile
    cp -R "${p4_stage}/lib/." "${sysroot}/lib/"
    cp -R "${p4_stage}/include/." "${sysroot}/include/"

    local py_bdir="${bdir}/cpython"
    mkdir -p "${py_bdir}"
    cat > "${py_bdir}/config.site" <<'SITE'
ac_cv_file__dev_ptmx=no
ac_cv_file__dev_ptc=no
ac_cv_little_endian_double=yes
ac_cv_func_getentropy=no
ac_cv_have_long_long_format=yes
ac_cv_func_clock_settime=no
ac_cv_func_dup3=no
ac_cv_func_pipe2=no
ac_cv_func_system=no
SITE
    (
      cd "${py_bdir}"
      unset MACOSX_DEPLOYMENT_TARGET
      GAL_TARGET_IOS=1 \
      CONFIG_SITE="${py_bdir}/config.site" \
      CC="${cc_bin}" \
      CXX="${cxx_bin}" \
      CPP="${cc_bin} -E -arch arm64 -isysroot ${sdk_path}" \
      AR="${ar_bin}" \
      RANLIB="${ranlib_bin}" \
      READELF="true" \
      CPPFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -I${sysroot}/include" \
      CFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden -fno-common -I${sysroot}/include" \
      LDFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -L${p4_stage}/lib -L${shim_lib} -L${sysroot}/lib" \
      "${WORK_DIR}/src/cpython/configure" \
        --host=aarch64-apple-darwin \
        --build="${HOST_ARCH}-apple-darwin" \
        --prefix="${p4_stage}" \
        --disable-toolbox-glue \
        --disable-test-modules \
        --enable-ipv6 \
        --with-build-python="${BUILD_PYTHON}" \
        --with-ensurepip=no \
        --with-openssl="${p4_stage}" || {
          echo "=== CPython config.log errors ===" >&2
          grep -n -C 4 'error:' "${py_bdir}/config.log" | tail -n 80 >&2 || true
          exit 1
        }

      python3 "${ROOT_DIR}/Scripts/patch-cpython-ios.py" --write-setup "${py_bdir}" "${sysroot}"
      # Point _lzma and zlib -L lookup toward shim_lib if cached libGalSharedDeps-only sysroot is used.
      python3 - "${py_bdir}/Modules/Setup.local" "${shim_lib}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
shim = sys.argv[2]
txt = p.read_text(encoding="utf-8")
txt = txt.replace("_lzmamodule.c -llzma", f"-L{shim} _lzmamodule.c -llzma")
txt = txt.replace("zlibmodule.c -lz", f"-L{shim} zlibmodule.c -lz")
p.write_text(txt, encoding="utf-8")
PY
      mkdir -p "${py_bdir}/Modules/expat" "${py_bdir}/Modules/_hacl" "${py_bdir}/Modules/_blake2" "${py_bdir}/Modules/cjkcodecs"
      rm -f "${py_bdir}/Makefile" "${py_bdir}/Modules/config.c"
      make -f Makefile.pre Makefile
      grep -q 'PyInit_zlib' "${py_bdir}/Modules/config.c" || { echo "ERROR: PyInit_zlib missing from Modules/config.c" >&2; exit 1; }
      grep -q 'PyInit__ssl' "${py_bdir}/Modules/config.c" || { echo "ERROR: PyInit__ssl missing from Modules/config.c" >&2; exit 1; }
      grep -q 'PyInit__struct' "${py_bdir}/Modules/config.c" || { echo "ERROR: PyInit__struct missing from Modules/config.c" >&2; exit 1; }
      grep -q 'PyInit__posixsubprocess' "${py_bdir}/Modules/config.c" || { echo "ERROR: PyInit__posixsubprocess missing from Modules/config.c" >&2; exit 1; }
      make -j "${NCPU}" libpython3.12.a Modules/expat/libexpat.a Modules/_hacl/libHacl_Hash_SHA2.a
      merge_static_archives "${py_bdir}/libpython3.12.merged.a" "${py_bdir}/merge_extra" \
        "${py_bdir}/libpython3.12.a" \
        "${py_bdir}/Modules/expat/libexpat.a" \
        "${py_bdir}/Modules/_hacl/libHacl_Hash_SHA2.a"
      mv -f "${py_bdir}/libpython3.12.merged.a" "${py_bdir}/libpython3.12.a"
      xcrun nm "${py_bdir}/libpython3.12.a" > "${py_bdir}/libpython3.12.nm.txt"
      for req_sym in PyInit_zlib PyInit__ssl PyInit_pyexpat XML_ParserCreate PyInit__sha2 PyInit__posixsubprocess; do
        grep -q "${req_sym}" "${py_bdir}/libpython3.12.nm.txt" || { echo "ERROR: ${req_sym} missing from libpython3.12.a" >&2; exit 1; }
      done
      mkdir -p "${p4_stage}/include/python3.12" "${p4_stage}/lib"
      cp -f "${py_bdir}/libpython3.12.a" "${p4_stage}/lib/"
      cp -R "${WORK_DIR}/src/cpython/Include/." "${p4_stage}/include/python3.12/"
      cp -f "${py_bdir}/pyconfig.h" "${p4_stage}/include/python3.12/pyconfig.h"
      find "${py_bdir}" -maxdepth 4 -name '_sysconfigdata_*.py' -exec cp -f {} "${p4_stage}/lib/" \;
    )

    echo "==> Verifying Phase 4 Mach-O target platforms (${slice_name})"
    python3 - "${sdk}" \
      "${p4_stage}/lib/libssl.a" \
      "${p4_stage}/lib/libcrypto.a" \
      "${p4_stage}/lib/libharfbuzz.a" \
      "${p4_stage}/lib/libfribidi.a" \
      "${p4_stage}/lib/libpython3.12.a" <<'PY'
import re, subprocess, sys
sdk = sys.argv[1]
allowed = {"2", "IOS"} if sdk == "iphoneos" else {"7", "IOSSIMULATOR"}
for lib in sys.argv[2:]:
    out = subprocess.check_output(["xcrun", "otool", "-l", lib], text=True, errors="replace")
    found = set(re.findall(r"^\s*platform\s+(\S+)", out, flags=re.M))
    bad = found - allowed
    if bad:
        print(f"ERROR: Phase 4 archive {lib} has wrong Mach-O platform(s) {sorted(bad)} for sdk={sdk}", file=sys.stderr)
        sys.exit(1)
print(f"Phase 4 platform audit PASSED for {len(sys.argv)-2} archives ({sdk}).")
PY

    cp -R "${p4_stage}/lib/." "${sysroot}/lib/"
    cp -R "${p4_stage}/include/." "${sysroot}/include/"

    if [[ -n "${TP_P4_CACHE_DIR}" ]]; then
      echo "==> Storing Phase 4 third-party cache snapshot for ${slice_name}"
      rm -rf "${TP_P4_CACHE_DIR}/${slice_name}"
      mkdir -p "${TP_P4_CACHE_DIR}/${slice_name}/lib" "${TP_P4_CACHE_DIR}/${slice_name}/include"
      cp -f "${p4_stage}/lib/libssl.a" "${p4_stage}/lib/libcrypto.a" \
            "${p4_stage}/lib/libharfbuzz.a" "${p4_stage}/lib/libfribidi.a" \
            "${p4_stage}/lib/libpython3.12.a" "${TP_P4_CACHE_DIR}/${slice_name}/lib/"
      cp -f "${p4_stage}/lib/_sysconfigdata_"*.py "${TP_P4_CACHE_DIR}/${slice_name}/lib/" 2>/dev/null || true
      cp -R "${p4_stage}/include/openssl" "${p4_stage}/include/harfbuzz" \
            "${p4_stage}/include/fribidi" "${p4_stage}/include/python3.12" \
            "${TP_P4_CACHE_DIR}/${slice_name}/include/"
    fi
  fi

  echo "==> Merging OpenSSL, HarfBuzz, and FriBidi into libGalSharedDeps.a (${slice_name})"
  merge_static_archives "${sysroot}/lib/libGalSharedDeps.a.phase4" "${bdir}/merge_p4_shared" \
    "${sysroot}/lib/libGalSharedDeps.a" \
    "${sysroot}/lib/libssl.a" \
    "${sysroot}/lib/libcrypto.a" \
    "${sysroot}/lib/libharfbuzz.a" \
    "${sysroot}/lib/libfribidi.a"
  mv -f "${sysroot}/lib/libGalSharedDeps.a.phase4" "${sysroot}/lib/libGalSharedDeps.a"
}

build_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="${PREBUILT_DIR}/sysroot/${slice_name}"
  local bdir="${WORK_DIR}/build/${slice_name}"

  rm -rf "${sysroot}" "${bdir}"
  mkdir -p "${sysroot}/lib" "${sysroot}/include" "${bdir}"

  build_thirdparty_for_slice "${sdk}" "${slice_name}" "${sysroot}" "${bdir}"
  build_phase4_thirdparty_for_slice "${sdk}" "${slice_name}" "${sysroot}" "${bdir}"

  local core_cmake=(
    -G Ninja
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_SYSTEM_PROCESSOR=arm64
    -DCMAKE_OSX_SYSROOT="${sdk}"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_C_VISIBILITY_PRESET=hidden
    -DCMAKE_CXX_VISIBILITY_PRESET=hidden
    -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON
    -DCMAKE_C_FLAGS=-fno-common
    -DCMAKE_INSTALL_PREFIX="${sysroot}"
    -DGAL_SYSROOT="${sysroot}"
    -DGAL_COREABI_INCLUDE="${ROOT_DIR}/CoreABI/include"
  )

  echo "==> Building GalCoreABI, GalCoreONS, GalCoreVNDS, GalCoreKiriKiri, GalCoreRenPy for ${slice_name}"
  cmake -S "${ROOT_DIR}/CoreABI" -B "${bdir}/CoreABI" "${core_cmake[@]}"
  cmake --build "${bdir}/CoreABI" -j "${NCPU}"
  cmake --install "${bdir}/CoreABI"

  cmake -S "${ROOT_DIR}/Cores/GalCoreONS" -B "${bdir}/GalCoreONS" "${core_cmake[@]}" -DONS_SRC_DIR="${WORK_DIR}/src/onscripter_yuri"
  cmake --build "${bdir}/GalCoreONS" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreONS"

  cmake -S "${ROOT_DIR}/Cores/GalCoreVNDS" -B "${bdir}/GalCoreVNDS" "${core_cmake[@]}" -DVNDC_SRC_DIR="${WORK_DIR}/src/vnds"
  cmake --build "${bdir}/GalCoreVNDS" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreVNDS"

  cmake -S "${ROOT_DIR}/Cores/GalCoreKiriKiri" -B "${bdir}/GalCoreKiriKiri" "${core_cmake[@]}" -DKRKR_SRC_DIR="${WORK_DIR}/src/krkrsdl2"
  cmake --build "${bdir}/GalCoreKiriKiri" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreKiriKiri"

  cmake -S "${ROOT_DIR}/Cores/GalCoreRenPy" -B "${bdir}/GalCoreRenPy" "${core_cmake[@]}" \
    -DPYGAME_SDL2_SRC_DIR="${WORK_DIR}/src/pygame_sdl2" \
    -DPYGAME_SDL2_GEN_DIR="${WORK_DIR}/src/pygame_sdl2/gen3-static" \
    -DRENPY_SRC_DIR="${WORK_DIR}/src/renpy" \
    -DRENPY_GEN_DIR="${WORK_DIR}/src/renpy/tmp/gen3-static" \
    -DRENPY_INC_DIR="${WORK_DIR}/renpy-inc"
  cmake --build "${bdir}/GalCoreRenPy" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreRenPy"

  echo "==> Merging libpython3.12.a into libGalCoreRenPy.a (${slice_name})"
  merge_static_archives "${sysroot}/lib/libGalCoreRenPy.a.merged" "${bdir}/merge_renpy" \
    "${sysroot}/lib/libGalCoreRenPy.a" \
    "${sysroot}/lib/libpython3.12.a"
  mv -f "${sysroot}/lib/libGalCoreRenPy.a.merged" "${sysroot}/lib/libGalCoreRenPy.a"

  echo "==> Localizing internal C++ symbols for native cores (${slice_name})"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreONS.a" "${bdir}/loc_ons" "_gal_core_ons_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/loc_vnds" "_gal_core_vnds_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/loc_krkr" "_gal_core_kirikiri_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreRenPy.a" "${bdir}/loc_renpy" "_gal_core_renpy_register"

  echo "==> Auditing exported symbols (${slice_name})"
  check_exported_symbols "${sysroot}/lib/libGalCoreABI.a" "${bdir}/nm_abi.txt" "require_any" "_gal_"
  check_exported_symbols "${sysroot}/lib/libGalCoreONS.a" "${bdir}/nm_ons.txt" "require_any" "_gal_core_ons_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/nm_vnds.txt" "require_any" "_gal_core_vnds_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/nm_krkr.txt" "require_any" "_gal_core_kirikiri_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreRenPy.a" "${bdir}/nm_renpy.txt" "require_any" "_gal_core_renpy_register"
}

build_slice "iphoneos" "ios-arm64"
build_slice "iphonesimulator" "ios-arm64-simulator"

echo "==> Packaging XCFrameworks"
mkdir -p "${PREBUILT_DIR}/coreabi_headers" "${PREBUILT_DIR}/shared_headers_ios" "${PREBUILT_DIR}/shared_headers_sim"
cp "${ROOT_DIR}/CoreABI/include/"*.h "${PREBUILT_DIR}/coreabi_headers/"
cp "${ROOT_DIR}/CoreABI/include/module.modulemap" "${PREBUILT_DIR}/coreabi_headers/module.modulemap"

cp -R "${PREBUILT_DIR}/sysroot/ios-arm64/include/." "${PREBUILT_DIR}/shared_headers_ios/"
cp -R "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/include/." "${PREBUILT_DIR}/shared_headers_sim/"
rm -f "${PREBUILT_DIR}/shared_headers_ios/"gal_*.h "${PREBUILT_DIR}/shared_headers_ios/module.modulemap"
rm -f "${PREBUILT_DIR}/shared_headers_sim/"gal_*.h "${PREBUILT_DIR}/shared_headers_sim/module.modulemap"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreABI.a" \
  -headers "${PREBUILT_DIR}/coreabi_headers" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreABI.a" \
  -headers "${PREBUILT_DIR}/coreabi_headers" \
  -output "${XCF_DIR}/GalCoreABI.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalSharedDeps.a" \
  -headers "${PREBUILT_DIR}/shared_headers_ios" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalSharedDeps.a" \
  -headers "${PREBUILT_DIR}/shared_headers_sim" \
  -output "${XCF_DIR}/GalSharedDeps.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreONS.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreONS.a" \
  -output "${XCF_DIR}/GalCoreONS.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreVNDS.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreVNDS.a" \
  -output "${XCF_DIR}/GalCoreVNDS.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreKiriKiri.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreKiriKiri.a" \
  -output "${XCF_DIR}/GalCoreKiriKiri.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreRenPy.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreRenPy.a" \
  -output "${XCF_DIR}/GalCoreRenPy.xcframework"

echo "==> Packaging renpy_runtime.zip (CPython 3.12 stdlib + pure-Python deps + pygame_sdl2 + Ren'Py 8 + bootstrap)"
python3 - "${WORK_DIR}/src/cpython/Lib" \
           "${RENPY_PYDEPS_DIR}" \
           "${WORK_DIR}/src/pygame_sdl2/src/pygame_sdl2" \
           "${WORK_DIR}/src/renpy/renpy" \
           "${ROOT_DIR}/Cores/GalCoreRenPy/gal_renpy_bootstrap.py" \
           "${ROOT_DIR}/Cores/GalCoreRenPy/gal_renpy_py2compat.py" \
           "${PREBUILT_DIR}/sysroot/ios-arm64/lib" \
           "${PREBUILT_DIR}/resources/renpy_runtime.zip" <<'PY'
import pathlib, sys, zipfile

py_lib = pathlib.Path(sys.argv[1])
pydeps_dir = pathlib.Path(sys.argv[2])
pg_dir = pathlib.Path(sys.argv[3])
rp_dir = pathlib.Path(sys.argv[4])
boot_py = pathlib.Path(sys.argv[5])
py2_py = pathlib.Path(sys.argv[6])
ios_lib = pathlib.Path(sys.argv[7])
out_zip = pathlib.Path(sys.argv[8])
out_zip.parent.mkdir(parents=True, exist_ok=True)

skip_lib_dirs = {
    "test", "__pycache__", "idlelib", "tkinter", "turtledemo",
    "ensurepip", "venv", "unittest", "pydoc_data", "lib2to3"
}

written = set()
def add_file(zf: zipfile.ZipFile, src: pathlib.Path, arc: str) -> None:
    if arc in written:
        return
    written.add(arc)
    zf.write(src, arc)

with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for p in py_lib.rglob("*"):
        if p.is_dir():
            continue
        rel = p.relative_to(py_lib)
        if rel.parts[0] in skip_lib_dirs or "__pycache__" in rel.parts:
            continue
        if p.suffix in (".pyc", ".pyo", ".exe", ".dll", ".whl", ".a"):
            continue
        add_file(zf, p, rel.as_posix())

    for p in pydeps_dir.rglob("*"):
        if p.is_dir():
            continue
        rel = p.relative_to(pydeps_dir)
        if any(
            part in ("__pycache__", "bin")
            or part.endswith(".dist-info")
            or part.endswith(".egg-info")
            for part in rel.parts
        ):
            continue
        if p.suffix not in (".py", ".pem"):
            continue
        add_file(zf, p, rel.as_posix())

    for sc in ios_lib.glob("_sysconfigdata_*.py"):
        add_file(zf, sc, sc.name)

    for p in pg_dir.rglob("*"):
        if p.is_dir() or "__pycache__" in p.parts:
            continue
        if p.suffix not in (".py", ".ttf", ".txt"):
            continue
        add_file(zf, p, (pathlib.Path("pygame_sdl2") / p.relative_to(pg_dir)).as_posix())

    for p in rp_dir.rglob("*"):
        if p.is_dir() or "__pycache__" in p.parts:
            continue
        if p.suffix in (".pyx", ".pxd", ".c", ".cc", ".cpp", ".h", ".pyc", ".pyo"):
            continue
        add_file(zf, p, (pathlib.Path("renpy") / p.relative_to(rp_dir)).as_posix())

    add_file(zf, boot_py, "gal_renpy_bootstrap.py")
    add_file(zf, py2_py, "gal_renpy_py2compat.py")
    scproxy_src = (
        '"""Minimal Darwin _scproxy shim for iOS static CPython (matches renpy-build)."""\n'
        "def _get_proxy_settings():\n"
        "    return {'exclude_simple': 1}\n\n"
        "def _get_proxies():\n"
        "    return {}\n"
    )
    if "_scproxy.py" not in written:
        written.add("_scproxy.py")
        zf.writestr("_scproxy.py", scproxy_src)

    names = set(zf.namelist())
    required = [
        "encodings/__init__.py",
        "six.py",
        "ecdsa/__init__.py",
        "future/__init__.py",
        "pygame_sdl2/__init__.py",
        "renpy/__init__.py",
        "renpy/vc_version.py",
        "renpy/styledata/__init__.py",
        "renpy/gl2/assimp.py",
        "gal_renpy_bootstrap.py",
        "gal_renpy_py2compat.py",
        "_scproxy.py",
    ]
    missing = [item for item in required if item not in names]
    if missing:
        raise RuntimeError(f"renpy_runtime.zip missing required entries: {missing}")

print(f"Packed renpy_runtime.zip ({out_zip.stat().st_size / (1024*1024):.2f} MB, {len(written)} files)")
PY

echo "==> Packing prebuilt tarball"
tar -C "${PREBUILT_DIR}" -czf "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz" xcframeworks resources
ls -lh "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz"
echo "Done building Phase 4 iOS dependencies and cores."
