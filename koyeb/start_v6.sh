#!/bin/sh

# ============================================================
# [V6] Alpine 容器。基于 V5.1 文件 47352968a8564d3a9fff81fe9d03b80fc16d950d。
# 继续使用原有必填变量。部署前替换示例 UUID 和 ENC 密钥，不要公开真实凭据。
# Koyeb HTTP 55555 路由 / 保留全部旧入口，健康检查仍用 /healthz。
# 两套入口并存。按需在 Koyeb 添加 HTTP 端口，勾选 Public HTTPS access。
# 原 Nginx 路径    直达路径       容器端口    客户端复制对应原节点，只改 path。
# /xhttp           /fast          33333       普通 XHTTP
# /xhttp2cf        /fast2cf       33334       普通 XHTTP，沿用原 2cf 分流
# /enc             /fastenc       33335       ENC + Vision
# /enc2cf          /fastenc2cf    33336       ENC + Vision，沿用原 2cf 分流
# 直达端口使用 TCP 健康检查。/healthz 仅由 55555 的 Nginx 提供。
# 撤掉直达路由不影响原路径。Cloudflared 继续直连原 Socket。
# ============================================================

# 基于alpine容器的原始sh
# [V5.1] 以原始 V5 为底稿。搜索方括号内的 V5.1 可逐处查看修改。
# Xray 的 JSON 不接受 # 注释，字段变更统一标在对应写入命令上方。
# 从环境变量中获取 CLOUDFLARED_TOKEN，如果没有则退出脚本
: "${CLOUDFLARED_TOKEN:?missing CLOUDFLARED_TOKEN}"

# [V5.1] V5 要求 Realm 令牌，但启动和保活命令均已注释。停用期间不再要求填写。
# 手动启用时请同时恢复此项检查、安装和末尾两处命令。
# : "${REALM_TOKEN:?missing REALM_TOKEN}"
: "${CF_SNI:?missing CF_SNI}"
: "${CF_UUID:?missing CF_UUID}"

# [V5.1] CF 出站和保活地址都依赖这个域名，缺失时在下载前报错。启动日志标明版本。
: "${KOYEB_PUBLIC_DOMAIN:?missing KOYEB_PUBLIC_DOMAIN}"
echo "start_v6 20270101 Alpine | XHTTP TCP 33333-33336 + Unix Socket"

# ============================================================
# [网络性能优化] Go 并行度
#
# Koyeb Free 只有 0.1 vCPU。
# cloudflared 和 Xray 都是 Go 程序。
#
# 即使新版 Go 已经能识别 cgroup CPU quota，
# Go 当前对自动 GOMAXPROCS 仍有最小 2 的规则。
# 对只有 0.1 vCPU 的实例，2 个并行执行线程仍明显高于实际 CPU 配额，
# 容易产生短时 CPU burst -> cgroup throttling。
#
# 固定 GOMAXPROCS=1：
# - 不限制 goroutine 数量
# - 不妨碍异步网络 I/O
# - 只限制同时执行 Go 代码的并行度
# - 减少 cloudflared / Xray 内部 CPU 调度竞争和 quota throttling
#
# 如果外部已经显式指定 GOMAXPROCS，则尊重外部值。
# ============================================================
export GOMAXPROCS="${GOMAXPROCS:-1}"

# ============================================================
# [网络性能优化] Go 垃圾回收策略
#
# Koyeb Free 的 CPU 配额仅为 0.1 vCPU，
# 当前容器常态内存使用量约 170~180 MB，
# 相对于 512 MB 内存限制，仍有较多可用空间。
#
# Xray 和 cloudflared 均为 Go 程序，
# 各自拥有独立的 Go Runtime 和垃圾回收器。
#
# Go 默认 GOGC=100。
# [V6] 默认提高至 200，允许堆内存在两次 GC 之间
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

# [V6] 显示本次启动实际传给两个 Go 进程的参数，便于识别平台覆盖值。
echo "GOMAXPROCS=$GOMAXPROCS GOGC=$GOGC"

# 16个默认uuid列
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

