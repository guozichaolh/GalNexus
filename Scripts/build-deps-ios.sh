#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT_DIR}/deps/deps-manifest.json"
WORK_DIR="${ROOT_DIR}/.deps-work"
PREBUILT_DIR="${ROOT_DIR}/prebuilt"
XCF_DIR="${PREBUILT_DIR}/xcframeworks"
TP_CACHE_DIR="${GAL_THIRDPARTY_CACHE_DIR:-}"
TP_P4_CACHE_DIR="${GAL_THIRDPARTY_P4_CACHE_DIR:-}"
TP_P5_CACHE_DIR="${GAL_THIRDPARTY_P5_CACHE_DIR:-}"
TP_P5B_CACHE_DIR="${GAL_THIRDPARTY_P5B_CACHE_DIR:-}"

rm -rf "${PREBUILT_DIR}"
mkdir -p "${WORK_DIR}/src" "${XCF_DIR}" "${PREBUILT_DIR}/resources"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
HOST_ARCH="$(uname -m)"
HOST_TRIPLE="${HOST_ARCH}-apple-darwin$(uname -r)"

retry_cmd() {
  local attempt=1
  local max_attempts=5
  while true; do
    if "$@"; then
      return 0
    fi
    if [[ "${attempt}" -ge "${max_attempts}" ]]; then
      return 1
    fi
    echo "WARNING: command failed (attempt ${attempt}/${max_attempts}), retrying..." >&2
    attempt=$((attempt + 1))
    sleep 2
  done
}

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
  rm -rf "${dest}"
  if [[ "${name}" == "husk" ]]; then
    if git -c http.version=HTTP/1.1 clone --filter=blob:none --no-checkout --depth 1 "${url}" "${dest}" 2>/dev/null \
       && retry_cmd git -C "${dest}" fetch --filter=blob:none --depth 1 origin "${ref}" 2>/dev/null; then
      git -C "${dest}" sparse-checkout set src/translation-layer src/translation-layer-next
      git -C "${dest}" checkout -q FETCH_HEAD
      return
    fi
    rm -rf "${dest}"
  fi
  git init -q "${dest}"
  git -C "${dest}" remote add origin "${url}"
  if ! retry_cmd git -C "${dest}" fetch --depth 1 origin "${ref}" 2>/dev/null; then
    rm -rf "${dest}"
    retry_cmd git clone -q "${url}" "${dest}"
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
    "openssl", "harfbuzz",
    "fmt", "expat", "inih", "libsndfile", "icu",
    "cglm", "physfs", "openal-soft", "libtheora", "theoraplay", "libyaml"
}
for item in data["shared_dependencies"]:
    if item["name"] in shared_targets and item.get("ref_type") != "tarball":
        print(item["name"])
        print(item["repo"])
        print(item["ref"])

engine_targets = {"onscripter_yuri", "vnds", "krkrsdl2", "renpy", "mkxp_z"}
seen_repos = set()
for eng in data["engines"]:
    eid = eng["id"]
    if eid in engine_targets:
        print(eid)
        print(eng["upstream_reference"])
        print(eng["ref"])
        for comp in eng.get("companion_repos", []):
            if comp.get("name") in {"pygame_sdl2", "cpython"}:
                print(comp["name"])
                print(comp["repo"])
                print(comp["ref"])
    elif eid == "reallive":
        if "siglus_rs" not in seen_repos:
            seen_repos.add("siglus_rs")
            print("siglus_rs")
            print(eng["upstream_reference"])
            print(eng["ref"])
    elif eid == "alicesoft_system":
        print("xsystem4")
        print(eng["upstream_reference"])
        print(eng["ref"])
        for comp in eng.get("companion_repos", []):
            if comp.get("name") in {"xsystem35-sdl2", "libsys4"}:
                print(comp["name"])
                print(comp["repo"])
                print(comp["ref"])
    elif eid == "easyrpg":
        print("easyrpg_player")
        print(eng["upstream_reference"])
        print(eng["ref"])
        for comp in eng.get("companion_repos", []):
            if comp.get("name") == "liblcf":
                print("liblcf")
                print(comp["repo"])
                print(comp["ref"])
    elif eid in {"artemis", "catsystem2", "bgi_ethornell"} and eng.get("batch") == "6A":
        name_map = {
            "artemis": "artemis_compat",
            "catsystem2": "catsystem2",
            "bgi_ethornell": "openbgi",
        }
        print(name_map[eid])
        print(eng.get("repo") or eng["upstream_reference"])
        print(eng["ref"])
    elif eid == "yuris" and eng.get("batch") == "6B":
        print("yuris_kernel")
        print(eng["repo"])
        print(eng["ref"])
    elif eid == "gal_win32_core" and eng.get("batch") in ("7A", "7B"):
        print("retrowin32")
        print(eng.get("repo") or eng["upstream_reference"])
        print(eng["ref"])
        for comp in eng.get("companion_repos", []):
            if comp.get("name") == "blink":
                print("blink")
                print(comp["repo"])
                print(comp["ref"])
    elif eid == "gal_droid_core" and eng.get("batch") in ("8A", "8B", "8A+8B"):
        print("husk")
        print(eng.get("repo") or eng["upstream_reference"])
        print(eng["ref"])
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
target = sys.argv[2]
for item in data["shared_dependencies"]:
    if item["name"] == target:
        print(item["repo"])
        sys.exit(0)
for eng in data["engines"]:
    for comp in eng.get("companion_repos", []):
        if comp.get("name") == target:
            print(comp["repo"])
            sys.exit(0)
raise SystemExit(f"Tarball dependency not found: {target}")
PY
)"
  echo "==> Fetching tarball ${name} (${url})"
  rm -rf "${dest}"
  mkdir -p "${dest}"
  local tmp_tar="${WORK_DIR}/${name}.tar"
  local tar_flag="-xJf"
  if [[ "${url}" == *.tar.gz || "${url}" == *.tgz ]]; then
    tmp_tar="${WORK_DIR}/${name}.tar.gz"
    tar_flag="-xzf"
  else
    tmp_tar="${WORK_DIR}/${name}.tar.xz"
    tar_flag="-xJf"
  fi
  retry_cmd curl -fsSL -L -C - "${url}" -o "${tmp_tar}"
  tar "${tar_flag}" "${tmp_tar}" --strip-components=1 -C "${dest}"
  rm -f "${tmp_tar}"
}

# Phase 8B build rev: 3
fetch_angle_ios() {
  local angle_root="${WORK_DIR}/src/angle-ios"
  if [[ -d "${angle_root}/libEGL.xcframework" && -d "${angle_root}/libGLESv2.xcframework" && -f "${angle_root}/include/EGL/egl.h" ]]; then
    echo "==> Using existing ANGLE iOS prebuilt frameworks"
    return
  fi
  local info
  info="$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for item in data["shared_dependencies"]:
    if item["name"] == "ANGLE":
        print(item["repo"])
        print(item["sha256"])
        sys.exit(0)
raise SystemExit("ANGLE entry missing from manifest")
PY
)"
  local url expected_sha
  url="$(echo "${info}" | sed -n '1p')"
  expected_sha="$(echo "${info}" | sed -n '2p')"
  local tmp_tar="${WORK_DIR}/angle-ios.tar.gz"
  echo "==> Fetching ANGLE Metal iOS binaries (${url})"
  retry_cmd curl -fsSL -L -C - "${url}" -o "${tmp_tar}"
  local actual_sha
  actual_sha="$(shasum -a 256 "${tmp_tar}" | awk '{print $1}')"
  if [[ "${actual_sha}" != "${expected_sha}" ]]; then
    echo "ERROR: ANGLE iOS SHA256 mismatch (expected ${expected_sha}, got ${actual_sha})" >&2
    rm -f "${tmp_tar}"
    exit 1
  fi
  rm -rf "${angle_root}"
  mkdir -p "${angle_root}"
  tar -xzf "${tmp_tar}" --strip-components=1 -C "${angle_root}"
  rm -f "${tmp_tar}"
  test -d "${angle_root}/libEGL.xcframework"
  test -d "${angle_root}/libGLESv2.xcframework"
  test -f "${angle_root}/include/EGL/eglext_angle.h"
}

fetch_moltenvk_ios() {
  local mvk_root="${WORK_DIR}/src/moltenvk-ios"
  if [[ -f "${mvk_root}/MoltenVK.xcframework/Info.plist" && -f "${mvk_root}/include/vulkan/vulkan.h" ]]; then
    echo "==> Using existing MoltenVK iOS prebuilt frameworks"
    return
  fi
  local info
  info="$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for item in data["shared_dependencies"]:
    if item["name"] == "MoltenVK":
        print(item["repo"])
        print(item["sha256"])
        sys.exit(0)
raise SystemExit("MoltenVK entry missing from manifest")
PY
)"
  local url expected_sha
  url="$(echo "${info}" | sed -n '1p')"
  expected_sha="$(echo "${info}" | sed -n '2p')"
  local tmp_tar="${WORK_DIR}/MoltenVK-all.tar"
  if [[ -f "${tmp_tar}" ]] && [[ "$(shasum -a 256 "${tmp_tar}" | awk '{print $1}')" == "${expected_sha}" ]]; then
    echo "==> Using verified cached MoltenVK tarball (${tmp_tar})"
  else
    echo "==> Fetching MoltenVK v1.4.2 binaries (${url})"
    retry_cmd curl -fsSL -L -C - "${url}" -o "${tmp_tar}"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "${tmp_tar}" | awk '{print $1}')"
  if [[ "${actual_sha}" != "${expected_sha}" ]]; then
    echo "ERROR: MoltenVK SHA256 mismatch (expected ${expected_sha}, got ${actual_sha})" >&2
    rm -f "${tmp_tar}"
    exit 1
  fi
  local stage_mvk="${WORK_DIR}/moltenvk-extract"
  rm -rf "${stage_mvk}" "${mvk_root}"
  mkdir -p "${stage_mvk}" "${mvk_root}/include"
  local mvk_paths
  mvk_paths="$(tar -tf "${tmp_tar}" | python3 -c '
import sys
xcf = inc = None
for raw in sys.stdin:
    p = raw.rstrip("\r\n")
    if p.endswith("dynamic/MoltenVK.xcframework/Info.plist") and not xcf:
        xcf = p[:-len("/Info.plist")]
    if p.endswith("include/vulkan/vulkan.h") and not inc:
        inc = p[:-len("/vulkan/vulkan.h")]
if not xcf or not inc:
    raise SystemExit("Could not locate dynamic/MoltenVK.xcframework or include/vulkan/vulkan.h in MoltenVK-all.tar")
print(xcf)
print(inc)
')"
  local tar_xcf tar_inc
  tar_xcf="$(echo "${mvk_paths}" | sed -n '1p')"
  tar_inc="$(echo "${mvk_paths}" | sed -n '2p')"
  tar -xf "${tmp_tar}" -C "${stage_mvk}" "${tar_xcf}" "${tar_inc}"
  rm -f "${tmp_tar}"

  local orig_xcf="${stage_mvk}/${tar_xcf}"
  local orig_inc="${stage_mvk}/${tar_inc}"
  local ios_fw=""
  local sim_fw=""
  for cand in "${orig_xcf}"/ios-arm64/MoltenVK.framework "${orig_xcf}"/ios-arm64_*/MoltenVK.framework; do
    if [[ -d "${cand}" ]]; then
      ios_fw="${cand}"
      break
    fi
  done
  for cand in "${orig_xcf}"/ios-*simulator*/MoltenVK.framework; do
    if [[ -d "${cand}" ]]; then
      sim_fw="${cand}"
      break
    fi
  done
  if [[ -z "${ios_fw}" || -z "${sim_fw}" ]]; then
    echo "ERROR: MoltenVK.xcframework missing required iOS device/simulator slices" >&2
    exit 1
  fi

  local slim_stage="${WORK_DIR}/moltenvk-slim"
  rm -rf "${slim_stage}"
  mkdir -p "${slim_stage}/ios" "${slim_stage}/sim"
  cp -R "${ios_fw}" "${slim_stage}/ios/MoltenVK.framework"
  cp -R "${sim_fw}" "${slim_stage}/sim/MoltenVK.framework"
  if lipo "${slim_stage}/sim/MoltenVK.framework/MoltenVK" -verify_arch x86_64 2>/dev/null; then
    lipo "${slim_stage}/sim/MoltenVK.framework/MoltenVK" -thin arm64 -output "${slim_stage}/sim/MoltenVK.framework/MoltenVK.arm64"
    mv "${slim_stage}/sim/MoltenVK.framework/MoltenVK.arm64" "${slim_stage}/sim/MoltenVK.framework/MoltenVK"
  fi
  xcodebuild -create-xcframework \
    -framework "${slim_stage}/ios/MoltenVK.framework" \
    -framework "${slim_stage}/sim/MoltenVK.framework" \
    -output "${mvk_root}/MoltenVK.xcframework"

  for subinc in vulkan vk_video MoltenVK; do
    if [[ -d "${orig_inc}/${subinc}" ]]; then
      cp -R "${orig_inc}/${subinc}" "${mvk_root}/include/"
    fi
  done
  rm -rf "${stage_mvk}" "${slim_stage}"
  test -f "${mvk_root}/MoltenVK.xcframework/Info.plist"
  test -f "${mvk_root}/include/vulkan/vulkan.h"
}

