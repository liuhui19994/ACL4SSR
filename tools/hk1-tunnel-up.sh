#!/bin/sh
# HK1(Armbian) → Oracle 反向隧道：HK1 的 22 端口映射到 Oracle 的 127.0.0.1:2222
# 用法：
#   sh hk1-tunnel-up.sh              # 前台测试，Ctrl+C 结束
#   sh hk1-tunnel-up.sh --install    # 装 systemd 服务并启动
#   KEY=/root/.ssh/xxx sh hk1-tunnel-up.sh   # 指定私钥
set -u

ORACLE_HOST="134.185.85.251"
ORACLE_USER="hk1tunnel"
REMOTE_PORT="2222"
LOCAL_PORT="22"

echo "==> [1/3] 在 /root/.ssh 里找匹配的私钥"
FOUND=""
if [ -n "${KEY:-}" ] && [ -f "$KEY" ]; then
    FOUND="$KEY"
    echo "    用环境变量指定：$KEY"
fi

if [ -z "$FOUND" ]; then
    for k in /root/.ssh/*; do
        [ -f "$k" ] || continue
        case "$k" in
            *.pub|*known_hosts*|*config*|*authorized_keys*) continue ;;
        esac
        pub=$(ssh-keygen -y -P '' -f "$k" 2>/dev/null) || continue
        echo "    检查 $k"
        if echo "$pub" | grep -qF "AAAAICIpHEH30OUlan3VsZ0id1j5vtJUtq4Uy220E5Ol82bb"; then
            FOUND="$k"; echo "    ✅ 公钥匹配：$k"; break
        fi
    done
fi

if [ -z "$FOUND" ]; then
    echo
    echo "[x] 没有匹配那把公钥的私钥。列出 /root/.ssh 现状："
    ls -l /root/.ssh 2>/dev/null | sed 's/^/    /'
    echo
    echo "    解决办法（二选一）："
    echo "    A. 已经有别的私钥能登 Oracle：KEY=/root/.ssh/你的密钥 sh $0"
    echo "    B. 生成新的，把公钥贴给我，我加到 Oracle："
    echo "       ssh-keygen -t ed25519 -N '' -f /root/.ssh/hk1tunnel"
    echo "       cat /root/.ssh/hk1tunnel.pub"
    exit 1
fi

TUNNEL_OPTS="-N -T -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=accept-new -o IdentitiesOnly=yes -i $FOUND"

echo
echo "==> [2/3] 测试认证与转发"
# hk1tunnel 的 shell 是 nologin，不能执行命令，所以用「连上后挂住」判断成功：
#   timeout 杀掉(124) = 隧道建立并保持 = 成功；立刻退出 = 认证失败或端口被占
timeout 8 ssh $TUNNEL_OPTS -R 127.0.0.1:${REMOTE_PORT}:127.0.0.1:${LOCAL_PORT} \
    "${ORACLE_USER}@${ORACLE_HOST}" 2>/tmp/tunnel.err
rc=$?
if [ "$rc" = 124 ]; then
    echo "    ✅ 隧道已建立（保持 8 秒无报错）"
elif grep -qi 'permission denied\|no auth methods\|publickey' /tmp/tunnel.err; then
    echo "    [x] 认证失败，密钥没被 Oracle 接受："
    sed 's/^/        /' /tmp/tunnel.err
    exit 1
elif grep -qi 'remote port forwarding failed\|administratively prohibited' /tmp/tunnel.err; then
    echo "    [x] Oracle 侧端口 $REMOTE_PORT 已被占用（旧隧道没断？）"
    sed 's/^/        /' /tmp/tunnel.err
    exit 1
else
    echo "    [!] 退出码 $rc，日志："
    sed 's/^/        /' /tmp/tunnel.err
fi

if [ "${1:-}" != "--install" ]; then
    echo
    echo "==> [3/3] 前台运行（Ctrl+C 退出）"
    echo "    Oracle 127.0.0.1:${REMOTE_PORT}  ->  HK1 127.0.0.1:${LOCAL_PORT}"
    exec ssh $TUNNEL_OPTS -R 127.0.0.1:${REMOTE_PORT}:127.0.0.1:${LOCAL_PORT} "${ORACLE_USER}@${ORACLE_HOST}"
fi

echo
echo "==> [3/3] 写入 /etc/systemd/system/hermes-tunnel.service 并启动"
cat > /etc/systemd/system/hermes-tunnel.service <<UNIT
[Unit]
Description=Reverse SSH tunnel to Oracle (HK1:22 -> 127.0.0.1:${REMOTE_PORT})
After=network-online.target ssh.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/ssh ${TUNNEL_OPTS} -R 127.0.0.1:${REMOTE_PORT}:127.0.0.1:${LOCAL_PORT} ${ORACLE_USER}@${ORACLE_HOST}
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now hermes-tunnel.service
sleep 5
printf '    systemd 状态: '; systemctl is-active hermes-tunnel.service
echo
echo "完成。检查：systemctl status hermes-tunnel --no-pager | head -20"
echo "停用：systemctl disable --now hermes-tunnel"