# xray vless enc设定
decryption="mlkem768x25519plus.native.600s.YpQG-Oct_pBDuMd0HvPhMaH_JMsq1qJjkLEHyDaGuu9sy3kIe5EOKIZPrGahoqLtTRdCZRXWM8RkxMTqLP2Obw"
# encryption="mlkem768x25519plus.native.0rtt.yxqHhit6BVJpAHcvHisZ7DG8ctVXLPSFiotDrxmK18acqOYn4Mk8xZi4iqFnhQFLxUME-ZoMe9dc2LZW9nahmrvIu2xYAya5ZgYrgCox-LhIC6OZeym1FWitQ9NIz8MkPYoYTrMaXlKGozfLInknX7E4vPyRrhR7S2Gul4kuT6aUj2JiSSJZPVAtXGuwexA0cNjOUqF6Z7AYNSkojcF2aSJxm5hoaAFRIbEQqvqy5iib8FJRyCvHNqAFnVjFPzo8ZjMaNCgdoWTOUPkbsUaYlqewwJSUfAOneOwOxpcuRAIZKGZkYQLKtfHNUKknSAWKD9FdAgKUxVE8vKuzSRTKnMW2MJIkFNepeNWvwnQq2inF7_O0-nyq7KR1nVVv29ShM-w9UEWFOTBoD7AY8INlLtaddskjl_ci6odvJCalyueuAGlwZTmqjBicl9BNMJgCI2JSbKV9CpaTXXuZLnaLO0xHNZe20IkhcCiIsRAi-1JctKUXXtwoFDCd6HwRmutFsSgkStCwjvpDMSo7Jrksvqp9I_R1CQgf0ACBkhDAiYYjeLmxidNSutAz3TBhQVI5xkS1dPya-SUg2GCGRwsTxZzDlUeksEyW64kN9FOoTwYPNKeST5NJyPEOS0S_UPu7HDwOmkC4_VdOu_NhgbcfUCbC56tsUyuJSTq_PuQJhexIItiod1mhWPBNd1miKzpWXBgAF_Jx1uoGr3CANoefxZepTGssNoKwClgTQlihmbI_7Qt72rdjvWEkVZYw89rEq3d1dYBQ4RuMMspOk-dyaekyBLB3uhEATdZSONIz1Tq1zPYYQ5w92MmH68QL96uuUKLOI0Cpvui_r3cF5SQVwsqjJNnHG_lVtcuilUxoipsfPqGoZ3RP1ThfFZwU9KnPUkW5_kg0bjpYkkFmeDgXXBxntKCVOOFn0QufCfJQyXMxdykFDct_Vrsc_iAPPIOyDmZ4bNh9iuHID6C3I1touXd2jEN3JugCvPLD2yGIAxeemDFaEWuDy3MDdthyQHxKgPmyziMulXug1-mWzihRL6GUsaLA3ffMJ4UPH3y3y9wzXSGnnpSIFPvO3YmL4bAV4ETEtuWnM3J-rGsMOCG36BhfRQVvlTBxqyFRFgzLMlGi5LY2plxV1spUaNsc0aaGCwwvTpp67tCaz7KEOniCFcA8LzZP7ummtdMohxq2N3Rty5dL14SC91i9ZQg7_wijylSTT3zFyWZONLF-Nve3eoO35VZsM2PEjmN2EtCYPYkXB8JW26GOJCVBihtTiIN4dxAcWRJWciNzTMMIxecJnDZ271VLFPJHMMMG1XbDIBvIFOIqy1g-CiRtBmFujPQWvOHPGrtHuSN5iPG3eSCM20NeM_ymWflkCuVz6MQ4YaRPS8IqwtB1kIBUDYJUxxC93spp-NB1TJlvzaLOYshoHqJuSUSx8akMAciG1SbDelhWLaWuN7LCxmtn8PJ3ooqX-iSjwyrJsftMBDoka4sI_CCINAIHWlwlsapr1dFVGYcwzddSFxgNFOyRmeIOmBkPnoN65ADF6ACDC0AbTxNhYepTmsM-Wxc2yM67bhLbVf4"

