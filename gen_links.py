#!/usr/bin/env python3
"""生成 Unikraft 节点的全套交付物：直连 + CF 双链，VLESS WS 主用 + VLESS XHTTP 备用 + Trojan WS + VMess WS。

只依赖 Python 标准库（二维码可选，需 qrcode+Pillow，缺了也不报错）。
用法：
    python3 gen_links.py --domain xxx.sin.unikraft.app --uuid <UUID> \\
        --ws-path /abc --xhttp-path /def --out-dir ./node-out
    python3 gen_links.py --domain xxx.sin.unikraft.app --cf-domain v.example.com \\
        --uuid <UUID> --ws-path /abc --xhttp-path /def --out-dir ./node-out

输出：
    links.txt       4 条直连（VLESS WS 443 + VLESS XHTTP 8443 + Trojan WS 2053 + VMess WS 2083），有 CF 域名时再加 4 条 CF 链，共 8 条
    clash.yaml      全部条目（mihomo >= 1.19.22 才支持 XHTTP；低版本只用 WS 那几条）
    sing-box.json   VLESS WS + Trojan WS + VMess WS —— sing-box 任何版本都不支持 XHTTP，别把 XHTTP 往里加
    node.json       清单（不含 UUID 以外的秘密）
    node-ws-direct.png  主用 WS 直连的二维码（有 qrcode 库时才生成）

注意：
  - XHTTP 客户端统一用 mode=packet-up：对 CDN / 反向代理兼容性最高。
  - CF 回源用客户端同端口：CF 443 -> 源站 443（WS），CF 8443 -> 源站 8443（XHTTP）。
  - 直连和 CF 链共用同一套 UUID / 路径，只换 host 和 sni。
"""
import argparse
import json
import os
import sys
import urllib.parse
import uuid as uuid_mod


def build_ws_link(host, uuid, port, path, name):
    q = urllib.parse.urlencode({
        "encryption": "none", "security": "tls", "sni": host, "fp": "chrome",
        "type": "ws", "host": host, "path": path,
    })
    return f"vless://{uuid}@{host}:{port}?{q}#{urllib.parse.quote(name)}"


def build_xhttp_link(host, uuid, port, path, name):
    q = urllib.parse.urlencode({
        "encryption": "none", "security": "tls", "sni": host, "fp": "chrome",
        "type": "xhttp", "host": host, "path": path, "mode": "packet-up",
    })
    return f"vless://{uuid}@{host}:{port}?{q}#{urllib.parse.quote(name)}"


def build_trojan_link(host, password, port, path, name):
    q = urllib.parse.urlencode({
        "security": "tls", "sni": host, "fp": "chrome",
        "type": "ws", "host": host, "path": path,
    })
    return f"trojan://{urllib.parse.quote(password, safe='')}@{host}:{port}?{q}#{urllib.parse.quote(name)}"


def build_vmess_link(host, uuid, port, path, name):
    import base64
    obj = {
        "v": "2", "ps": name, "add": host, "port": str(port), "id": uuid,
        "aid": "0", "scy": "auto", "net": "ws", "type": "none",
        "host": host, "path": path, "tls": "tls", "sni": host, "fp": "chrome",
    }
    raw = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode()
    return "vmess://" + base64.urlsafe_b64encode(raw).decode().rstrip("=")


def clash_yaml(entries):
    """entries: dicts with keys: name, proto (vless/trojan/vmess), host, port,
    uuid/password, transport (ws/xhttp), path. Hand-written minimal YAML."""
    lines = ["proxies:"]
    for e in entries:
        proto = e.get("proto", "vless")
        lines += [
            f"  - name: \"{e['name']}\"",
            f"    type: {proto}",
            f"    server: {e['host']}",
            f"    port: {e['port']}",
        ]
        if proto == "trojan":
            lines.append(f"    password: {e['password']}")
        else:
            lines.append(f"    uuid: {e['uuid']}")
            if proto == "vmess":
                lines.append("    alterId: 0")
                lines.append("    cipher: auto")
        lines += [
            "    tls: true",
            f"    servername: {e['host']}",
            "    client-fingerprint: chrome",
            f"    network: {e['transport']}",
        ]
        if e["transport"] == "ws":
            lines += [
                "    ws-opts:",
                f"      path: {e['path']}",
                "      headers:",
                f"        Host: {e['host']}",
            ]
        else:
            lines += [
                "    xhttp-opts:",
                f"      path: {e['path']}",
                "      mode: packet-up",
                "      headers:",
                f"        Host: {e['host']}",
            ]
        lines.append("    udp: true")
    names = ", ".join(f"\"{e['name']}\"" for e in entries)
    lines += [
        "proxy-groups:",
        "  - name: PROXY",
        "    type: url-test",
        f"    proxies: [{names}]",
        "    url: http://www.gstatic.com/generate_204",
        "    interval: 300",
        "  - name: 手动选择",
        "    type: select",
        f"    proxies: [{names}]",
        "rules:",
        "  - MATCH,PROXY",
        "",
    ]
    return "\n".join(lines)


