#!/usr/bin/env bash
# 探针：确认本机 Claude Code 是否会在 statusline 负载里给出 rate_limits。
#
# 背景：Claude Code 把 5h/7d 额度搭在自己推理响应的 anthropic-ratelimit-unified-*
# header 上带回来，再通过 statusline 的 stdin JSON 交给脚本 —— 这条路**零额外请求**。
# 但官方文档写明该字段仅对 Claude.ai 订阅（Pro/Max）、且在本会话发生首次 API 响应后才出现。
#
# 用法（不会改动你的任何配置）：
#   1. 把下面这行加到 ~/.claude/statusline-command.sh 的 `input=$(cat)` 之后：
#        printf '%s' "$input" | /绝对路径/scripts/statusline-probe.sh
#   2. 在 Claude Code 里随便发一条消息，等状态栏刷新
#   3. cat ~/Library/Application\ Support/ClaudeSwapMenu/statusline_usage.json
#
# 有内容 = 这条路在你的账号上可用；文件始终不出现 = 该账号拿不到 rate_limits。
set -euo pipefail

OUT_DIR="$HOME/Library/Application Support/ClaudeSwapMenu"
OUT="$OUT_DIR/statusline_usage.json"

mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR" 2>/dev/null || true

input=$(cat)

# 只留额度字段，绝不落盘任何会话内容 / 路径 / 凭据
printf '%s' "$input" | jq -c '
  {
    five_hour:   .rate_limits.five_hour,
    seven_day:   .rate_limits.seven_day,
    captured_at: (now | floor)
  }
  | select(.five_hour != null or .seven_day != null)
' > "$OUT.tmp" 2>/dev/null || true

if [ -s "$OUT.tmp" ]; then
    mv "$OUT.tmp" "$OUT"
    chmod 600 "$OUT"
else
    # 本次负载没有 rate_limits：保留上一次的结果，不要清空
    rm -f "$OUT.tmp"
fi