fetch_boost_headers() {
  local boost_root="${WORK_DIR}/src/boost_headers"
  if [[ -f "${boost_root}/boost/version.hpp" && -d "${boost_root}/boost/icl" ]]; then
    echo "==> Using existing Boost headers"
    return
  fi
  local info
  info="$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for item in data["shared_dependencies"]:
    if item["name"] == "boost_headers":
        print(item["repo"])
        print(item["sha256"])
        sys.exit(0)
raise SystemExit("boost_headers entry missing from manifest")
PY
)"
  local url expected_sha
  url="$(echo "${info}" | sed -n '1p')"
  expected_sha="$(echo "${info}" | sed -n '2p')"
  local tmp_tar="${WORK_DIR}/boost-1.87.0-b2-nodocs.tar.xz"
  if [[ ! -f "${tmp_tar}" ]]; then
    echo "==> Fetching Boost headers (${url})"
    retry_cmd curl -fsSL -L -C - "${url}" -o "${tmp_tar}"
  else
    echo "==> Using staged Boost archive ${tmp_tar}"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "${tmp_tar}" | awk '{print $1}')"
  if [[ "${actual_sha}" != "${expected_sha}" ]]; then
    echo "ERROR: Boost headers SHA256 mismatch (expected ${expected_sha}, got ${actual_sha})" >&2
    rm -f "${tmp_tar}"
    exit 1
  fi
  rm -rf "${boost_root}"
  mkdir -p "${boost_root}"
  tar -xJf "${tmp_tar}" --strip-components=1 -C "${boost_root}" boost-1.87.0/boost
  rm -f "${tmp_tar}"
  test -f "${boost_root}/boost/version.hpp"
  test -d "${boost_root}/boost/icl"
}

fetch_dynarmic() {
  local info
  info="$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for eng in data["engines"]:
    if eng["id"] == "gal_droid_core":
        for comp in eng.get("companion_repos", []):
            if comp.get("name") == "dynarmic-arm32":
                print(f"MAIN\t{comp['repo']}\t{comp['ref']}")
                for sub in comp.get("submodules", []):
                    sname = "fmt" if sub["name"] == "fmt_dynarmic" else sub["name"]
                    sub_path = sub.get("path") or f"externals/{sname}"
                    print(f"SUB\t{sub_path}\t{sub['repo']}\t{sub['ref']}")
                sys.exit(0)
raise SystemExit("dynarmic-arm32 entry missing from manifest")
PY
)"
  local main_line main_repo main_ref
  main_line="$(echo "${info}" | head -n 1)"
  main_repo="$(echo "${main_line}" | cut -f2)"
  main_ref="$(echo "${main_line}" | cut -f3)"
  clone_dep "dynarmic" "${main_repo}" "${main_ref}"

  local dyn_dir="${WORK_DIR}/src/dynarmic"
  while IFS=$'\t' read -r kind sub_path sub_repo sub_ref; do
    [[ "${kind}" == "SUB" ]] || continue
    local sub_dest="${dyn_dir}/${sub_path}"
    if [[ -d "${sub_dest}/.git" || -f "${sub_dest}/CMakeLists.txt" ]]; then
      echo "==> Using existing dynarmic submodule ${sub_path}"
      continue
    fi
    echo "==> Fetching dynarmic submodule ${sub_path} (${sub_repo} @ ${sub_ref})"
    rm -rf "${sub_dest}"
    git init -q "${sub_dest}"
    git -C "${sub_dest}" remote add origin "${sub_repo}"
    if ! retry_cmd git -C "${sub_dest}" fetch --depth 1 origin "${sub_ref}" 2>/dev/null; then
      rm -rf "${sub_dest}"
      retry_cmd git clone -q "${sub_repo}" "${sub_dest}"
      git -C "${sub_dest}" checkout -q "${sub_ref}"
    else
      git -C "${sub_dest}" checkout -q FETCH_HEAD
    fi
  done <<< "${info}"
}

fetch_icu_data_zip() {
  local icu_in_dir="${WORK_DIR}/src/icu/icu4c/source/data/in"
  local existing_dat
  existing_dat="$(find "${icu_in_dir}" -maxdepth 1 -name 'icudt*.dat' -print -quit 2>/dev/null || true)"
  if [[ -n "${existing_dat}" && -f "${existing_dat}" ]]; then
    echo "==> Using existing ICU binary data archive: $(basename "${existing_dat}")"
    return
  fi
  local url
  url="$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
for item in data["shared_dependencies"]:
    if item["name"] == "icu":
        print(item.get("data_zip_url", ""))
        sys.exit(0)
raise SystemExit("ICU entry missing from manifest")
PY
)"
  if [[ -z "${url}" ]]; then
    echo "ERROR: icu data_zip_url missing from manifest" >&2
    exit 1
  fi
  echo "==> Fetching ICU prebuilt data archive (${url})"
  local tmp_zip="${WORK_DIR}/icu-data-bin.zip"
  curl -fsSL -L "${url}" -o "${tmp_zip}"
  mkdir -p "${icu_in_dir}"
  python3 - "${tmp_zip}" "${icu_in_dir}" <<'PY'
import pathlib, shutil, sys, zipfile
zip_path = pathlib.Path(sys.argv[1])
dest_dir = pathlib.Path(sys.argv[2])
found = False
with zipfile.ZipFile(zip_path, "r") as zf:
    for info in zf.infolist():
        if not info.is_dir() and pathlib.Path(info.filename).name.endswith(".dat"):
            out_file = dest_dir / pathlib.Path(info.filename).name
            with zf.open(info) as src, open(out_file, "wb") as dst:
                shutil.copyfileobj(src, dst)
            print(f"Extracted ICU data archive: {out_file}")
            found = True
if not found:
    raise RuntimeError("No .dat archive found inside ICU data zip")
PY
  rm -f "${tmp_zip}"
}

init_easyrpg_submodules() {
  local erpg_dir="${WORK_DIR}/src/easyrpg_player"
  local sub="builds/libretro/libretro-common"
  if [[ ! -f "${erpg_dir}/${sub}/include/libretro.h" ]]; then
    echo "==> Initializing EasyRPG submodule ${sub}"
    git -C "${erpg_dir}" submodule update --init --depth 1 "${sub}" 2>/dev/null || \
      git -C "${erpg_dir}" submodule update --init "${sub}"
  fi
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

init_yuris_submodules() {
  local yuris_dir="${WORK_DIR}/src/yuris_kernel"
  if [[ -d "${yuris_dir}" && ! -f "${yuris_dir}/yu-emote/Cargo.toml" ]]; then
    echo "==> Initializing yuris-kernel submodule yu-emote"
    retry_cmd git -C "${yuris_dir}" submodule update --init --depth 1 --recursive yu-emote 2>/dev/null || \
      retry_cmd git -C "${yuris_dir}" submodule update --init --recursive yu-emote
  fi
}

while IFS= read -r dep && IFS= read -r repo && IFS= read -r ref; do
  clone_dep "$dep" "$repo" "$ref"
done < <(read_manifest_sources)

init_krkr_submodules
init_easyrpg_submodules
init_yuris_submodules
fetch_angle_ios
fetch_moltenvk_ios
fetch_boost_headers
fetch_dynarmic
fetch_tarball_dep "fribidi" "configure"
fetch_tarball_dep "pixman" "meson.options"
fetch_tarball_dep "libffi" "configure"
fetch_tarball_dep "SDL2_sound" "CMakeLists.txt"
fetch_tarball_dep "ruby" "configure"
fetch_icu_data_zip

echo "==> Applying GalNexus iOS compatibility patches to upstream sources"
python3 "${ROOT_DIR}/Scripts/patch-sdl2-galnexus.py" "${WORK_DIR}/src/SDL2" "${ROOT_DIR}"
python3 "${ROOT_DIR}/Scripts/patch-luajit-ios.py" "${WORK_DIR}/src/LuaJIT"
python3 "${ROOT_DIR}/Scripts/patch-ons-ios.py" "${WORK_DIR}/src/onscripter_yuri"
python3 "${ROOT_DIR}/Scripts/patch-vndc-ios.py" "${WORK_DIR}/src/vnds"
python3 "${ROOT_DIR}/Scripts/patch-krkr-ios.py" "${WORK_DIR}/src/krkrsdl2"
python3 "${ROOT_DIR}/Scripts/patch-cpython-ios.py" "${WORK_DIR}/src/cpython"
python3 "${ROOT_DIR}/Scripts/patch-renpy-ios.py" "${WORK_DIR}/src/pygame_sdl2" "${WORK_DIR}/src/renpy"
python3 "${ROOT_DIR}/Scripts/patch-xsystem35-ios.py" "${WORK_DIR}/src/xsystem35-sdl2"
python3 "${ROOT_DIR}/Scripts/patch-physfs-ios.py" "${WORK_DIR}/src/physfs"
python3 "${ROOT_DIR}/Scripts/patch-ruby-ios.py" "${WORK_DIR}/src/ruby"
python3 "${ROOT_DIR}/Scripts/patch-xsystem4-ios.py" "${WORK_DIR}/src/xsystem4" "${WORK_DIR}/src/libsys4"
python3 "${ROOT_DIR}/Scripts/patch-mkxpz-ios.py" "${WORK_DIR}/src/mkxp_z"
python3 "${ROOT_DIR}/Scripts/patch-artemis-ios.py" "${WORK_DIR}/src/artemis_compat"
python3 "${ROOT_DIR}/Scripts/patch-siglus-ios.py" "${WORK_DIR}/src/siglus_rs"
python3 "${ROOT_DIR}/Scripts/patch-retrowin32-ios.py" "${WORK_DIR}/src/retrowin32"
python3 "${ROOT_DIR}/Scripts/patch-blink-ios.py" "${WORK_DIR}/src/blink"
python3 "${ROOT_DIR}/Scripts/patch-husk-ios.py" "${WORK_DIR}/src/husk"
python3 "${ROOT_DIR}/Scripts/patch-dynarmic-ios.py" "${WORK_DIR}/src/dynarmic"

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

  if ! xcrun nm -m -gU "${lib_path}" > "${tmp_out}" 2>/dev/null; then
    xcrun nm-classic -m -gU "${lib_path}" > "${tmp_out}"
  fi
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

  local nm_bin
  nm_bin="$(xcrun --sdk "${sdk}" --find nm)"

  if [[ -n "${TP_CACHE_DIR}" \
     && -f "${TP_CACHE_DIR}/${slice_name}/lib/libGalSharedDeps.a" \
     && -d "${TP_CACHE_DIR}/${slice_name}/include/SDL2" \
     && -f "${TP_CACHE_DIR}/${slice_name}/include/EGL/egl.h" ]] \
     && "${nm_bin}" "${TP_CACHE_DIR}/${slice_name}/lib/libGalSharedDeps.a" | grep -q 'eglGetPlatformDisplay'; then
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

  # ---- Stage 3: SDL2 (with ANGLE Metal EGL/GLES) + Satellites ----
  mkdir -p "${sysroot}/include"
  for angle_hdr_dir in EGL GLES2 GLES3 KHR; do
    if [[ -d "${WORK_DIR}/src/angle-ios/include/${angle_hdr_dir}" ]]; then
      rm -rf "${sysroot}/include/${angle_hdr_dir}"
      cp -R "${WORK_DIR}/src/angle-ios/include/${angle_hdr_dir}" "${sysroot}/include/${angle_hdr_dir}"
    fi
  done

  cmake -S "${WORK_DIR}/src/SDL2" -B "${bdir}/SDL2" \
    "${common_cmake[@]}" \
    -DSDL_SHARED=OFF \
    -DSDL_STATIC=ON \
    -DSDL_TEST=OFF \
    -DSDL_TESTS=OFF \
    -DSDL_HIDAPI=OFF \
    -DGALNEXUS_COREABI_INCLUDE="${ROOT_DIR}/CoreABI/include" \
    -DGALNEXUS_ANGLE_INCLUDE="${WORK_DIR}/src/angle-ios/include"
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
        --build="${HOST_TRIPLE}" \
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
        --build="${HOST_TRIPLE}" \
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

build_host_icu_once() {
  local icu_host="${WORK_DIR}/build/icu-host"
  local cross_mk="${icu_host}/config/icucross.mk"
  local pkgdata_bin="${icu_host}/bin/pkgdata"
  if [[ -f "${cross_mk}" && -x "${pkgdata_bin}" ]]; then
    echo "==> Reusing existing host ICU tools (${icu_host})"
    return
  fi
  echo "========================================"
  echo "Building Host ICU Tools (for iOS cross-build)"
  echo "========================================"
  rm -rf "${icu_host}"
  mkdir -p "${icu_host}"
  (
    cd "${icu_host}"
    unset SDKROOT IPHONEOS_DEPLOYMENT_TARGET IPHONESIMULATOR_DEPLOYMENT_TARGET
    CC="xcrun --sdk macosx clang -arch ${HOST_ARCH}" \
    CXX="xcrun --sdk macosx clang++ -arch ${HOST_ARCH}" \
    "${WORK_DIR}/src/icu/icu4c/source/configure" \
      --disable-shared \
      --enable-static \
      --disable-extras \
      --disable-icuio \
      --disable-layoutex \
      --disable-tests \
      --disable-samples
    make -j "${NCPU}"
  )
}

build_phase5_thirdparty_for_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="$3"
  local bdir="$4"
  local p5_stage="${bdir}/p5_stage"

  local p5_cache_ok=0
  if [[ -n "${TP_P5_CACHE_DIR}" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libfmt.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libexpat.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libinih.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libpixman-1.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libsndfile.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libicuuc.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libicui18n.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/libicudata.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/liblcf.a" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/cmake/fmt/fmt-config.cmake" \
     && -f "${TP_P5_CACHE_DIR}/${slice_name}/lib/cmake/liblcf/liblcf-config.cmake" ]]; then
    p5_cache_ok=1
  fi

  if [[ "${p5_cache_ok}" -eq 1 ]]; then
    echo "========================================"
    echo "Restoring cached Phase 5 sysroot for ${slice_name}"
    echo "========================================"
    cp -R "${TP_P5_CACHE_DIR}/${slice_name}/lib/." "${sysroot}/lib/"
    cp -R "${TP_P5_CACHE_DIR}/${slice_name}/include/." "${sysroot}/include/"
  else
    local sdk_path cc_bin cxx_bin ar_bin ranlib_bin strip_bin min_flag meson_subsys
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    cc_bin="$(xcrun --sdk "${sdk}" --find clang)"
    cxx_bin="$(xcrun --sdk "${sdk}" --find clang++)"
    ar_bin="$(xcrun --sdk "${sdk}" --find ar)"
    ranlib_bin="$(xcrun --sdk "${sdk}" --find ranlib)"
    strip_bin="$(xcrun --sdk "${sdk}" --find strip)"
    if [[ "${sdk}" == "iphonesimulator" ]]; then
      min_flag="-mios-simulator-version-min=16.0"
      meson_subsys="ios-simulator"
    else
      min_flag="-miphoneos-version-min=16.0"
      meson_subsys="ios"
    fi

    rm -rf "${p5_stage}"
    mkdir -p "${p5_stage}/lib" "${p5_stage}/include"

    echo "========================================"
    echo "Building Phase 5A Deps (fmt, expat, inih, pixman, libsndfile, ICU, liblcf) for ${slice_name}"
    echo "========================================"

    local p5_cmake=(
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
      -DCMAKE_C_FLAGS="-fno-common"
      -DCMAKE_INSTALL_PREFIX="${p5_stage}"
      -DCMAKE_PREFIX_PATH="${p5_stage}"
      -DCMAKE_FIND_ROOT_PATH="${p5_stage}"
      -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
      -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
      -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
    )

    # 1. fmt 11.1.4
    cmake -S "${WORK_DIR}/src/fmt" -B "${bdir}/fmt" \
      "${p5_cmake[@]}" \
      -DBUILD_SHARED_LIBS=OFF \
      -DFMT_DOC=OFF \
      -DFMT_TEST=OFF \
      -DFMT_INSTALL=ON
    cmake --build "${bdir}/fmt" -j "${NCPU}"
    cmake --install "${bdir}/fmt"

    # 2. expat R_2_11_0
    cmake -S "${WORK_DIR}/src/expat/expat" -B "${bdir}/expat" \
      "${p5_cmake[@]}" \
      -DBUILD_SHARED_LIBS=OFF \
      -DEXPAT_SHARED_LIBS=OFF \
      -DEXPAT_BUILD_DOCS=OFF \
      -DEXPAT_BUILD_EXAMPLES=OFF \
      -DEXPAT_BUILD_TESTS=OFF \
      -DEXPAT_BUILD_TOOLS=OFF \
      -DEXPAT_BUILD_PKGCONFIG=OFF
    cmake --build "${bdir}/expat" -j "${NCPU}"
    cmake --install "${bdir}/expat"

    # 3. inih (r62 static C library)
    mkdir -p "${bdir}/inih"
    "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 \
      -fvisibility=hidden -fno-common \
      -DINI_ALLOW_MULTILINE=1 \
      -DINI_ALLOW_INLINE_COMMENTS=1 \
      -DINI_STOP_ON_FIRST_ERROR=0 \
      -c "${WORK_DIR}/src/inih/ini.c" -o "${bdir}/inih/ini.o"
    "${ar_bin}" rcs "${p5_stage}/lib/libinih.a" "${bdir}/inih/ini.o"
    "${ranlib_bin}" "${p5_stage}/lib/libinih.a"
    cp -f "${WORK_DIR}/src/inih/ini.h" "${p5_stage}/include/ini.h"

    # 4. pixman 0.44.2 (Meson static)
    local pixman_cross="${bdir}/pixman-cross.txt"
    cat > "${pixman_cross}" <<MESON
[binaries]
c = '${cc_bin}'
ar = '${ar_bin}'
strip = '${strip_bin}'

[built-in options]
c_args = ['-arch', 'arm64', '-isysroot', '${sdk_path}', '${min_flag}', '-fvisibility=hidden', '-fno-common', '-O2']
c_link_args = ['-arch', 'arm64', '-isysroot', '${sdk_path}', '${min_flag}']

[host_machine]
system = 'darwin'
subsystem = '${meson_subsys}'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
MESON
    rm -rf "${bdir}/pixman"
    meson setup "${bdir}/pixman" "${WORK_DIR}/src/pixman" \
      --cross-file "${pixman_cross}" \
      --prefix="${p5_stage}" \
      --libdir=lib \
      --buildtype=release \
      --default-library=static \
      -Dtests=disabled \
      -Ddemos=disabled \
      -Dgtk=disabled \
      -Dlibpng=disabled \
      -Dopenmp=disabled \
      -Dtls=disabled \
      -Dgnu-inline-asm=disabled \
      -Da64-neon=disabled
    ninja -C "${bdir}/pixman" -j "${NCPU}" install

    # 5. libsndfile 1.2.2 (PCM/WAV/AIFF, zero external GPL deps)
    cmake -S "${WORK_DIR}/src/libsndfile" -B "${bdir}/libsndfile" \
      "${p5_cmake[@]}" \
      -DBUILD_SHARED_LIBS=OFF \
      -DBUILD_PROGRAMS=OFF \
      -DBUILD_EXAMPLES=OFF \
      -DBUILD_TESTING=OFF \
      -DENABLE_EXTERNAL_LIBS=OFF \
      -DENABLE_MPEG=OFF \
      -DENABLE_CPACK=OFF \
      -DINSTALL_MANPAGES=OFF \
      -DINSTALL_PKGCONFIG_MODULE=OFF \
      -DENABLE_PACKAGE_CONFIG=OFF
    cmake --build "${bdir}/libsndfile" -j "${NCPU}"
    cmake --install "${bdir}/libsndfile"

    # 6. ICU 79.1 (static C/C++ + static data archive via host cross-build)
    mkdir -p "${bdir}/icu"
    (
      cd "${bdir}/icu"
      unset MACOSX_DEPLOYMENT_TARGET
      CC="${cc_bin}" \
      CXX="${cxx_bin}" \
      AR="${ar_bin}" \
      RANLIB="${ranlib_bin}" \
      CFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -O2 -fvisibility=hidden -fno-common -DU_STATIC_IMPLEMENTATION" \
      CXXFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -O2 -fvisibility=hidden -fno-common -DU_STATIC_IMPLEMENTATION -std=c++17" \
      ASFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag}" \
      LDFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag}" \
      "${WORK_DIR}/src/icu/icu4c/source/configure" \
        --host=aarch64-apple-darwin \
        --build="${HOST_TRIPLE}" \
        --with-cross-build="${WORK_DIR}/build/icu-host" \
        --prefix="${p5_stage}" \
        --enable-static \
        --disable-shared \
        --disable-dyload \
        --disable-tools \
        --disable-extras \
        --disable-icuio \
        --disable-layoutex \
        --disable-tests \
        --disable-samples \
        --with-data-packaging=static
      make -j "${NCPU}"
      make install
    )

    # Guard against pkgdata assembling icudata without iOS/Simulator min-version flags.
    if ! python3 - "${sdk}" "${p5_stage}/lib/libicudata.a" <<'PY'
