#!/bin/sh

# ============================================================
# Koyeb 容器入口 | Alpine Linux amd64 · BusyBox /bin/sh
# 部署前在私有副本中设置入站 UUID 和 ENC 密钥。平台变量见同目录 README.md。
# Nginx 在 55555 接收 Koyeb 的 / 路由，HTTP 健康检查使用 /healthz。
# 两套入口并存。按需在 Koyeb 添加 HTTP 端口，勾选 Public HTTPS access。
# Nginx 路径       直达路径       容器端口    同一行的两个入口共用认证和分流设置。
# /ngws             /ws            1010        WebSocket
# /ngws2cf          /ws2cf         2020        WebSocket，2cf 分流
# /ngxhttp          /xhttp         3030        普通 XHTTP
# /ngxhttp2cf       /xhttp2cf      4040        普通 XHTTP，2cf 分流
# /ngenc            /enc           5050        ENC + Vision
# /ngenc2cf         /enc2cf        6060        ENC + Vision，2cf 分流
# 直达端口使用 TCP 健康检查。/healthz 仅由 55555 的 Nginx 提供。
# Cloudflared 可直接连接 /run/xray 下的 Socket，隧道规则单独配置。
# ============================================================

# ============================================================
# 启动参数 | 下载依赖前检查必填变量
# ============================================================
# cloudflared 使用此令牌连接由 Cloudflare 管理的隧道。
: "${CLOUDFLARED_TOKEN:?missing CLOUDFLARED_TOKEN}"

# Realm 默认停用。启用时需同时配置令牌检查、下载、启动和定时巡检。
# CF_SNI 和 CF_UUID 用于 Xray 的 cf 出站，与隧道令牌和入站用户分开管理。
# : "${REALM_TOKEN:?missing REALM_TOKEN}"
: "${CF_SNI:?missing CF_SNI}"
: "${CF_UUID:?missing CF_UUID}"

# 填写裸域名，脚本分别拼接 cf 出站端口和 HTTPS 保活地址。
: "${KOYEB_PUBLIC_DOMAIN:?missing KOYEB_PUBLIC_DOMAIN}"
echo "start_v6 20270101v2 Alpine | WS + XHTTP TCP 1010/2020/3030/4040/5050/6060 + Unix Socket"

# ============================================================
# [网络性能优化] Go 并行度
#
# Koyeb Free 只有 0.1 vCPU。
# cloudflared 和 Xray 都是 Go 程序。
#
# 即使新版 Go 已经能识别 cgroup CPU quota，
# 自动并行度可能大于容器能持续使用的 CPU 份额。
# 对只有 0.1 vCPU 的实例，2 个并行执行线程仍明显高于实际 CPU 配额，
# 容易产生短时 CPU burst -> cgroup throttling。
#
# 固定 GOMAXPROCS=1：
# - 不限制 goroutine 数量
# - 不妨碍异步网络 I/O
# - 只限制同时执行 Go 代码的并行度
# - 目标是降低单个进程的突发 CPU 消耗，多个进程仍共享配额
#
# 如果外部已经显式指定 GOMAXPROCS，则尊重外部值。
# ============================================================
export GOMAXPROCS="${GOMAXPROCS:-1}"

# ============================================================
# [网络性能优化] Go 垃圾回收策略
#
# Koyeb Free 的 CPU 配额仅为 0.1 vCPU，
# 按常态内存约 170~180 MB 的负载估算，
# 相对于 512 MB 内存限制，仍有较多可用空间。
#
# Xray 和 cloudflared 均为 Go 程序，
# 各自拥有独立的 Go Runtime 和垃圾回收器。
#
# Go 默认 GOGC=100。
# 脚本设为 200，允许堆内存在两次 GC 之间
# 获得更多增长空间，降低由内存分配触发的 GC 频率。
#
# 预期收益：
# - 减少垃圾回收占用的 CPU 时间
# - 减少高并发请求期间的 GC 调度开销
# - 利用剩余内存换取一定的 CPU 性能余量
#
# 注意：
# - GOGC 不限制进程最大内存
# - GOGC 不改变 GOMAXPROCS 并行度
# - GOGC 不会关闭 GC
# - 实际收益取决于各进程的内存分配行为
#
# 如果外部已经显式指定 GOGC，则尊重外部值。
# ============================================================
export GOGC="${GOGC:-200}"

# 显示本次启动实际传给两个 Go 进程的参数，便于识别平台覆盖值。
echo "GOMAXPROCS=$GOMAXPROCS GOGC=$GOGC"

