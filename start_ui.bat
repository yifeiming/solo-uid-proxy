@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo Starting solo-uid-proxy Web Console at http://127.0.0.1:18080 ...
python ui\server.py
pause