# ========== 安装curl jq unzip nginx wireguard-tools ca-certificates
echo "安装curl jq unzip nginx wireguard-tools ca-certificates"

# [V5.1] 沿用镜像自己的软件源。只用 wg 生成密钥，故仅装 wireguard-tools-wg。
# 安装或证书更新失败就停止。记录 Alpine 和 Nginx 版本，便于排查 latest 镜像变化。
echo "Alpine $(cat /etc/alpine-release)"
apk add --no-cache curl jq unzip nginx wireguard-tools-wg ca-certificates || exit 1
update-ca-certificates || exit 1
nginx -v

# ========== 安装xray
echo "安装xray"

# [V5.1] 临时目录允许已存在。配置目录在下方一次创建，Alpine 自带 /usr/local/bin。
mkdir -p /xray || exit 1

# [V5.1] 保留 V5 取首个 Release 的规则，精确匹配 amd64 包。jq 没找到地址就停止。
# 下载最多额外重试两次，限制连接和单次传输时间。只解压 xray，避免重复解压另行下载的规则库。
# 每一步检查退出状态，避免安装未完成就启动。输出实际版本以便排障。
XRAY_api=$(curl -fsSL --retry 2 --connect-timeout 10 --max-time 60 https://api.github.com/repos/XTLS/xray-core/releases?per_page=1) || exit 1
XRAY_url=$(printf '%s' "$XRAY_api" | jq -er 'first(.[0].assets[] | select(.name == "Xray-linux-64.zip") | .browser_download_url | select(type == "string" and length > 0))') || exit 1
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "${XRAY_url}" -o /xray/xray.zip || exit 1
unzip -o /xray/xray.zip xray -d /xray || exit 1

mv /xray/xray /usr/local/bin/xray || exit 1
chmod +x /usr/local/bin/xray || exit 1
xray version

# [V5.1] 合并建目录并检查结果。配置含认证资料和 WG 私钥，只允许运行 Xray 的 root 访问。
mkdir -p /etc/xray/confs /var/log/xray || exit 1
chmod 700 /etc/xray/confs || exit 1
export XRAY_LOCATION_ASSET=/etc/xray/confs

# 下载传统 GeoIP 和 GeoSite
GEOIP_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat"
GEOSITE_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"

# [V5.1] 两个规则库沿用原地址，下载加上与 Xray 安装包相同的超时和重试。
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "$GEOIP_URL" -o /etc/xray/confs/geoip.dat || exit 1
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "$GEOSITE_URL" -o /etc/xray/confs/geosite.dat || exit 1

rm -rf /xray

# ========== warp-reg.sh for apline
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
    # [V5.1-fix] 临时文件创建失败也进入 Direct 回退。
    tmp_json=$(mktemp) || return 1
    trap 'rm -f "$tmp_json"' EXIT INT TERM

    payload=$(
        jq -cn \
            --arg key "$public_key_client" \
            --arg tos "$(utc_now)" \
            '{key:$key,tos:$tos}'
    ) || err 'failed to build registration payload'

    # [V5.1] 限制注册等待时间，超时走原有回退分支。注册 POST 不自动重试。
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
        # [V5.1] 注册响应可能含敏感资料，只输出下面的错误提示。
        echo "unexpected WARP registration response" >&2
        return 1
    }
}

make_reserved() {
    # [V5.1-fix] Xray 要求 WARP Reserved 恰好为 3 字节。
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
    # [V5.1] 5. 修正 V5 备注中的 1280。实际默认 MTU 一直是 1200，仍允许环境变量覆盖。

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

    # [V5.1-fix] 直接使用 make_reserved 已校验的结果，不再重复解码。

    mtu="$MTU"

}