# 16 个入站 UUID | 替换所有启用的示例账号，检查每个入站的 clients 列表。
uuid0="00000000-0000-0000-0000-000000000000"
uuid1="11111111-1111-1111-1111-111111111111"
uuid2="22222222-2222-2222-2222-222222222222"
uuid3="33333333-3333-3333-3333-333333333333"
uuid4="44444444-4444-4444-4444-444444444444"
uuid5="55555555-5555-5555-5555-555555555555"
uuid6="66666666-6666-6666-6666-666666666666"
uuid7="77777777-7777-7777-7777-777777777777"
uuid8="88888888-8888-8888-8888-888888888888"
uuid9="99999999-9999-9999-9999-999999999999"
uuida="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
uuidb="bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
uuidc="cccccccc-cccc-cccc-cccc-cccccccccccc"
uuidd="dddddddd-dddd-dddd-dddd-dddddddddddd"
uuide="eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
uuidf="ffffffff-ffff-ffff-ffff-ffffffffffff"

# VLESS ENC | 服务端使用 decryption，客户端使用配对的 encryption。
decryption="mlkem768x25519plus.native.600s.YpQG-Oct_pBDuMd0HvPhMaH_JMsq1qJjkLEHyDaGuu9sy3kIe5EOKIZPrGahoqLtTRdCZRXWM8RkxMTqLP2Obw"
# encryption="mlkem768x25519plus.native.0rtt.yxqHhit6BVJpAHcvHisZ7DG8ctVXLPSFiotDrxmK18acqOYn4Mk8xZi4iqFnhQFLxUME-ZoMe9dc2LZW9nahmrvIu2xYAya5ZgYrgCox-LhIC6OZeym1FWitQ9NIz8MkPYoYTrMaXlKGozfLInknX7E4vPyRrhR7S2Gul4kuT6aUj2JiSSJZPVAtXGuwexA0cNjOUqF6Z7AYNSkojcF2aSJxm5hoaAFRIbEQqvqy5iib8FJRyCvHNqAFnVjFPzo8ZjMaNCgdoWTOUPkbsUaYlqewwJSUfAOneOwOxpcuRAIZKGZkYQLKtfHNUKknSAWKD9FdAgKUxVE8vKuzSRTKnMW2MJIkFNepeNWvwnQq2inF7_O0-nyq7KR1nVVv29ShM-w9UEWFOTBoD7AY8INlLtaddskjl_ci6odvJCalyueuAGlwZTmqjBicl9BNMJgCI2JSbKV9CpaTXXuZLnaLO0xHNZe20IkhcCiIsRAi-1JctKUXXtwoFDCd6HwRmutFsSgkStCwjvpDMSo7Jrksvqp9I_R1CQgf0ACBkhDAiYYjeLmxidNSutAz3TBhQVI5xkS1dPya-SUg2GCGRwsTxZzDlUeksEyW64kN9FOoTwYPNKeST5NJyPEOS0S_UPu7HDwOmkC4_VdOu_NhgbcfUCbC56tsUyuJSTq_PuQJhexIItiod1mhWPBNd1miKzpWXBgAF_Jx1uoGr3CANoefxZepTGssNoKwClgTQlihmbI_7Qt72rdjvWEkVZYw89rEq3d1dYBQ4RuMMspOk-dyaekyBLB3uhEATdZSONIz1Tq1zPYYQ5w92MmH68QL96uuUKLOI0Cpvui_r3cF5SQVwsqjJNnHG_lVtcuilUxoipsfPqGoZ3RP1ThfFZwU9KnPUkW5_kg0bjpYkkFmeDgXXBxntKCVOOFn0QufCfJQyXMxdykFDct_Vrsc_iAPPIOyDmZ4bNh9iuHID6C3I1touXd2jEN3JugCvPLD2yGIAxeemDFaEWuDy3MDdthyQHxKgPmyziMulXug1-mWzihRL6GUsaLA3ffMJ4UPH3y3y9wzXSGnnpSIFPvO3YmL4bAV4ETEtuWnM3J-rGsMOCG36BhfRQVvlTBxqyFRFgzLMlGi5LY2plxV1spUaNsc0aaGCwwvTpp67tCaz7KEOniCFcA8LzZP7ummtdMohxq2N3Rty5dL14SC91i9ZQg7_wijylSTT3zFyWZONLF-Nve3eoO35VZsM2PEjmN2EtCYPYkXB8JW26GOJCVBihtTiIN4dxAcWRJWciNzTMMIxecJnDZ271VLFPJHMMMG1XbDIBvIFOIqy1g-CiRtBmFujPQWvOHPGrtHuSN5iPG3eSCM20NeM_ymWflkCuVz6MQ4YaRPS8IqwtB1kIBUDYJUxxC93spp-NB1TJlvzaLOYshoHqJuSUSx8akMAciG1SbDelhWLaWuN7LCxmtn8PJ3ooqX-iSjwyrJsftMBDoka4sI_CCINAIHWlwlsapr1dFVGYcwzddSFxgNFOyRmeIOmBkPnoN65ADF6ACDC0AbTxNhYepTmsM-Wxc2yM67bhLbVf4"

# ========== 安装curl jq unzip nginx wireguard-tools ca-certificates
echo "安装curl jq unzip nginx wireguard-tools ca-certificates"