import re, subprocess, sys
sdk = sys.argv[1]
allowed = {"2", "IOS"} if sdk == "iphoneos" else {"7", "IOSSIMULATOR"}
out = subprocess.check_output(["xcrun", "otool", "-l", sys.argv[2]], text=True, errors="replace")
found = set(re.findall(r"^\s*platform\s+(\S+)", out, flags=re.M))
if not found or (found - allowed):
    sys.exit(1)
PY
    then
      echo "==> Rebuilding libicudata.a with explicit iOS Mach-O platform flags (${sdk})"
      local icudat_tmp="${bdir}/icu_dat_fix"
      rm -rf "${icudat_tmp}"
      mkdir -p "${icudat_tmp}"
      local dat_file
      dat_file="$(find "${WORK_DIR}/src/icu/icu4c/source/data/in" -maxdepth 1 -name 'icudt*.dat' -print -quit)"
      DYLD_LIBRARY_PATH="${WORK_DIR}/build/icu-host/lib" \
        "${WORK_DIR}/build/icu-host/bin/genccode" \
        -n icudt79_dat -e icudt79 -f icudt79l_dat -d "${icudat_tmp}" "${dat_file}"
      local dat_c
      dat_c="$(find "${icudat_tmp}" -name 'icudt*.c' -print -quit)"
      "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -fno-common \
        -c "${dat_c}" -o "${icudat_tmp}/icudt79l_dat.o"
      rm -f "${p5_stage}/lib/libicudata.a"
      "${ar_bin}" rcs "${p5_stage}/lib/libicudata.a" "${icudat_tmp}/icudt79l_dat.o"
      "${ranlib_bin}" "${p5_stage}/lib/libicudata.a"
    fi

    # 7. liblcf 0.8.1 (uses inih, ICU, expat from p5_stage)
    cmake -S "${WORK_DIR}/src/liblcf" -B "${bdir}/liblcf" \
      "${p5_cmake[@]}" \
      -DCMAKE_CXX_FLAGS="-DU_STATIC_IMPLEMENTATION" \
      -DBUILD_SHARED_LIBS=OFF \
      -DLIBLCF_WITH_INI=ON \
      -DLIBLCF_WITH_ICU=ON \
      -DLIBLCF_WITH_XML=ON \
      -DLIBLCF_ENABLE_TOOLS=OFF \
      -DLIBLCF_ENABLE_TESTS=OFF \
      -DLIBLCF_UPDATE_MIMEDB=OFF \
      -DLIBLCF_ENABLE_INSTALL=ON \
      -DINIH_INCLUDE_DIR="${p5_stage}/include" \
      -DINIH_LIBRARY="${p5_stage}/lib/libinih.a" \
      -DICU_ROOT="${p5_stage}" \
      -DICU_INCLUDE_DIR="${p5_stage}/include" \
      -DICU_UC_LIBRARY="${p5_stage}/lib/libicuuc.a" \
      -DICU_I18N_LIBRARY="${p5_stage}/lib/libicui18n.a" \
      -DICU_DATA_LIBRARY="${p5_stage}/lib/libicudata.a" \
      -DEXPAT_INCLUDE_DIR="${p5_stage}/include" \
      -DEXPAT_LIBRARY="${p5_stage}/lib/libexpat.a"
    cmake --build "${bdir}/liblcf" -j "${NCPU}"
    cmake --install "${bdir}/liblcf"

    # Make exported CMake config files relocatable when cached across workspaces.
    python3 - "${p5_stage}" <<'PY'
import pathlib, sys
stage = pathlib.Path(sys.argv[1])
stage_str = str(stage)
stage_resolved = str(stage.resolve())
for cmake_file in (stage / "lib" / "cmake").rglob("*.cmake"):
    txt = cmake_file.read_text(encoding="utf-8", errors="replace")
    updated = txt.replace(stage_resolved, "${_IMPORT_PREFIX}").replace(stage_str, "${_IMPORT_PREFIX}")
    if updated != txt:
        cmake_file.write_text(updated, encoding="utf-8")
PY

    echo "==> Verifying Phase 5A Mach-O target platforms (${slice_name})"
    python3 - "${sdk}" \
      "${p5_stage}/lib/libfmt.a" \
      "${p5_stage}/lib/libexpat.a" \
      "${p5_stage}/lib/libinih.a" \
      "${p5_stage}/lib/libpixman-1.a" \
      "${p5_stage}/lib/libsndfile.a" \
      "${p5_stage}/lib/libicuuc.a" \
      "${p5_stage}/lib/libicui18n.a" \
      "${p5_stage}/lib/libicudata.a" \
      "${p5_stage}/lib/liblcf.a" <<'PY'
import re, subprocess, sys
sdk = sys.argv[1]
allowed = {"2", "IOS"} if sdk == "iphoneos" else {"7", "IOSSIMULATOR"}
for lib in sys.argv[2:]:
    out = subprocess.check_output(["xcrun", "otool", "-l", lib], text=True, errors="replace")
    found = set(re.findall(r"^\s*platform\s+(\S+)", out, flags=re.M))
    bad = found - allowed
    if not found or bad:
        print(f"ERROR: Phase 5A archive {lib} has wrong/empty Mach-O platform(s) {sorted(found)} for sdk={sdk}", file=sys.stderr)
        sys.exit(1)
