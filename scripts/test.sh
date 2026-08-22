#!/usr/bin/env bash
# 跑单元测试。
#
# 本机只装了 Command Line Tools（无 Xcode），swift-testing 的 framework 在
# CLT 目录下且 SwiftPM 不会自动去找，`_Testing_Foundation` 交叉导入 overlay
# 在 CLT 里也只有 dylib 没有 swiftmodule，所以这三组 flag 都是必需的。
set -euo pipefail

FW="${SWIFT_TESTING_FRAMEWORKS:-/Library/Developer/CommandLineTools/Library/Developer/Frameworks}"

if [ ! -d "$FW/Testing.framework" ]; then
    echo "[test] ERROR: Testing.framework not found at $FW" >&2
    echo "[test] Set SWIFT_TESTING_FRAMEWORKS to the directory containing it." >&2
    exit 1
fi

exec swift test \
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
    -Xswiftc -F -Xswiftc "$FW" \
    -Xlinker -F -Xlinker "$FW" \
    -Xlinker -rpath -Xlinker "$FW" \
    "$@"
