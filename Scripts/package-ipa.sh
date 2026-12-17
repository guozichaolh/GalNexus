#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <path-to-GalNexus.app> [output-ipa-path]" >&2
  exit 1
fi

APP_PATH="$1"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_IPA="${2:-${ROOT_DIR}/dist/GalNexus-Phase1-unsigned.ipa}"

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
