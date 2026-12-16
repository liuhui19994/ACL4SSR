#!/bin/sh
# 在 HK1（Armbian）上建立到 Oracle 的反向隧道：HK1自己 22 端口 → Oracle 127.0.0.1:2222
# 用法：sh hk1-tunnel-up.sh          # 前台测试，Ctrl+C 结束
#       sh hk1-tunnel-up.sh --install # 装成 systemd 服务并启动
set -u

ORACLE_HOST="134.185.85.251"
ORACLE_USER="hk1tunnel"
REMOTE_PORT="2222"
LOCAL_PORT="22"

KEY=""
for k in /root/.ssh/id_ed25519 /root/.ssh/id_rsa /root/.ssh/hk1tunnel /root/.ssh/hk1tunnel_ed25519 /root/.ssh/hermes_tunnel; do
    [ -f "$k" ] || continue
    if ssh -i "$k" -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=8 \
           -o IdentitiesOnly=yes -p 22 "$ORACLE_USER@$ORACLE_HOST" true 2>/dev/null; then
        KEY="$k"; break
    fi
done
if [ -z "$KEY" ]; then
    echo "[x] 没找到能登录 $ORACLE_USER@$ORACLE_HOST 的私钥。"
    echo "    ls -l /root/.ssh/  看看密钥叫什么，或重新生成："
    echo "    ssh-keygen -t ed25519 -N '' -f /root/.ssh/hk1tunnel"
    echo "    然后把 /root/.ssh/hk1tunnel.pub 内容加到 Oracle 的 /home/hk1tunnel/.ssh/authorized_keys"
    exit 1
fi
echo "==> 使用密钥：$KEY"

TUNNEL_OPTS="-N -T -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes \
-o StrictHostKeyChecking=no -o IdentitiesOnly=yes -i $KEY \
-R 127.0.0.1:${REMOTE_PORT}:127.0.0.1:${LOCAL_PORT}"

if [ "${1:-}" != "--install" ]; then
    echo "==> 前台运行反向隧道（Ctrl+C 退出）"
    echo "    隧道：Oracle 127.0.0.1:${REMOTE_PORT}  ->  HK1 127.0.0.1:${LOCAL_PORT}"
    echo "    另开一个终端在 Oracle 上验证： ssh -p ${REMOTE_PORT} root@127.0.0.1"
    exec ssh $TUNNEL_OPTS "${ORACLE_USER}@${ORACLE_HOST}"
fi

echo "==> 写入 systemd 服务 /etc/systemd/system/hermes-tunnel.service"
cat > /etc/systemd/system/hermes-tunnel.service <<UNIT
[Unit]
Description=Reverse SSH tunnel to Oracle (HK1:22 -> 127.0.0.1:${REMOTE_PORT})
After=network-online.target ssh.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/ssh ${TUNNEL_OPTS} ${ORACLE_USER}@${ORACLE_HOST}
Restart=always
RestartSec=10
User=root

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now hermes-tunnel.service
sleep 6
echo
echo "==> 服务状态"
systemctl --no-pager --lines=0 status hermes-tunnel.service | head -8
echo
echo "==> 本机监听检查（应该没有 2222，因为端口在远端）"
ss -ltn | grep -c ":${REMOTE_PORT} " || true
echo
echo "完成。停用：systemctl disable --now hermes-tunnel"
