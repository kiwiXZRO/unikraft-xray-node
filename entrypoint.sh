#!/bin/sh
# 容器启动时用环境变量生成 xray 配置，再启动 xray。
# UUID / WS_PATH / XHTTP_PATH / TROJAN_PASSWORD / TROJAN_WS_PATH / VMESS_WS_PATH
# 由 deploy.sh 在 `unikraft run -e` 里传入，不写进镜像。
# 端口：8080 = VLESS+WS，8081 = VLESS+XHTTP，8082 = Trojan+WS，8083 = VMess+WS。
# 平台在外层终结 TLS 再以明文 HTTP 转进来，所以 xray 四个入站都不开 TLS、不放证书：
#   443:8080/http+tls  -> WS 入站（HTTP 模式，支持 WS Upgrade）
#   8443:8081/tls      -> XHTTP 入站（TCP 模式，TLS 终结后转发明文 HTTP；8443 只能用 tls，不能加 http）
#   2053:8082/tls      -> Trojan+WS 入站（同理，2053 只能用 tls）
#   2083:8083/tls      -> VMess+WS 入站（同理，2083 只能用 tls）
# XHTTP 服务端 mode 用 auto（接受 packet-up / stream-up / stream-one），
# 客户端链接统一用 packet-up：对 CDN / 反向代理兼容性最高，CF 前置也走这条。
# VMess 复用同一个 UUID，不再单独设 VMESS_UUID。
set -eu

UUID="${UUID:?必须设置 UUID 环境变量}"
WS_PATH="${WS_PATH:-/ws}"
XHTTP_PATH="${XHTTP_PATH:-/xhttp}"
TROJAN_PASSWORD="${TROJAN_PASSWORD:?必须设置 TROJAN_PASSWORD 环境变量}"
TROJAN_WS_PATH="${TROJAN_WS_PATH:-/trojan-ws}"
VMESS_WS_PATH="${VMESS_WS_PATH:-/vmess-ws}"

mkdir -p /etc/xray
cat > /etc/xray/config.json <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "port": 8080,
      "listen": "0.0.0.0",
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "${UUID}" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": { "path": "${WS_PATH}" }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls"] }
    },
    {
      "port": 8081,
      "listen": "0.0.0.0",
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "${UUID}" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": { "path": "${XHTTP_PATH}", "mode": "auto" }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls"] }
    },
    {
      "port": 8082,
      "listen": "0.0.0.0",
      "protocol": "trojan",
      "settings": {
        "clients": [ { "password": "${TROJAN_PASSWORD}" } ]
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": { "path": "${TROJAN_WS_PATH}" }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls"] }
    },
    {
      "port": 8083,
      "listen": "0.0.0.0",
      "protocol": "vmess",
      "settings": {
        "clients": [ { "id": "${UUID}", "alterId": 0 } ]
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": { "path": "${VMESS_WS_PATH}" }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls"] }
    }
  ],
  "outbounds": [ { "protocol": "freedom", "settings": {} } ]
}
EOF

echo "[entrypoint] xray listening on 8080 (vless ws ${WS_PATH}), 8081 (vless xhttp ${XHTTP_PATH}), 8082 (trojan ws ${TROJAN_WS_PATH}), 8083 (vmess ws ${VMESS_WS_PATH})"
# 把节点链接也打到日志里，控制台 Logs 页就能直接复制导入。
# 容器启动时不知道平台分配的域名，所以 DOMAIN 要手动加一个环境变量：
# 控制台实例页 Runtime 里加 DOMAIN=<绿框里的域名> 再重启，日志里就会出现下面几条链接。
# （不加 DOMAIN 也没事，只是日志里不打印链接；链接照样可以用 gen_links.py 在本地生成。）
# 注意：日志是明文，Trojan 链接里带密码，打印前只打 VLESS/VMess，Trojan 链接不在日志里打。
if [ -n "${DOMAIN:-}" ]; then
  _ws_noslash="${WS_PATH#/}"
  _xhttp_noslash="${XHTTP_PATH#/}"
  _vmess_noslash="${VMESS_WS_PATH#/}"
  echo "[entrypoint] 节点链接（直接复制到 v2rayN / v2rayNG 导入）："
  echo "[entrypoint] vless://${UUID}@${DOMAIN}:443?encryption=none&security=tls&sni=${DOMAIN}&fp=chrome&type=ws&host=${DOMAIN}&path=%2F${_ws_noslash}#Unikraft-WS-Direct"
  echo "[entrypoint] vless://${UUID}@${DOMAIN}:8443?encryption=none&security=tls&sni=${DOMAIN}&fp=chrome&type=xhttp&host=${DOMAIN}&path=%2F${_xhttp_noslash}&mode=packet-up#Unikraft-XHTTP-Direct"
  echo "[entrypoint] VMess WS 在 2083 端口，路径 ${VMESS_WS_PATH}，用 gen_links.py 生成 vmess:// 链接导入（UUID 与 VLESS 相同）"
else
  echo "[entrypoint] 提示：加环境变量 DOMAIN=<你的域名> 再重启，日志里会直接打印节点链接（可复制导入）"
fi
exec /usr/local/bin/xray run -c /etc/xray/config.json
