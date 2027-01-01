#!/bin/sh
# Alpine amd64 · V6 · 单一公网端口，路由表同时生成 Nginx 与 Xray 配置。
set -e
umask 077
export GOMAXPROCS="${GOMAXPROCS:-1}"
: "${KOYEB_PUBLIC_DOMAIN:?missing domain}" "${CF_SNI:?missing SNI}" "${CF_UUID:?missing CF_UUID}"
: "${VLESS_DECRYPTION:?set VLESS_DECRYPTION in Koyeb Secrets}"
: "${WS_UUIDS:?comma separated WS ids}" "${XHTTP_UUIDS:?comma separated XHTTP and ENC ids}"
case "$KOYEB_PUBLIC_DOMAIN" in *[!a-zA-Z0-9.-]*) exit 2 ;; esac
case "$CF_SNI" in *[!a-zA-Z0-9.-]*) exit 2 ;; esac
case "$CF_UUID" in *[!a-zA-Z0-9_-]*) exit 2 ;; esac
case "${MTU:-1200}" in *[!0-9]*) exit 2 ;; esac
case "${XHTTP_TRANSPORT:=tcp}" in tcp | unix) ;; *) exit 2 ;; esac
case "${XHTTP_BUFFER:=16k}" in 4k | 8k | 16k) ;; *) exit 2 ;; esac
case "${CLIENT_IP:=compat}" in compat | off) ;; *) exit 2 ;; esac
case "${REALM_ENABLED:=0}" in 0 | 1) ;; *) exit 2 ;; esac
export XHTTP_TRANSPORT CLIENT_IP
# WS 保持 TCP 升级。四组 XHTTP 可切换本机传输。所有路径保留原始 URI。
routes() {
    cat << 'ROUTES'
ws 11111 vless_ws ws
ws2cf 22222 vless_ws_cf ws
xhttp 33333 vless_xhttp xhttp
xhttp2cf 44444 vless_xhttp_cf xhttp
enc 3333 vless_enc_xhttp enc
enc2cf 4444 vless_enc_xhttp_cf enc
ROUTES
}