main() {
    check_deps
    gen_keys

    # [V5.1-fix] 注册与 Reserved 校验均成功才启用 WG。
    # 显式清空 reserved，确保下面原有的 Direct 分支被选中。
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

# 增加 WG 注册状态变量
WG_ENABLED=0
main "$@"

# ========== 写入xray
echo "写入xray"

# [V5.1] 配置目录已在安装阶段创建并检查，此处不重复创建。

if [ -z "$private_key" ] \
    || [ -z "$addresses" ] \
    || [ -z "$public_key" ] \
    || [ -z "$allowed_ips" ] \
    || [ -z "$reserved" ] \
    || [ -z "$mtu" ]; then
    echo "注册warp 失败"

    # 出站文件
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

    # 路由文件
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

    # wg出站文件
    # [V5.1] 下方仅新增 wg.settings.noKernelTun = true。受限容器可能无法写入内核参数，
    # 因此明确使用用户态网络栈。原来的 MTU、地址、密钥和路由保持不变。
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

    # wg路由文件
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
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf","koyeb_xhttp_cf","koyeb_enc_xhttp_cf"],
                "ip": ["geoip:cloudflare"],
                "balancerTag": "wg_fallback"
            },
            {
                "inboundTag": ["vless_ws_cf","vless_xhttp_cf","vless_enc_xhttp_cf","koyeb_xhttp_cf","koyeb_enc_xhttp_cf"],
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

# 入站文件
# [V5.1] 入站变更对照表（下方 JSON 的全部差异）
# ① 原有七个入站保留嗅探。省略默认的 metadataOnly=false，保留 http、tls、quic 和 routeOnly。
# ② 六个 VLESS 入站移除 trustedXForwardedFor。现有路由不使用来源 IP，Xray 不再依赖 CF 请求头还原访客 IP。
# ③ WS 仍用 11111 和 22222。仅以下四个 XHTTP 入站用 listen 取代原 listen 和 port。
#    /xhttp  从 127.0.0.1:33333 改为 /run/xray/vless_xhttp.sock,0660
#    /xhttp2cf  从 127.0.0.1:44444 改为 /run/xray/vless_xhttp_cf.sock,0660
#    /enc  从 127.0.0.1:3333 改为 /run/xray/vless_enc_xhttp.sock,0660
#    /enc2cf  从 127.0.0.1:4444 改为 /run/xray/vless_enc_xhttp_cf.sock,0660
#    0660 是权限值，不属于文件名。改路径时须同步调整 Nginx upstream。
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
            "listen": "127.0.0.1",
            "port": 11111,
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
                    "path": "/ws"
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
            "listen": "127.0.0.1",
            "port": 22222,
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
                    "path": "/ws2cf"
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
                    "path": "/xhttp",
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
                    "path": "/xhttp2cf",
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
                    "path": "/enc",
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
                    "path": "/enc2cf",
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
# [V6] 四条 XHTTP 各自增加 Koyeb 直达入口，不改动原有入站
#
# Koyeb 只能将 HTTP 路由指向容器的端口，不能连接 Unix Socket。
# 用安装阶段已有的 jq 从同一份配置复制客户端、嗅探及传输设置，
# 避免后续改 UUID 时遗漏一条线路。只有地址、端口、标签和服务端 path 不同。
# 分别复制对应入站，保留各自的 UUID、decryption 和 flow。
# WG 启用时，两个 *_cf 直达标签也加入上方 wg_fallback 和 cf_fallback 规则。
# Koyeb 去掉前缀后，保留的会话 ID、序号等由 Xray 根路径处理。
# 先写临时文件再替换，防止重定向截断原 JSON。jq 仍在启动前卸载。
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
            | .streamSettings.xhttpSettings.path = "/"
          end;
    .inbounds += [
        direct_inbound("vless_xhttp";        "koyeb_xhttp";        33333),
        direct_inbound("vless_xhttp_cf";     "koyeb_xhttp_cf";     33334),
        direct_inbound("vless_enc_xhttp";    "koyeb_enc_xhttp";    33335),
        direct_inbound("vless_enc_xhttp_cf"; "koyeb_enc_xhttp_cf"; 33336)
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
# [V5.1] Xray 启动与恢复
# ============================================================
# 原来首次启动、cron 补启动、WG 故障重启各自拉起进程。
# Unix Socket 在强制终止后可能残留，三个入口共用一把锁和同一套清理顺序。
cat << 'XRAY_START_EOF' > /usr/local/bin/start_xray.sh || exit 1
#!/bin/sh
# [V6] 手工单独启动或巡检拉起时也采用相同的 GC 默认值，已有环境变量优先。
export GOGC="${GOGC:-200}"
export GOMAXPROCS="${GOMAXPROCS:-1}"
export XRAY_LOCATION_ASSET=/etc/xray/confs
# [V5.1] 持锁到启动检查完成，避免两个任务同时删除对方的 Socket。
exec 9>/run/xray-start.lock || exit 1
flock -x 9 || exit 1

# [V5.1-fix] 检查四条 XHTTP 入口的 Socket 文件类型。
# 只检查本地启动条件，不把外网故障当作 Socket 故障。
sockets_ready() {
    for socket in vless_xhttp vless_xhttp_cf vless_enc_xhttp vless_enc_xhttp_cf; do
        [ -S "/run/xray/$socket.sock" ] || return 1
    done
}

# [V5.1-fix] 巡检发现进程存在但 Socket 缺失时，走原有加锁重启流程。
if [ "${1:-}" = restart ] || { pgrep -x xray >/dev/null 2>&1 && ! sockets_ready; }; then
    # [V5.1] 以下沿用 V5 的停止顺序。pgrep -x 匹配进程名，不能填写完整路径。
    # 获取 Xray PID
    XRAY_PIDS=$(pgrep -x xray 2>/dev/null || true)

    # 优雅停止
    if [ -n "$XRAY_PIDS" ]; then

        for PID in $XRAY_PIDS; do
            kill -TERM "$PID" 2>/dev/null || true
        done

        # 最多等待10秒
        i=0

        while [ "$i" -lt 10 ]; do

            if ! pgrep -x xray >/dev/null 2>&1; then
                break
            fi

            sleep 1
            i=$((i + 1))
        done

        # 仍未退出才强制结束
        XRAY_PIDS=$(pgrep -x xray 2>/dev/null || true)

        if [ -n "$XRAY_PIDS" ]; then

            for PID in $XRAY_PIDS; do
                kill -KILL "$PID" 2>/dev/null || true
            done

            sleep 1
        fi
    fi

    # 确认旧进程已经退出
    if pgrep -x xray >/dev/null 2>&1; then
        echo "RESTART_FAILED old Xray process still exists" >&2
        exit 1
    fi
elif pgrep -x xray >/dev/null; then
    # [V5.1-fix] 进程与四个 Socket 均存在才直接返回，不清理正常连接。
    exit 0
fi

# [V5.1] 仅清理 Xray 专用目录。关闭子进程的 9 号描述符，防止它一直占锁。
rm -f /run/xray/*.sock || exit 1
# 启动 Xray
nohup /usr/local/bin/xray run -confdir /etc/xray/confs/ 9>&- >/var/log/xray/startup.log 2>&1 &
pid=$!
# [V5.1-fix] 保留原来的 2 秒观察期，低 CPU 配额下最多等待 15 秒。
# PID 存活且四个 Socket 均创建才返回成功；这不是端到端连通性测试。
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
# [V5.1] 目录锁在强制结束后可能一直残留。改由 BusyBox flock 管理，锁文件可保留。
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
# [V5.1] 8 号描述符持有探测锁。其他探测仍在运行时跳过本轮。
exec 8>"$LOCK_FILE" || exit 1
flock -n -x 8 || exit 0

BODY_FILE=""
ERR_FILE=""

cleanup() {
    [ -n "$BODY_FILE" ] && rm -f "$BODY_FILE"
    [ -n "$ERR_FILE" ] && rm -f "$ERR_FILE"
    # [V5.1] 脚本退出时自动释放文件锁，清理函数只需删除临时文件。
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

    # [V5.1] 停止和启动步骤移到 start_xray.sh，保留原有冷却期及日志。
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

# [V5.1] 探测脚本无法执行时立即报错，避免部署后才发现定时任务失效。
chmod 700 /usr/local/bin/check_wg_cf.sh || exit 1

# ========== 安装cfd
echo "安装cfd"
# [V5.1] Cloudflared 也执行限时下载和失败检查，输出版本用于对照部署日志。
curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o /usr/local/bin/cloudflared || exit 1
chmod +x /usr/local/bin/cloudflared || exit 1
cloudflared --version

# ========= 安装REALM
# [V5.1] 原版下载 Realm 后并未运行。随启动命令一起保留为注释，避免冷启动时白下载。
# REALM_api=$(curl -fsSL https://api.github.com/repos/apernet/hysteria-realm-server/releases?per_page=1)
# REALM_url=$(echo "${REALM_api}" | jq -r '.[0].assets[] | select(.name | endswith("linux-amd64")) | .browser_download_url')
# curl -fsSL "${REALM_url}" -o /usr/local/bin/realm
# chmod +x /usr/local/bin/realm

# ========== Docker Hub 反代
echo "写入 docker registry 反代 nginx 配置"

# [V5.1] 新增 Xray 专用目录。2750 的 setgid 位使新 Socket 继承 nginx 组。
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
    # [V5.1] 原先四个 location 直接连本地 TCP。各自使用独立连接池，避免混用入口。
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


        # =========================================================
        # Xray WebSocket
        # =========================================================

        # Koyeb 主路线：
        # /ws -> Xray 127.0.0.1:11111
        location = /ws {
            proxy_pass http://127.0.0.1:11111;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
            proxy_set_header X-Real-IP "";
            proxy_set_header X-Forwarded-For "";
            proxy_set_header CF-Connecting-IP "";

            proxy_buffering off;
            proxy_request_buffering off;

            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
        }

        # Cloudflared 备选路线：
        # /ws2cf -> Xray 127.0.0.1:22222
        location = /ws2cf {
            proxy_pass http://127.0.0.1:22222;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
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
        # XHTTP 实际请求不只有 /xhttp，
        # 还会出现：
        #
        # /xhttp/<session-id>
        # /xhttp/<session-id>/<sequence>
        #
        # 所以不能使用：
        #
        # location = /xhttp
        #
        # 必须匹配 /xhttp 及其所有子路径。

        # Koyeb 主路线：
        # [V5.1] /xhttp 原来连接 127.0.0.1:33333，现在交给 local_vless_xhttp。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/xhttp(?:/|$) {
            proxy_pass http://local_vless_xhttp;
            # [V5.1] 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;

            # XHTTP 不是 WebSocket，不传 Upgrade
            proxy_set_header Connection "";
            # [V5.1] 也显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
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

        # Cloudflared 备选路线：
        # [V5.1] /xhttp2cf 原来连接 127.0.0.1:44444，现在交给 local_vless_xhttp_cf。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/xhttp2cf(?:/|$) {
            proxy_pass http://local_vless_xhttp_cf;
            # [V5.1] 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Connection "";
            # [V5.1] 也显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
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

        # Koyeb enc路线：
        # [V5.1] /enc 原来连接 127.0.0.1:3333，现在交给 local_vless_enc_xhttp。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/enc(?:/|$) {
            proxy_pass http://local_vless_enc_xhttp;
            # [V5.1] 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;

            # XHTTP 不是 WebSocket，不传 Upgrade
            proxy_set_header Connection "";
            # [V5.1] 也显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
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

        # Cloudflared enc备选路线：
        # [V5.1] /enc2cf 原来连接 127.0.0.1:4444，现在交给 local_vless_enc_xhttp_cf。
        # 不拼接 URI，保留 session、序号和查询参数。
        location ~ ^/enc2cf(?:/|$) {
            proxy_pass http://local_vless_enc_xhttp_cf;
            # [V5.1] 关闭缓冲时单次最多读取 64k，以减少大流量转发时的读取次数。同步设置缓冲组以通过 Nginx 大小校验。
            proxy_buffer_size 64k;
            proxy_buffers 8 32k;

            proxy_http_version 1.1;

            proxy_set_header Host $http_host;
            proxy_set_header Connection "";
            # [V5.1] 也显式清除 Upgrade，只有 WS 入口需要升级协议。
            proxy_set_header Upgrade "";

            # [V5.1] 对应上方 VLESS 入站的来源头调整。清空这三个头，避免直接透传来访者提供的值。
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

# [V5.1] 启动前分别校验两份配置。--check 用于全新测试容器，仍会安装软件、注册 WARP 和写配置，
# 校验后退出，不启动服务或写入 cron。它不检查实际 Socket 权限和公网连通性。
nginx -t -c /etc/nginx/nginx.conf || exit 1
/usr/local/bin/xray run -test -confdir /etc/xray/confs/ || exit 1
if [ "${1:-}" = --check ]; then
    echo "V5.1 configuration checks passed (WG_ENABLED=$WG_ENABLED)"
    exit 0
fi

# ========== 定时任务写入 /etc/crontabs/root
cat << EOF > /etc/crontabs/root

# [V5.1] 锚定 master 进程命令行开头，避免把正在执行本条命令的 shell 当作 Nginx。
*/10 * * * * pgrep -f "^nginx: master process" > /dev/null || /usr/sbin/nginx -c /etc/nginx/nginx.conf

# [V5.1] BusyBox pgrep -x 使用进程名。沿用 V5 的隧道参数和检查周期。
*/10 * * * * pgrep -x cloudflared > /dev/null || nohup /usr/local/bin/cloudflared tunnel --edge-ip-version 4 --protocol http2 --loglevel fatal run --token "$CLOUDFLARED_TOKEN" > /dev/null 2>&1 &

# [V5.1] 十分钟一次的补启动交给统一脚本，和 WG 重启互斥。
*/10 * * * * /usr/local/bin/start_xray.sh

# */25 * * * * pgrep -x "/usr/local/bin/realm" > /dev/null || /usr/local/bin/realm --token "$REALM_TOKEN" --listen 127.0.0.1:5555 > /dev/null 2>&1 &

*/15 * * * * curl -fsSL --max-time 20 "https://$KOYEB_PUBLIC_DOMAIN/healthz" > keep_alive.log

EOF

# [V6] WARP 外部检测每小时第 7、37 分钟执行，避开整十分钟巡检。
# 仅 WG 注册成功时写入。内置 Observatory 仍每 5 分钟探测，WG 保活仍为 25 秒。
if [ "$WG_ENABLED" = "1" ]; then
    echo "7,37 * * * * /usr/local/bin/check_wg_cf.sh" >> /etc/crontabs/root
fi

# ========== 启动
# 清理
# [V5.1] 对应前面的精简安装包名。运行时 WireGuard 由 Xray 实现，无需保留 wg 工具。
apk del jq unzip wireguard-tools-wg
# apk cache clean
# ============================================================
# 清理上次运行遗留的临时状态
# 必须在启动后台任务和 crond 之前执行
# ============================================================
# [V5.1] 已使用 flock，启动时不再删除旧目录锁。
rm -f /tmp/wg_cf_last_restart
rm -f /tmp/wg-cf-body.*
rm -f /tmp/wg-cf-error.*

# [V5.1] 把原来最后启动的 Xray 提前，检查进程存活后才开放 Nginx 健康检查。
# 如果 Nginx 启动失败则退出，避免只剩 cron 在运行。
echo "后台启动xray"
/usr/local/bin/start_xray.sh || exit 1

echo "后台启动nginx docker registry proxy"
nginx -c /etc/nginx/nginx.conf || exit 1

echo "后台启动cloudflared"
nohup /usr/local/bin/cloudflared tunnel --edge-ip-version 4 --protocol http2 --loglevel fatal run --token "$CLOUDFLARED_TOKEN" > /dev/null 2>&1 &

# [V5.1] Xray 已在 Nginx 之前启动，此处无需再次拉起。

# echo "后台启动realm"
# nohup /usr/local/bin/realm --token "$REALM_TOKEN" --listen 127.0.0.1:5555 > /dev/null 2>&1 &

echo "前台启动crond保活容器"
# [V5.1] 用 exec 让前台 crond 接替启动 shell，保留原保活方式。
exec crond -f