def singbox_json(entries):
    """sing-box: VLESS WS + Trojan WS + VMess WS. XHTTP excluded (sing-box does not support it)."""
    outbounds = []
    for e in entries:
        if e["transport"] == "xhttp":
            continue
        tls = {"enabled": True, "server_name": e["host"],
               "utls": {"enabled": True, "fingerprint": "chrome"}}
        transport = {"type": "ws", "path": e["path"], "headers": {"Host": e["host"]}}
        if e.get("proto", "vless") == "trojan":
            outbounds.append({
                "type": "trojan", "tag": e["name"], "server": e["host"],
                "server_port": e["port"], "password": e["password"],
                "tls": tls, "transport": transport,
            })
        elif e.get("proto", "vless") == "vmess":
            outbounds.append({
                "type": "vmess", "tag": e["name"], "server": e["host"],
                "server_port": e["port"], "uuid": e["uuid"], "alter_id": 0,
                "security": "auto", "tls": tls, "transport": transport,
            })
        else:
            outbounds.append({
                "type": "vless", "tag": e["name"], "server": e["host"],
                "server_port": e["port"], "uuid": e["uuid"],
                "tls": tls, "transport": transport,
            })
    outbounds.append({"type": "direct", "tag": "direct"})
    return {"outbounds": outbounds}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--domain", required=True, help="Unikraft 平台给的域名，如 xxx.sin.unikraft.app")
    ap.add_argument("--cf-domain", default=None, help="可选：已接 Cloudflare 的自有域名，如 v.example.com")
    ap.add_argument("--uuid", required=True)
    ap.add_argument("--ws-path", default="/ws")
    ap.add_argument("--xhttp-path", default="/xhttp")
    ap.add_argument("--trojan-password", default=None)
    ap.add_argument("--trojan-ws-path", default="/trojan-ws")
    ap.add_argument("--vmess-ws-path", default="/vmess-ws")
    ap.add_argument("--out-dir", required=True)
    args = ap.parse_args()

    try:
        uuid_mod.UUID(args.uuid)
    except ValueError:
        print(f"[FAIL] UUID 非法: {args.uuid}", file=sys.stderr)
        return 2
    for p, label in [(args.ws_path, "WS"), (args.xhttp_path, "XHTTP"), (args.trojan_ws_path, "Trojan WS"), (args.vmess_ws_path, "VMess WS")]:
        if not p.startswith("/"):
            print(f"[FAIL] {label} 路径必须以 / 开头: {p}", file=sys.stderr)
            return 2

    entries = [
        {"name": "Unikraft-WS-Direct", "host": args.domain, "port": 443, "proto": "vless",
         "uuid": args.uuid, "transport": "ws", "path": args.ws_path,
         "link": build_ws_link(args.domain, args.uuid, 443, args.ws_path, "Unikraft-WS-Direct")},
        {"name": "Unikraft-XHTTP-Direct", "host": args.domain, "port": 8443, "proto": "vless",
         "uuid": args.uuid, "transport": "xhttp", "path": args.xhttp_path,
         "link": build_xhttp_link(args.domain, args.uuid, 8443, args.xhttp_path, "Unikraft-XHTTP-Direct")},
    ]
    if args.trojan_password:
        entries += [
            {"name": "Unikraft-Trojan-Direct", "host": args.domain, "port": 2053, "proto": "trojan",
             "password": args.trojan_password, "transport": "ws", "path": args.trojan_ws_path,
             "link": build_trojan_link(args.domain, args.trojan_password, 2053, args.trojan_ws_path, "Unikraft-Trojan-Direct")},
            {"name": "Unikraft-VMess-Direct", "host": args.domain, "port": 2083, "proto": "vmess",
             "uuid": args.uuid, "transport": "ws", "path": args.vmess_ws_path,
             "link": build_vmess_link(args.domain, args.uuid, 2083, args.vmess_ws_path, "Unikraft-VMess-Direct")},
        ]
    if args.cf_domain:
        entries += [
            {"name": "Unikraft-WS-CF", "host": args.cf_domain, "port": 443, "proto": "vless",
             "uuid": args.uuid, "transport": "ws", "path": args.ws_path,
             "link": build_ws_link(args.cf_domain, args.uuid, 443, args.ws_path, "Unikraft-WS-CF")},
            {"name": "Unikraft-XHTTP-CF", "host": args.cf_domain, "port": 8443, "proto": "vless",
             "uuid": args.uuid, "transport": "xhttp", "path": args.xhttp_path,
             "link": build_xhttp_link(args.cf_domain, args.uuid, 8443, args.xhttp_path, "Unikraft-XHTTP-CF")},
        ]
        if args.trojan_password:
            entries += [
                {"name": "Unikraft-Trojan-CF", "host": args.cf_domain, "port": 2053, "proto": "trojan",
                 "password": args.trojan_password, "transport": "ws", "path": args.trojan_ws_path,
                 "link": build_trojan_link(args.cf_domain, args.trojan_password, 2053, args.trojan_ws_path, "Unikraft-Trojan-CF")},
                {"name": "Unikraft-VMess-CF", "host": args.cf_domain, "port": 2083, "proto": "vmess",
                 "uuid": args.uuid, "transport": "ws", "path": args.vmess_ws_path,
                 "link": build_vmess_link(args.cf_domain, args.uuid, 2083, args.vmess_ws_path, "Unikraft-VMess-CF")},
            ]

    out = os.path.abspath(args.out_dir)
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "links.txt"), "w", encoding="utf-8") as f:
        for e in entries:
            f.write(f"# {e['name']}\n{e['link']}\n\n")
    with open(os.path.join(out, "clash.yaml"), "w", encoding="utf-8") as f:
        f.write(clash_yaml(entries))
    with open(os.path.join(out, "sing-box.json"), "w", encoding="utf-8") as f:
        f.write(json.dumps(singbox_json(entries), indent=2, ensure_ascii=False) + "\n")

    qr_done = False
    try:
        import qrcode
        from PIL import Image  # noqa: F401  (qrcode 依赖 Pillow)
        qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, box_size=10, border=4)
        qr.add_data(entries[0]["link"])
        qr.make(fit=True)
        qr.make_image(fill_color="black", back_color="white").save(os.path.join(out, "node-ws-direct.png"))
        qr_done = True
    except Exception as exc:  # noqa: BLE001 - 二维码是锦上添花，缺库也不应阻断交付
        print(f"[WARN] 二维码未生成（{exc}）；手机端可直接粘贴 links.txt 里的链接导入", file=sys.stderr)

    manifest = {
        "domain": args.domain, "cf_domain": args.cf_domain,
        "ws_path": args.ws_path, "xhttp_path": args.xhttp_path,
        "links": [{"name": e["name"], "link": e["link"]} for e in entries],
        "notes": [
            "主用 XHTTP（8443，mode=packet-up，Bettbox 833ms 最快），WS（443）备用；Trojan WS（2053）与 VMess WS（2083，复用同一 UUID）为兼容性备用。",
            "sing-box.json 含 VLESS WS + Trojan WS + VMess WS，不含 XHTTP：sing-box 不支持 XHTTP，XHTTP 请用 v2rayNG / NekoBox / mihomo>=1.19.22。",
            "Unikraft Hobby 免费档无公开月流量上限数字，别当无限流量用；只做个人自用，别公开分享。",
            "CF 链需要域名已托管到 Cloudflare 且开了小黄云（Proxied），SSL 模式 Full (Strict)。",
        ],
        "qr_generated": qr_done,
    }
    with open(os.path.join(out, "node.json"), "w", encoding="utf-8") as f:
        f.write(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")

    print(f"已生成到 {out}：")
    for e in entries:
        print(f"  - {e['name']}: {e['host']}:{e['port']} ({e['transport']})")
    print("  - links.txt / clash.yaml / sing-box.json / node.json" + (" / node-ws-direct.png" if qr_done else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
