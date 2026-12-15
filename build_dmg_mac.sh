#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
BUILD_DIR="${ROOT_DIR}/build/dmg"
STAGE_DIR="${BUILD_DIR}/staging"
TMP_DMG="${BUILD_DIR}/pySSP-temp.dmg"
FINAL_DMG="${BUILD_DIR}/pySSP-final.dmg"
LAYOUT_TEMPLATE="${ROOT_DIR}/packaging/macos/dmg-layout.DS_Store"
APP_VERSION="0.0.0"
OUT_DMG=""
VOL_NAME="pySSP Installer"
BG_MAX_PX="${DMG_BG_MAX_PX:-900}"
ABOUT_SRC=""
ABOUT_RENDERED="${BUILD_DIR}/about.rendered.md"
LICENSE_SRC=""
SLA_XML="${BUILD_DIR}/sla.xml"
MACOS_SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:-}"
MACOS_NOTARY_PROFILE="${MACOS_NOTARY_PROFILE:-}"
VERIFY_ARGS=(--verify --deep --strict)

if [[ -n "${MACOS_SIGN_IDENTITY}" || -n "${MACOS_NOTARY_PROFILE}" ]]; then
  if [[ -z "${MACOS_SIGN_IDENTITY}" || -z "${MACOS_NOTARY_PROFILE}" ]]; then
    echo "[ERROR] Set both MACOS_SIGN_IDENTITY and MACOS_NOTARY_PROFILE for a release DMG."
    exit 1
  fi
  VERIFY_ARGS+=(-R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
fi

required_apps=(
  "pySSP.app"
  "pySSP_cleanstart.app"
  "pySSP_debug.app"
)

verify_app_signature() {
  if ! codesign "${VERIFY_ARGS[@]}" "$1"; then
    echo "[ERROR] Invalid app signature: $1"
    return 1
  fi
}

echo "[INFO] Validating required files..."
for app in "${required_apps[@]}"; do
  if [[ ! -d "${DIST_DIR}/${app}" ]]; then
    echo "[ERROR] Missing app bundle: ${DIST_DIR}/${app}"
    echo "[INFO] Build apps first with: ./build_pyinstaller_mac.sh"
    exit 1
  fi
  if ! verify_app_signature "${DIST_DIR}/${app}"; then
    echo "[INFO] Rebuild the apps with ./build_pyinstaller_mac.sh before packaging."
    exit 1
  fi
done

if [[ ! -f "${ROOT_DIR}/logo.png" ]]; then
  echo "[ERROR] Missing background image: ${ROOT_DIR}/logo.png"
  exit 1
fi

if [[ -f "${ROOT_DIR}/version.json" ]]; then
  APP_VERSION="$(python3 -c 'import json; print(json.load(open("version.json","r",encoding="utf-8")).get("version","0.0.0"))')"
fi
APP_VERSION_SAFE="$(printf '%s' "${APP_VERSION}" | tr -cs '[:alnum:]._-+' '_')"
OUT_DMG="${DIST_DIR}/pySSP-macOS-${APP_VERSION_SAFE}.dmg"

if [[ -f "${ROOT_DIR}/pyssp/assets/about/about.md" ]]; then
  ABOUT_SRC="${ROOT_DIR}/pyssp/assets/about/about.md"
else
  echo "[ERROR] Missing about source file: ${ROOT_DIR}/pyssp/assets/about/about.md"
  exit 1
fi

if [[ -f "${ROOT_DIR}/pyssp/assets/about/license.md" ]]; then
  LICENSE_SRC="${ROOT_DIR}/pyssp/assets/about/license.md"
elif [[ -f "${ROOT_DIR}/LICENSE" ]]; then
  LICENSE_SRC="${ROOT_DIR}/LICENSE"
else
  echo "[ERROR] Missing license source file (expected pyssp/assets/about/license.md or LICENSE)."
  exit 1
fi

mkdir -p "${BUILD_DIR}"
python3 - "${ABOUT_SRC}" "${ABOUT_RENDERED}" "${APP_VERSION}" <<'PY'
import pathlib
import sys

src = pathlib.Path(sys.argv[1])
dst = pathlib.Path(sys.argv[2])
version = sys.argv[3]
text = src.read_text(encoding="utf-8", errors="replace")
dst.write_text(text.replace("{{VERSION}}", version), encoding="utf-8")
PY

echo "[INFO] Preparing DMG staging directory..."
rm -rf "${STAGE_DIR}"
mkdir -p "${STAGE_DIR}/pyssp" "${STAGE_DIR}/.background"

cp -R "${DIST_DIR}/pySSP.app" "${STAGE_DIR}/pyssp/"
cp -R "${DIST_DIR}/pySSP_cleanstart.app" "${STAGE_DIR}/pyssp/"
cp -R "${DIST_DIR}/pySSP_debug.app" "${STAGE_DIR}/pyssp/"
cp "${ABOUT_RENDERED}" "${STAGE_DIR}/about.md"
cp "${LICENSE_SRC}" "${STAGE_DIR}/license.md"

if command -v sips >/dev/null 2>&1; then
  echo "[INFO] Resizing DMG background to max ${BG_MAX_PX}px..."
  sips -Z "${BG_MAX_PX}" "${ROOT_DIR}/logo.png" --out "${STAGE_DIR}/.background/logo.png" >/dev/null
else
  cp "${ROOT_DIR}/logo.png" "${STAGE_DIR}/.background/logo.png"
fi

if [[ -f "${LAYOUT_TEMPLATE}" ]]; then
  echo "[INFO] Using DMG layout template: ${LAYOUT_TEMPLATE}"
  cp "${LAYOUT_TEMPLATE}" "${STAGE_DIR}/.DS_Store"
fi

ln -s /Applications "${STAGE_DIR}/Applications"

cat > "${STAGE_DIR}/INSTALL.txt" <<'EOF'
pySSP macOS install
===================

1. Drag the "pyssp" folder into Applications.
2. Open pySSP.app from the copied folder.

Included apps:
- pySSP.app
- pySSP_cleanstart.app
- pySSP_debug.app

Also included:
- about.md
- license.md
EOF

rm -f "${TMP_DMG}" "${FINAL_DMG}"

size_kb="$(du -sk "${STAGE_DIR}" | awk '{print $1}')"
dmg_size_kb="$((size_kb + 200000))"

echo "[INFO] Creating writable DMG..."
hdiutil create \
  -size "${dmg_size_kb}k" \
  -fs HFS+ \
  -volname "${VOL_NAME}" \
  -srcfolder "${STAGE_DIR}" \
  -format UDRW \
  "${TMP_DMG}" >/dev/null

echo "[INFO] Mounting DMG for Finder layout..."
attach_out="$(hdiutil attach -readwrite -noverify -noautoopen "${TMP_DMG}")"
device="$(echo "${attach_out}" | awk '/^\/dev\// {print $1; exit}')"
mount_point="$(echo "${attach_out}" | awk -F '\t' '/^\/dev\// && $3 ~ /^\// {print $3; exit}')"

if [[ -z "${device}" ]]; then
  echo "[ERROR] Failed to mount DMG."
  exit 1
fi
trap 'hdiutil detach "${device}" >/dev/null 2>&1 || true' EXIT
if [[ ! -d "${mount_point}" ]]; then
  echo "[ERROR] Failed to find the mounted DMG volume."
  exit 1
fi

if [[ ! -s "${mount_point}/.DS_Store" ]]; then
  echo "[INFO] DMG layout template not present in mounted image; asking Finder to create layout metadata..."
  osascript <<EOF
tell application "Finder"
  tell disk "${VOL_NAME}"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {100, 100, 980, 650}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 96
    set text size of opts to 14
    set background picture of opts to file ".background:logo.png"
    set position of item "pyssp" to {180, 300}
    set position of item "Applications" to {740, 300}
    set position of item "INSTALL.txt" to {180, 120}
    set position of item "about.md" to {360, 120}
    set position of item "license.md" to {740, 120}
    close
    open
    update without registering applications
    delay 3
    close
  end tell
end tell
EOF
fi

ds_store_path="${mount_point}/.DS_Store"
for _ in {1..15}; do
  if [[ -s "${ds_store_path}" ]]; then
    break
  fi
  sleep 1
done

if [[ ! -s "${ds_store_path}" ]]; then
  echo "[ERROR] Finder did not persist DMG layout metadata to ${ds_store_path}."
  exit 1
fi

echo "[INFO] Verifying apps on the disk image..."
for app in "${required_apps[@]}"; do
  verify_app_signature "${mount_point}/pyssp/${app}"
done

echo "[INFO] Finalizing DMG..."
sync
hdiutil detach "${device}" >/dev/null
trap - EXIT
hdiutil convert "${TMP_DMG}" -format UDZO -imagekey zlib-level=9 -o "${FINAL_DMG}" >/dev/null
rm -f "${TMP_DMG}"

echo "[INFO] Embedding DMG license agreement resources..."
python3 - "${ABOUT_RENDERED}" "${SLA_XML}" <<'PY'
import base64
import pathlib
import sys

license_path = pathlib.Path(sys.argv[1])
out_xml = pathlib.Path(sys.argv[2])

default_lpic = [
    0x0002, 0x0011, 0x0003, 0x0001, 0x0000, 0x0000, 0x0002, 0x0000,
    0x0008, 0x0003, 0x0000, 0x0001, 0x0004, 0x0000, 0x0004, 0x0005,
    0x0000, 0x000E, 0x0006, 0x0001, 0x0005, 0x0007, 0x0000, 0x0007,
    0x0008, 0x0000, 0x0047, 0x0009, 0x0000, 0x0034, 0x000A, 0x0001,
    0x0035, 0x000B, 0x0001, 0x0020, 0x000C, 0x0000, 0x0011, 0x000D,
    0x0000, 0x005B, 0x0004, 0x0000, 0x0033, 0x000F, 0x0001, 0x000C,
    0x0010, 0x0000, 0x000B, 0x000E, 0x0000,
]
default_menu = [
    "English",
    "Agree",
    "Disagree",
    "Print",
    "Save...",
    'You agree to the License Agreement terms when you click the "Agree" button.',
    "Software License Agreement",
    "This text cannot be saved.  This disk may be full or locked, or the file may be locked.",
    "Unable to print.  Make sure you have selected a printer.",
]

def break_long_line(line: str) -> list[str]:
    max_len = 255
    out = []
    i = 0
    while i < len(line):
        n = min(max_len, len(line) - i)
        if i + n < len(line):
            while n > 0 and line[i + n - 1] != " ":
                n -= 1
        if n == 0:
            raise SystemExit("license contains a token longer than 255 characters")
        out.append(line[i:i+n])
        i += n
    if not line:
        out.append("")
    return out

raw = license_path.read_text(encoding="utf-8", errors="replace")
lines: list[str] = []
for src_line in raw.splitlines():
    lines.extend(break_long_line(src_line))

license_data = bytearray()
for l in lines:
    license_data.extend(l.encode("utf-8"))
    license_data.append(0x0D)
license_data.append(0x0D)

lpic_data = bytearray()
for n in default_lpic:
    lpic_data.extend(n.to_bytes(2, "big"))

menu_data = bytearray()
menu_data.extend(len(default_menu).to_bytes(2, "big"))
for l in default_menu:
    b = l.encode("utf-8")
    if len(b) > 255:
        raise SystemExit("menu line too long for STR# resource")
    menu_data.append(len(b))
    menu_data.extend(b)

def entry(data: bytes, rid: int, name: str) -> str:
    b64 = base64.b64encode(data).decode("ascii")
    return (
        "<dict>"
        "<key>Attributes</key><string>0x0000</string>"
        "<key>Data</key><data>" + b64 + "</data>"
        "<key>ID</key><string>" + str(rid) + "</string>"
        "<key>Name</key><string>" + name + "</string>"
        "</dict>"
    )

license_key = "RTF " if license_path.suffix.lower() == ".rtf" else "TEXT"
xml = (
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
    '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    '<plist version="1.0"><dict>'
    '<key>LPic</key><array>' + entry(bytes(lpic_data), 5000, "") + "</array>"
    '<key>STR#</key><array>' + entry(bytes(menu_data), 5002, "English") + "</array>"
    f"<key>{license_key}</key><array>" + entry(bytes(license_data), 5002, "English") + "</array>"
    "</dict></plist>"
)
out_xml.parent.mkdir(parents=True, exist_ok=True)
out_xml.write_text(xml, encoding="utf-8")
PY

hdiutil udifrez -xml "${SLA_XML}" "FIXME_WHY_IS_THIS_ARGUMENT_NEEDED" "${FINAL_DMG}" >/dev/null
rm -f "${SLA_XML}"

if [[ -n "${MACOS_SIGN_IDENTITY}" ]]; then
  echo "[INFO] Signing and notarizing the release DMG..."
  codesign --sign "${MACOS_SIGN_IDENTITY}" --timestamp --identifier com.pyssp.installer "${FINAL_DMG}"
  xcrun notarytool submit "${FINAL_DMG}" --keychain-profile "${MACOS_NOTARY_PROFILE}" --wait
  xcrun stapler staple "${FINAL_DMG}"
  xcrun stapler validate "${FINAL_DMG}"
else
  echo "[INFO] This DMG is for local testing. GitHub releases require a signed and notarized DMG."
fi
mv -f "${FINAL_DMG}" "${OUT_DMG}"

echo
echo "[SUCCESS] DMG created:"
echo "  ${OUT_DMG}"
