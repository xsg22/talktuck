#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .tools .vendor .build
# 构建底座必须是独立发行的 Python 3.12：Homebrew 的 python@3.12 按构建机系统编译
# （2026-12 实测 minos 27.0 且引用 macOS 27 才导出的 `_dup3`），打进 App 后
# 在 macOS 27 以下系统会 dlopen 失败、worker 以 255 退出（“Qwen语音定稿失败”）。
if [[ -z "${ASR_BUILD_PYTHON:-}" ]]; then
    ASR_BUILD_PYTHON="$(uv python find 3.12 2>/dev/null || true)"
fi
if [[ -z "${ASR_BUILD_PYTHON:-}" ]]; then
    ASR_BUILD_PYTHON="$(command -v python3.12 || command -v python3 || true)"
fi
[[ -n "${ASR_BUILD_PYTHON:-}" ]] || { print -u2 '找不到 Python 3.12 构建底座；请安装 python.org 或 uv 维护的独立版本'; exit 1; }
export ASR_BUILD_PYTHON
print "构建底座：$ASR_BUILD_PYTHON"
python3 Scripts/prepare-asr-runtime.py
xcrun clang++ -std=c++17 -O3 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 \
    -I .vendor/sherpa-runtime/sherpa_onnx/include Native/paraformer-live.cpp \
    -L .vendor/sherpa-runtime/sherpa_onnx/lib -lsherpa-onnx-c-api \
    -Wl,-rpath,@executable_path -framework AudioToolbox -framework CoreFoundation -o .build/paraformer-live
"$ASR_BUILD_PYTHON" Scripts/build-qwen-runtime.py

.tools/asr-venv/bin/python Scripts/collect-asr-licenses.py