# 使用 Alpine 镜像配置的软件源。wireguard-tools-wg 提供注册时生成密钥所需的 wg。
# 安装或证书更新失败就停止。记录 Alpine 和 Nginx 版本，便于排查 latest 镜像变化。
echo "Alpine $(cat /etc/alpine-release)"
apk add --no-cache curl jq unzip nginx wireguard-tools-wg ca-certificates || exit 1
update-ca-certificates || exit 1
nginx -v

# ========== 安装 Xray
echo "安装xray"

# /xray 用于暂存下载包，程序安装在 /usr/local/bin。
mkdir -p /xray || exit 1

# 从 GitHub 返回的首个 Release 选择 amd64 包。找不到匹配资源时终止安装。
# 下载最多额外重试两次，限制连接和单次传输时间。只解压 xray，避免重复解压另行下载的规则库。
# 每一步检查退出状态，避免安装未完成就启动。输出实际版本以便排障。
XRAY_api=$(curl -fsSL --retry 2 --connect-timeout 10 --max-time 60 https://api.github.com/repos/XTLS/xray-core/releases?per_page=1) || exit 1
XRAY_url=$(printf '%s' "$XRAY_api" | jq -er 'first(.[0].assets[] | select(.name == "Xray-linux-64.zip") | .browser_download_url | select(type == "string" and length > 0))') || exit 1
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "${XRAY_url}" -o /xray/xray.zip || exit 1
unzip -o /xray/xray.zip xray -d /xray || exit 1

mv /xray/xray /usr/local/bin/xray || exit 1
chmod +x /usr/local/bin/xray || exit 1
xray version

# 配置包含认证资料和 WG 私钥，仅允许运行 Xray 的 root 访问。
mkdir -p /etc/xray/confs /var/log/xray || exit 1
chmod 700 /etc/xray/confs || exit 1
export XRAY_LOCATION_ASSET=/etc/xray/confs

# 下载传统 GeoIP 和 GeoSite
GEOIP_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat"
GEOSITE_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"

# 两个规则库都需要下载成功，否则依赖 GeoIP 和 GeoSite 的路由无法正常加载。
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "$GEOIP_URL" -o /etc/xray/confs/geoip.dat || exit 1
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "$GEOSITE_URL" -o /etc/xray/confs/geosite.dat || exit 1

rm -rf /xray

# ========== 注册 Cloudflare WARP 并提取 WireGuard 参数
echo "warp-reg.sh注册warp"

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
    # 临时文件创建失败也进入 Direct 回退。
    tmp_json=$(mktemp) || return 1
    trap 'rm -f "$tmp_json"' EXIT INT TERM

    payload=$(
        jq -cn \
            --arg key "$public_key_client" \
            --arg tos "$(utc_now)" \
            '{key:$key,tos:$tos}'
    ) || err 'failed to build registration payload'

    # 限制注册等待时间。注册 POST 不自动重试，失败时使用不含 WG 的配置。
    curl -fsSL --connect-timeout 10 --max-time 30 --tlsv1.3 -X POST "$API_URL" \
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
        # 注册响应可能含敏感资料，只输出下面的错误提示。
        echo "unexpected WARP registration response" >&2
        return 1
    }
}

make_reserved() {
    # Xray 要求 WARP Reserved 恰好为 3 字节。
    # 先独立检查 base64 的退出状态，不能让管道末尾的 od/awk 掩盖解码失败。
    # 二进制数据写入临时文件，避免 shell 变量丢失 NUL 字节。
    client_id=$(jq -er '.config.client_id | select(type == "string" and length > 0)' "$tmp_json") || return 1
    reserved_file=$(mktemp) || return 1
    if ! printf '%s' "$client_id" | base64 -d > "$reserved_file" 2> /dev/null; then
        rm -f "$reserved_file"
        return 1
    fi
    if [ "$(wc -c < "$reserved_file" | tr -d ' ')" != 3 ]; then
        rm -f "$reserved_file"
        return 1
    fi
    reserved=$(od -An -tu1 -v "$reserved_file" | awk 'NF { for (i=1; i<=NF; i++) { printf "%s%s", sep, $i; sep=", " } }')
    rm -f "$reserved_file"
    [ -n "$reserved" ]
}

assign_warp_vars() {
    # 依赖：
    # 1. private_key 已经由 gen_keys() 生成
    # 2. tmp_json 是 Cloudflare WARP 注册接口返回内容的临时 JSON 文件
    # 3. jq 已安装
    # 4. base64 / od / awk 可用；Alpine BusyBox 默认通常有
    # MTU 默认 1200，可通过同名环境变量覆盖。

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

    # reserved 使用 make_reserved 校验过的三个字节。

    mtu="$MTU"

}

main() {
    check_deps
    gen_keys

    # 注册与 Reserved 校验均成功才启用 WG。
    # 清空 reserved 会使后面的配置生成逻辑选择不含 WG 的分支。
    reserved=""
    if register_warp && make_reserved; then
        assign_warp_vars
    else
        reserved=""
        echo "WARP registration or Reserved validation failed, falling back to direct" >&2
    fi
    # 注册响应含密钥等信息，使用结束即删除，不等容器退出。
    [ -z "${tmp_json:-}" ] || rm -f "$tmp_json"
}

