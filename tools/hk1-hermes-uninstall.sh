#!/usr/bin/env bash
# =============================================================================
# Hermes Agent 卸载脚本 —— Armbian / HK1 Box 专用
#
#   用法:
#     bash hk1-hermes-uninstall.sh --dry-run     # 只看会删什么，不动手
#     bash hk1-hermes-uninstall.sh -y            # 直接卸载（先自动备份）
#
#   只删 Hermes 自己的东西；moOde / mpd / 音频栈完全不碰。
# =============================================================================
set -uo pipefail

ASSUME_YES=0
DRY=0
for a in "$@"; do
  case "$a" in
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY=1 ;;
    -h|--help)    sed -n '2,12p' "$0"; exit 0 ;;
  esac
done

C_OK=$'\033[36m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_OFF=$'\033[0m'
log()  { printf '%s==>%s %s\n' "$C_OK"   "$C_OFF" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_WARN" "$C_OFF" "$*"; }
die()  { printf '%s[x]%s %s\n' "$C_ERR"  "$C_OFF" "$*"; exit 1; }
run()  { if [ "$DRY" = 1 ]; then printf '    would: %s\n' "$*"; else "$@"; fi; }

[ "$(id -u)" = 0 ] || die "请用 root 运行（HK1 上就是 root）"

LAUNCHERS=(/usr/local/bin/hermes /usr/local/bin/hermes-agent /usr/local/bin/hermes-acp
           /usr/local/bin/hermes-web-ui /usr/local/bin/hermes-studio-mcp
           /usr/local/bin/hermes-web-ui-mcp /usr/local/bin/ekko-studio
           /usr/local/bin/ekko-studio-mcp /usr/local/bin/ekko-studio-web
           /usr/bin/hermes /usr/bin/hermes-agent /usr/bin/hermes-acp)
TREES=(/usr/local/lib/hermes-agent /root/.hermes /opt/hermes-agent /root/hermes-agent)
NODE_LINKS=(/usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx)

# ---- 1. 盘点 ----
log "盘点已安装的组件"
found_tree=0
for p in "${TREES[@]}"; do
  [ -e "$p" ] && { found_tree=1; printf '    目录  %-32s %s\n' "$p" "$(du -sh "$p" 2>/dev/null | cut -f1)"; }
done
for p in "${LAUNCHERS[@]}"; do [ -e "$p" ] && printf '    启动器 %s\n' "$p"; done
for p in "${NODE_LINKS[@]}"; do
  [ -L "$p" ] && printf '    软链   %-24s -> %s\n' "$p" "$(readlink "$p")"
done

units_sys=$(systemctl list-unit-files --no-legend --no-pager 'hermes*' 'run-*hermes*' 2>/dev/null | awk '{print $1}')
units_user=$(XDG_RUNTIME_DIR=/run/user/0 systemctl --user list-unit-files --no-legend --no-pager 'hermes*' 2>/dev/null | awk '{print $1}')
for u in $units_sys;  do printf '    系统服务 %s\n' "$u"; done
for u in $units_user; do printf '    用户服务 %s\n' "$u"; done
[ -d /root/.config/systemd/user ] && for f in /root/.config/systemd/user/hermes*; do
  [ -e "$f" ] && printf '    用户单元文件 %s\n' "$f"
done

if [ "$found_tree" = 0 ]; then
  warn "没找到 Hermes 安装目录，可能已经卸载过了；继续做收尾清理。"
fi

# ---- 2. 确认 ----
if [ "$ASSUME_YES" != 1 ] && [ "$DRY" != 1 ]; then
  echo
  warn "以上内容会全部删除（/root/.hermes 会先备份成 tar.gz）。"
  read -r -p "确认继续？输入 yes 回车: " ans
  [ "$ans" = "yes" ] || die "已取消，什么都没改"
fi

# ---- 3. 备份用户数据 ----
if [ -d /root/.hermes ]; then
  ts=$(date +%Y%m%d-%H%M%S)
  bak="/root/hermes-backup-${ts}.tar.gz"
  log "备份配置/技能/记忆/session 到 $bak"
  if [ "$DRY" = 1 ]; then
    printf '    would: tar -czf %s -C /root/.hermes <配置类文件>\n' "$bak"
  else
    tar -czf "$bak" -C /root/.hermes \
      $(cd /root/.hermes 2>/dev/null && ls -d config.yaml .env SOUL.md auth.json state.db \
        skills memories cron profiles sessions 2>/dev/null) 2>/dev/null
    [ -s "$bak" ] && log "备份完成: $(du -h "$bak" | cut -f1)" || warn "备份为空（可能没装过配置），继续"
  fi
fi

# ---- 4. 停服务 ----
log "停止 Hermes 进程与服务"
for u in $units_user; do
  run env XDG_RUNTIME_DIR=/run/user/0 systemctl --user stop "$u" 2>/dev/null
  run env XDG_RUNTIME_DIR=/run/user/0 systemctl --user disable "$u" 2>/dev/null
done
for u in $units_sys; do
  run systemctl stop "$u" 2>/dev/null
  run systemctl disable "$u" 2>/dev/null
done
run pkill -f '/hermes-agent/' 2>/dev/null
run pkill -f 'hermes webapp' 2>/dev/null
run pkill -f 'hermes gateway' 2>/dev/null
run pkill -f 'hermes-tunnel' 2>/dev/null
[ "$DRY" = 1 ] || sleep 2
run fuser -k 9120/tcp 2>/dev/null
for f in /etc/systemd/system/hermes*.service /etc/systemd/system/hermes*.timer; do
  [ -e "$f" ] && { log "删除单元 $f"; run rm -f "$f"; }
done
run rm -rf /etc/systemd/system/hermes.service.d
run systemctl daemon-reload 2>/dev/null
run systemctl reset-failed 2>/dev/null
if [ -d /root/.config/systemd/user ]; then
  for f in /root/.config/systemd/user/hermes*; do
    [ -e "$f" ] && { log "删除用户单元 $f"; run rm -f "$f"; }
  done
  run env XDG_RUNTIME_DIR=/run/user/0 systemctl --user daemon-reload 2>/dev/null
fi

# ---- 5. 删启动器与安装树 ----
log "删除启动器"
for p in "${LAUNCHERS[@]}"; do
  [ -e "$p" ] || [ -L "$p" ] && { run rm -f "$p"; }
done
log "删除 node/npm/npx 软链（只在它们指向 Hermes 自带 node 时）"
for p in "${NODE_LINKS[@]}"; do
  if [ -L "$p" ] && readlink "$p" | grep -q '\.hermes'; then run rm -f "$p"; fi
done
log "删除安装目录"
for p in "${TREES[@]}"; do
  [ -e "$p" ] && { log "  rm -rf $p"; run rm -rf "$p"; }
done

# ---- 6. 收尾 ----
log "清理缓存与残留"
[ -d /root/.local/share/uv/tools/browser-use ] && {
  [ -d /root/.hermes ] || run rm -rf /root/.local/share/uv/tools/browser-use; }
run rm -rf /root/.cache/hermes /tmp/hermes* 2>/dev/null
if crontab -l 2>/dev/null | grep -qi hermes; then
  warn "crontab 里有 hermes 相关任务："
  crontab -l 2>/dev/null | grep -i hermes | sed 's/^/    /'
  [ "$DRY" = 1 ] || { crontab -l 2>/dev/null | grep -vi hermes | crontab -; log "已移除 crontab 中的 hermes 行"; }
fi
if grep -n 'hermes' /root/.bashrc /root/.profile 2>/dev/null | grep -qv '^$'; then
  warn "shell 启动文件里还有 hermes 字样（不影响使用，需要的话手动删）："
  grep -n 'hermes' /root/.bashrc /root/.profile 2>/dev/null | sed 's/^/    /'
fi

# ---- 7. 校验 ----
echo
log "校验"
[ "$DRY" = 1 ] && { warn "dry-run 结束，什么都没改。"; exit 0; }
fail=0
if command -v hermes >/dev/null 2>&1; then warn "hermes 命令仍存在: $(command -v hermes)"; fail=1; else log "hermes 命令已不存在 ✅"; fi
if ss -ltnp 2>/dev/null | grep -q ':9120'; then warn "9120 端口仍被占用"; fail=1; else log "9120 端口已释放 ✅"; fi
if ls /etc/systemd/system/hermes* >/dev/null 2>&1; then warn "系统单元文件仍在"; fail=1; else log "系统单元已清空 ✅"; fi
if [ -d /root/.hermes ]; then warn "/root/.hermes 仍在"; fail=1; else log "/root/.hermes 已删除 ✅"; fi
if systemctl is-active --quiet mpd 2>/dev/null; then log "moOde/mpd 仍在运行 ✅"; else warn "mpd 当前不是 active 状态（卸载前如果不是 active 就正常）"; fi

echo
if [ "$fail" = 0 ]; then log "卸载完成。重启一次更干净: reboot"; else warn "有残留项，见上面的 [!] 提示"; fi
