@echo off
rem Double-click to run Codictionary from this computer (see README).
rem Builds the web app on first run, then starts the server with a phone
rem link and opens the browser. Use --build to rebuild after code changes.
cd /d "%~dp0"
if /i "%~1"=="--build" (
  shift
  if exist build\web\index.html del /q build\web\index.html
)
if not exist build\web\index.html (
  echo Building the web app...
  call flutter build web --release --no-pub || goto :error
)
dart tools\serve.dart --lan --open
goto :eof

:error
echo Build failed.
pause
