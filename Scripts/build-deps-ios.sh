#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT_DIR}/deps/deps-manifest.json"
WORK_DIR="${ROOT_DIR}/.deps-work"
PREBUILT_DIR="${ROOT_DIR}/prebuilt"
XCF_DIR="${PREBUILT_DIR}/xcframeworks"

rm -rf "${PREBUILT_DIR}"
mkdir -p "${WORK_DIR}/src" "${XCF_DIR}"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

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

read_manifest_phase1() {
  python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
targets = {"zlib", "zstd", "xz", "libarchive", "uchardet"}
for item in data["shared_dependencies"]:
    if item["name"] in targets:
        print(item["name"])
        print(item["repo"])
        print(item["ref"])
PY
}

while IFS= read -r dep && IFS= read -r repo && IFS= read -r ref; do
  clone_dep "$dep" "$repo" "$ref"
done < <(read_manifest_phase1)

build_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="${PREBUILT_DIR}/sysroot/${slice_name}"
  local bdir="${WORK_DIR}/build/${slice_name}"

  rm -rf "${sysroot}" "${bdir}"
  mkdir -p "${sysroot}/lib" "${sysroot}/include" "${bdir}"

  local common_cmake=(
    -G Ninja
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_SYSROOT="${sdk}"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_C_VISIBILITY_PRESET=hidden
    -DCMAKE_CXX_VISIBILITY_PRESET=hidden
    -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON
    -DCMAKE_INSTALL_PREFIX="${sysroot}"
  )

  echo "========================================"
  echo "Building Phase 1 Dependencies for ${sdk} (${slice_name})"
  echo "========================================"

  # 1. zlib
  cmake -S "${WORK_DIR}/src/zlib" -B "${bdir}/zlib" \
    "${common_cmake[@]}" \
    -DZLIB_BUILD_TESTING=OFF \
    -DZLIB_BUILD_SHARED=OFF \
    -DZLIB_BUILD_STATIC=ON \
    -DZLIB_INSTALL=ON
  cmake --build "${bdir}/zlib" -j "${NCPU}"
  cmake --install "${bdir}/zlib"

  # 2. zstd
  cmake -S "${WORK_DIR}/src/zstd/build/cmake" -B "${bdir}/zstd" \
    "${common_cmake[@]}" \
    -DZSTD_BUILD_PROGRAMS=OFF \
    -DZSTD_BUILD_SHARED=OFF \
    -DZSTD_BUILD_STATIC=ON \
    -DZSTD_BUILD_TESTS=OFF \
    -DZSTD_LEGACY_SUPPORT=ON
  cmake --build "${bdir}/zstd" -j "${NCPU}"
  cmake --install "${bdir}/zstd"

  # 3. xz (liblzma)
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

  # 4. libarchive (strictly no fork/posix_spawnp on iOS)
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
    -DCMAKE_PREFIX_PATH="${sysroot}" \
    -DCMAKE_FIND_ROOT_PATH="${sysroot}" \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${sysroot}/lib/libz.a" \
    -DLIBLZMA_INCLUDE_DIR="${sysroot}/include" \
    -DLIBLZMA_LIBRARY="${sysroot}/lib/liblzma.a" \
    -DZSTD_INCLUDE_DIR="${sysroot}/include" \
    -DZSTD_LIBRARY="${sysroot}/lib/libzstd.a"
  cmake --build "${bdir}/libarchive" --target archive_static -j "${NCPU}"
  cmake --install "${bdir}/libarchive"

  # 5. uchardet (build libuchardet static target only, skip test/CLI executables)
  cmake -S "${WORK_DIR}/src/uchardet" -B "${bdir}/uchardet" \
    "${common_cmake[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC=OFF \
    -DBUILD_BINARY=OFF \
    -DBUILD_TESTING=OFF
  cmake --build "${bdir}/uchardet" --target libuchardet -j "${NCPU}"
  local uchardet_lib
  uchardet_lib="$(find "${bdir}/uchardet" -name 'libuchardet.a' -print -quit)"
  if [[ -z "${uchardet_lib}" || ! -f "${uchardet_lib}" ]]; then
    echo "ERROR: libuchardet.a not found after build" >&2
    exit 1
  fi
  cp "${uchardet_lib}" "${sysroot}/lib/libuchardet.a"
  mkdir -p "${sysroot}/include/uchardet"
  cp "${WORK_DIR}/src/uchardet/src/uchardet.h" "${sysroot}/include/uchardet.h"
  cp "${WORK_DIR}/src/uchardet/src/uchardet.h" "${sysroot}/include/uchardet/uchardet.h"

  # 6. GalCoreABI (pure C99)
  cmake -S "${ROOT_DIR}/CoreABI" -B "${bdir}/CoreABI" \
    "${common_cmake[@]}" \
    -DGAL_SYSROOT="${sysroot}"
  cmake --build "${bdir}/CoreABI" -j "${NCPU}"
  cmake --install "${bdir}/CoreABI"

  # Verify GalCoreABI exports ONLY _gal_* symbols (avoid pipe to prevent llvm-nm SIGPIPE)
  echo "==> Checking GalCoreABI symbol visibility (${slice_name})"
  local nm_out="${bdir}/galcore_symbols.txt"
  xcrun nm -gU "${sysroot}/lib/libGalCoreABI.a" > "${nm_out}"
  python3 - "${nm_out}" <<'PY'
