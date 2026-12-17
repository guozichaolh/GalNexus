#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT_DIR}/deps/deps-manifest.json"
WORK_DIR="${ROOT_DIR}/.deps-work"
PREBUILT_DIR="${ROOT_DIR}/prebuilt"
XCF_DIR="${PREBUILT_DIR}/xcframeworks"
TP_CACHE_DIR="${GAL_THIRDPARTY_CACHE_DIR:-}"

rm -rf "${PREBUILT_DIR}"
mkdir -p "${WORK_DIR}/src" "${XCF_DIR}"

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
    "LuaJIT", "WAMR", "FFmpeg"
}
for item in data["shared_dependencies"]:
    if item["name"] in shared_targets:
        print(item["name"])
        print(item["repo"])
        print(item["ref"])

engine_targets = {"onscripter_yuri", "vnds", "krkrsdl2"}
for eng in data["engines"]:
    if eng["id"] in engine_targets:
        print(eng["id"])
        print(eng["upstream_reference"])
        print(eng["ref"])
PY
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

echo "==> Applying GalNexus iOS compatibility patches to upstream sources"
python3 "${ROOT_DIR}/Scripts/patch-sdl2-galnexus.py" "${WORK_DIR}/src/SDL2" "${ROOT_DIR}"
python3 "${ROOT_DIR}/Scripts/patch-luajit-ios.py" "${WORK_DIR}/src/LuaJIT"
python3 "${ROOT_DIR}/Scripts/patch-ons-ios.py" "${WORK_DIR}/src/onscripter_yuri"
python3 "${ROOT_DIR}/Scripts/patch-vndc-ios.py" "${WORK_DIR}/src/vnds"
python3 "${ROOT_DIR}/Scripts/patch-krkr-ios.py" "${WORK_DIR}/src/krkrsdl2"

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

build_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="${PREBUILT_DIR}/sysroot/${slice_name}"
  local bdir="${WORK_DIR}/build/${slice_name}"

  rm -rf "${sysroot}" "${bdir}"
  mkdir -p "${sysroot}/lib" "${sysroot}/include" "${bdir}"

  build_thirdparty_for_slice "${sdk}" "${slice_name}" "${sysroot}" "${bdir}"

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

  echo "==> Building GalCoreABI, GalCoreONS, GalCoreVNDS, GalCoreKiriKiri for ${slice_name}"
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

  echo "==> Localizing internal C++ symbols for GalCoreONS, GalCoreVNDS, GalCoreKiriKiri (${slice_name})"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreONS.a" "${bdir}/loc_ons" "_gal_core_ons_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/loc_vnds" "_gal_core_vnds_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/loc_krkr" "_gal_core_kirikiri_register"

  echo "==> Auditing exported symbols (${slice_name})"
  check_exported_symbols "${sysroot}/lib/libGalCoreABI.a" "${bdir}/nm_abi.txt" "require_any" "_gal_"
  check_exported_symbols "${sysroot}/lib/libGalCoreONS.a" "${bdir}/nm_ons.txt" "require_any" "_gal_core_ons_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/nm_vnds.txt" "require_any" "_gal_core_vnds_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/nm_krkr.txt" "require_any" "_gal_core_kirikiri_register"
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

echo "==> Packing prebuilt tarball"
tar -C "${PREBUILT_DIR}" -czf "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz" xcframeworks
ls -lh "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz"
echo "Done building Phase 3 iOS dependencies and cores."
