@echo off
chcp 65001 >nul
rem opview 紅綠燈號誌資料產生工具：雙擊執行，輸出在 out\tw_signals.bin
cd /d "%~dp0"
if not exist .venv (
  echo 建立 Python 虛擬環境...
  py -3 -m venv .venv || python -m venv .venv || (echo 找不到 Python 3.10 以上，請先安裝 & pause & exit /b 1)
  .venv\Scripts\python -m pip install --upgrade pip
  .venv\Scripts\python -m pip install osmium requests || (echo 安裝套件失敗 & pause & exit /b 1)
)
.venv\Scripts\python build_tw_signals.py %*
pause