print(f"Phase 5A platform audit PASSED for {len(sys.argv)-2} archives ({sdk}).")
PY

    cp -R "${p5_stage}/lib/." "${sysroot}/lib/"
    cp -R "${p5_stage}/include/." "${sysroot}/include/"

    if [[ -n "${TP_P5_CACHE_DIR}" ]]; then
      echo "==> Storing Phase 5A third-party cache snapshot for ${slice_name}"
      rm -rf "${TP_P5_CACHE_DIR}/${slice_name}"
      mkdir -p "${TP_P5_CACHE_DIR}/${slice_name}/lib" "${TP_P5_CACHE_DIR}/${slice_name}/include"
      cp -f \
        "${p5_stage}/lib/libfmt.a" \
        "${p5_stage}/lib/libexpat.a" \
        "${p5_stage}/lib/libinih.a" \
        "${p5_stage}/lib/libpixman-1.a" \
        "${p5_stage}/lib/libsndfile.a" \
        "${p5_stage}/lib/libicuuc.a" \
        "${p5_stage}/lib/libicui18n.a" \
        "${p5_stage}/lib/libicudata.a" \
        "${p5_stage}/lib/liblcf.a" \
        "${TP_P5_CACHE_DIR}/${slice_name}/lib/"
      cp -R "${p5_stage}/lib/cmake" "${TP_P5_CACHE_DIR}/${slice_name}/lib/"
      cp -R "${p5_stage}/include/." "${TP_P5_CACHE_DIR}/${slice_name}/include/"
    fi
  fi

  echo "==> Merging Phase 5A shared libs into libGalSharedDeps.a (${slice_name})"
  merge_static_archives "${sysroot}/lib/libGalSharedDeps.a.phase5" "${bdir}/merge_p5_shared" \
    "${sysroot}/lib/libGalSharedDeps.a" \
    "${sysroot}/lib/libfmt.a" \
    "${sysroot}/lib/libexpat.a" \
    "${sysroot}/lib/libinih.a" \
    "${sysroot}/lib/libpixman-1.a" \
    "${sysroot}/lib/libsndfile.a" \
    "${sysroot}/lib/libicuuc.a" \
    "${sysroot}/lib/libicui18n.a" \
    "${sysroot}/lib/libicudata.a"
  mv -f "${sysroot}/lib/libGalSharedDeps.a.phase5" "${sysroot}/lib/libGalSharedDeps.a"
}