import sys
bad = []
with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        parts = line.strip().split()
        if len(parts) == 3 and parts[1] in ("T", "D", "S", "R", "C"):
            sym = parts[2]
            if not sym.startswith("_gal_"):
                bad.append(line.strip())
if bad:
    print("ERROR: Non-_gal_ exported symbols found in libGalCoreABI.a:")
    for item in bad:
        print(" ", item)
    sys.exit(1)
print("Symbol visibility check PASSED: all exported symbols use _gal_ prefix.")
PY

  # 7. Merge shared deps into single static library archive
  echo "==> Merging shared dependencies for ${slice_name}"
  local shared_inputs=(
    "${sysroot}/lib/libz.a"
    "${sysroot}/lib/libzstd.a"
    "${sysroot}/lib/liblzma.a"
    "${sysroot}/lib/libarchive.a"
    "${sysroot}/lib/libuchardet.a"
  )
  if ! /usr/bin/libtool -static -o "${sysroot}/lib/libGalSharedDeps.a" "${shared_inputs[@]}"; then
    echo "WARNING: libtool -static failed; falling back to BSD ar unpack/repack"
    local merge_dir="${bdir}/merge_objs"
    rm -rf "${merge_dir}"
    mkdir -p "${merge_dir}"
    python3 - "${merge_dir}" "${shared_inputs[@]}" <<'PY'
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
    rm -f "${sysroot}/lib/libGalSharedDeps.a"
    find "${merge_dir}" -name '*.o' -print0 | xargs -0 xcrun ar -rcs "${sysroot}/lib/libGalSharedDeps.a"
    xcrun ranlib "${sysroot}/lib/libGalSharedDeps.a"
  fi
}

build_slice "iphoneos" "ios-arm64"
build_slice "iphonesimulator" "ios-arm64-simulator"

echo "==> Creating GalCoreABI.xcframework"
mkdir -p "${PREBUILT_DIR}/coreabi_headers"
cp "${ROOT_DIR}/CoreABI/include/"*.h "${PREBUILT_DIR}/coreabi_headers/"
cp "${ROOT_DIR}/CoreABI/include/module.modulemap" "${PREBUILT_DIR}/coreabi_headers/module.modulemap"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreABI.a" \
  -headers "${PREBUILT_DIR}/coreabi_headers" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreABI.a" \
  -headers "${PREBUILT_DIR}/coreabi_headers" \
  -output "${XCF_DIR}/GalCoreABI.xcframework"

echo "==> Creating GalSharedDeps.xcframework"
mkdir -p "${PREBUILT_DIR}/shared_headers_ios" "${PREBUILT_DIR}/shared_headers_sim"
cp -R "${PREBUILT_DIR}/sysroot/ios-arm64/include/." "${PREBUILT_DIR}/shared_headers_ios/"
cp -R "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/include/." "${PREBUILT_DIR}/shared_headers_sim/"
rm -f "${PREBUILT_DIR}/shared_headers_ios/"gal_*.h "${PREBUILT_DIR}/shared_headers_ios/module.modulemap"
rm -f "${PREBUILT_DIR}/shared_headers_sim/"gal_*.h "${PREBUILT_DIR}/shared_headers_sim/module.modulemap"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalSharedDeps.a" \
  -headers "${PREBUILT_DIR}/shared_headers_ios" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalSharedDeps.a" \
  -headers "${PREBUILT_DIR}/shared_headers_sim" \
  -output "${XCF_DIR}/GalSharedDeps.xcframework"

echo "==> Packing prebuilt tarball"
tar -C "${PREBUILT_DIR}" -czf "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz" xcframeworks sysroot
ls -lh "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz"
echo "Done building iOS dependencies."
