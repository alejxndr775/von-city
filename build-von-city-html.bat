@echo off
rem Compile Von City into a single self-contained HTML file.
rem Uses the local Godot editor + godot_inline_html.py (Web preset, threads off).
rem Usage:
rem   build-von-city-html.bat [extra args passed to godot_inline_html.py]
rem   build-von-city-html.bat --debug
rem   build-von-city-html.bat --zopfli   (slow, ~0.5 MiB smaller; needs: pip install zopfli)
rem   build-von-city-html.bat --help
setlocal
cd /d "%~dp0"

rem ---- Locate Python ----
set "PYTHON=python"
where python >nul 2>nul
if errorlevel 1 (
    set "PYTHON=py -3"
    where py >nul 2>nul
    if errorlevel 1 (
        echo ERROR: Python 3 was not found in PATH. Install it from https://www.python.org/downloads/
        exit /b 1
    )
)

rem ---- Locate Godot (prefer the exe shipped next to this bat) ----
set "GODOT="
if exist "%~dp0Godot_v4.7.2-stable_win64.exe" set "GODOT=%~dp0Godot_v4.7.2-stable_win64.exe"
if defined GODOT_EXE set "GODOT=%GODOT_EXE%"
if defined GODOT goto :have_godot
where godot >nul 2>nul
if errorlevel 1 (
    echo ERROR: Godot not found. Put Godot_v4.7.2-stable_win64.exe next to this bat,
    echo        or add godot to PATH, or set GODOT_EXE env var.
    exit /b 1
)
for /f "delims=" %%G in ('where godot') do if not defined GODOT set "GODOT=%%G"
:have_godot

if not exist "%~dp0godot_inline_html.py" (
    echo ERROR: godot_inline_html.py not found next to this bat.
    exit /b 1
)
if not exist "%~dp0project.godot" (
    echo ERROR: project.godot not found. Run this bat from the Von City project folder.
    exit /b 1
)

echo Building Von City single-file HTML...
echo   Project: %~dp0
echo   Godot:   %GODOT%
echo   Preset:  Web
echo   Output:  %~dp0von-city.html
echo.

%PYTHON% "%~dp0godot_inline_html.py" --project "%~dp0." --preset "Web" --godot "%GODOT%" --output "%~dp0von-city.html" %*
if %ERRORLEVEL% neq 0 (
    echo.
    echo BUILD FAILED with exit code %ERRORLEVEL%.
    exit /b %ERRORLEVEL%
)

echo.
echo Done: "%~dp0von-city.html"
echo Open it in a browser (double-click, or: start von-city.html).
endlocal
