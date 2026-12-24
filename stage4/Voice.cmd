@echo off
setlocal
set "PY=C:\Espressif\python_env\idf6.1_py3.11_env\Scripts\python.exe"
"%PY%" -B -X utf8 -u "%~dp0launch.py" %*
set "RESULT=%errorlevel%"
if "%~1"=="" pause
exit /b %RESULT%
