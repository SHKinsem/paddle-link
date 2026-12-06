@echo off
chcp 65001 >nul
cd /d "%~dp0"
rem 桨板曲线网页版：本地开一个网页服务（http://localhost:8010）并用 Edge 打开。窗口开着才能用。
set VENV=D:\Projects\xiao-ota-bridge-20261109\.venv\Scripts\python.exe
if exist "%VENV%" ( "%VENV%" serve.py & goto :eof )
where py >nul 2>nul && ( py -3 serve.py & goto :eof )
where python >nul 2>nul && ( python serve.py & goto :eof )
echo 没找到 Python。请安装 Python 3（python.org）后再双击本文件。
pause
