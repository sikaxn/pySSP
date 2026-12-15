@echo off
setlocal

set "ROOT_DIR=%~dp0"
set "VERSION_FILE=%ROOT_DIR%version.json"
set "GENERATED_VERSION_DIR=%ROOT_DIR%.build_meta"
set "GENERATED_VERSION_FILE=%GENERATED_VERSION_DIR%\version.json"
set "APP_VERSION=0.0.0"
set "APP_BUILD_ID="
set "APP_BASENAME=pySSP-%APP_VERSION%"
set "APP_EXE_NAME=pySSP"
set "APP_DIST_DIR=%ROOT_DIR%dist\pySSP"
set "APP_VERSIONED_DIR=%ROOT_DIR%dist\%APP_BASENAME%"
set "SPLEETER_CLI_DIR=%ROOT_DIR%dist\spleeter-cli"
set "SPLEETER_CLI_EXE=%SPLEETER_CLI_DIR%\spleeter-cli.exe"
set "SPLEETER_MODEL_INDEX=%SPLEETER_CLI_DIR%\_internal\models\2stems\model.index"
set "PIPENV_IGNORE_VIRTUALENVS=1"
set "PIPENV_VENV_IN_PROJECT=1"
pushd "%ROOT_DIR%"

where pipenv >nul 2>&1
if errorlevel 1 (
    echo [INFO] pipenv not found. Installing with Python launcher...
    py -m pip install --user pipenv
    if errorlevel 1 (
        echo [ERROR] Failed to install pipenv.
        popd
        exit /b 1
    )
)

echo [INFO] Ensuring pipenv uses Python 3.12...
pipenv --python 3.12
if errorlevel 1 (
    echo [ERROR] Could not create/select a Python 3.12 pipenv.
    popd
    exit /b 1
)

set "PY_OK="
for /f %%i in ('pipenv run python -c "import sys; print('ok' if sys.version_info[:2] == (3, 12) else 'bad')"') do set "PY_OK=%%i"
if /I not "%PY_OK%"=="ok" (
    echo [WARN] Existing pipenv is not using Python 3.12. Recreating environment...
    pipenv --rm
    pipenv --python 3.12
    if errorlevel 1 (
        echo [ERROR] Failed to recreate pipenv with Python 3.12.
        popd
        exit /b 1
    )
)

echo [INFO] Installing dependencies from Pipfile.lock/Pipfile...
pipenv install --dev
if errorlevel 1 (
    echo [ERROR] pipenv install failed.
    popd
    exit /b 1
)

if exist "%VERSION_FILE%" (
    if not exist "%GENERATED_VERSION_DIR%" mkdir "%GENERATED_VERSION_DIR%"
    for /f "usebackq tokens=1,2 delims==" %%A in (`pipenv run python scripts\generate_build_version.py --source "%VERSION_FILE%" --output "%GENERATED_VERSION_FILE%"`) do (
        if /I "%%A"=="version" set "APP_VERSION=%%B"
        if /I "%%A"=="build_id" set "APP_BUILD_ID=%%B"
    )
    if not exist "%GENERATED_VERSION_FILE%" (
        echo [ERROR] Failed to generate build metadata version file.
        popd
        exit /b 1
    )
)
set "APP_BASENAME=pySSP-%APP_VERSION%"
set "APP_VERSIONED_DIR=%ROOT_DIR%dist\%APP_BASENAME%"
echo [INFO] Build version: %APP_VERSION%
if defined APP_BUILD_ID echo [INFO] Build id: %APP_BUILD_ID%

if not exist "%SPLEETER_CLI_EXE%" (
    echo [ERROR] Prebuilt spleeter-cli not found at:
    echo [ERROR]   %SPLEETER_CLI_EXE%
    echo [INFO] Build it first with spleeter-cli\build_pyinstaller.bat
    popd
    exit /b 1
)
if not exist "%SPLEETER_MODEL_INDEX%" (
    echo [ERROR] Prebuilt spleeter-cli model not found at:
    echo [ERROR]   %SPLEETER_MODEL_INDEX%
    echo [INFO] Rebuild it with spleeter-cli\build_pyinstaller.bat
    popd
    exit /b 1
)

echo [INFO] Cleaning previous pySSP PyInstaller output...
if exist "%ROOT_DIR%build\pySSP" (
    rmdir /s /q "%ROOT_DIR%build\pySSP"
    if errorlevel 1 (
        echo [ERROR] Failed to remove previous pySSP build work directory.
        popd
        exit /b 1
    )
)
if exist "%APP_DIST_DIR%" (
    rmdir /s /q "%APP_DIST_DIR%"
    if errorlevel 1 (
        echo [ERROR] Failed to remove previous pySSP dist directory.
        popd
        exit /b 1
    )
)

