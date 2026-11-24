# cereal（openpilot 紀錄格式定義）

`export_opview_replay.py` 在電腦上讀 rlog / qlog 用（pycapnp）。在 comma 上執行時用 openpilot 自己的，不用這個資料夾。

- `log.capnp`、`custom.capnp`、`deprecated.capnp`、`include/c++.capnp`：openpilot-dp0111pre 的 `cereal/`
- `car.capnp`：opendbc 的 `opendbc/car/car.capnp`（openpilot / sunnypilot 新版）

openpilot、opendbc 都是 MIT 授權。capnp 格式向後相容：其他分支的紀錄只要 opview 用到的欄位編號相同就能讀，
多出來或不認得的欄位會略過。
