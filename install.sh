#!/bin/bash
# Install or update TitleTab from the latest GitHub release:
#   curl -fsSL https://raw.githubusercontent.com/lideming/TitleTab/main/install.sh | bash
# TITLETAB_URL and TITLETAB_DIR override the download and the target folder.
set -euo pipefail

main() {
  local url=${TITLETAB_URL:-https://github.com/lideming/TitleTab/releases/latest/download/TitleTab.zip}
  # Certificate that signs the releases; forks need their own.
  local cert=ebe779f3f5f28eccd88c5ae1d97d7ee9883d9214
  local major minor dir app
  IFS=. read -r major minor _ <<< "$(sw_vers -productVersion).0"
  [ "$major" -ge 14 ] || { echo "需要 macOS 14 及以上"; exit 1; }

  # Update in place, so there is never a second copy.
  if [ -n "${TITLETAB_DIR:-}" ]; then dir=$TITLETAB_DIR
  elif [ -d "$HOME/Applications/TitleTab.app" ]; then dir=$HOME/Applications
  elif [ -w /Applications ]; then dir=/Applications
  else dir=$HOME/Applications; fi
  app=$dir/TitleTab.app

  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "下载 TitleTab…"
  curl -fL --progress-bar -o "$tmp/t.zip" "$url"
  ditto -x -k "$tmp/t.zip" "$tmp"
  codesign --verify --strict -R="identifier \"local.titletab\" and certificate leaf = H\"$cert\"" "$tmp/TitleTab/TitleTab.app" \
    || { echo "签名校验失败，没有安装"; exit 1; }

  # Permissions granted to a copy signed with another certificate no longer count, but would
  # still show as allowed. Clear TitleTab's own entries so they can be granted again.
  if [ -d "$app" ] && ! codesign --verify -R="certificate leaf = H\"$cert\"" "$app" 2>/dev/null; then
    echo "签名证书已更换，需要重新授权一次（预览用的录屏权限也是）"
    tccutil reset Accessibility local.titletab >/dev/null 2>&1 || true
    tccutil reset ScreenCapture local.titletab >/dev/null 2>&1 || true
  fi

  mkdir -p "$dir"
  pkill -f "$app/Contents/MacOS/TitleTab" && sleep 1 || true
  rm -rf "$app"
  ditto "$tmp/TitleTab/TitleTab.app" "$app"
  echo "已安装到 $app"
  open "$app"

  # Asked of the app itself: permission belongs to it, not to this terminal.
  open -n -W -o "$tmp/status" "$app" --args --trusted
  if grep -q true "$tmp/status"; then
    echo "授权仍然有效，可以直接使用。"
    return
  fi
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
  echo
  echo "最后一步需要你手动授权（系统不允许脚本代劳），已打开设置页面："
  if [ "$major" -gt 27 ] || { [ "$major" -eq 27 ] && [ "$minor" -ge 3 ]; }; then
    echo "  点 + 添加 TitleTab（在 Recently Requested 里，或到 $dir 选择），"
    echo "  然后选 Override System Protections。"
  else
    echo "  在列表里打开 TitleTab 的开关。"
  fi
  echo "授权后自动生效，按 ⌘Tab 使用。装有 AltTab 等同类工具请先退出。"
}

main