echo [INFO] Building documentation HTML...
if not exist docs\source\conf.py (
    echo [ERROR] docs\source\conf.py not found.
    popd
    exit /b 1
)
pipenv run sphinx-build -b html docs\source docs\build\html
if errorlevel 1 (
    echo [ERROR] Documentation build failed.
    popd
    exit /b 1
)
if not exist docs\build\html\index.html (
    echo [ERROR] Missing docs\build\html\index.html after documentation build.
    popd
    exit /b 1
)

echo [INFO] Building app (no terminal) with PyInstaller...
pipenv run pyinstaller ^
  --noconfirm ^
  --clean ^
  --windowed ^
  --name %APP_EXE_NAME% ^
  --icon "pyssp\assets\app_icon.ico" ^
  --collect-all "pedalboard" ^
  --collect-all "pedalboard_native" ^
  --collect-data "imageio_ffmpeg" ^
  --add-data "pyssp\assets;pyssp\assets" ^
  --add-data "docs\build\html;docs\build\html" ^
  --add-data ".build_meta\version.json;." ^
  main.py
if errorlevel 1 (
    echo [ERROR] PyInstaller GUI build failed.
    popd
    exit /b 1
)

echo [INFO] Adding cleanstart launcher...
(
  echo @echo off
  echo setlocal
  echo set "EXE_DIR=%%~dp0"
  echo "%%EXE_DIR%%pySSP.exe" --cleanstart
  echo exit /b %%ERRORLEVEL%%
) > "%ROOT_DIR%dist\pySSP\pySSP_cleanstart.bat"
if errorlevel 1 (
    echo [ERROR] Failed to create cleanstart launcher.
    popd
    exit /b 1
)

echo [INFO] Adding debug launcher...
(
  echo @echo off
  echo setlocal
  echo set "EXE_DIR=%%~dp0"
  echo "%%EXE_DIR%%pySSP.exe" -debug
  echo exit /b %%ERRORLEVEL%%
) > "%ROOT_DIR%dist\pySSP\pySSP_debug.bat"
if errorlevel 1 (
    echo [ERROR] Failed to create debug launcher.
    popd
    exit /b 1
)

echo [INFO] Bundling prebuilt spleeter-cli payload...
if not exist "%APP_DIST_DIR%\tools" mkdir "%APP_DIST_DIR%\tools"
xcopy "%SPLEETER_CLI_DIR%" "%APP_DIST_DIR%\tools\spleeter-cli\" /E /I /Y >nul
if errorlevel 1 (
    echo [ERROR] Failed to copy spleeter-cli payload into app bundle.
    popd
    exit /b 1
)
if not exist "%APP_DIST_DIR%\tools\spleeter-cli\spleeter-cli.exe" (
    echo [ERROR] spleeter-cli executable is missing from the app bundle.
    popd
    exit /b 1
)
if not exist "%APP_DIST_DIR%\tools\spleeter-cli\_internal\models\2stems\model.index" (
    echo [ERROR] spleeter-cli model is missing from the app bundle.
    popd
    exit /b 1
)

if exist "%APP_VERSIONED_DIR%" (
    rmdir /s /q "%APP_VERSIONED_DIR%"
    if errorlevel 1 (
        echo [ERROR] Failed to remove previous versioned pySSP directory.
        popd
        exit /b 1
    )
)
call :rename_dist_with_retry "%APP_DIST_DIR%" "%APP_BASENAME%" 5 2
if errorlevel 1 (
    popd
    exit /b 1
)

echo.
echo [SUCCESS] Build complete:
echo   %ROOT_DIR%dist\%APP_BASENAME%\pySSP.exe
echo   %ROOT_DIR%dist\%APP_BASENAME%\pySSP_cleanstart.bat
echo   %ROOT_DIR%dist\%APP_BASENAME%\pySSP_debug.bat

popd
exit /b 0

:rename_dist_with_retry
setlocal
set "SOURCE_DIR=%~1"
set "TARGET_NAME=%~2"
set "MAX_ATTEMPTS=%~3"
set "WAIT_SECONDS=%~4"
set /a ATTEMPT=1

:rename_dist_retry
move "%SOURCE_DIR%" "%ROOT_DIR%dist\%TARGET_NAME%" >nul
if not errorlevel 1 (
    endlocal
    exit /b 0
)

echo [WARN] Failed to rename dist folder to versioned name on attempt %ATTEMPT% of %MAX_ATTEMPTS%.
if exist "%ROOT_DIR%scripts\find_locking_processes.ps1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT_DIR%scripts\find_locking_processes.ps1" -Path "%SOURCE_DIR%"
)
if %ATTEMPT% GEQ %MAX_ATTEMPTS% (
    echo [ERROR] Failed to rename dist folder to versioned name after %MAX_ATTEMPTS% attempts.
    endlocal
    exit /b 1
)

echo [INFO] Waiting %WAIT_SECONDS%s before retrying rename...
powershell -NoProfile -Command "Start-Sleep -Seconds %WAIT_SECONDS%"
set /a ATTEMPT+=1
goto :rename_dist_retry
