#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="${ROOT_DIR}/version.json"
GENERATED_VERSION_DIR="${ROOT_DIR}/.build_meta"
GENERATED_VERSION_FILE="${GENERATED_VERSION_DIR}/version.json"
SPLEETER_CLI_DIR="${ROOT_DIR}/dist/spleeter-cli"
SPLEETER_CLI_EXE="${SPLEETER_CLI_DIR}/spleeter-cli"
SPLEETER_CLI_STASH="${ROOT_DIR}/.build_meta/spleeter-cli-stash"
APP_VERSION="0.0.0"
APP_BUILD_ID=""
PYINSTALLER_ARGS=(--noconfirm --clean --windowed --name pySSP)
SIGN_ARGS=(--force --sign -)
if [[ -n "${MACOS_SIGN_IDENTITY:-}" ]]; then
  PYINSTALLER_ARGS+=(--codesign-identity "${MACOS_SIGN_IDENTITY}")
  SIGN_ARGS=(--force --sign "${MACOS_SIGN_IDENTITY}" --options runtime --timestamp)
fi
export PIPENV_IGNORE_VIRTUALENVS=1
export PIPENV_VENV_IN_PROJECT=1
cd "${ROOT_DIR}"

run_pipenv() {
  if command -v pipenv >/dev/null 2>&1; then
    pipenv "$@"
  else
    python3 -m pipenv "$@"
  fi
}

if ! command -v pipenv >/dev/null 2>&1 && ! python3 -m pipenv --version >/dev/null 2>&1; then
  echo "[INFO] pipenv not found. Installing with python3..."
  python3 -m pip install --user pipenv
fi

echo "[INFO] Ensuring pipenv uses Python 3.12..."
if ! run_pipenv --python 3.12; then
  echo "[ERROR] Could not create/select a Python 3.12 pipenv."
  exit 1
fi

PY_OK="$(run_pipenv run python -c 'import sys; print("ok" if sys.version_info[:2] == (3, 12) else "bad")')"
if [[ "${PY_OK}" != "ok" ]]; then
  echo "[WARN] Existing pipenv is not using Python 3.12. Recreating environment..."
  run_pipenv --rm || true
  if ! run_pipenv --python 3.12; then
    echo "[ERROR] Failed to recreate pipenv with Python 3.12."
    exit 1
  fi
fi

echo "[INFO] Installing dependencies from Pipfile.lock/Pipfile..."
if ! run_pipenv install --dev; then
  echo "[WARN] Locked dependency install failed. Retrying without lock..."
  if ! run_pipenv install --dev --skip-lock; then
    echo "[ERROR] pipenv install failed."
    exit 1
  fi
fi

if [[ -f "${VERSION_FILE}" ]]; then
  mkdir -p "${GENERATED_VERSION_DIR}"
  while IFS='=' read -r key value; do
    if [[ "${key}" == "version" ]]; then
      APP_VERSION="${value}"
    elif [[ "${key}" == "build_id" ]]; then
      APP_BUILD_ID="${value}"
    fi
  done < <(run_pipenv run python scripts/generate_build_version.py --source "${VERSION_FILE}" --output "${GENERATED_VERSION_FILE}")
  if [[ ! -f "${GENERATED_VERSION_FILE}" ]]; then
    echo "[ERROR] Failed to generate build metadata version file."
    exit 1
  fi
fi
echo "[INFO] Build version: ${APP_VERSION}"
if [[ -n "${APP_BUILD_ID}" ]]; then
  echo "[INFO] Build id: ${APP_BUILD_ID}"
fi

if [[ ! -x "${SPLEETER_CLI_EXE}" ]]; then
  printf "[INFO] Prebuilt spleeter-cli not found at %s\n" "${SPLEETER_CLI_EXE}"
  read -r -p "Build spleeter-cli now? [y/N] " BUILD_SPLEETER
  case "${BUILD_SPLEETER}" in
    y|Y|yes|YES)
      if ! "${ROOT_DIR}/spleeter-cli/build_pyinstaller_mac.sh"; then
        echo "[ERROR] Failed to build spleeter-cli."
        exit 1
      fi
      ;;
    *)
      echo "[WARN] Continuing without bundled spleeter-cli."
      ;;
  esac
fi

