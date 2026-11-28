@echo off
cd /d "%~dp0"
python air_mouse_server.py --uninstall %*
pause