render_ingress() {
    routes > "$out/routes"
    jq -Rn '
      def ids: split(",") | map(gsub("^ +| +$";"") | ascii_downcase)
        | if length > 0 and (unique|length)==length and
          all(.[];test("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$"))
          then map({id:.}) else error("invalid or duplicate UUID") end;
      def sniff: {enabled:true,destOverride:["http","tls","quic"],metadataOnly:false,routeOnly:true};
      (env.WS_UUIDS|ids) as $ws | (env.XHTTP_UUIDS|ids) as $xh |
      {inbounds: ([{tag:"in-socks",listen:"127.0.0.1",port:10808,protocol:"socks",
          settings:{udp:true,ip:"127.0.0.1"},sniffing:sniff}] +
        [inputs | split(" ") as [$name,$port,$tag,$kind] |
          ($kind=="ws") as $isws |
          {tag:$tag,protocol:"vless",sniffing:sniff,
           settings:({clients:(if $isws then $ws else $xh end)} +
             if $kind=="enc" then {decryption:env.VLESS_DECRYPTION,flow:"xtls-rprx-vision"}
             else {decryption:"none"} end),
           streamSettings:((if $isws then {network:"ws",wsSettings:{path:("/"+$name)}}
             else {network:"xhttp",xhttpSettings:{path:("/"+$name),mode:"auto"}} end) +
             if env.CLIENT_IP=="compat" then {sockopt:{trustedXForwardedFor:["CF-Connecting-IP"]}} else {} end)}
           + if ($isws|not) and env.XHTTP_TRANSPORT=="unix"
             then {listen:("/run/xray6/"+$name+".sock,0660")}
             else {listen:"127.0.0.1",port:($port|tonumber)} end])}
    ' "$out/routes" > "$out/inbounds.json"
    : > "$out/pools"
    : > "$out/locations"
    while read -r name port tag kind; do
        backend="127.0.0.1:$port"
        if [ "$kind" = ws ]; then
            printf 'location = /%s {\n    proxy_pass http://%s;\n' "$name" "$backend"
            echo '    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;'
        else
            if [ "$XHTTP_TRANSPORT" = unix ]; then backend="unix:/run/xray6/$name.sock"; fi
            cat >> "$out/pools" << POOL
upstream pool_$tag {
    server $backend;
    keepalive 8;
    keepalive_requests 1000;
    keepalive_timeout 65s;
}
POOL
            printf 'location ~ ^/%s(?:/|$) {\n    proxy_pass http://pool_%s;\n' "$name" "$tag"
            echo '    proxy_set_header Connection "";
    proxy_cache off;
    gzip off;
    add_header X-Accel-Buffering no always;'
            echo "    proxy_buffer_size $XHTTP_BUFFER;
    proxy_buffers 8 $XHTTP_BUFFER;"
        fi
        echo '    proxy_set_header Host $http_host;'
        if [ "$CLIENT_IP" = compat ]; then
            echo '    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;'
        else
            echo '    proxy_set_header X-Real-IP "";
    proxy_set_header X-Forwarded-For "";
    proxy_set_header CF-Connecting-IP "";'
        fi
        echo '}'
    done < "$out/routes" > "$out/locations"
    {
        cat << 'GLOBAL'
user nginx;

# [网络性能优化]
# Koyeb Free 只有 0.1 vCPU，而且同容器还有 cloudflared / Xray / WG。
# worker_processes auto 在容器环境中可能按宿主机可见 CPU 数量生成多个 worker，
# 多 worker 无法获得更多 CPU quota，只会增加调度和内存开销。
# 因此固定为 1 个 worker。
worker_processes 1;

pid /run/nginx/nginx.pid;

events {
    # [网络性能优化]
    # worker_connections 包含客户端连接和 upstream 连接，
    # 反向代理一次连接通常会同时占 client + upstream 两个连接。
    #
    # 1024 本身不会预分配 1024 个连接的全部资源，只是上限。
    # 对 0.1 vCPU 来说已经很充足，因此保持 1024，不需要继续放大。
    worker_connections 1024;
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    server_tokens off;

    access_log off;
    error_log /dev/stderr warn;

    # 动态 Docker CDN 域名解析
    resolver 1.1.1.1 8.8.8.8 ipv6=off valid=300s;
    resolver_timeout 5s;

    sendfile on;
    tcp_nopush on;

    keepalive_timeout 65s;

    # Docker 镜像及 XHTTP 不限制请求体大小
    client_max_body_size 0;
    client_body_timeout 3600s;
    send_timeout 3600s;

    # 通用反向代理设置
    proxy_ssl_server_name on;
    proxy_http_version 1.1;

    proxy_buffering off;
    proxy_request_buffering off;

    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;

    # WebSocket Connection 头
    map $http_upgrade $connection_upgrade {
        default upgrade;
        ''      close;
    }

    # 重写 Docker Registry 返回的认证地址
    map $upstream_http_www_authenticate $docker_auth_header {
        default $upstream_http_www_authenticate;

        "~Bearer realm=\"https://auth\.docker\.io/token\",(.*)"
        "Bearer realm=\"https://$http_host/token\",$1";
    }

GLOBAL
        cat "$out/pools"
        cat << 'SERVER'
    server {
        # Koyeb 当前唯一公开的容器端口
        listen 0.0.0.0:55555 default_server;

        server_name _;

        # =========================================================
        # 基础响应
        # =========================================================

        # Koyeb 健康检查
        location = /healthz {
            access_log off;
            default_type text/plain;
            return 200 "ok\n";
        }

        # 根路径返回正常响应
        location = / {
            access_log off;
            default_type text/plain;
            return 200 "ok\n";
        }



        # =========================================================
        # 网络链路诊断（临时测试）
        # =========================================================

        location = /debug-network {
            access_log off;
            default_type text/plain;
            add_header Cache-Control "no-store" always;

            return 200 "=== Nginx Connection ===\nscheme: $scheme\nserver_addr: $server_addr\nserver_port: $server_port\nremote_addr: $remote_addr\nremote_port: $remote_port\nserver_protocol: $server_protocol\nssl_protocol: $ssl_protocol\nssl_cipher: $ssl_cipher\n\n=== HTTP Headers ===\nhost: $http_host\nforwarded: $http_forwarded\nx_real_ip: $http_x_real_ip\nx_forwarded_for: $http_x_forwarded_for\nx_forwarded_proto: $http_x_forwarded_proto\nx_forwarded_port: $http_x_forwarded_port\nx_forwarded_host: $http_x_forwarded_host\n\n=== Cloudflare ===\ncf_ray: $http_cf_ray\ncf_visitor: $http_cf_visitor\ncf_connecting_ip: $http_cf_connecting_ip\ncf_ipcountry: $http_cf_ipcountry\ncdn_loop: $http_cdn_loop\n\n=== Envoy ===\nx_envoy_external_address: $http_x_envoy_external_address\nx_envoy_internal: $http_x_envoy_internal\nx_envoy_original_proto: $http_x_envoy_original_proto\nx_request_id: $http_x_request_id\n";
        }

SERVER
        cat "$out/locations"
        cat << 'REGISTRY'
        # Docker Hub Token Service
        # =========================================================

        location = /token {
            # 使用变量延迟 DNS 解析，避免 Nginx 启动时
            # 因临时 DNS 失败而整个启动失败
            set $docker_auth_upstream auth.docker.io;

            proxy_pass https://$docker_auth_upstream/token$is_args$args;

            proxy_ssl_name $docker_auth_upstream;
            proxy_ssl_server_name on;

            proxy_set_header Host auth.docker.io;
            proxy_set_header User-Agent $http_user_agent;
        }


        # =========================================================
        # Docker Registry V2 API
        # =========================================================

        location /v2/ {
            set $docker_registry_upstream registry-1.docker.io;

            # 保留原始 /v2/... 请求路径及查询参数
            proxy_pass https://$docker_registry_upstream$request_uri;

            proxy_ssl_name $docker_registry_upstream;
            proxy_ssl_server_name on;

            proxy_set_header Host registry-1.docker.io;
            proxy_set_header Authorization $http_authorization;
            proxy_set_header User-Agent $http_user_agent;

            proxy_hide_header WWW-Authenticate;

            add_header WWW-Authenticate
                $docker_auth_header
                always;

            add_header Docker-Distribution-Api-Version
                registry/2.0
                always;

            # Docker Hub 返回 Blob CDN 地址时，
            # 将跳转地址重写回当前反代域名
            proxy_redirect
                ~^https://([^/]+)/(.*)$
                https://$http_host/proxy/$1/$2;
        }


        # =========================================================
        # Docker Blob CDN
        # =========================================================

        # 处理经过上面重写后的：
        #
        # /proxy/<上游域名>/<文件路径>
        location ~ ^/proxy/([^/]+)(/.*)$ {
            proxy_pass https://$1$2$is_args$args;

            proxy_ssl_name $1;
            proxy_ssl_server_name on;

            proxy_set_header Host $1;

            # Blob CDN 一般不需要 Docker Authorization
            proxy_set_header Authorization "";
            proxy_set_header User-Agent $http_user_agent;

            proxy_redirect
                ~^https://([^/]+)/(.*)$
                https://$http_host/proxy/$1/$2;
        }


        # =========================================================
        # 其他路径
        # =========================================================

        location / {
            return 404;
        }
    }
}

REGISTRY
    } > "$out/nginx.conf"
}