# 只有 WG 参数齐全时才启用 WireGuard 出站和外部探测任务。
WG_ENABLED=0
main "$@"

# ========== 生成 Xray 配置
echo "写入xray"

# 配置分支 | 参数缺失时生成 direct 和 cf 出站，跳过 WG 探测及专属分流。

if [ -z "$private_key" ] \
    || [ -z "$addresses" ] \
    || [ -z "$public_key" ] \
    || [ -z "$allowed_ips" ] \
    || [ -z "$reserved" ] \
    || [ -z "$mtu" ]; then
    echo "注册warp 失败"

    # 出站 | direct 为默认出口，cf 处理下方规则指定的目标。
    cat << EOF > /etc/xray/confs/outbounds.json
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
    cat << EOF > /etc/xray/confs/observatory.json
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

    # 路由 | 指定域名与中国大陆 IP 走 cf，其余流量默认直连。
    cat << EOF > /etc/xray/confs/routing.json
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

else
    echo "注册warp 成功"
    WG_ENABLED=1

    # 出站 | direct、cf 和 wg
    # noKernelTun 让 Xray 在用户态处理 WireGuard 流量，
    # 适合无法配置内核隧道设备的容器。
    cat << EOF > /etc/xray/confs/outbounds.json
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
            "noKernelTun": true,
            "mtu": $mtu
            }
        }
    ]
}
EOF

    # wg观测文件
    cat << EOF > /etc/xray/confs/observatory.json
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

    # 路由按顺序匹配。探测走 wg，全局规则优先于 2cf 分流，两个均衡器均回退到 direct。
    cat << EOF > /etc/xray/confs/routing.json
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
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf","koyeb_ws_cf","koyeb_xhttp_cf","koyeb_enc_xhttp_cf"],
                "ip": ["geoip:cloudflare"],
                "balancerTag": "wg_fallback"
            },
            {
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf","koyeb_ws_cf","koyeb_xhttp_cf","koyeb_enc_xhttp_cf"],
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

fi

# ============================================================
# 本地入站 | SOCKS 探测、WebSocket 和 XHTTP
# ============================================================
# SOCKS 仅监听回环地址的 10808，供 check_wg_cf.sh 探测使用。
# 两条 WebSocket 和四条 XHTTP 使用独立的 Unix Socket。
# Nginx 与 cloudflared 可分别连接同一 Socket，不需要彼此转发。
# listen 末尾的 ,0660 指定文件权限。Nginx 和隧道配置只填写文件路径。
# 修改 Socket 名称时，同步检查下方启动巡检、Nginx upstream 和隧道规则。
# 嗅探 HTTP、TLS 和 QUIC。routeOnly 让嗅探结果用于路由判断，连接目标保持不变。
# 按目标和入站标签分流，无需从外部请求头解析访客地址。
cat << EOF > /etc/xray/confs/inbounds.json
{
    "inbounds": [
        {
            "tag": "in-socks",
            "port": 10808,
            "listen": "127.0.0.1",
            "protocol": "socks",
            "settings": {
                "udp": true,
                "ip": "127.0.0.1"
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_ws",
            "listen": "/run/xray/vless_ws.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "none",
                "clients": [
                    {
                        "id": "$uuid0"
                    },
                    {
                        "id": "$uuid1"
                    },
                    {
                        "id": "$uuid2"
                    },
                    {
                        "id": "$uuid3"
                    },
                    {
                        "id": "$uuid4"
                    },
                    {
                        "id": "$uuid5"
                    },
                    {
                        "id": "$uuid6"
                    },
                    {
                        "id": "$uuid7"
                    },
                    {
                        "id": "$uuid8"
                    },
                    {
                        "id": "$uuid9"
                    }
                ]
            },
            "streamSettings": {
                "network": "ws",
                "wsSettings": {
                    "path": "/ngws"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_ws_cf",
            "listen": "/run/xray/vless_ws_cf.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "none",
                "clients": [
                    {
                        "id": "$uuid0"
                    },
                    {
                        "id": "$uuid1"
                    },
                    {
                        "id": "$uuid2"
                    },
                    {
                        "id": "$uuid3"
                    },
                    {
                        "id": "$uuid4"
                    },
                    {
                        "id": "$uuid5"
                    },
                    {
                        "id": "$uuid6"
                    },
                    {
                        "id": "$uuid7"
                    },
                    {
                        "id": "$uuid8"
                    },
                    {
                        "id": "$uuid9"
                    }
                ]
            },
            "streamSettings": {
                "network": "ws",
                "wsSettings": {
                    "path": "/ngws2cf"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_xhttp",
            "listen": "/run/xray/vless_xhttp.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "none",
                "clients": [
                    {
                        "id": "$uuida"
                    },
                    {
                        "id": "$uuidb"
                    },
                    {
                        "id": "$uuidc"
                    },
                    {
                        "id": "$uuidd"
                    },
                    {
                        "id": "$uuide"
                    },
                    {
                        "id": "$uuidf"
                    }
                ]
            },
            "streamSettings": {
                "network": "xhttp",
                "xhttpSettings": {
                    "path": "/ngxhttp",
                    "mode": "auto"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_xhttp_cf",
            "listen": "/run/xray/vless_xhttp_cf.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "none",
                "clients": [
                    {
                        "id": "$uuida"
                    },
                    {
                        "id": "$uuidb"
                    },
                    {
                        "id": "$uuidc"
                    },
                    {
                        "id": "$uuidd"
                    },
                    {
                        "id": "$uuide"
                    },
                    {
                        "id": "$uuidf"
                    }
                ]
            },
            "streamSettings": {
                "network": "xhttp",
                "xhttpSettings": {
                    "path": "/ngxhttp2cf",
                    "mode": "auto"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_enc_xhttp",
            "listen": "/run/xray/vless_enc_xhttp.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "$decryption",
                "flow": "xtls-rprx-vision",
                "clients": [
                    {
                        "id": "$uuida"
                    },
                    {
                        "id": "$uuidb"
                    },
                    {
                        "id": "$uuidc"
                    },
                    {
                        "id": "$uuidd"
                    },
                    {
                        "id": "$uuide"
                    },
                    {
                        "id": "$uuidf"
                    }
                ]
            },
            "streamSettings": {
                "network": "xhttp",
                "xhttpSettings": {
                    "path": "/ngenc",
                    "mode": "auto"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        },
        {
            "tag": "vless_enc_xhttp_cf",
            "listen": "/run/xray/vless_enc_xhttp_cf.sock,0660",
            "protocol": "vless",
            "settings": {
                "decryption": "$decryption",
                "flow": "xtls-rprx-vision",
                "clients": [
                    {
                        "id": "$uuida"
                    },
                    {
                        "id": "$uuidb"
                    },
                    {
                        "id": "$uuidc"
                    },
                    {
                        "id": "$uuidd"
                    },
                    {
                        "id": "$uuide"
                    },
                    {
                        "id": "$uuidf"
                    }
                ]
            },
            "streamSettings": {
                "network": "xhttp",
                "xhttpSettings": {
                    "path": "/ngenc2cf",
                    "mode": "auto"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true
            }
        }
    ]
}
EOF

# ============================================================
# Koyeb 直达入站 | 同一套认证配置，两种接入方式
#
# Koyeb 网关从容器外访问，直达入口监听 0.0.0.0。1010 需要允许绑定低端口。
# 用安装阶段已有的 jq 从同一份配置复制客户端、嗅探及传输设置，
# 避免后续改 UUID 时遗漏一条线路。只有地址、端口、标签和服务端 path 不同。
# 分别复制对应入站，保留各自的 UUID、decryption 和 flow。
# WG 启用时，三个 *_cf 直达标签也加入上方 wg_fallback 和 cf_fallback 规则。
# Koyeb 去掉前缀后，保留的会话 ID、序号等由 Xray 根路径处理。
# 先写临时文件再替换，防止重定向截断原 JSON。jq 只在安装阶段使用。
# ============================================================
infile=/etc/xray/confs/inbounds.json
jq -e '
    def direct_inbound($source; $tag; $port):
        [.inbounds[] | select(.tag == $source)] as $src
        | if ($src | length) != 1 then error("expected one inbound: " + $source)
          else $src[0]
            | .tag = $tag
            | .listen = "0.0.0.0"
            | .port = $port
            | if .streamSettings.network == "ws" then .streamSettings.wsSettings.path = "/"
              elif .streamSettings.network == "xhttp" then .streamSettings.xhttpSettings.path = "/"
              else error("unexpected transport: " + $source)
              end
          end;
    .inbounds += [
        direct_inbound("vless_ws";           "koyeb_ws";           1010),
        direct_inbound("vless_ws_cf";        "koyeb_ws_cf";        2020),
        direct_inbound("vless_xhttp";        "koyeb_xhttp";        3030),
        direct_inbound("vless_xhttp_cf";     "koyeb_xhttp_cf";     4040),
        direct_inbound("vless_enc_xhttp";    "koyeb_enc_xhttp";    5050),
        direct_inbound("vless_enc_xhttp_cf"; "koyeb_enc_xhttp_cf"; 6060)
    ]
' "$infile" > "$infile.tmp" && mv "$infile.tmp" "$infile" || exit 1

# log文件
cat << EOF > /etc/xray/confs/log.json
{
    "log": {
        "logLevel": "error",
        "access": "none",
        "error": "/var/log/xray/error.log"
    }
}
EOF

# GeoIP 和 GeoSite 自动更新及热重载
cat << EOF > /etc/xray/confs/geodata.json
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

# ============================================================
# Xray 启动与恢复
# ============================================================
# 首次启动、cron 巡检和 WG 故障恢复都调用 start_xray.sh。
# Unix Socket 在强制终止后可能残留，三个入口共用一把锁和同一套清理顺序。
cat << 'XRAY_START_EOF' > /usr/local/bin/start_xray.sh || exit 1
#!/bin/sh
# 手工单独启动或巡检拉起时也采用相同的 GC 默认值，已有环境变量优先。
export GOGC="${GOGC:-200}"
export GOMAXPROCS="${GOMAXPROCS:-1}"
export XRAY_LOCATION_ASSET=/etc/xray/confs
# 持锁到启动检查完成，避免两个任务同时删除对方的 Socket。
exec 9>/run/xray-start.lock || exit 1
flock -x 9 || exit 1

# 巡检与清理使用同一份清单，只管理这六个入站。
SOCKET_NAMES="vless_ws vless_ws_cf vless_xhttp vless_xhttp_cf vless_enc_xhttp vless_enc_xhttp_cf"
# 只检查本地启动条件，不把外网故障当作 Socket 故障。
sockets_ready() {
    for socket in $SOCKET_NAMES; do
        [ -S "/run/xray/$socket.sock" ] || return 1
    done
}

# 巡检发现进程存在但 Socket 缺失时，在锁内重启 Xray。
if [ "${1:-}" = restart ] || { pgrep -x "/usr/local/bin/xray" >/dev/null 2>&1 && ! sockets_ready; }; then
    # BusyBox pgrep -x 按启动时的绝对路径匹配 Xray。先发 TERM，等待超时后再强制结束。
    # 获取 Xray PID
    XRAY_PIDS=$(pgrep -x "/usr/local/bin/xray" 2>/dev/null || true)

    # 优雅停止
    if [ -n "$XRAY_PIDS" ]; then

        for PID in $XRAY_PIDS; do
            kill -TERM "$PID" 2>/dev/null || true
        done

        # 最多等待10秒
        i=0

        while [ "$i" -lt 10 ]; do

            if ! pgrep -x "/usr/local/bin/xray" >/dev/null 2>&1; then
                break
            fi

            sleep 1
            i=$((i + 1))
        done

        # 仍未退出才强制结束
        XRAY_PIDS=$(pgrep -x "/usr/local/bin/xray" 2>/dev/null || true)

        if [ -n "$XRAY_PIDS" ]; then

            for PID in $XRAY_PIDS; do
                kill -KILL "$PID" 2>/dev/null || true
            done

            sleep 1
        fi
    fi

    # 确认旧进程已经退出
    if pgrep -x "/usr/local/bin/xray" >/dev/null 2>&1; then
        echo "RESTART_FAILED old Xray process still exists" >&2
        exit 1
    fi
elif pgrep -x "/usr/local/bin/xray" >/dev/null; then
    # 进程与六个 Socket 均存在才直接返回，不清理正常连接。
    exit 0
fi

# 仅清理 Xray 专用目录。关闭子进程的 9 号描述符，防止它一直占锁。
for socket in $SOCKET_NAMES; do
    rm -f "/run/xray/$socket.sock" || exit 1
done
# 启动 Xray
nohup /usr/local/bin/xray run -confdir /etc/xray/confs/ 9>&- >/var/log/xray/startup.log 2>&1 &
pid=$!
# 启动后先等待 2 秒，再逐秒检查，总等待时间约 15 秒。
# PID 存活且六个 Socket 均创建才返回成功；这不是端到端连通性测试。
sleep 2
i=2
while kill -0 "$pid" 2>/dev/null; do
    if sockets_ready; then
        exit 0
    fi
    [ "$i" -lt 15 ] || break
    sleep 1
    i=$((i + 1))
done
echo "Xray 启动失败或 Socket 未就绪，请查看 /var/log/xray/startup.log" >&2
# 防止失败的启动留下后台进程；下一次巡检可重新启动。
kill -TERM "$pid" 2>/dev/null || true
exit 1
XRAY_START_EOF
chmod 700 /usr/local/bin/start_xray.sh || exit 1

# ============================================================
# WG -> Cloudflare HTTPS 连通性检测
# ============================================================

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
# BusyBox flock 随文件描述符关闭释放锁。锁文件存在时也可以正常获取锁。
LOCK_FILE="/run/wg_cf_check.lock"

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
# 8 号描述符持有探测锁。其他探测仍在运行时跳过本轮。
exec 8>"$LOCK_FILE" || exit 1
flock -n -x 8 || exit 0

BODY_FILE=""
ERR_FILE=""

cleanup() {
    [ -n "$BODY_FILE" ] && rm -f "$BODY_FILE"
    [ -n "$ERR_FILE" ] && rm -f "$ERR_FILE"
    # 脚本退出时自动释放文件锁，清理函数只需删除临时文件。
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

    # 由 start_xray.sh 统一停止和拉起进程，探测脚本负责冷却与复测。
    # 调用时关闭子进程的探测锁描述符，父进程继续持锁直到复测结束。
    if /usr/local/bin/start_xray.sh restart 8>&-; then
        log "RESTART_OK Xray process started"
        return 0
    else
        log "RESTART_FAILED Xray process did not start"
        return 1
    fi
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

# 探测脚本无法执行时立即报错，避免部署后才发现定时任务失效。
chmod 700 /usr/local/bin/check_wg_cf.sh || exit 1

# ========== 安装 cloudflared
echo "安装cfd"
# 限时下载 cloudflared，安装成功后输出版本用于排障。
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o /usr/local/bin/cloudflared || exit 1
chmod +x /usr/local/bin/cloudflared || exit 1
cloudflared --version

# ========= 安装REALM
# 可选组件 Realm | 默认跳过下载，启用前请检查令牌和末尾的启动、巡检命令。
# REALM_api=$(curl -fsSL https://api.github.com/repos/apernet/hysteria-realm-server/releases?per_page=1)
# REALM_url=$(echo "${REALM_api}" | jq -r '.[0].assets[] | select(.name | endswith("linux-amd64")) | .browser_download_url')
# curl -fsSL "${REALM_url}" -o /usr/local/bin/realm
# chmod +x /usr/local/bin/realm

# ========== Docker Hub 反代
echo "写入 docker registry 反代 nginx 配置"

# /run/xray 的 2750 权限包含 setgid，使新 Socket 继承 nginx 组。
# Nginx 可进入目录并连接 0660 的 Socket，无权在目录内增删文件。
mkdir -p /run/nginx /var/lib/nginx/tmp/client_body /run/xray || exit 1
chown root:nginx /run/xray || exit 1
chmod 2750 /run/xray || exit 1

cat << 'EOF' > /etc/nginx/nginx.conf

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
    # WS 握手升级后独占上游连接，不配置空闲连接池。
    upstream local_vless_ws {
        server unix:/run/xray/vless_ws.sock;
    }
    upstream local_vless_ws_cf {
        server unix:/run/xray/vless_ws_cf.sock;
    }

    # 四条 XHTTP 路由各用一个独立连接池，每个池只连接对应的 Socket。
    # 每池最多缓存 32 条空闲连接，活跃请求数不受这个数值限制。此处不写权限后缀。
    upstream local_vless_xhttp {
        server unix:/run/xray/vless_xhttp.sock;
        keepalive 32;
    }
    upstream local_vless_xhttp_cf {
        server unix:/run/xray/vless_xhttp_cf.sock;
        keepalive 32;
    }
    upstream local_vless_enc_xhttp {
        server unix:/run/xray/vless_enc_xhttp.sock;
        keepalive 32;
    }
    upstream local_vless_enc_xhttp_cf {
        server unix:/run/xray/vless_enc_xhttp_cf.sock;
        keepalive 32;
    }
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

    server {
        # Nginx 接收 Koyeb 根路由，直达路径由网关交给 Xray 对应的 TCP 端口。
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


        # =========================================================
        # Xray WebSocket
        # =========================================================

        # 普通 WebSocket 入口
        # /ngws -> Xray /run/xray/vless_ws.sock
        location = /ngws {
            proxy_pass http://local_vless_ws;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            proxy_buffering off;
            proxy_request_buffering off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
        }

        # 参与 2cf 分流的 WebSocket 入口
        # /ngws2cf -> Xray /run/xray/vless_ws_cf.sock
        location = /ngws2cf {
            proxy_pass http://local_vless_ws_cf;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            proxy_buffering off;
            proxy_request_buffering off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
        }


        # =========================================================
        # Xray XHTTP
        # =========================================================

        # 注意：
        # XHTTP 实际请求不只有 /ngxhttp，
        # 还会出现：
        #
        # /ngxhttp/<session-id>
        # /ngxhttp/<session-id>/<sequence>
        #
        # 所以不能使用：
        #
        # location = /ngxhttp
        #
        # 必须匹配 /ngxhttp 及其所有子路径。

        # 普通 XHTTP
        # /ngxhttp 通过 Unix Socket 转发至 local_vless_xhttp。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/ngxhttp(?:/|$) {
            proxy_pass http://local_vless_xhttp;
            # 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;

            # XHTTP 不是 WebSocket，不传 Upgrade
            proxy_set_header Connection "";
            # 显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            # 禁止缓存和请求缓冲，确保流式传输
            proxy_buffering off;
            proxy_request_buffering off;
            proxy_cache off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;

            add_header X-Accel-Buffering no always;
        }

        # 普通 XHTTP，参与 2cf 分流
        # /ngxhttp2cf 通过 Unix Socket 转发至 local_vless_xhttp_cf。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/ngxhttp2cf(?:/|$) {
            proxy_pass http://local_vless_xhttp_cf;
            # 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Connection "";
            # 显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            proxy_buffering off;
            proxy_request_buffering off;
            proxy_cache off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;

            add_header X-Accel-Buffering no always;
        }

        # ENC + Vision
        # /ngenc 通过 Unix Socket 转发至 local_vless_enc_xhttp。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/ngenc(?:/|$) {
            proxy_pass http://local_vless_enc_xhttp;
            # 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;

            # XHTTP 不是 WebSocket，不传 Upgrade
            proxy_set_header Connection "";
            # 显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            # 禁止缓存和请求缓冲，确保流式传输
            proxy_buffering off;
            proxy_request_buffering off;
            proxy_cache off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;

            add_header X-Accel-Buffering no always;
        }

        # ENC + Vision，参与 2cf 分流
        # /ngenc2cf 通过 Unix Socket 转发至 local_vless_enc_xhttp_cf。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/ngenc2cf(?:/|$) {
            proxy_pass http://local_vless_enc_xhttp_cf;
            # 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Connection "";
            # 显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # 清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            proxy_buffering off;
            proxy_request_buffering off;
            proxy_cache off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;

            add_header X-Accel-Buffering no always;
        }


        # =========================================================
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

EOF

# 启动前分别校验两份配置。--check 用于全新测试容器，仍会安装软件、注册 WARP 和写配置，
# 校验后退出，不启动服务或写入 cron。它不检查实际 Socket 权限和公网连通性。
nginx -t -c /etc/nginx/nginx.conf || exit 1
/usr/local/bin/xray run -test -confdir /etc/xray/confs/ || exit 1
if [ "${1:-}" = --check ]; then
    echo "V6 configuration checks passed (WG_ENABLED=$WG_ENABLED)"
    exit 0
fi

# ========== 定时任务写入 /etc/crontabs/root
cat << EOF > /etc/crontabs/root

# 锚定 master 进程命令行开头，避免把正在执行本条命令的 shell 当作 Nginx。
*/10 * * * * pgrep -f "^nginx: master process" > /dev/null || /usr/sbin/nginx -c /etc/nginx/nginx.conf

# 每十分钟按启动时的绝对路径检查 cloudflared，缺失时使用 IPv4 和 HTTP/2 重连。
*/10 * * * * pgrep -x "/usr/local/bin/cloudflared" > /dev/null || nohup /usr/local/bin/cloudflared tunnel --edge-ip-version 4 --protocol http2 --loglevel fatal run --token "$CLOUDFLARED_TOKEN" > /dev/null 2>&1 &

# 十分钟一次的补启动交给统一脚本，和 WG 重启互斥。
*/10 * * * * /usr/local/bin/start_xray.sh

# */25 * * * * pgrep -x "/usr/local/bin/realm" > /dev/null || /usr/local/bin/realm --token "$REALM_TOKEN" --listen 127.0.0.1:5555 > /dev/null 2>&1 &

*/15 * * * * curl -fsSL --max-time 20 "https://$KOYEB_PUBLIC_DOMAIN/healthz" > keep_alive.log

EOF

# WARP 外部检测每小时第 7、37 分钟执行，避开整十分钟巡检。
# 仅 WG 注册成功时写入。内置 Observatory 每 5 分钟探测，WG 保活为 25 秒。
if [ "$WG_ENABLED" = "1" ]; then
    echo "7,37 * * * * /usr/local/bin/check_wg_cf.sh" >> /etc/crontabs/root
fi

# ========== 启动
# 清理
# 运行时由 Xray 处理 WireGuard 流量，生成配置后即可卸载密钥工具。
apk del jq unzip wireguard-tools-wg
# apk cache clean
# ============================================================
# 清理上次运行遗留的临时状态
# 必须在启动后台任务和 crond 之前执行
# ============================================================
# 清理探测临时文件和重启时间记录。运行锁由 flock 管理。
rm -f /tmp/wg_cf_last_restart
rm -f /tmp/wg-cf-body.*
rm -f /tmp/wg-cf-error.*

# 先确认 Xray 进程和六个 Socket 就绪，再启动 Nginx 提供 /healthz。
# 如果 Nginx 启动失败则退出，避免只剩 cron 在运行。
echo "后台启动xray"
/usr/local/bin/start_xray.sh || exit 1

echo "后台启动nginx docker registry proxy"
nginx -c /etc/nginx/nginx.conf || exit 1

echo "后台启动cloudflared"
nohup /usr/local/bin/cloudflared tunnel --edge-ip-version 4 --protocol http2 --loglevel fatal run --token "$CLOUDFLARED_TOKEN" > /dev/null 2>&1 &

# 可选组件 Realm | 启用时同时检查下载步骤及定时巡检。

# echo "后台启动realm"
# nohup /usr/local/bin/realm --token "$REALM_TOKEN" --listen 127.0.0.1:5555 > /dev/null 2>&1 &

echo "前台启动crond保活容器"
# 前台 crond 接替启动 shell，负责执行巡检、保活和探测任务。
exec crond -f
