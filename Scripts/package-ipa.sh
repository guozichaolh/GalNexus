#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <path-to-GalNexus.app> [output-ipa-path]" >&2
  exit 1
fi

APP_PATH="$1"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_IPA="${2:-${ROOT_DIR}/dist/GalNexus-v1.1.0-unsigned.ipa}"

if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: .app bundle not found at ${APP_PATH}" >&2
  exit 1
fi

APP_NAME="$(basename "${APP_PATH}" .app)"
BIN_PATH="${APP_PATH}/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "ERROR: Main executable missing at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> Verifying Mach-O architecture"
lipo -info "${BIN_PATH}"
if ! lipo -info "${BIN_PATH}" | grep -q "arm64"; then
  echo "ERROR: Expected arm64 Mach-O binary inside ${APP_PATH}" >&2
  exit 1
fi

echo "==> Verifying Info.plist and required production resources"
python3 - "${APP_PATH}" "${ROOT_DIR}/project.yml" <<'PY'
import os
import plistlib
import re
import sys

app = sys.argv[1]
project_yml = sys.argv[2]
with open(project_yml, "r", encoding="utf-8") as yf:
    yml_text = yf.read()
m = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', yml_text)
expected_version = m.group(1) if m else "1.1.0"

plist_path = os.path.join(app, "Info.plist")
if not os.path.isfile(plist_path):
    raise SystemExit(f"ERROR: Missing Info.plist at {plist_path}")

with open(plist_path, "rb") as f:
    info = plistlib.load(f)

def require_eq(key, expected):
    actual = info.get(key)
    if actual != expected:
        raise SystemExit(f"ERROR: Info.plist[{key}] expected {expected!r}, got {actual!r}")

def require_nonempty(key, kind):
    val = info.get(key)
    if not isinstance(val, kind) or len(val) == 0:
        raise SystemExit(f"ERROR: Info.plist[{key}] must be a non-empty {kind.__name__}, got {val!r}")

require_eq("CFBundleIdentifier", "io.galnexus.app")
require_eq("CFBundleShortVersionString", expected_version)
require_nonempty("UILaunchScreen", dict)
require_eq("UIFileSharingEnabled", True)
require_eq("LSSupportsOpeningDocumentsInPlace", True)
require_nonempty("NSLocalNetworkUsageDescription", str)
ats = info.get("NSAppTransportSecurity")
if not isinstance(ats, dict) or ats.get("NSAllowsLocalNetworking") is not True:
    raise SystemExit(f"ERROR: Info.plist[NSAppTransportSecurity][NSAllowsLocalNetworking] must be True, got {ats!r}")
require_nonempty("CFBundleDocumentTypes", list)
require_nonempty("UTImportedTypeDeclarations", list)
require_nonempty("UISupportedInterfaceOrientations", list)

required_paths = [
    "Assets.car",
    "galnexus_web_bridge.js",
    "GalNexusFallbackCJK.ttf",
    "renpy_runtime.zip",
    "ruby_stdlib.zip",
    "Frameworks/libEGL.framework",
    "Frameworks/libGLESv2.framework",
    "Frameworks/MoltenVK.framework",
]
for rel in required_paths:
    full = os.path.join(app, rel)
    if not os.path.exists(full):
        raise SystemExit(f"ERROR: Missing required bundle resource: {full}")

print(f"[PASS] Info.plist ({len(info)} keys) and all required resources verified for v{info['CFBundleShortVersionString']} ({info.get('CFBundleVersion')})")
PY

mkdir -p "$(dirname "${OUT_IPA}")"
OUT_IPA="$(cd "$(dirname "${OUT_IPA}")" && pwd)/$(basename "${OUT_IPA}")"
rm -f "${OUT_IPA}"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

mkdir -p "${STAGE_DIR}/Payload"
cp -R "${APP_PATH}" "${STAGE_DIR}/Payload/"

# Ensure strictly unsigned payload for sideloading signers (SideStore / AltStore / TrollStore / LiveContainer)
rm -rf "${STAGE_DIR}/Payload/${APP_NAME}.app/_CodeSignature"
rm -rf "${STAGE_DIR}/Payload/${APP_NAME}.app/Frameworks/"*.framework/_CodeSignature

(
  cd "${STAGE_DIR}"
  zip -qry "${OUT_IPA}" Payload
)

shasum -a 256 "${OUT_IPA}" > "${OUT_IPA}.sha256"
ls -lh "${OUT_IPA}" "${OUT_IPA}.sha256"
cat "${OUT_IPA}.sha256"
