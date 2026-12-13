@echo off
setlocal
cd /d "%~dp0"
if exist ".venv\Scripts\python.exe" goto install

where py >nul 2>nul
if errorlevel 1 goto use_python
py -3 -m venv ".venv"
if errorlevel 1 goto failed
goto install

:use_python
python -m venv ".venv"
if errorlevel 1 goto failed

:install
".venv\Scripts\python.exe" -c "import sys; sys.exit(sys.version_info < (3, 10))"
if errorlevel 1 (
    echo Install Python 3.10 or later, then recreate the .venv folder.
    goto failed
)
".venv\Scripts\python.exe" -m pip install --disable-pip-version-check -r requirements.txt
if errorlevel 1 goto failed
".venv\Scripts\python.exe" run.py
if errorlevel 1 goto failed
exit /b 0

:failed
echo Shiju could not start. Review the message above.
pause
exit /b 1
