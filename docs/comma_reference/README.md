# comma 端參考實作（opview v2.0.14 時點）

說明見上層的 `OPVIEW_PORTING_zh-TW.md`。這裡的檔案是**對照用**，不要整檔覆蓋到其他分支。

| 檔案 | 原始位置 | 分支 |
|---|---|---|
| `sunnypilot/webrtcd.py` | `openpilot/system/webrtc/webrtcd.py` | Candy0707/openpilot `test`（libdatachannel） |
| `sunnypilot/test_opview.py` | `openpilot/system/webrtc/tests/test_opview.py` | 同上 |
| `sunnypilot/opviewd.py` | `openpilot/sunnypilot/opview/opviewd.py` | 同上 |
| `dragonpilot/webrtcd.py` | `system/webrtc/webrtcd.py` | herizon1054/openpilot `dp0111pre`（aiortc） |

注意：`dragonpilot/webrtcd.py` 的雷達點只用 `p.measured` 過濾，請改用 `sunnypilot/webrtcd.py` 的寫法（整筆沒有 measured 時不過濾），見移植指南 6.1。