if [[ -n "${MACOS_SIGN_IDENTITY:-}" && -x "${SPLEETER_CLI_EXE}" ]]; then
  developer_id_requirement='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
  if ! codesign --verify --strict -R="${developer_id_requirement}" "${SPLEETER_CLI_EXE}"; then
    echo "[INFO] Rebuilding spleeter-cli with the Developer ID identity..."
    "${ROOT_DIR}/spleeter-cli/build_pyinstaller_mac.sh"
    codesign --verify --strict -R="${developer_id_requirement}" "${SPLEETER_CLI_EXE}"
  fi
fi

echo "[INFO] Cleaning previous PyInstaller output..."
rm -rf build
rm -rf "${SPLEETER_CLI_STASH}"
if [[ -d "${SPLEETER_CLI_DIR}" ]]; then
  echo "[INFO] Preserving prebuilt spleeter-cli payload..."
  mkdir -p "${GENERATED_VERSION_DIR}"
  mv "${SPLEETER_CLI_DIR}" "${SPLEETER_CLI_STASH}"
fi
find dist -mindepth 1 -maxdepth 1 ! -name 'spleeter-cli' -exec rm -rf {} + 2>/dev/null || true
rm -rf "${SPLEETER_CLI_DIR}"
mkdir -p dist
if [[ -d "${SPLEETER_CLI_STASH}" ]]; then
  mv "${SPLEETER_CLI_STASH}" "${SPLEETER_CLI_DIR}"
fi

echo "[INFO] Building documentation HTML..."
if [[ ! -f "docs/source/conf.py" ]]; then
  echo "[ERROR] docs/source/conf.py not found."
  exit 1
fi
if ! run_pipenv run sphinx-build -b html docs/source docs/build/html; then
  echo "[ERROR] Documentation build failed."
  exit 1
fi
if [[ ! -f "docs/build/html/index.html" ]]; then
  echo "[ERROR] Missing docs/build/html/index.html after documentation build."
  exit 1
fi

if [[ -f "pyssp/assets/app_icon.png" ]] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  TMP_ICONSET="$(mktemp -d)/pyssp.iconset"
  mkdir -p "${TMP_ICONSET}"

  sips -z 16 16 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_16x16.png" >/dev/null
  sips -z 32 32 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_16x16@2x.png" >/dev/null
  sips -z 32 32 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_32x32.png" >/dev/null
  sips -z 64 64 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_32x32@2x.png" >/dev/null
  sips -z 128 128 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_128x128.png" >/dev/null
  sips -z 256 256 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_128x128@2x.png" >/dev/null
  sips -z 256 256 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_256x256.png" >/dev/null
  sips -z 512 512 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_256x256@2x.png" >/dev/null
  sips -z 512 512 pyssp/assets/app_icon.png --out "${TMP_ICONSET}/icon_512x512.png" >/dev/null
  cp pyssp/assets/app_icon.png "${TMP_ICONSET}/icon_512x512@2x.png"

  ICON_PATH="${ROOT_DIR}/build/app_icon.icns"
  mkdir -p "${ROOT_DIR}/build"
  iconutil -c icns "${TMP_ICONSET}" -o "${ICON_PATH}"
  PYINSTALLER_ARGS+=(--icon "${ICON_PATH}")
fi

echo "[INFO] Building app (no terminal) with PyInstaller..."
if ! run_pipenv run pyinstaller \
  "${PYINSTALLER_ARGS[@]}" \
  --collect-all "pedalboard" \
  --collect-all "pedalboard_native" \
  --collect-data "imageio_ffmpeg" \
  --add-data "pyssp/assets:pyssp/assets" \
  --add-data "docs/build/html:docs/build/html" \
  --add-data ".build_meta/version.json:." \
  main.py; then
  echo "[ERROR] PyInstaller GUI build failed."
  exit 1
fi

APP_BUNDLE="${ROOT_DIR}/dist/pySSP.app"
APP_BIN="${APP_BUNDLE}/Contents/MacOS/pySSP"
if [[ ! -x "${APP_BIN}" ]]; then
  echo "[ERROR] Missing app executable: ${APP_BIN}"
  exit 1
fi

if [[ -d "${ROOT_DIR}/dist/pySSP" ]]; then
  echo "[INFO] Removing redundant onedir output (dist/pySSP)..."
  rm -rf "${ROOT_DIR}/dist/pySSP"
fi

