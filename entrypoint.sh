#!/bin/sh
# Hardened: nginx front (camouflage) + xray internal.
# Public (gateway TLS terminated): 443->8080 VLESS-WS, 8443->8081 XHTTP family
# (VLESS/Trojan/VMess by path), 2053->8082 Trojan-WS+gRPC, 2083->8083 VMess-WS+gRPC.
# Unknown paths serve camouflage site. XHTTP padding on.
# WARP: extra VLESS-WS inbound on 443 (random path) routed to WireGuard/WARP outbound.
set -eu
UUID="${UUID:?}"; WS_PATH="${WS_PATH:-/ws}"; XHTTP_PATH="${XHTTP_PATH:-/xhttp}"
TROJAN_PASSWORD="${TROJAN_PASSWORD:?}"; TROJAN_WS_PATH="${TROJAN_WS_PATH:-/trojan-ws}"
VMESS_WS_PATH="${VMESS_WS_PATH:-/vmess-ws}"
TROJAN_XHTTP_PATH="${TROJAN_XHTTP_PATH:?}"; VMESS_XHTTP_PATH="${VMESS_XHTTP_PATH:?}"
TROJAN_GRPC_SERVICE="${TROJAN_GRPC_SERVICE:?}"; VMESS_GRPC_SERVICE="${VMESS_GRPC_SERVICE:?}"
WARP_WS_PATH="${WARP_WS_PATH:?}"; WARP_PRIVATE_KEY="${WARP_PRIVATE_KEY:?}"
WARP_ADDRESS_V4="${WARP_ADDRESS_V4:?}"; WARP_ADDRESS_V6="${WARP_ADDRESS_V6:?}"
WARP_PEER_PUBLIC_KEY="${WARP_PEER_PUBLIC_KEY:?}"; WARP_RESERVED="${WARP_RESERVED:?}"
# getip Taiwan exit (optional; only set on SFO)
GETIP_WS_PATH="${GETIP_WS_PATH:-}"; GETIP_PRIVATE_KEY="${GETIP_PRIVATE_KEY:-}"
GETIP_ADDRESS="${GETIP_ADDRESS:-}"; GETIP_PEER_PUBLIC_KEY="${GETIP_PEER_PUBLIC_KEY:-}"
NGINX_GETIP=""; XRAY_GETIP_IN=""; XRAY_GETIP_OUT=""; XRAY_GETIP_RULE=""
if [ -n "$GETIP_WS_PATH" ]; then
  NGINX_GETIP="  location ${GETIP_WS_PATH} { proxy_pass http://127.0.0.1:18090;
   proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection \"upgrade\"; }"
  XRAY_GETIP_IN=",{\"tag\":\"getip-in\",\"port\":18090,\"listen\":\"127.0.0.1\",\"protocol\":\"vless\",\"settings\":{\"clients\":[{\"id\":\"${UUID}\"}],\"decryption\":\"none\"},\"streamSettings\":{\"network\":\"ws\",\"wsSettings\":{\"path\":\"${GETIP_WS_PATH}\"}},\"sniffing\":{\"enabled\":true,\"destOverride\":[\"http\",\"tls\"]}}"
  XRAY_GETIP_OUT=",{\"tag\":\"getip-out\",\"protocol\":\"wireguard\",\"settings\":{\"secretKey\":\"${GETIP_PRIVATE_KEY}\",\"address\":[\"${GETIP_ADDRESS}\"],\"peers\":[{\"publicKey\":\"${GETIP_PEER_PUBLIC_KEY}\",\"allowedIPs\":[\"::/0\"],\"endpoint\":\"tw-ch-ap-1.getip.online:38047\",\"keepAlive\":25}],\"mtu\":1280,\"noKernelTun\":true}}"
  XRAY_GETIP_RULE=",{\"type\":\"field\",\"inboundTag\":[\"getip-in\"],\"outboundTag\":\"getip-out\"}"