GEOIP_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat"
GEOSITE_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"

render_egress() {
    # 两条分支与 V5 的规则顺序一致，注册失败不产生指向 wg 的规则。
    if [ "$WG_ENABLED" = 1 ]; then
        cat << EOF > "$out"/outbounds.json
{
    "outbounds": [
        {
            "tag": "direct",
            "protocol": "freedom"
        },
        {
            "tag": "cf",
            "protocol": "vless",
            "settings": {
                "address": "$KOYEB_PUBLIC_DOMAIN",
                "port": 443,
                "id": "$CF_UUID",
                "encryption": "none"
            },
            "streamSettings": {
                "network": "xhttp",
                "security": "tls",
                "tlsSettings": {
                    "allowInsecure": false,
                    "serverName": "$CF_SNI",
                    "fingerprint": "chrome",
                    "echConfigList": "cloudflare-ech.com+https://1.1.1.1/dns-query",
                    "echForceQuery": "full"
                },
                "xhttpSettings": {
                    "mode": "stream-one",
                    "extra": {
                        "xPaddingPlacement": "queryInHeader",
                        "xPaddingKey": "_234567",
                        "xPaddingHeader": "234567",
                        "xPaddingObfsMode": true,
                        "xPaddingMethod": "tokenish"
                    },
                    "path": "/"
                }
            }
        },
        {
            "tag": "wg",
            "protocol": "wireguard",
            "settings": {
                "secretKey": "$private_key",
                "address": [ $addresses ],
                "peers": [
                    {
                    "publicKey": "$public_key",
                    "allowedIPs": [ $allowed_ips ],
                    "keepAlive": 25,
                    "endpoint": "162.159.192.1:2408"
                    }
                ],
            "reserved": [ $reserved ],
            "mtu": $mtu
            }
        }
    ]
}
EOF

        # wg观测文件
        cat << EOF > "$out"/observatory.json
{
    "observatory": {
        "subjectSelector": [
            "cf",
            "wg"
        ],
        "probeUrl": "http://www.gstatic.com/generate_204",
        "probeInterval": "5m",
        "enableConcurrency": true
    }
}
EOF

        # wg路由文件
        cat << EOF > "$out"/routing.json
{
    "routing": {
        "domainStrategy": "AsIs",
        "rules": [
            {
                "inboundTag": ["in-socks"],
                "outboundTag": "wg"
            },
            {
                "domain": [
                    "domain:fcc.gov",
                    "geosite:google-gemini"
                ],
                "outboundTag": "cf"
            },
            {
                "ip": ["geoip:cn"],
                "outboundTag": "cf"
            },
            {
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf"],
                "ip": ["geoip:cloudflare"],
                "balancerTag": "wg_fallback"
            },
            {
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf"],
                "balancerTag": "cf_fallback"
            }
        ],
        "balancers": [
            {
                "tag": "cf_fallback",
                "selector": ["cf"],
                "fallbackTag": "direct"
            },
            {
                "tag": "wg_fallback",
                "selector": ["wg"],
                "fallbackTag": "direct"
            }
        ]
    }
}
EOF
    else
        cat << EOF > "$out"/outbounds.json
{
    "outbounds": [
        {
            "tag": "direct",
            "protocol": "freedom"
        },
        {
            "tag": "cf",
            "protocol": "vless",
            "settings": {
                "address": "$KOYEB_PUBLIC_DOMAIN",
                "port": 443,
                "id": "$CF_UUID",
                "encryption": "none"
            },
            "streamSettings": {
                "network": "xhttp",
                "security": "tls",
                "tlsSettings": {
                    "allowInsecure": false,
                    "serverName": "$CF_SNI",
                    "fingerprint": "chrome",
                    "echConfigList": "cloudflare-ech.com+https://1.1.1.1/dns-query",
                    "echForceQuery": "full"
                },
                "xhttpSettings": {
                    "mode": "stream-one",
                    "extra": {
                        "xPaddingPlacement": "queryInHeader",
                        "xPaddingKey": "_234567",
                        "xPaddingHeader": "234567",
                        "xPaddingObfsMode": true,
                        "xPaddingMethod": "tokenish"
                    },
                    "path": "/"
                }
            }
        }
    ]
}
EOF

        # 观测文件
        cat << EOF > "$out"/observatory.json
{
    "observatory": {
        "subjectSelector": [
            "cf"
        ],
        "probeUrl": "http://www.gstatic.com/generate_204",
        "probeInterval": "5m",
        "enableConcurrency": true
    }
}
EOF

        # 路由文件
        cat << EOF > "$out"/routing.json
{
    "routing": {
        "domainStrategy": "AsIs",
        "rules": [
            {
                "domain": [
                    "domain:fcc.gov",
                    "geosite:google-gemini"
                ],
                "outboundTag": "cf"
            },
            {
                "ip": ["geoip:cn"],
                "outboundTag": "cf"
            }
        ]
    }
}
EOF
    fi
    cat << EOF > "$out"/log.json
{
    "log": {
        "logLevel": "error",
        "access": "none",
        "error": "/var/log/xray/error.log"
    }
}
EOF

    # GeoIP 和 GeoSite 自动更新及热重载
    cat << EOF > "$out"/geodata.json
{
    "geodata": {
        "cron": "0 4 * * *",
        "assets": [
            {
                "url": "$GEOIP_URL",
                "file": "geoip.dat"
            },
            {
                "url": "$GEOSITE_URL",
                "file": "geosite.dat"
            }
        ]
    }
}
EOF
    for f in "$out"/*.json; do jq -e . "$f" > /dev/null; done
}

# 离线渲染只使用新目录，不安装依赖、不注册、不修改正在运行的服务。
case "${1:-}" in
    --render)
        out=${2:?new directory}
        mkdir -- "$out"
        WG_ENABLED=0
        if [ "${3:-}" = wg ]; then
            WG_ENABLED=1
            private_key=fixture
            public_key=fixture
            addresses='"192.0.2.1/32"'
            allowed_ips='"0.0.0.0/0", "::/0"'
            reserved='1,2,3'
            mtu=1200
        fi
        render_ingress
        render_egress
        exit 0
        ;;
    '' | --check) ;;
    *) exit 2 ;;
esac
: "${CLOUDFLARED_TOKEN:?missing token}"
if [ "$REALM_ENABLED" = 1 ]; then : "${REALM_TOKEN:?missing token}"; fi
echo 'Koyeb V6'
umask 022
apk add --no-cache curl jq unzip nginx wireguard-tools ca-certificates runit
mkdir -p /run/nginx /var/lib/nginx/tmp/client_body /var/log/xray /run/xray6
chown root:nginx /run/xray6
chmod 2750 /run/xray6
out=/etc/xray/v6
mkdir -p "$out"
chmod 700 "$out"
export XRAY_LOCATION_ASSET="$out"
umask 077
render_ingress
nginx -t -c "$out/nginx.conf"
# 安装可执行文件，外部可指定经过确认的发行版标签。
fetch() {
    curl -fLsS --retry 3 --connect-timeout 10 --max-time 150 "$1" -o "$2"
}
release=latest/download
if [ -n "${XRAY_RELEASE:-}" ]; then release="download/$XRAY_RELEASE"; fi
fetch "https://github.com/XTLS/Xray-core/releases/$release/Xray-linux-64.zip" "$out/core.zip"
unzip -op "$out/core.zip" xray > /usr/local/bin/xray
rm "$out/core.zip"
fetch "$GEOIP_URL" "$out/geoip.dat"
fetch "$GEOSITE_URL" "$out/geosite.dat"
fetch https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 /usr/local/bin/cloudflared
chmod 755 /usr/local/bin/xray /usr/local/bin/cloudflared
if [ "$REALM_ENABLED" = 1 ]; then
    REALM_api=$(curl -fsSL https://api.github.com/repos/apernet/hysteria-realm-server/releases?per_page=1)
    REALM_url=$(echo "${REALM_api}" | jq -r '.[0].assets[] | select(.name | endswith("linux-amd64")) | .browser_download_url')
    curl -fsSL "${REALM_url}" -o /usr/local/bin/realm
    chmod +x /usr/local/bin/realm
fi
API_URL="${API_URL:-https://api.cloudflareclient.com/v0a2158/reg}"
CF_CLIENT_VERSION="${CF_CLIENT_VERSION:-a-7.21-0721}"
MTU="${MTU:-1200}"

err() {
    printf >&2 'ERROR: %s\n' "$*"
    exit 1
}

need_cmd() {
    command -v "$1" > /dev/null 2>&1 || err "missing command: $1"
}

check_deps() {
    need_cmd curl
    need_cmd jq
    need_cmd wg
    need_cmd base64
    need_cmd od
    need_cmd date
    need_cmd mktemp
}

utc_now() {
    date -u '+%Y-%m-%dT%H:%M:%S.000Z'
}

gen_keys() {
    private_key=$(wg genkey) || err 'failed to generate WireGuard private key'
    public_key_client=$(printf '%s' "$private_key" | wg pubkey) || err 'failed to derive WireGuard public key'
}

register_warp() {
    tmp_json=$(mktemp)
    trap 'rm -f "$tmp_json"' EXIT INT TERM

    payload=$(
        jq -cn \
            --arg key "$public_key_client" \
            --arg tos "$(utc_now)" \
            '{key:$key,tos:$tos}'
    ) || err 'failed to build registration payload'

    curl --max-time 20 -fsSL --tlsv1.3 -X POST "$API_URL" \
        -H "CF-Client-Version: $CF_CLIENT_VERSION" \
        -H 'Content-Type: application/json' \
        --data "$payload" \
        -o "$tmp_json" \
        || {
            echo "WARP registration request failed" >&2
            return 1
        }

    jq -e '
        (.config.client_id // "" | length > 0) and
        (.config.peers[0].public_key // "" | length > 0) and
        (.config.peers[0].endpoint.v4 // "" | length > 0) and
        (.config.interface.addresses.v4 // "" | length > 0)
    ' "$tmp_json" > /dev/null || {

        echo "unexpected WARP registration response" >&2
        return 1
    }
}

assign_warp_vars() {
    # 依赖：
    # 1. private_key 已经由 gen_keys() 生成
    # 2. tmp_json 是 Cloudflare WARP 注册接口返回内容的临时 JSON 文件
    # 3. jq 已安装
    # 4. base64 / od / awk 可用；Alpine BusyBox 默认通常有
    # 5. MTU 沿用 V5 默认 1200

    public_key=$(jq -r '.config.peers[0].public_key // empty' "$tmp_json")

    address_v4=$(jq -r '.config.interface.addresses.v4 // empty' "$tmp_json")
    address_v6=$(jq -r '.config.interface.addresses.v6 // empty' "$tmp_json")

    addresses=$(jq -rn \
        --arg v4 "$address_v4" \
        --arg v6 "$address_v6" '
        [
            if $v4 != "" then $v4 + "/32" else empty end,
            if $v6 != "" then $v6 + "/128" else empty end
        ]
        | map(@json)
        | join(", ")
    ')

    allowed_ips=$(jq -rn '
        ["0.0.0.0/0", "::/0"]
        | map(@json)
        | join(", ")
    ')

    reserved_str=$(jq -r '.config.client_id // empty' "$tmp_json")

    reserved=$(
        printf '%s' "$reserved_str" \
            | base64 -d 2> /dev/null \
            | od -An -tu1 -v \
            | awk '
            NF {
                for (i = 1; i <= NF; i++) {
                    printf "%s%s", sep, $i
                    sep = ", "
                }
            }
        '
    )

    mtu="$MTU"

}

main() {
    check_deps
    gen_keys

    if register_warp; then
        assign_warp_vars
        if printf '%s' "$reserved" | grep -Eq '^[0-9]+, [0-9]+, [0-9]+$'; then
            WG_ENABLED=1
        else
            echo "Invalid WARP reserved bytes, using fallback" >&2
        fi
    else
        echo "WARP registration failed, using V5 non-WG rules" >&2
    fi
}

# 增加 WG 注册状态变量
WG_ENABLED=0
main "$@"

rm -f "$tmp_json"
trap - EXIT INT TERM
render_egress
xray run -test -confdir "$out"
if [ "${1:-}" = --check ]; then
    echo "V6 config checks passed (WG_ENABLED=$WG_ENABLED)"
    exit 0
fi
unset WS_UUIDS XHTTP_UUIDS VLESS_DECRYPTION CF_UUID
printf '%s' "$CLOUDFLARED_TOKEN" > "$out/tunnel.secret"
if [ "$REALM_ENABLED" = 1 ]; then printf '%s' "$REALM_TOKEN" > "$out/realm.secret"; fi
unset CLOUDFLARED_TOKEN REALM_TOKEN
# runsv 独占启动权限。探针只请求重启，避免 cron 与探针同时拉起 Xray。
services=$(mktemp -d /run/koyeb6.XXXXXX)
ln -sfn "$services" /run/koyeb6-current
service() {
    mkdir -p "$services/$1"
    {
        echo '#!/bin/sh'
        echo 'set -e'
        cat
    } > "$services/$1/run"
    chmod 700 "$services/$1/run"
}
service xray << 'RUN'
# 只有 runsv 确认旧进程已退出后才执行。
if [ "$XHTTP_TRANSPORT" = unix ]; then
    rm -f /run/xray6/*.sock
fi
exec /usr/local/bin/xray run -confdir /etc/xray/v6
RUN
service nginx << 'RUN'
exec nginx -c /etc/xray/v6/nginx.conf -g 'daemon off;'
RUN
service tunnel << 'RUN'
exec /usr/local/bin/cloudflared tunnel --edge-ip-version 4 --protocol http2 --loglevel fatal run --token-file /etc/xray/v6/tunnel.secret
RUN
if [ "$REALM_ENABLED" = 1 ]; then
    service realm << 'RUN'
exec /usr/local/bin/realm --token "$(cat /etc/xray/v6/realm.secret)" --listen 127.0.0.1:5555
RUN
fi
service cron << 'RUN'
exec crond -f
RUN
cat << 'WG_CHECK_EOF' > /usr/local/bin/check_wg_cf.sh
#!/bin/sh

# ============================================================
# WG -> Cloudflare HTTPS 检测
# 连续两次传输失败后，自动重启 Xray
# ============================================================

SOCKS_PROXY="socks5h://127.0.0.1:10808"
TEST_URL="https://api.cloudflare.com/client/v4/ips"

CONNECT_TIMEOUT=5
MAX_TIME=15
RETRY_DELAY=5

LOG_FILE="/var/log/xray/wg_cf_probe.log"

# 防止检测任务并发
LOCK_DIR="/tmp/wg_cf_check.lock"

# 重启冷却时间：15分钟
RESTART_STAMP="/tmp/wg_cf_last_restart"
RESTART_COOLDOWN=900

mkdir -p /var/log/xray || exit 1

log() {
    printf '%s %s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        "$*" >> "$LOG_FILE"
}

# 获取执行锁
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    exit 0
fi

BODY_FILE=""
ERR_FILE=""

cleanup() {
    [ -n "$BODY_FILE" ] && rm -f "$BODY_FILE"
    [ -n "$ERR_FILE" ] && rm -f "$ERR_FILE"
    rmdir "$LOCK_DIR" 2>/dev/null || true
}

trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# 日志超过1MB时轮换
if [ -f "$LOG_FILE" ]; then
    LOG_SIZE=$(wc -c < "$LOG_FILE" | tr -d ' ')

    case "$LOG_SIZE" in
        ''|*[!0-9]*) LOG_SIZE=0 ;;
    esac

    if [ "$LOG_SIZE" -ge 1048576 ]; then
        mv -f "$LOG_FILE" "$LOG_FILE.1"
    fi
fi

BODY_FILE=$(mktemp /tmp/wg-cf-body.XXXXXX) || {
    log "ERROR cannot create body temp file"
    exit 1
}

ERR_FILE=$(mktemp /tmp/wg-cf-error.XXXXXX) || {
    log "ERROR cannot create error temp file"
    exit 1
}

# ============================================================
# 单次检测
# ============================================================

run_probe() {

    : > "$BODY_FILE"
    : > "$ERR_FILE"

    CURL_META=$(
        curl --silent --show-error \
            --proxy "$SOCKS_PROXY" \
            --noproxy "" \
            --connect-timeout "$CONNECT_TIMEOUT" \
            --max-time "$MAX_TIME" \
            --output "$BODY_FILE" \
            --write-out '%{http_code}|%{time_total}' \
            "$TEST_URL" \
            2>"$ERR_FILE"
    )

    CURL_RC=$?

    HTTP_CODE=${CURL_META%%|*}
    TOTAL_TIME=${CURL_META#*|}

    BODY_PREVIEW=$(head -c 220 "$BODY_FILE" | tr -d '\r\n')
    CURL_ERROR=$(head -c 160 "$ERR_FILE" | tr -d '\r\n')

    # 没有取得 HTTP 响应
    if [ "$CURL_RC" -ne 0 ] \
        || [ -z "$HTTP_CODE" ] \
        || [ "$HTTP_CODE" = "000" ]; then

        PROBE_STATE="TRANSPORT_FAIL"
        return 1
    fi

    # HTTP 2xx 且 Cloudflare API 返回 success=true
    case "$HTTP_CODE" in
        2[0-9][0-9])

            if grep -Eq '"success"[[:space:]]*:[[:space:]]*true' "$BODY_FILE"; then
                PROBE_STATE="OK"
                return 0
            fi
            ;;
    esac

    # 收到了 HTTP 响应，但 API 返回异常
    PROBE_STATE="API_RESPONSE_FAIL"
    return 2
}

# ============================================================
# 重启 Xray
# ============================================================

restart_xray() {

    NOW_EPOCH=$(date +%s)

    LAST_RESTART=0

    if [ -f "$RESTART_STAMP" ]; then
        LAST_RESTART=$(cat "$RESTART_STAMP")
    fi

    case "$LAST_RESTART" in
        ''|*[!0-9]*) LAST_RESTART=0 ;;
    esac

    # 15分钟冷却，防止反复重启
    if [ "$LAST_RESTART" -gt 0 ]; then

        ELAPSED=$((NOW_EPOCH - LAST_RESTART))

        if [ "$ELAPSED" -ge 0 ] \
            && [ "$ELAPSED" -lt "$RESTART_COOLDOWN" ]; then

            log "RESTART_SKIPPED cooldown=${ELAPSED}s"
            return 1
        fi
    fi

    printf '%s\n' "$NOW_EPOCH" > "$RESTART_STAMP"

    log "ACTION restarting Xray"

    if sv -w 15 restart /run/koyeb6-current/xray && sleep 2 && sv status /run/koyeb6-current/xray | grep -q '^run:'; then
        log "RESTART_OK Xray supervised"
        return 0
    fi
    log "RESTART_FAILED check supervisor"
    return 1
}

# ============================================================
# 第一次检测
# ============================================================

run_probe

if [ "$PROBE_STATE" = "OK" ]; then

    log "OK http=$HTTP_CODE time=${TOTAL_TIME}s body=$BODY_PREVIEW"
    exit 0

fi

if [ "$PROBE_STATE" = "API_RESPONSE_FAIL" ]; then

    log "API_RESPONSE_FAIL http=$HTTP_CODE time=${TOTAL_TIME}s body=$BODY_PREVIEW; WG transport reachable, no restart"
    exit 2

fi

log "WARN transport failure rc=$CURL_RC http=${HTTP_CODE:-000} error=$CURL_ERROR"

# ============================================================
# 第二次确认
# ============================================================

sleep "$RETRY_DELAY"

run_probe

if [ "$PROBE_STATE" = "OK" ]; then

    log "RECOVERED_AFTER_RETRY http=$HTTP_CODE time=${TOTAL_TIME}s"
    exit 0

fi

if [ "$PROBE_STATE" = "API_RESPONSE_FAIL" ]; then

    log "API_RESPONSE_FAIL_ON_RETRY http=$HTTP_CODE body=$BODY_PREVIEW; WG transport reachable, no restart"
    exit 2

fi

log "CONFIRMED transport failure after two attempts"

# ============================================================
# 确认故障后重启 Xray
# ============================================================

if ! restart_xray; then
    exit 1
fi

# ============================================================
# 重启后再次检测
# ============================================================

sleep 3

run_probe

if [ "$PROBE_STATE" = "OK" ]; then

    log "RECOVERED_AFTER_RESTART http=$HTTP_CODE time=${TOTAL_TIME}s"
    exit 0

fi

if [ "$PROBE_STATE" = "API_RESPONSE_FAIL" ]; then

    log "Xray restarted; HTTP response received but API failed http=$HTTP_CODE body=$BODY_PREVIEW"
    exit 2

fi

log "STILL_FAILED_AFTER_RESTART rc=$CURL_RC http=${HTTP_CODE:-000} error=$CURL_ERROR"

exit 1

WG_CHECK_EOF

chmod 700 /usr/local/bin/check_wg_cf.sh

mkdir -p /etc/crontabs
echo "*/15 * * * * curl -fsSL --max-time 20 https://$KOYEB_PUBLIC_DOMAIN/healthz >/dev/null" > /etc/crontabs/root
if [ "$WG_ENABLED" = 1 ]; then
    echo '*/2 * * * * /usr/local/bin/check_wg_cf.sh' >> /etc/crontabs/root
fi
rm -rf /tmp/wg_cf_check.lock
rm -f /tmp/wg_cf_last_restart /tmp/wg-cf-body.* /tmp/wg-cf-error.*
umask 022
exec runsvdir "$services"