build_phase5b_thirdparty_for_slice() {
  local sdk="$1"
  local slice_name="$2"
  local sysroot="$3"
  local bdir="$4"
  local p5b_stage="${bdir}/p5b_stage"
  local p5b_sysroot="${WORK_DIR}/p5b-sysroot/${slice_name}"

  rm -rf "${p5b_sysroot}"
  mkdir -p "${p5b_sysroot}/lib" "${p5b_sysroot}/include"

  local p5b_cache_ok=0
  if [[ -n "${TP_P5B_CACHE_DIR}" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libturbojpeg.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libcglm.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libffi.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libphysfs.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libopenal.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libSDL2_sound.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libtheoradec.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libtheoraplay.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libyaml.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/libruby.3.3-static.a" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/lib/rbconfig.rb" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/include/ruby-3.3.0/ruby.h" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/include/ruby-3.3.0/aarch64-darwin/ruby/config.h" \
     && -f "${TP_P5B_CACHE_DIR}/${slice_name}/.p5b-extinit-v2" ]]; then
    p5b_cache_ok=1
  fi

  if [[ "${p5b_cache_ok}" -eq 1 ]]; then
    echo "========================================"
    echo "Restoring cached Phase 5B sysroot for ${slice_name}"
    echo "========================================"
    cp -R "${TP_P5B_CACHE_DIR}/${slice_name}/lib/." "${p5b_sysroot}/lib/"
    cp -R "${TP_P5B_CACHE_DIR}/${slice_name}/include/." "${p5b_sysroot}/include/"
  else
    local sdk_path cc_bin cxx_bin ar_bin ranlib_bin strip_bin nm_bin min_flag
    local rust_target dep_target_var
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    cc_bin="$(xcrun --sdk "${sdk}" --find clang)"
    cxx_bin="$(xcrun --sdk "${sdk}" --find clang++)"
    ar_bin="$(xcrun --sdk "${sdk}" --find ar)"
    ranlib_bin="$(xcrun --sdk "${sdk}" --find ranlib)"
    strip_bin="$(xcrun --sdk "${sdk}" --find strip)"
    nm_bin="$(xcrun --sdk "${sdk}" --find nm)"
    if [[ "${sdk}" == "iphonesimulator" ]]; then
      min_flag="-mios-simulator-version-min=16.0"
      rust_target="aarch64-apple-ios-sim"
      dep_target_var="IPHONESIMULATOR_DEPLOYMENT_TARGET"
    else
      min_flag="-miphoneos-version-min=16.0"
      rust_target="aarch64-apple-ios"
      dep_target_var="IPHONEOS_DEPLOYMENT_TARGET"
    fi

    rm -rf "${p5b_stage}"
    mkdir -p "${p5b_stage}/lib/pkgconfig" "${p5b_stage}/include"

    # Shim root pointing shared deps + SDL2 CMake/pkg-config directly at libGalSharedDeps.a
    local p5b_shim_root="${bdir}/p5b_shim_root"
    rm -rf "${p5b_shim_root}"
    mkdir -p "${p5b_shim_root}/lib/cmake/SDL2" "${p5b_shim_root}/lib/pkgconfig"
    ln -sf "${sysroot}/include" "${p5b_shim_root}/include"
    for shim_a in libz.a libssl.a libcrypto.a libogg.a libvorbis.a libvorbisfile.a libSDL2.a libfreetype.a libpng16.a libpng.a libjpeg.a; do
      if [[ -f "${sysroot}/lib/${shim_a}" ]]; then
        ln -sf "${sysroot}/lib/${shim_a}" "${p5b_shim_root}/lib/${shim_a}"
      else
        ln -sf "${sysroot}/lib/libGalSharedDeps.a" "${p5b_shim_root}/lib/${shim_a}"
      fi
    done
    cat > "${p5b_shim_root}/lib/cmake/SDL2/SDL2Config.cmake" <<CMAKE
if(NOT TARGET SDL2::SDL2-static)
  add_library(SDL2::SDL2-static STATIC IMPORTED)
  set_target_properties(SDL2::SDL2-static PROPERTIES
    IMPORTED_LOCATION "${p5b_shim_root}/lib/libSDL2.a"
    INTERFACE_INCLUDE_DIRECTORIES "${sysroot}/include/SDL2;${sysroot}/include"
  )
endif()
if(NOT TARGET SDL2::SDL2)
  add_library(SDL2::SDL2 ALIAS SDL2::SDL2-static)
endif()
set(SDL2_FOUND TRUE)
set(SDL2_INCLUDE_DIRS "${sysroot}/include/SDL2")
set(SDL2_LIBRARIES "${p5b_shim_root}/lib/libSDL2.a")
CMAKE
    for pc_name in zlib openssl libssl libcrypto ogg vorbis vorbisfile sdl2; do
      cat > "${p5b_shim_root}/lib/pkgconfig/${pc_name}.pc" <<PC
prefix=${p5b_shim_root}
libdir=${p5b_shim_root}/lib
includedir=${sysroot}/include

Name: ${pc_name}
Description: GalNexus shared static dependency shim
Version: 1.0.0
Libs: -L${p5b_shim_root}/lib -lGalSharedDeps
Cflags: -I${sysroot}/include -I${sysroot}/include/SDL2
PC
    done

    echo "========================================"
    echo "Building Phase 5B Deps (TurboJPEG, cglm, libffi, PhysFS, OpenAL, SDL2_sound, Theora, YAML, Ruby 3.3+YJIT) for ${slice_name}"
    echo "========================================"

    local p5b_cmake=(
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
      -DCMAKE_C_FLAGS="-fno-common"
      -DCMAKE_CXX_FLAGS="-fno-common"
      -DCMAKE_INSTALL_PREFIX="${p5b_stage}"
      -DCMAKE_PREFIX_PATH="${p5b_stage};${p5b_shim_root};${sysroot}"
      -DCMAKE_FIND_ROOT_PATH="${p5b_stage};${p5b_shim_root};${sysroot}"
      -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
      -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
      -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
    )

    # 1. libturbojpeg.a (kept isolated from libGalSharedDeps.a to avoid collision with libjpeg.a)
    cmake -S "${WORK_DIR}/src/libjpeg-turbo" -B "${bdir}/libturbojpeg" \
      "${p5b_cmake[@]}" \
      -DCMAKE_INSTALL_PREFIX="${bdir}/tj_install" \
      -DENABLE_SHARED=OFF \
      -DENABLE_STATIC=ON \
      -DWITH_TURBOJPEG=ON
    cmake --build "${bdir}/libturbojpeg" -j "${NCPU}"
    cmake --install "${bdir}/libturbojpeg"
    cp -f "${bdir}/tj_install/lib/libturbojpeg.a" "${p5b_stage}/lib/libturbojpeg.a"
    cp -f "${bdir}/tj_install/include/turbojpeg.h" "${p5b_stage}/include/turbojpeg.h"

    # 2. cglm
    cmake -S "${WORK_DIR}/src/cglm" -B "${bdir}/cglm" \
      "${p5b_cmake[@]}" \
      -DCGLM_SHARED=OFF \
      -DCGLM_STATIC=ON \
      -DCGLM_USE_TEST=OFF
    cmake --build "${bdir}/cglm" -j "${NCPU}"
    cmake --install "${bdir}/cglm"

    # 3. libffi
    local ffi_bdir="${bdir}/libffi"
    rm -rf "${ffi_bdir}"
    mkdir -p "${ffi_bdir}"
    (
      cd "${ffi_bdir}"
      unset MACOSX_DEPLOYMENT_TARGET
      CC="${cc_bin}" \
      AR="${ar_bin}" \
      RANLIB="${ranlib_bin}" \
      CFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -O2 -fvisibility=hidden -fno-common" \
      LDFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag}" \
      "${WORK_DIR}/src/libffi/configure" \
        --host=aarch64-apple-darwin \
        --build="${HOST_TRIPLE}" \
        --prefix="${p5b_stage}" \
        --enable-static \
        --disable-shared \
        --disable-docs \
        --disable-multi-os-directory
      make -j "${NCPU}"
      make install
    )
    find "${p5b_stage}/lib" -maxdepth 4 \( -name "ffi.h" -o -name "ffitarget.h" \) -exec cp -f {} "${p5b_stage}/include/" \;

    # 4. PhysFS
    cmake -S "${WORK_DIR}/src/physfs" -B "${bdir}/physfs" \
      "${p5b_cmake[@]}" \
      -DPHYSFS_BUILD_STATIC=ON \
      -DPHYSFS_BUILD_SHARED=OFF \
      -DPHYSFS_BUILD_TEST=OFF \
      -DPHYSFS_BUILD_DOCS=OFF
    cmake --build "${bdir}/physfs" -j "${NCPU}"
    cmake --install "${bdir}/physfs"

    # 5. OpenAL-Soft (SDL2 + Null backends; CoreAudio disabled)
    cmake -S "${WORK_DIR}/src/openal-soft" -B "${bdir}/openal-soft" \
      "${p5b_cmake[@]}" \
      -DLIBTYPE=STATIC \
      -DALSOFT_UTILS=OFF \
      -DALSOFT_EXAMPLES=OFF \
      -DALSOFT_TESTS=OFF \
      -DALSOFT_INSTALL_CONFIG=OFF \
      -DALSOFT_INSTALL_HRTF_DATA=OFF \
      -DALSOFT_INSTALL_AMBDEC_PRESETS=OFF \
      -DALSOFT_INSTALL_EXAMPLES=OFF \
      -DALSOFT_INSTALL_UTILS=OFF \
      -DALSOFT_BACKEND_SDL2=ON \
      -DALSOFT_REQUIRE_SDL2=ON \
      -DALSOFT_BACKEND_COREAUDIO=OFF \
      -DALSOFT_BACKEND_NULL=ON \
      -DSDL2_INCLUDE_DIR="${sysroot}/include/SDL2" \
      -DSDL2_LIBRARY="${p5b_shim_root}/lib/libSDL2.a"
    cmake --build "${bdir}/openal-soft" -j "${NCPU}"
    cmake --install "${bdir}/openal-soft"

    # 6. SDL2_sound
    cmake -S "${WORK_DIR}/src/SDL2_sound" -B "${bdir}/SDL2_sound" \
      "${p5b_cmake[@]}" \
      -DSDLSOUND_BUILD_SHARED=OFF \
      -DSDLSOUND_BUILD_STATIC=ON \
      -DSDLSOUND_BUILD_TEST=OFF \
      -DSDLSOUND_DECODER_MIDI=OFF \
      -DSDLSOUND_DECODER_TIMIDITY=OFF \
      -DSDL2_INCLUDE_DIR="${sysroot}/include/SDL2" \
      -DSDL2_INCLUDE_DIRS="${sysroot}/include/SDL2" \
      -DSDL2_LIBRARY="${p5b_shim_root}/lib/libSDL2.a"
    cmake --build "${bdir}/SDL2_sound" -j "${NCPU}"
    cmake --install "${bdir}/SDL2_sound"
    if [[ ! -f "${p5b_stage}/lib/libSDL2_sound.a" && -f "${p5b_stage}/lib/libSDL2_sound-static.a" ]]; then
      cp -f "${p5b_stage}/lib/libSDL2_sound-static.a" "${p5b_stage}/lib/libSDL2_sound.a"
    fi

    # 7. libtheoradec (direct static C compile of xiph/theora portable decoder sources)
    local theora_bdir="${bdir}/libtheoradec"
    rm -rf "${theora_bdir}"
    mkdir -p "${theora_bdir}" "${p5b_stage}/include/theora"
    local theora_srcs=(
      apiwrapper.c bitpack.c decapiwrapper.c decinfo.c decode.c
      dequant.c fragment.c huffdec.c idct.c info.c internal.c quant.c state.c
    )
    local theora_objs=()
    for tsrc in "${theora_srcs[@]}"; do
      "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 \
        -fvisibility=hidden -fno-common \
        -I"${WORK_DIR}/src/libtheora/include" \
        -I"${WORK_DIR}/src/libtheora/lib" \
        -I"${sysroot}/include" \
        -c "${WORK_DIR}/src/libtheora/lib/${tsrc}" \
        -o "${theora_bdir}/${tsrc%.c}.o"
      theora_objs+=("${theora_bdir}/${tsrc%.c}.o")
    done
    rm -f "${p5b_stage}/lib/libtheoradec.a"
    "${ar_bin}" rcs "${p5b_stage}/lib/libtheoradec.a" "${theora_objs[@]}"
    "${ranlib_bin}" "${p5b_stage}/lib/libtheoradec.a"
    cp -R "${WORK_DIR}/src/libtheora/include/theora/." "${p5b_stage}/include/theora/"

    # 8. theoraplay
    local tp_bdir="${bdir}/theoraplay"
    rm -rf "${tp_bdir}"
    mkdir -p "${tp_bdir}"
    "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 \
      -fvisibility=hidden -fno-common \
      -I"${WORK_DIR}/src/theoraplay" \
      -I"${p5b_stage}/include" \
      -I"${sysroot}/include" \
      -c "${WORK_DIR}/src/theoraplay/theoraplay.c" \
      -o "${tp_bdir}/theoraplay.o"
    rm -f "${p5b_stage}/lib/libtheoraplay.a"
    "${ar_bin}" rcs "${p5b_stage}/lib/libtheoraplay.a" "${tp_bdir}/theoraplay.o"
    "${ranlib_bin}" "${p5b_stage}/lib/libtheoraplay.a"
    cp -f "${WORK_DIR}/src/theoraplay/theoraplay.h" "${p5b_stage}/include/theoraplay.h"

    # 9. libyaml
    cmake -S "${WORK_DIR}/src/libyaml" -B "${bdir}/libyaml" \
      "${p5b_cmake[@]}" \
      -DBUILD_SHARED_LIBS=OFF \
      -DBUILD_TESTING=OFF
    cmake --build "${bdir}/libyaml" -j "${NCPU}"
    cmake --install "${bdir}/libyaml"

    # 10. Static Ruby 3.3.7 + YJIT (ARM64 iOS)
    local ruby_bdir="${bdir}/ruby"
    rm -rf "${ruby_bdir}"
    mkdir -p "${ruby_bdir}"
    local rustc_bin
    rustc_bin="$(command -v rustc)"
    if [[ -z "${rustc_bin}" ]]; then
      echo "ERROR: rustc is required to build Ruby 3.3 YJIT for iOS" >&2
      exit 1
    fi
    (
      cd "${ruby_bdir}"
      env -u MACOSX_DEPLOYMENT_TARGET \
        PKG_CONFIG_LIBDIR="${p5b_stage}/lib/pkgconfig:${p5b_shim_root}/lib/pkgconfig" \
        SDKROOT="${sdk_path}" \
        "${dep_target_var}=16.0" \
        CC="${cc_bin} -arch arm64 -isysroot ${sdk_path} ${min_flag}" \
        CXX="${cxx_bin} -arch arm64 -isysroot ${sdk_path} ${min_flag}" \
        CPP="${cc_bin} -E -arch arm64 -isysroot ${sdk_path} ${min_flag}" \
        AR="${ar_bin}" \
        RANLIB="${ranlib_bin}" \
        STRIP="${strip_bin}" \
        NM="${nm_bin}" \
        RUSTC="${rustc_bin} --target=${rust_target}" \
        CPPFLAGS="-I${p5b_stage}/include -I${sysroot}/include" \
        CFLAGS="-O2 -fno-common -fvisibility=hidden -I${p5b_stage}/include -I${sysroot}/include" \
        LDFLAGS="-arch arm64 -isysroot ${sdk_path} ${min_flag} -L${p5b_stage}/lib -L${p5b_shim_root}/lib" \
        DLDFLAGS="-L${p5b_stage}/lib -L${p5b_shim_root}/lib" \
        ac_cv_func_getentropy=no \
        ac_cv_func_system=no \
        ac_cv_func_fork=no \
        ac_cv_func_vfork=no \
        ac_cv_func_execve=no \
        ac_cv_func_posix_spawn=no \
        ac_cv_func_posix_spawnp=no \
        ac_cv_func_daemon=no \
        ac_cv_func_getattrlist=no \
        ac_cv_func_fgetattrlist=no \
        ac_cv_func_dup3=no \
        ac_cv_func_pipe2=no \
        ac_cv_func_setpgrp_void=yes \
        "${WORK_DIR}/src/ruby/configure" \
          --host=aarch64-apple-darwin \
          --build="${HOST_TRIPLE}" \
          --prefix="${p5b_stage}" \
          --with-os-version-style=none \
          --with-coroutine=arm64 \
          --disable-shared \
          --enable-static \
          --enable-install-static-library \
          --with-static-linked-ext \
          --disable-install-doc \
          --disable-dtrace \
          --without-gmp \
          --disable-rjit \
          --enable-yjit \
          --with-openssl-dir="${p5b_shim_root}" \
          --with-zlib-dir="${p5b_shim_root}" \
          --with-libyaml-dir="${p5b_stage}" \
          --with-libffi-dir="${p5b_stage}" \
          --with-out-ext=dbm,gdbm,readline,win32,win32ole,syslog,pty,-test- || {
          echo "=== Ruby config.log errors ===" >&2
          grep -n -C 4 'error:' "${ruby_bdir}/config.log" | tail -n 80 >&2 || true
          exit 1
        }

      env -u MACOSX_DEPLOYMENT_TARGET \
        PKG_CONFIG_LIBDIR="${p5b_stage}/lib/pkgconfig:${p5b_shim_root}/lib/pkgconfig" \
        SDKROOT="${sdk_path}" \
        "${dep_target_var}=16.0" \
        make -j "${NCPU}" \
          RUSTC="${rustc_bin} --target=${rust_target}" \
          libruby.3.3-static.a exts libencs
      rm -f "${ruby_bdir}/ext/extinit.c" "${ruby_bdir}/ext/extinit.o"
      env -u MACOSX_DEPLOYMENT_TARGET \
        PKG_CONFIG_LIBDIR="${p5b_stage}/lib/pkgconfig:${p5b_shim_root}/lib/pkgconfig" \
        SDKROOT="${sdk_path}" \
        "${dep_target_var}=16.0" \
        make -f exts.mk ext/extinit.o
      if ! grep -q 'Init_zlib' "${ruby_bdir}/ext/extinit.c"; then
        echo "ERROR: Ruby ext/extinit.c missing Init_zlib registration!" >&2
        cat "${ruby_bdir}/ext/extinit.c" >&2 || true
        exit 1
      fi
      env -u MACOSX_DEPLOYMENT_TARGET \
        PKG_CONFIG_LIBDIR="${p5b_stage}/lib/pkgconfig:${p5b_shim_root}/lib/pkgconfig" \
        SDKROOT="${sdk_path}" \
        "${dep_target_var}=16.0" \
        make -j "${NCPU}" enc/encinit.o 2>/dev/null || true

      "${ar_bin}" d "${ruby_bdir}/libruby.3.3-static.a" main.o dmyext.o 2>/dev/null || true
      if [[ -f "${ruby_bdir}/enc/encinit.o" ]]; then
        "${ar_bin}" d "${ruby_bdir}/libruby.3.3-static.a" dmyenc.o 2>/dev/null || true
      fi

      local ruby_extra_objs=()
      for obj_cand in "${ruby_bdir}/ext/extinit.o" "${ruby_bdir}/enc/encinit.o"; do
        if [[ -f "${obj_cand}" ]]; then
          ruby_extra_objs+=("${obj_cand}")
        fi
      done
      if [[ "${#ruby_extra_objs[@]}" -gt 0 ]]; then
        rm -f "${ruby_bdir}/libgal_ruby_initobjs.a"
        "${ar_bin}" rcs "${ruby_bdir}/libgal_ruby_initobjs.a" "${ruby_extra_objs[@]}"
        "${ranlib_bin}" "${ruby_bdir}/libgal_ruby_initobjs.a"
      fi

      local ruby_archives=("${ruby_bdir}/libruby.3.3-static.a")
      if [[ -f "${ruby_bdir}/libgal_ruby_initobjs.a" ]]; then
        ruby_archives+=("${ruby_bdir}/libgal_ruby_initobjs.a")
      fi
      while IFS= read -r a_file; do
        ruby_archives+=("${a_file}")
      done < <(find "${ruby_bdir}/ext" "${ruby_bdir}/enc" -name '*.a' 2>/dev/null | sort)

      merge_static_archives "${p5b_stage}/lib/libruby.3.3-static.a" "${bdir}/merge_ruby" "${ruby_archives[@]}"

      "${nm_bin}" "${p5b_stage}/lib/libruby.3.3-static.a" > "${ruby_bdir}/libruby.nm.txt"
      for req_rsym in _Init_ext _Init_zlib _Init_openssl _Init_psych _rb_yjit_enabled_p; do
        grep -q "${req_rsym}" "${ruby_bdir}/libruby.nm.txt" || {
          echo "ERROR: Required Ruby symbol ${req_rsym} missing from libruby.3.3-static.a" >&2
          exit 1
        }
      done
      if [[ -f "${ruby_bdir}/enc/encinit.o" ]]; then
        grep -q '_Init_encdb' "${ruby_bdir}/libruby.nm.txt" || {
          echo "ERROR: _Init_encdb missing from libruby.3.3-static.a" >&2
          exit 1
        }
      fi

      mkdir -p "${p5b_stage}/include/ruby-3.3.0/aarch64-darwin/ruby"
      cp -R "${WORK_DIR}/src/ruby/include/." "${p5b_stage}/include/ruby-3.3.0/"
      if [[ -d "${ruby_bdir}/.ext/include/aarch64-darwin" ]]; then
        cp -R "${ruby_bdir}/.ext/include/aarch64-darwin/." "${p5b_stage}/include/ruby-3.3.0/aarch64-darwin/"
      elif [[ -d "${ruby_bdir}/.ext/include" ]]; then
        find "${ruby_bdir}/.ext/include" -mindepth 1 -maxdepth 1 -type d ! -name ruby -exec cp -R {}/. "${p5b_stage}/include/ruby-3.3.0/aarch64-darwin/" \;
      fi
      if [[ ! -f "${p5b_stage}/include/ruby-3.3.0/aarch64-darwin/ruby/config.h" ]]; then
        local found_cfg
        found_cfg="$(find "${ruby_bdir}" -name 'config.h' -path '*ruby/config.h' | head -n 1 || true)"
        if [[ -z "${found_cfg}" ]]; then
          echo "ERROR: ruby/config.h not found after Ruby build" >&2
          exit 1
        fi
        cp -f "${found_cfg}" "${p5b_stage}/include/ruby-3.3.0/aarch64-darwin/ruby/config.h"
      fi
      cp -f "${ruby_bdir}/rbconfig.rb" "${p5b_stage}/lib/rbconfig.rb"
    )

    echo "==> Verifying Phase 5B Mach-O target platforms (${slice_name})"
    python3 - "${sdk}" \
      "${p5b_stage}/lib/libturbojpeg.a" \
      "${p5b_stage}/lib/libcglm.a" \
      "${p5b_stage}/lib/libffi.a" \
      "${p5b_stage}/lib/libphysfs.a" \
      "${p5b_stage}/lib/libopenal.a" \
      "${p5b_stage}/lib/libSDL2_sound.a" \
      "${p5b_stage}/lib/libtheoradec.a" \
      "${p5b_stage}/lib/libtheoraplay.a" \
      "${p5b_stage}/lib/libyaml.a" \
      "${p5b_stage}/lib/libruby.3.3-static.a" <<'PY'
import re, subprocess, sys
sdk = sys.argv[1]
allowed = {"2", "IOS"} if sdk == "iphoneos" else {"7", "IOSSIMULATOR"}
for lib in sys.argv[2:]:
    out = subprocess.check_output(["xcrun", "otool", "-l", lib], text=True, errors="replace")
    found = set(re.findall(r"^\s*platform\s+(\S+)", out, flags=re.M))
    bad = found - allowed
    if bad:
        print(f"ERROR: Phase 5B archive {lib} has wrong Mach-O platform(s) {sorted(bad)} for sdk={sdk} (expected {sorted(allowed)})", file=sys.stderr)
        sys.exit(1)
print(f"Phase 5B platform audit PASSED for {len(sys.argv)-2} archives ({sdk}).")
PY

    if [[ -n "${TP_P5B_CACHE_DIR}" ]]; then
      echo "==> Storing Phase 5B cache snapshot for ${slice_name}"
      rm -rf "${TP_P5B_CACHE_DIR}/${slice_name}"
      mkdir -p "${TP_P5B_CACHE_DIR}/${slice_name}/lib" "${TP_P5B_CACHE_DIR}/${slice_name}/include"
      cp -f \
        "${p5b_stage}/lib/libturbojpeg.a" \
        "${p5b_stage}/lib/libcglm.a" \
        "${p5b_stage}/lib/libffi.a" \
        "${p5b_stage}/lib/libphysfs.a" \
        "${p5b_stage}/lib/libopenal.a" \
        "${p5b_stage}/lib/libSDL2_sound.a" \
        "${p5b_stage}/lib/libtheoradec.a" \
        "${p5b_stage}/lib/libtheoraplay.a" \
        "${p5b_stage}/lib/libyaml.a" \
        "${p5b_stage}/lib/libruby.3.3-static.a" \
        "${p5b_stage}/lib/rbconfig.rb" \
        "${TP_P5B_CACHE_DIR}/${slice_name}/lib/"
      cp -R "${p5b_stage}/include/." "${TP_P5B_CACHE_DIR}/${slice_name}/include/"
      touch "${TP_P5B_CACHE_DIR}/${slice_name}/.p5b-extinit-v2"
    fi

    cp -R "${p5b_stage}/lib/." "${p5b_sysroot}/lib/"
    cp -R "${p5b_stage}/include/." "${p5b_sysroot}/include/"
  fi

  # Expose cglm, libffi, and turbojpeg headers into main sysroot for GalCoreXSystem4,
  # while keeping libturbojpeg.a and Ruby/PhysFS/OpenAL/SDL2_sound/theora/yaml strictly isolated.
  if [[ -d "${p5b_sysroot}/include/cglm" ]]; then
    rm -rf "${sysroot}/include/cglm"
    cp -R "${p5b_sysroot}/include/cglm" "${sysroot}/include/cglm"
  fi
  for hdr in ffi.h ffitarget.h turbojpeg.h; do
    if [[ -f "${p5b_sysroot}/include/${hdr}" ]]; then
      cp -f "${p5b_sysroot}/include/${hdr}" "${sysroot}/include/${hdr}"
    fi
  done

  echo "==> Merging Phase 5B shared libs (cglm, libffi) into libGalSharedDeps.a (${slice_name})"
  merge_static_archives "${sysroot}/lib/libGalSharedDeps.a.phase5b" "${bdir}/merge_p5b_shared" \
    "${sysroot}/lib/libGalSharedDeps.a" \
    "${p5b_sysroot}/lib/libcglm.a" \
    "${p5b_sysroot}/lib/libffi.a"
  mv -f "${sysroot}/lib/libGalSharedDeps.a.phase5b" "${sysroot}/lib/libGalSharedDeps.a"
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
  build_phase5_thirdparty_for_slice "${sdk}" "${slice_name}" "${sysroot}" "${bdir}"
  build_phase5b_thirdparty_for_slice "${sdk}" "${slice_name}" "${sysroot}" "${bdir}"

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

  echo "==> Building Phase 5A Cores (XSystem35, EasyRPG, AVG32, RealLive) for ${slice_name}"
  local sdk_path cc_bin ar_bin ranlib_bin min_flag
  sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  cc_bin="$(xcrun --sdk "${sdk}" --find clang)"
  ar_bin="$(xcrun --sdk "${sdk}" --find ar)"
  ranlib_bin="$(xcrun --sdk "${sdk}" --find ranlib)"
  if [[ "${sdk}" == "iphonesimulator" ]]; then
    min_flag="-mios-simulator-version-min=16.0"
  else
    min_flag="-miphoneos-version-min=16.0"
  fi

  # 5A.1: AliceSoft System 3.x (xsystem35-sdl2)
  cmake -S "${ROOT_DIR}/Cores/GalCoreXSystem35" -B "${bdir}/GalCoreXSystem35" "${core_cmake[@]}" \
    -DXSYS35_SRC_DIR="${WORK_DIR}/src/xsystem35-sdl2"
  cmake --build "${bdir}/GalCoreXSystem35" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreXSystem35"

  # 5A.2: EasyRPG Player (static libretro) + GalCoreEasyRPG + liblcf
  local p5_shim_lib="${bdir}/p5_shim_lib"
  mkdir -p "${p5_shim_lib}"
  for base_a in libz.a libpng16.a libfreetype.a libharfbuzz.a libogg.a libvorbis.a libvorbisfile.a; do
    if [[ -f "${sysroot}/lib/${base_a}" ]]; then
      cp -f "${sysroot}/lib/${base_a}" "${p5_shim_lib}/${base_a}"
    else
      ln -sf "${sysroot}/lib/libGalSharedDeps.a" "${p5_shim_lib}/${base_a}"
    fi
  done

  cmake -S "${WORK_DIR}/src/easyrpg_player" -B "${bdir}/easyrpg_player" \
    -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_SYSTEM_PROCESSOR=arm64 \
    -DCMAKE_OSX_SYSROOT="${sdk}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_C_VISIBILITY_PRESET=hidden \
    -DCMAKE_CXX_VISIBILITY_PRESET=hidden \
    -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
    -DCMAKE_C_FLAGS="-fno-common" \
    -DCMAKE_CXX_FLAGS="-DU_STATIC_IMPLEMENTATION" \
    -DCMAKE_PREFIX_PATH="${sysroot}" \
    -DCMAKE_FIND_ROOT_PATH="${sysroot}" \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH \
    -DPLAYER_TARGET_PLATFORM=libretro \
    -DBUILD_SHARED_LIBS=OFF \
    -DPLAYER_BUILD_LIBLCF=OFF \
    -DPLAYER_ENABLE_TESTS=OFF \
    -DPLAYER_WITH_NATIVE_MIDI=OFF \
    -DPLAYER_WITH_MPG123=OFF \
    -DPLAYER_WITH_OPUS=OFF \
    -DPLAYER_WITH_WILDMIDI=OFF \
    -DPLAYER_WITH_FLUIDSYNTH=OFF \
    -DPLAYER_WITH_FLUIDLITE=OFF \
    -DPLAYER_WITH_XMP=OFF \
    -DPLAYER_WITH_LHASA=OFF \
    -DPLAYER_WITH_NLOHMANN_JSON=OFF \
    -DPLAYER_AUDIO_RESAMPLER=OFF \
    -DPLAYER_WITH_FREETYPE=ON \
    -DPLAYER_WITH_HARFBUZZ=ON \
    -DPLAYER_WITH_LIBSNDFILE=ON \
    -DPLAYER_WITH_OGGVORBIS=ON \
    -DPLAYER_ENABLE_FMMIDI=ON \
    -DPLAYER_ENABLE_DRWAV=ON \
    -DZLIB_INCLUDE_DIR="${sysroot}/include" \
    -DZLIB_LIBRARY="${p5_shim_lib}/libz.a" \
    -DPNG_PNG_INCLUDE_DIR="${sysroot}/include" \
    -DPNG_LIBRARY="${p5_shim_lib}/libpng16.a" \
    -DFREETYPE_INCLUDE_DIRS="${sysroot}/include/freetype2" \
    -DFREETYPE_LIBRARY="${p5_shim_lib}/libfreetype.a" \
    -DHARFBUZZ_INCLUDE_DIR="${sysroot}/include/harfbuzz" \
    -DHARFBUZZ_LIBRARY="${p5_shim_lib}/libharfbuzz.a" \
    -DPIXMAN_INCLUDE_DIR="${sysroot}/include/pixman-1" \
    -DPIXMAN_LIBRARY="${sysroot}/lib/libpixman-1.a" \
    -DSNDFILE_INCLUDE_DIR="${sysroot}/include" \
    -DSNDFILE_LIBRARY="${sysroot}/lib/libsndfile.a" \
    -DVORBISFILE_INCLUDE_DIR="${sysroot}/include" \
    -DVORBISFILE_LIBRARY="${p5_shim_lib}/libvorbisfile.a" \
    -DVORBIS_LIBRARY="${p5_shim_lib}/libvorbis.a" \
    -DOGG_LIBRARY="${p5_shim_lib}/libogg.a" \
    -DINIH_INCLUDE_DIR="${sysroot}/include" \
    -DINIH_LIBRARY="${sysroot}/lib/libinih.a" \
    -DICU_ROOT="${sysroot}" \
    -DICU_INCLUDE_DIR="${sysroot}/include" \
    -DICU_UC_LIBRARY="${sysroot}/lib/libicuuc.a" \
    -DICU_I18N_LIBRARY="${sysroot}/lib/libicui18n.a" \
    -DICU_DATA_LIBRARY="${sysroot}/lib/libicudata.a" \
    -DEXPAT_INCLUDE_DIR="${sysroot}/include" \
    -DEXPAT_LIBRARY="${sysroot}/lib/libexpat.a" \
    -Dfmt_DIR="${sysroot}/lib/cmake/fmt" \
    -Dliblcf_DIR="${sysroot}/lib/cmake/liblcf"
  cmake --build "${bdir}/easyrpg_player" --target easyrpg_libretro -j "${NCPU}"

  local easyrpg_lib retro_common_lib
  easyrpg_lib="$(find "${bdir}/easyrpg_player" -maxdepth 2 \( -name 'easyrpg_libretro.a' -o -name 'libeasyrpg_libretro.a' \) -print -quit)"
  retro_common_lib="$(find "${bdir}/easyrpg_player" -name 'libretro_common.a' -print -quit)"
  if [[ -z "${easyrpg_lib}" || ! -f "${easyrpg_lib}" ]]; then
    echo "ERROR: easyrpg_libretro.a not found after build" >&2
    exit 1
  fi
  if [[ -z "${retro_common_lib}" || ! -f "${retro_common_lib}" ]]; then
    echo "ERROR: libretro_common.a not found after build" >&2
    exit 1
  fi

  cmake -S "${ROOT_DIR}/Cores/GalCoreEasyRPG" -B "${bdir}/GalCoreEasyRPG" "${core_cmake[@]}" \
    -DCMAKE_CXX_FLAGS="-DU_STATIC_IMPLEMENTATION" \
    -DEASYRPG_SRC_DIR="${WORK_DIR}/src/easyrpg_player" \
    -DLIBLCF_SRC_DIR="${WORK_DIR}/src/liblcf"
  cmake --build "${bdir}/GalCoreEasyRPG" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreEasyRPG"

  merge_static_archives "${sysroot}/lib/libGalCoreEasyRPG.a.merged" "${bdir}/merge_easyrpg" \
    "${sysroot}/lib/libGalCoreEasyRPG.a" \
    "${easyrpg_lib}" \
    "${retro_common_lib}" \
    "${sysroot}/lib/liblcf.a"
  mv -f "${sysroot}/lib/libGalCoreEasyRPG.a.merged" "${sysroot}/lib/libGalCoreEasyRPG.a"

  # 5A.3 & 5A.4: VisualArt's AVG32 + RealLive (Rust siglus_rs crates + C99 ABI wrappers)
  local rust_target dep_target_var cc_env_var
  if [[ "${sdk}" == "iphonesimulator" ]]; then
    rust_target="aarch64-apple-ios-sim"
    dep_target_var="IPHONESIMULATOR_DEPLOYMENT_TARGET"
    cc_env_var="CC_aarch64_apple_ios_sim"
  else
    rust_target="aarch64-apple-ios"
    dep_target_var="IPHONEOS_DEPLOYMENT_TARGET"
    cc_env_var="CC_aarch64_apple_ios"
  fi

  local rust_target_dir="${bdir}/rust-target"
  env \
    -u MACOSX_DEPLOYMENT_TARGET \
    "SDKROOT=${sdk_path}" \
    "${dep_target_var}=16.0" \
    "${cc_env_var}=${cc_bin}" \
    "BINDGEN_EXTRA_CLANG_ARGS=--sysroot=${sdk_path}" \
    cargo build --release --manifest-path "${ROOT_DIR}/Cores/GalCoreAVG32/Cargo.toml" \
      --target "${rust_target}" --target-dir "${rust_target_dir}"

  env \
    -u MACOSX_DEPLOYMENT_TARGET \
    "SDKROOT=${sdk_path}" \
    "${dep_target_var}=16.0" \
    "${cc_env_var}=${cc_bin}" \
    "BINDGEN_EXTRA_CLANG_ARGS=--sysroot=${sdk_path}" \
    cargo build --release --manifest-path "${ROOT_DIR}/Cores/GalCoreRealLive/Cargo.toml" \
      --target "${rust_target}" --target-dir "${rust_target_dir}"

  mkdir -p "${bdir}/avg32_c" "${bdir}/reallive_c"
  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common -I"${ROOT_DIR}/CoreABI/include" \
    -c "${ROOT_DIR}/Cores/GalCoreAVG32/gal_core_avg32.c" -o "${bdir}/avg32_c/gal_core_avg32.o"
  "${ar_bin}" rcs "${bdir}/avg32_c/libgal_avg32_c.a" "${bdir}/avg32_c/gal_core_avg32.o"
  "${ranlib_bin}" "${bdir}/avg32_c/libgal_avg32_c.a"
  merge_static_archives "${sysroot}/lib/libGalCoreAVG32.a" "${bdir}/merge_avg32" \
    "${bdir}/avg32_c/libgal_avg32_c.a" \
    "${rust_target_dir}/${rust_target}/release/libgal_core_avg32.a"

  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common -I"${ROOT_DIR}/CoreABI/include" \
    -c "${ROOT_DIR}/Cores/GalCoreRealLive/gal_core_reallive.c" -o "${bdir}/reallive_c/gal_core_reallive.o"
  "${ar_bin}" rcs "${bdir}/reallive_c/libgal_reallive_c.a" "${bdir}/reallive_c/gal_core_reallive.o"
  "${ranlib_bin}" "${bdir}/reallive_c/libgal_reallive_c.a"
  merge_static_archives "${sysroot}/lib/libGalCoreRealLive.a" "${bdir}/merge_reallive" \
    "${bdir}/reallive_c/libgal_reallive_c.a" \
    "${rust_target_dir}/${rust_target}/release/libgal_core_reallive.a"

  # 5B.1: AliceSoft System 4.x (xsystem4 + libsys4 + ANGLE Metal GLES3)
  local p5b_sysroot="${WORK_DIR}/p5b-sysroot/${slice_name}"
  cmake -S "${ROOT_DIR}/Cores/GalCoreXSystem4" -B "${bdir}/GalCoreXSystem4" "${core_cmake[@]}" \
    -DXSYS4_SRC_DIR="${WORK_DIR}/src/xsystem4" \
    -DLIBSYS4_SRC_DIR="${WORK_DIR}/src/libsys4"
  cmake --build "${bdir}/GalCoreXSystem4" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreXSystem4"

  merge_static_archives "${sysroot}/lib/libGalCoreXSystem4.a.merged" "${bdir}/merge_xsys4" \
    "${sysroot}/lib/libGalCoreXSystem4.a" \
    "${p5b_sysroot}/lib/libturbojpeg.a"
  mv -f "${sysroot}/lib/libGalCoreXSystem4.a.merged" "${sysroot}/lib/libGalCoreXSystem4.a"

  # 5B.2: RPG Maker XP/VX/VX Ace (mkxp-z + static Ruby 3.3 YJIT + PhysFS + OpenAL + SDL2_sound + Theora)
  cmake -S "${ROOT_DIR}/Cores/GalCoreMkxpZ" -B "${bdir}/GalCoreMkxpZ" "${core_cmake[@]}" \
    -DGAL_P5B_SYSROOT="${p5b_sysroot}" \
    -DMKXPZ_SRC_DIR="${WORK_DIR}/src/mkxp_z"
  cmake --build "${bdir}/GalCoreMkxpZ" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreMkxpZ"

  merge_static_archives "${sysroot}/lib/libGalCoreMkxpZ.a.merged" "${bdir}/merge_mkxpz" \
    "${sysroot}/lib/libGalCoreMkxpZ.a" \
    "${p5b_sysroot}/lib/libruby.3.3-static.a" \
    "${p5b_sysroot}/lib/libphysfs.a" \
    "${p5b_sysroot}/lib/libopenal.a" \
    "${p5b_sysroot}/lib/libSDL2_sound.a" \
    "${p5b_sysroot}/lib/libtheoradec.a" \
    "${p5b_sysroot}/lib/libtheoraplay.a" \
    "${p5b_sysroot}/lib/libyaml.a"
  mv -f "${sysroot}/lib/libGalCoreMkxpZ.a.merged" "${sysroot}/lib/libGalCoreMkxpZ.a"

  # Phase 6A build rev: 1
  # 6A.1: BGI / Ethornell (Cytlan/openbgi ISO C99 + FreeType + Vorbisfile + FFmpeg)
  cmake -S "${ROOT_DIR}/Cores/GalCoreBGI" -B "${bdir}/GalCoreBGI" "${core_cmake[@]}" \
    -DOPENBGI_SRC_DIR="${WORK_DIR}/src/openbgi"
  cmake --build "${bdir}/GalCoreBGI" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreBGI"

  # 6A.2: CatSystem2 (Enginehost-project C11 + KCS VM + FES/CST/HG3 + stb_vorbis)
  cmake -S "${ROOT_DIR}/Cores/GalCoreCatSystem2" -B "${bdir}/GalCoreCatSystem2" "${core_cmake[@]}" \
    -DCS2_SRC_DIR="${WORK_DIR}/src/catsystem2"
  cmake --build "${bdir}/GalCoreCatSystem2" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreCatSystem2"

  # 6A.3: Artemis Engine (SIRENA-Core/artemis-compat C++17 + shared LuaJIT + ANGLE Metal GLES2 + AudioUnit)
  cmake -S "${ROOT_DIR}/Cores/GalCoreArtemis" -B "${bdir}/GalCoreArtemis" "${core_cmake[@]}" \
    -DARTEMIS_SRC_DIR="${WORK_DIR}/src/artemis_compat"
  cmake --build "${bdir}/GalCoreArtemis" -j "${NCPU}"
  cmake --install "${bdir}/GalCoreArtemis"

  merge_static_archives "${sysroot}/lib/libGalCoreArtemis.a.merged" "${bdir}/merge_artemis" \
    "${sysroot}/lib/libGalCoreArtemis.a" \
    "${bdir}/GalCoreArtemis/artemis-build/libartemis_core.a"
  mv -f "${sysroot}/lib/libGalCoreArtemis.a.merged" "${sysroot}/lib/libGalCoreArtemis.a"

  # Phase 6B build rev: 1
  local cxx_bin
  cxx_bin="$(xcrun --sdk "${sdk}" --find clang++)"
  local rust_target_env="${rust_target//-/_}"
  local cxx_env_var="CXX_${rust_target_env}"
  local rust_ar_env="AR_${rust_target_env}"
  local rust_cflags_env="CFLAGS_${rust_target_env}"
  local rust_cxxflags_env="CXXFLAGS_${rust_target_env}"

  # 6B.1: SiglusEngine (xmoezzz/siglus_rs crates/siglus_scene_vm + headless wgpu Metal + C99 ABI wrapper)
  env \
    -u MACOSX_DEPLOYMENT_TARGET \
    "SDKROOT=${sdk_path}" \
    "${dep_target_var}=16.0" \
    "${cc_env_var}=${cc_bin}" \
    "${cxx_env_var}=${cxx_bin}" \
    "${rust_ar_env}=${ar_bin}" \
    "${rust_cflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "${rust_cxxflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "BINDGEN_EXTRA_CLANG_ARGS=--sysroot=${sdk_path}" \
    cargo build --release --manifest-path "${ROOT_DIR}/Cores/GalCoreSiglus/Cargo.toml" \
      --target "${rust_target}" --target-dir "${rust_target_dir}"

  mkdir -p "${bdir}/siglus_c" "${bdir}/yuris_c"
  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common -I"${ROOT_DIR}/CoreABI/include" \
    -c "${ROOT_DIR}/Cores/GalCoreSiglus/gal_core_siglus.c" -o "${bdir}/siglus_c/gal_core_siglus.o"
  "${ar_bin}" rcs "${bdir}/siglus_c/libgal_siglus_c.a" "${bdir}/siglus_c/gal_core_siglus.o"
  "${ranlib_bin}" "${bdir}/siglus_c/libgal_siglus_c.a"
  merge_static_archives "${sysroot}/lib/libGalCoreSiglus.a" "${bdir}/merge_siglus" \
    "${bdir}/siglus_c/libgal_siglus_c.a" \
    "${rust_target_dir}/${rust_target}/release/libgal_core_siglus.a"

  # 6B.2: YU-RIS (NotFaceGUI/yuris-kernel yu-host-ios + C99 ABI wrapper)
  local rust_target_dir_yuris="${bdir}/rust-target-yuris"
  env \
    -u MACOSX_DEPLOYMENT_TARGET \
    "SDKROOT=${sdk_path}" \
    "${dep_target_var}=16.0" \
    "${cc_env_var}=${cc_bin}" \
    "${cxx_env_var}=${cxx_bin}" \
    "${rust_ar_env}=${ar_bin}" \
    "${rust_cflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "${rust_cxxflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "BINDGEN_EXTRA_CLANG_ARGS=--sysroot=${sdk_path}" \
    "CARGO_PROFILE_RELEASE_LTO=thin" \
    "CARGO_PROFILE_RELEASE_STRIP=false" \
    cargo build --release --manifest-path "${WORK_DIR}/src/yuris_kernel/Cargo.toml" \
      -p yu-host-ios --target "${rust_target}" --target-dir "${rust_target_dir_yuris}"

  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common -I"${ROOT_DIR}/CoreABI/include" \
    -I"${WORK_DIR}/src/yuris_kernel/crates/yu-platform/host-ios/include" \
    -c "${ROOT_DIR}/Cores/GalCoreYuris/gal_core_yuris.c" -o "${bdir}/yuris_c/gal_core_yuris.o"
  "${ar_bin}" rcs "${bdir}/yuris_c/libgal_yuris_c.a" "${bdir}/yuris_c/gal_core_yuris.o"
  "${ranlib_bin}" "${bdir}/yuris_c/libgal_yuris_c.a"
  merge_static_archives "${sysroot}/lib/libGalCoreYuris.a" "${bdir}/merge_yuris" \
    "${bdir}/yuris_c/libgal_yuris_c.a" \
    "${rust_target_dir_yuris}/${rust_target}/release/libyu_host_ios.a"

  # Phase 7B build rev: 2
  # 7B: GalWin32Core (evmar/retrowin32 x86-32 HLE + jart/blink ARM64 JIT-First + ANGLE D3D8/9 + KiriKiri DLL bridge)
  local rust_target_dir_win32="${bdir}/rust-target-win32"
  env \
    -u MACOSX_DEPLOYMENT_TARGET \
    "SDKROOT=${sdk_path}" \
    "${dep_target_var}=16.0" \
    "${cc_env_var}=${cc_bin}" \
    "${cxx_env_var}=${cxx_bin}" \
    "${rust_ar_env}=${ar_bin}" \
    "${rust_cflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "${rust_cxxflags_env}=-arch arm64 -isysroot ${sdk_path} ${min_flag} -fvisibility=hidden" \
    "BINDGEN_EXTRA_CLANG_ARGS=--sysroot=${sdk_path}" \
    cargo build --release --manifest-path "${ROOT_DIR}/Cores/GalCoreWin32/Cargo.toml" \
      --target "${rust_target}" --target-dir "${rust_target_dir_win32}"

  mkdir -p "${bdir}/win32_c" "${bdir}/blink_objs"
  local blink_dir="${WORK_DIR}/src/blink"
  local blink_cflags=(-arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -DNDEBUG -std=gnu11 -fvisibility=hidden -fno-common -I"${blink_dir}")
  local blink_srcs=(
    address.c alu.c alu1.c alu2.c alui.c bcd.c bit.c bitscan.c bmi1.c bmi2.c
    breg.c bus.c clmul.c cmpxchg.c cpuid.c crc32.c cvt.c deps.c divmul.c dll.c
    dubble.c errfd.c errno.c fds.c flag.c flags.c fpu.c fspath.c fusion.c
    gal_ios_shims.c high.c instruction.c jit.c jitflush.c legacy.c log.c
    machine.c map.c memory.c memorymalloc.c metal.c mmx.c modrm.c mxcsr.c
    op101.c path.c pml4t.c ppc.c pte32.c random.c rdrand.c reset.c smc.c
    sse.c sse2.c sse41.c sse42.c ssefloat.c ssemov.c stack.c startdir.c
    stats.c string.c throw.c time.c timespec.c uop.c vigna.c x86.c
    x86error.c x87.c x87math.c xadd.c xchg.c xlat.c xmmtype.c
  )
  local blink_objs=()
  for bsrc in "${blink_srcs[@]}"; do
    local bobj="${bdir}/blink_objs/${bsrc%.c}.o"
    if [[ "${bsrc}" == "uop.c" || "${bsrc}" == "x86.c" ]]; then
      "${cc_bin}" "${blink_cflags[@]}" -fno-jump-tables -c "${blink_dir}/blink/${bsrc}" -o "${bobj}"
    else
      "${cc_bin}" "${blink_cflags[@]}" -c "${blink_dir}/blink/${bsrc}" -o "${bobj}"
    fi
    blink_objs+=("${bobj}")
  done

  local angle_inc="${WORK_DIR}/src/angle-ios/include"
  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common \
    -I"${ROOT_DIR}/CoreABI/include" \
    -I"${sysroot}/include" \
    -I"${sysroot}/include/freetype2" \
    -c "${ROOT_DIR}/Cores/GalCoreWin32/gal_core_win32.c" -o "${bdir}/win32_c/gal_core_win32.o"
  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -DNDEBUG -std=gnu11 \
    -fvisibility=hidden -fno-common \
    -I"${ROOT_DIR}/Cores/GalCoreWin32" \
    -I"${blink_dir}" \
    -c "${ROOT_DIR}/Cores/GalCoreWin32/gal_blink_bridge.c" -o "${bdir}/win32_c/gal_blink_bridge.o"
  "${cc_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -std=c99 \
    -fvisibility=hidden -fno-common \
    -I"${angle_inc}" \
    -c "${ROOT_DIR}/Cores/GalCoreWin32/gal_win32_d3d_angle.c" -o "${bdir}/win32_c/gal_win32_d3d_angle.o"

  "${ar_bin}" rcs "${bdir}/win32_c/libgal_win32_c.a" \
    "${bdir}/win32_c/gal_core_win32.o" \
    "${bdir}/win32_c/gal_blink_bridge.o" \
    "${bdir}/win32_c/gal_win32_d3d_angle.o" \
    "${blink_objs[@]}"
  "${ranlib_bin}" "${bdir}/win32_c/libgal_win32_c.a"
  merge_static_archives "${sysroot}/lib/libGalCoreWin32.a" "${bdir}/merge_win32" \
    "${bdir}/win32_c/libgal_win32_c.a" \
    "${rust_target_dir_win32}/${rust_target}/release/libgal_core_win32.a"

  # Phase 8B build rev: 3
  # 8A + 8B: GalCoreDroid (Leviidev/Husk + azahar-emu/dynarmic A32->ARM64 JIT + MoltenVK v1.4.2 + ANGLE Metal)
  echo "==> Building dynarmic (A32 -> ARM64 JIT) for ${slice_name}"
  local boost_inc="${WORK_DIR}/src/boost_headers"
  local dyn_src="${WORK_DIR}/src/dynarmic"
  local dyn_bdir="${bdir}/dynarmic"
  find "${dyn_src}" "${boost_inc}" -exec touch {} + 2>/dev/null || true
  cmake -S "${dyn_src}" -B "${dyn_bdir}" \
    -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_SYSTEM_PROCESSOR=arm64 \
    -DCMAKE_OSX_SYSROOT="${sdk}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_POLICY_DEFAULT_CMP0144=NEW \
    -DCMAKE_C_VISIBILITY_PRESET=hidden \
    -DCMAKE_CXX_VISIBILITY_PRESET=hidden \
    -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
    -DDYNARMIC_FRONTENDS=A32 \
    -DDYNARMIC_TESTS=OFF \
    -DDYNARMIC_USE_BUNDLED_EXTERNALS=ON \
    -DDYNARMIC_USE_PRECOMPILED_HEADERS=OFF \
    -DDYNARMIC_WARNINGS_AS_ERRORS=OFF \
    -DDYNARMIC_ENABLE_CPU_FEATURE_DETECTION=OFF \
    -DCMAKE_C_FLAGS="-fno-common -fvisibility=hidden" \
    -DCMAKE_CXX_FLAGS="-fno-common -fvisibility=hidden -fvisibility-inlines-hidden" \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
    -DBOOST_ROOT="${boost_inc}" \
    -DBoost_INCLUDE_DIR="${boost_inc}" \
    -DBoost_NO_BOOST_CMAKE=ON
  cmake --build "${dyn_bdir}" --target dynarmic -j "${NCPU}"

  local dyn_a mcl_a fmt_a
  dyn_a="$(find "${dyn_bdir}" -name 'libdynarmic.a' -print -quit)"
  mcl_a="$(find "${dyn_bdir}" -name 'libmcl.a' -print -quit)"
  fmt_a="$(find "${dyn_bdir}" -name 'libfmt*.a' -print -quit)"
  if [[ -z "${dyn_a}" || ! -f "${dyn_a}" || -z "${mcl_a}" || ! -f "${mcl_a}" || -z "${fmt_a}" || ! -f "${fmt_a}" ]]; then
    echo "ERROR: Missing dynarmic static archives (${dyn_a}, ${mcl_a}, ${fmt_a})" >&2
    exit 1
  fi

  mkdir -p "${bdir}/droid_objs"
  local husk_tl="${WORK_DIR}/src/husk/src/translation-layer"
  local husk_tln="${WORK_DIR}/src/husk/src/translation-layer-next"
  local mvk_inc="${WORK_DIR}/src/moltenvk-ios/include"
  local droid_common=(
    -arch arm64
    -isysroot "${sdk_path}"
    ${min_flag}
    -O2
    -DNDEBUG
    -fvisibility=hidden
    -fno-common
    -Wno-deprecated-declarations
    -I"${ROOT_DIR}/CoreABI/include"
    -I"${ROOT_DIR}/Cores/GalCoreDroid"
    -I"${sysroot}/include"
    -I"${husk_tl}"
    -I"${husk_tln}"
    -I"${angle_inc}"
    -I"${mvk_inc}"
  )
  local droid_objs=()
  local obj_idx=0
  for dsrc in "${husk_tl}"/*.c "${husk_tln}"/*.c; do
    local dbase
    dbase="$(basename "${dsrc}")"
    if [[ "${dbase}" == "husk-console-host.c" ]]; then
      continue
    fi
    obj_idx=$((obj_idx + 1))
    local dobj="${bdir}/droid_objs/${obj_idx}_${dbase%.c}.o"
    "${cc_bin}" "${droid_common[@]}" -c "${dsrc}" -o "${dobj}"
    droid_objs+=("${dobj}")
  done
  for msrc in "${husk_tln}"/*.m; do
    local mbase
    mbase="$(basename "${msrc}")"
    obj_idx=$((obj_idx + 1))
    local mobj="${bdir}/droid_objs/${obj_idx}_${mbase%.m}.o"
    "${cc_bin}" "${droid_common[@]}" -fobjc-arc -c "${msrc}" -o "${mobj}"
    droid_objs+=("${mobj}")
  done
  local gal_droid_o="${bdir}/droid_objs/gal_core_droid.o"
  "${cc_bin}" "${droid_common[@]}" -std=c99 -c "${ROOT_DIR}/Cores/GalCoreDroid/gal_core_droid.c" -o "${gal_droid_o}"
  droid_objs+=("${gal_droid_o}")

  local gal_dyn_bridge_o="${bdir}/droid_objs/gal_dynarmic_bridge.o"
  "${cxx_bin}" -arch arm64 -isysroot "${sdk_path}" ${min_flag} -O2 -DNDEBUG -std=c++20 \
    -fvisibility=hidden -fvisibility-inlines-hidden -fno-common \
    -I"${ROOT_DIR}/Cores/GalCoreDroid" \
    -I"${dyn_src}/src" \
    -I"${dyn_src}/externals/mcl/include" \
    -I"${dyn_src}/externals/oaknut/include" \
    -I"${dyn_src}/externals/fmt/include" \
    -I"${dyn_src}/externals/robin-map/include" \
    -I"${boost_inc}" \
    -c "${ROOT_DIR}/Cores/GalCoreDroid/gal_dynarmic_bridge.cpp" \
    -o "${gal_dyn_bridge_o}"
  droid_objs+=("${gal_dyn_bridge_o}")

  "${ar_bin}" rcs "${bdir}/droid_objs/libgal_droid_objs.a" "${droid_objs[@]}"
  "${ranlib_bin}" "${bdir}/droid_objs/libgal_droid_objs.a"
  merge_static_archives "${sysroot}/lib/libGalCoreDroid.a" "${bdir}/merge_droid" \
    "${bdir}/droid_objs/libgal_droid_objs.a" \
    "${dyn_a}" \
    "${mcl_a}" \
    "${fmt_a}"

  echo "==> Localizing internal C++ / Rust symbols for native cores (${slice_name})"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreONS.a" "${bdir}/loc_ons" "_gal_core_ons_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/loc_vnds" "_gal_core_vnds_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/loc_krkr" "_gal_core_kirikiri_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreRenPy.a" "${bdir}/loc_renpy" "_gal_core_renpy_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreAVG32.a" "${bdir}/loc_avg32" "_gal_core_avg32_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreRealLive.a" "${bdir}/loc_reallive" "_gal_core_reallive_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreXSystem35.a" "${bdir}/loc_xsys35" "_gal_core_xsystem35_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreEasyRPG.a" "${bdir}/loc_easyrpg" "_gal_core_easyrpg_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreXSystem4.a" "${bdir}/loc_xsys4" "_gal_core_xsystem4_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreMkxpZ.a" "${bdir}/loc_mkxpz" "_gal_core_mkxpz_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreBGI.a" "${bdir}/loc_bgi" "_gal_core_bgi_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreCatSystem2.a" "${bdir}/loc_cs2" "_gal_core_catsystem2_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreArtemis.a" "${bdir}/loc_artemis" "_gal_core_artemis_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreSiglus.a" "${bdir}/loc_siglus" "_gal_core_siglus_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreYuris.a" "${bdir}/loc_yuris" "_gal_core_yuris_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreWin32.a" "${bdir}/loc_win32" "_gal_core_win32_register"
  localize_core_archive "${sdk}" "${sysroot}/lib/libGalCoreDroid.a" "${bdir}/loc_droid" "_gal_core_droid_register"

  echo "==> Auditing exported symbols (${slice_name})"
  check_exported_symbols "${sysroot}/lib/libGalCoreABI.a" "${bdir}/nm_abi.txt" "require_any" "_gal_"
  check_exported_symbols "${sysroot}/lib/libGalCoreONS.a" "${bdir}/nm_ons.txt" "require_any" "_gal_core_ons_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreVNDS.a" "${bdir}/nm_vnds.txt" "require_any" "_gal_core_vnds_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreKiriKiri.a" "${bdir}/nm_krkr.txt" "require_any" "_gal_core_kirikiri_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreRenPy.a" "${bdir}/nm_renpy.txt" "require_any" "_gal_core_renpy_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreAVG32.a" "${bdir}/nm_avg32.txt" "require_any" "_gal_core_avg32_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreRealLive.a" "${bdir}/nm_reallive.txt" "require_any" "_gal_core_reallive_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreXSystem35.a" "${bdir}/nm_xsys35.txt" "require_any" "_gal_core_xsystem35_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreEasyRPG.a" "${bdir}/nm_easyrpg.txt" "require_any" "_gal_core_easyrpg_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreXSystem4.a" "${bdir}/nm_xsys4.txt" "require_any" "_gal_core_xsystem4_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreMkxpZ.a" "${bdir}/nm_mkxpz.txt" "require_any" "_gal_core_mkxpz_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreBGI.a" "${bdir}/nm_bgi.txt" "require_any" "_gal_core_bgi_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreCatSystem2.a" "${bdir}/nm_cs2.txt" "require_any" "_gal_core_catsystem2_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreArtemis.a" "${bdir}/nm_artemis.txt" "require_any" "_gal_core_artemis_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreSiglus.a" "${bdir}/nm_siglus.txt" "require_any" "_gal_core_siglus_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreYuris.a" "${bdir}/nm_yuris.txt" "require_any" "_gal_core_yuris_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreWin32.a" "${bdir}/nm_win32.txt" "require_any" "_gal_core_win32_register"
  check_exported_symbols "${sysroot}/lib/libGalCoreDroid.a" "${bdir}/nm_droid.txt" "require_any" "_gal_core_droid_register"
}

build_host_icu_once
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

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreAVG32.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreAVG32.a" \
  -output "${XCF_DIR}/GalCoreAVG32.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreRealLive.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreRealLive.a" \
  -output "${XCF_DIR}/GalCoreRealLive.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreXSystem35.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreXSystem35.a" \
  -output "${XCF_DIR}/GalCoreXSystem35.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreEasyRPG.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreEasyRPG.a" \
  -output "${XCF_DIR}/GalCoreEasyRPG.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreXSystem4.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreXSystem4.a" \
  -output "${XCF_DIR}/GalCoreXSystem4.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreMkxpZ.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreMkxpZ.a" \
  -output "${XCF_DIR}/GalCoreMkxpZ.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreBGI.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreBGI.a" \
  -output "${XCF_DIR}/GalCoreBGI.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreCatSystem2.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreCatSystem2.a" \
  -output "${XCF_DIR}/GalCoreCatSystem2.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreArtemis.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreArtemis.a" \
  -output "${XCF_DIR}/GalCoreArtemis.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreSiglus.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreSiglus.a" \
  -output "${XCF_DIR}/GalCoreSiglus.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreYuris.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreYuris.a" \
  -output "${XCF_DIR}/GalCoreYuris.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreWin32.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreWin32.a" \
  -output "${XCF_DIR}/GalCoreWin32.xcframework"

xcodebuild -create-xcframework \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64/lib/libGalCoreDroid.a" \
  -library "${PREBUILT_DIR}/sysroot/ios-arm64-simulator/lib/libGalCoreDroid.a" \
  -output "${XCF_DIR}/GalCoreDroid.xcframework"

echo "==> Copying ANGLE Metal & MoltenVK XCFrameworks"
cp -R "${WORK_DIR}/src/angle-ios/libEGL.xcframework" "${XCF_DIR}/libEGL.xcframework"
cp -R "${WORK_DIR}/src/angle-ios/libGLESv2.xcframework" "${XCF_DIR}/libGLESv2.xcframework"
cp -R "${WORK_DIR}/src/moltenvk-ios/MoltenVK.xcframework" "${XCF_DIR}/MoltenVK.xcframework"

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

echo "==> Packing ruby_stdlib.zip (Ruby 3.3.7 stdlib + static ext wrappers + rbconfig.rb)"
python3 - "${WORK_DIR}/src/ruby/lib" \
           "${WORK_DIR}/src/ruby/ext" \
           "${WORK_DIR}/p5b-sysroot/ios-arm64/lib/rbconfig.rb" \
           "${PREBUILT_DIR}/resources/ruby_stdlib.zip" <<'PY'
import pathlib, sys, zipfile

lib_dir = pathlib.Path(sys.argv[1])
ext_dir = pathlib.Path(sys.argv[2])
rbconfig_path = pathlib.Path(sys.argv[3])
out_zip = pathlib.Path(sys.argv[4])
out_zip.parent.mkdir(parents=True, exist_ok=True)

written = set()
def add_file(zf, src, arcname):
    if arcname in written:
        return
    written.add(arcname)
    zf.write(src, arcname)

with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for p in sorted(lib_dir.rglob("*.rb")):
        rel = p.relative_to(lib_dir).as_posix()
        add_file(zf, p, rel)

    for ext_sub in sorted(ext_dir.rglob("lib")):
        if not ext_sub.is_dir():
            continue
        for p in sorted(ext_sub.rglob("*.rb")):
            rel = p.relative_to(ext_sub).as_posix()
            add_file(zf, p, rel)

    if rbconfig_path.exists():
        add_file(zf, rbconfig_path, "rbconfig.rb")

    names = set(zf.namelist())
    required = ["rbconfig.rb", "json.rb", "psych.rb", "uri.rb", "set.rb", "fileutils.rb"]
    missing = [item for item in required if item not in names]
    if missing:
        raise RuntimeError(f"ruby_stdlib.zip missing required entries: {missing}")

print(f"Packed ruby_stdlib.zip ({out_zip.stat().st_size / (1024*1024):.2f} MB, {len(written)} files)")
PY

echo "==> Packing prebuilt tarball"
tar -C "${PREBUILT_DIR}" -czf "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz" xcframeworks resources
ls -lh "${PREBUILT_DIR}/GalNexus-Deps-ios-arm64.tar.gz"
echo "Done building Phase 7A (Tier 1 + GalWin32Core) iOS dependencies and cores."