fi
mkdir -p /etc/xray /tmp/site
cat > /tmp/site/index.html <<'HTML'
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Northwind Studio</title><style>body{font-family:system-ui,sans-serif;margin:0;color:#222}header{padding:64px 24px;text-align:center;background:#f5f7fa}main{max-width:720px;margin:40px auto;padding:0 24px;line-height:1.7}footer{text-align:center;color:#888;padding:32px}</style></head><body><header><h1>Northwind Studio</h1><p>Design &amp; engineering consultancy</p></header><main><p>We help small teams ship reliable web products. Our practice covers product design, frontend engineering and cloud infrastructure.</p><p>Currently accepting a limited number of engagements for the coming quarter. Please reach out through your usual channel to discuss availability.</p></main><footer>&copy; 2026 Northwind Studio</footer></body></html>
HTML
cat > /tmp/nginx.conf <<NGINX
worker_processes 1;
error_log /dev/stderr warn;
pid /tmp/nginx.pid;
events { worker_connections 512; }
http { access_log off; client_max_body_size 0; sendfile on;
 proxy_http_version 1.1; proxy_set_header Host \$host;
 proxy_set_header X-Real-IP \$remote_addr; proxy_buffering off;
 proxy_request_buffering off; proxy_read_timeout 3600s; proxy_send_timeout 3600s;
 server { listen 8080; root /tmp/site; index index.html;
  location ${WS_PATH} { proxy_pass http://127.0.0.1:18080;
   proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection "upgrade"; }
  location ${WARP_WS_PATH} { proxy_pass http://127.0.0.1:18089;
   proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection "upgrade"; }
${NGINX_GETIP}
  location / { try_files \$uri \$uri/ =404; } }
 server { listen 8081; root /tmp/site; index index.html;
  location ${XHTTP_PATH} { proxy_pass http://127.0.0.1:18081; }
  location ${TROJAN_XHTTP_PATH} { proxy_pass http://127.0.0.1:18084; }
  location ${VMESS_XHTTP_PATH} { proxy_pass http://127.0.0.1:18085; }
  location / { try_files \$uri \$uri/ =404; } }
 server { listen 8082 http2; root /tmp/site; index index.html;
  location ${TROJAN_WS_PATH} { proxy_pass http://127.0.0.1:18082;
   proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection "upgrade"; }
  location /${TROJAN_GRPC_SERVICE} { grpc_pass grpc://127.0.0.1:18087; grpc_read_timeout 3600s; grpc_send_timeout 3600s; }
  location / { try_files \$uri \$uri/ =404; } }
 server { listen 8083 http2; root /tmp/site; index index.html;
  location ${VMESS_WS_PATH} { proxy_pass http://127.0.0.1:18083;
   proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection "upgrade"; }
  location /${VMESS_GRPC_SERVICE} { grpc_pass grpc://127.0.0.1:18088; grpc_read_timeout 3600s; grpc_send_timeout 3600s; }
  location / { try_files \$uri \$uri/ =404; } }
}
NGINX
cat > /etc/xray/config.json <<EOF
{"log":{"loglevel":"warning"},"inbounds":[
{"port":18080,"listen":"127.0.0.1","protocol":"vless","settings":{"clients":[{"id":"${UUID}"}],"decryption":"none"},"streamSettings":{"network":"ws","wsSettings":{"path":"${WS_PATH}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18081,"listen":"127.0.0.1","protocol":"vless","settings":{"clients":[{"id":"${UUID}"}],"decryption":"none"},"streamSettings":{"network":"xhttp","xhttpSettings":{"path":"${XHTTP_PATH}","mode":"auto","extra":{"xPaddingBytes":"100-1000"}}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18082,"listen":"127.0.0.1","protocol":"trojan","settings":{"clients":[{"password":"${TROJAN_PASSWORD}"}]},"streamSettings":{"network":"ws","wsSettings":{"path":"${TROJAN_WS_PATH}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18083,"listen":"127.0.0.1","protocol":"vmess","settings":{"clients":[{"id":"${UUID}","alterId":0}]},"streamSettings":{"network":"ws","wsSettings":{"path":"${VMESS_WS_PATH}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18084,"listen":"127.0.0.1","protocol":"trojan","settings":{"clients":[{"password":"${TROJAN_PASSWORD}"}]},"streamSettings":{"network":"xhttp","xhttpSettings":{"path":"${TROJAN_XHTTP_PATH}","mode":"auto","extra":{"xPaddingBytes":"100-1000"}}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18085,"listen":"127.0.0.1","protocol":"vmess","settings":{"clients":[{"id":"${UUID}","alterId":0}]},"streamSettings":{"network":"xhttp","xhttpSettings":{"path":"${VMESS_XHTTP_PATH}","mode":"auto","extra":{"xPaddingBytes":"100-1000"}}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18087,"listen":"127.0.0.1","protocol":"trojan","settings":{"clients":[{"password":"${TROJAN_PASSWORD}"}]},"streamSettings":{"network":"grpc","grpcSettings":{"serviceName":"${TROJAN_GRPC_SERVICE}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"port":18088,"listen":"127.0.0.1","protocol":"vmess","settings":{"clients":[{"id":"${UUID}","alterId":0}]},"streamSettings":{"network":"grpc","grpcSettings":{"serviceName":"${VMESS_GRPC_SERVICE}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}},
{"tag":"warp-in","port":18089,"listen":"127.0.0.1","protocol":"vless","settings":{"clients":[{"id":"${UUID}"}],"decryption":"none"},"streamSettings":{"network":"ws","wsSettings":{"path":"${WARP_WS_PATH}"}},"sniffing":{"enabled":true,"destOverride":["http","tls"]}}${XRAY_GETIP_IN}
],"outbounds":[{"tag":"direct","protocol":"freedom","settings":{}},
{"tag":"warp-out","protocol":"wireguard","settings":{"secretKey":"${WARP_PRIVATE_KEY}","address":["${WARP_ADDRESS_V4}","${WARP_ADDRESS_V6}"],"peers":[{"publicKey":"${WARP_PEER_PUBLIC_KEY}","allowedIPs":["0.0.0.0/0","::/0"],"endpoint":"engage.cloudflareclient.com:2408","keepAlive":25}],"reserved":[${WARP_RESERVED}],"mtu":1280,"noKernelTun":true}}${XRAY_GETIP_OUT}],
"routing":{"domainStrategy":"AsIs","rules":[{"type":"field","inboundTag":["warp-in"],"outboundTag":"warp-out"}${XRAY_GETIP_RULE}]}}
EOF
echo "xray-listening-hardened-8080-8083"
nginx -c /tmp/nginx.conf -t
nginx -c /tmp/nginx.conf
exec /usr/local/bin/xray run -c /etc/xray/config.json