if [[ -x "${SPLEETER_CLI_EXE}" ]]; then
  echo "[INFO] Bundling prebuilt spleeter-cli payload..."
  # Keep the frozen helper and its resources together and preserve its runtime lookup path.
  APP_TOOLS_DIR="${APP_BUNDLE}/Contents/Resources/tools"
  mkdir -p "${APP_TOOLS_DIR}"
  cp -R "${SPLEETER_CLI_DIR}" "${APP_TOOLS_DIR}/spleeter-cli"
  # Disk image creation can consume AppleDouble sidecars, so exclude them from the signed payload.
  find "${APP_TOOLS_DIR}/spleeter-cli" -type f -name '._*' -delete
  ln -s ../Resources/tools "${APP_BUNDLE}/Contents/MacOS/tools"
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}"
else
  echo "[WARN] Vocal removal will require building spleeter-cli separately."
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

create_wrapper_app() {
  local app_name="$1"
  local run_arg="$2"
  local bundle_id="$3"
  local launch_mode="${4:-direct}"
  local wrapper_app="${ROOT_DIR}/dist/${app_name}.app"
  local wrapper_exec="${wrapper_app}/Contents/MacOS/${app_name}"
  local wrapper_icon="${wrapper_app}/Contents/Resources/app_icon.icns"
  local main_icon="${APP_BUNDLE}/Contents/Resources/app_icon.icns"

  mkdir -p "${wrapper_app}/Contents/MacOS" "${wrapper_app}/Contents/Resources"

  cat > "${wrapper_app}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key>
  <string>${app_name}</string>
  <key>CFBundleExecutable</key>
  <string>${app_name}</string>
  <key>CFBundleIdentifier</key>
  <string>${bundle_id}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${app_name}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>11.0</string>
</dict>
</plist>
EOF

  cat > "${wrapper_exec}" <<EOF
#!/usr/bin/env bash
set -euo pipefail

DIST_DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")/../../.." && pwd)"
MAIN_APP="\${DIST_DIR}/pySSP.app"
MAIN_BIN="\${MAIN_APP}/Contents/MacOS/pySSP"

if [[ ! -x "\${MAIN_BIN}" ]]; then
  MSG="Required app is missing: \${MAIN_APP}"
  echo "[ERROR] \${MSG}" >&2
  if command -v osascript >/dev/null 2>&1; then
    osascript - "\${MSG}" <<'APPLESCRIPT'
on run argv
  display alert "pySSP launcher error" message (item 1 of argv) as critical
end run
APPLESCRIPT
  fi
  exit 1
fi

if [[ "${launch_mode}" == "terminal" ]]; then
  CMD="\"\${MAIN_BIN}\" ${run_arg}"
  if command -v osascript >/dev/null 2>&1; then
    osascript - "\${CMD}" <<'APPLESCRIPT'
on run argv
  set cmd to item 1 of argv
  tell application "Terminal"
    activate
    do script cmd
  end tell
end run
APPLESCRIPT
    exit 0
  fi
fi

exec "\${MAIN_BIN}" ${run_arg}
EOF

  chmod +x "${wrapper_exec}"
  if [[ -f "${main_icon}" ]]; then
    cp "${main_icon}" "${wrapper_icon}"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string app_icon.icns" "${wrapper_app}/Contents/Info.plist" >/dev/null 2>&1 || true
  fi
  codesign "${SIGN_ARGS[@]}" "${wrapper_app}"
  codesign --verify --deep --strict "${wrapper_app}"
}

echo "[INFO] Adding cleanstart launcher app..."
create_wrapper_app "pySSP_cleanstart" "--cleanstart" "com.pyssp.cleanstart" "direct"

echo "[INFO] Adding debug launcher app..."
create_wrapper_app "pySSP_debug" "-debug" "com.pyssp.debug" "terminal"

echo
echo "[SUCCESS] Build complete:"
echo "  ${ROOT_DIR}/dist/pySSP.app"
if [[ -d "${ROOT_DIR}/dist/pySSP_cleanstart.app" ]]; then
  echo "  ${ROOT_DIR}/dist/pySSP_cleanstart.app"
fi
if [[ -d "${ROOT_DIR}/dist/pySSP_debug.app" ]]; then
  echo "  ${ROOT_DIR}/dist/pySSP_debug.app"
fi
