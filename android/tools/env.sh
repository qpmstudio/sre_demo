#!/bin/bash
# Android 工具链环境：路径相对本文件所在目录推导，避免硬编码用户名/宿主路径。
# 用法：source 本文件，或用 -- 由 start-emulator-limited.sh 自动 source。
_TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
_ANDROID_ROOT="$(cd "$_TOOLS_DIR/.." && pwd)"

export JAVA_HOME="$_ANDROID_ROOT/jdk"
export ANDROID_HOME="$_ANDROID_ROOT/sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_USER_HOME="$_ANDROID_ROOT/home/.android"
export HOME="$_ANDROID_ROOT/home"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
export SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --no_https --proxy=http --proxy_host=127.0.0.1 --proxy_port=8899"
