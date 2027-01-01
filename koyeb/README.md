# Koyeb 单容器部署

[启动脚本 start_v6.sh](./start_v6.sh) 在一个 Alpine 容器里运行 Xray、Nginx 和 cloudflared。Nginx 负责按路径分流、Docker Hub 反代和健康检查。两条 WebSocket 和四条 XHTTP 线路也可以由 Koyeb 网关直接转到 Xray，两种方式可以同时使用。

**当前部署使用 5 个公开端口**，将 1 个留给 Nginx，另外 4 个用于 XHTTP 直达。WebSocket 通过 `/ngws` 和 `/ngws2cf` 使用。若只公开 `55555`，六条 Nginx 路径也都能使用。

脚本共创建 13 个 Xray 入站，包括 6 个 Unix Socket、6 个直达 TCP 监听和 1 个本机 SOCKS 探测入口。Koyeb 控制台只需配置要对外提供的端口。

## 部署前准备

使用 `alpine:latest` 的 Linux amd64 镜像，以 root 运行。脚本从 BusyBox `/bin/sh` 开始，通过 `apk` 安装 curl、jq、unzip、Nginx、WireGuard 工具和 CA 证书。启动时会下载二进制文件和规则库，具体版本以启动日志为准。

**先在私有副本中替换示例 UUID 和 ENC 密钥。** 检查各入站的 `clients` 列表，确保每个启用的账号都由你控制。WS 使用 `uuid0` 至 `uuid9`，普通和 ENC 两组 XHTTP 都使用 `uuida` 至 `uuidf`。同一线路的两种入口共享用户列表。ENC 客户端还需要配对的 `encryption`。请勿将真实凭据提交到公开仓库。

| 必填变量 | 用途 |
| --- | --- |
| `CLOUDFLARED_TOKEN` | Cloudflare Tunnel 的连接令牌 |
| `KOYEB_PUBLIC_DOMAIN` | Koyeb 公网域名，不含协议、端口和路径。用于 cf 出站拨号和访问 /healthz |
| `CF_SNI` | cf 出站的 TLS 服务名 |
| `CF_UUID` | cf 出站连接远端 VLESS 服务时的认证 ID |

可选变量包括 `GOMAXPROCS=1`、`GOGC=200` 和 `MTU=1200`。前两项传给 Xray 和 cloudflared，各进程独立生效。MTU 用于 WireGuard。脚本以 0.1 vCPU、512 MiB 的小实例为调优参考。

将私有脚本放入容器后执行 `/bin/sh /路径/start_v6.sh`。脚本会写入 Xray 配置、Nginx 主配置和 root 的 crontab，适合独立容器。前台进程为 crond。

## Koyeb 端口与路径

### 当前实例的五端口配置

在 **Exposed ports** 中，以下五项的 **Protocol 都选 HTTP**，勾选 **Public HTTPS access**。表中的 TCP 只指健康检查方式。客户端访问公网域名的 HTTPS 443。

| 容器端口 | Koyeb Path | 服务 | 健康检查 |
| ---: | --- | --- | --- |
| 55555 | `/` | Nginx，承接六条本地线路、Docker Hub 及诊断请求 | HTTP `/healthz` |
| 3030 | `/xhttp` | 普通 XHTTP | TCP |
| 4040 | `/xhttp2cf` | 普通 XHTTP，2cf 分流 | TCP |
| 5050 | `/enc` | XHTTP + ENC + Vision | TCP |
| 6060 | `/enc2cf` | XHTTP + ENC + Vision，2cf 分流 | TCP |

当前实例的控制台最多允许配置 5 个端口。脚本保留 `1010` 和 `2020` 的监听，按上表部署时，公网域名下的 `/ws` 和 `/ws2cf` 没有直达路由。以后需要 WS 直达时，先腾出对应名额，再添加下表中的 HTTP 路由即可，无需改脚本。撤下某个 XHTTP 直达端口前，可先将其客户端切到对应的 Nginx 路径。

即使没有公开 `1010`，Xray 启动时也会绑定该端口。若日志提示 `bind: permission denied`，检查容器是否允许进程绑定低于 1024 的端口。

### 六条线路与本地 Socket

| Nginx 路径 | 直达路径 | 直达端口 | Socket 文件名（位于 `/run/xray/`） | 直达入站标签 |
| --- | --- | ---: | --- | --- |
| `/ngws` | `/ws` | 1010（预留） | `vless_ws.sock` | `koyeb_ws` |
| `/ngws2cf` | `/ws2cf` | 2020（预留） | `vless_ws_cf.sock` | `koyeb_ws_cf` |
| `/ngxhttp` | `/xhttp` | 3030 | `vless_xhttp.sock` | `koyeb_xhttp` |
| `/ngxhttp2cf` | `/xhttp2cf` | 4040 | `vless_xhttp_cf.sock` | `koyeb_xhttp_cf` |
| `/ngenc` | `/enc` | 5050 | `vless_enc_xhttp.sock` | `koyeb_enc_xhttp` |
| `/ngenc2cf` | `/enc2cf` | 6060 | `vless_enc_xhttp_cf.sock` | `koyeb_enc_xhttp_cf` |

当同一行的两条路径都已开放，客户端只需修改路径。例如从 `/ngenc` 切到 `/enc`，UUID、加密和 Vision 设置保持不变。WS 升级后独占上游连接。四个 XHTTP 上游各配置 `keepalive 32`，Nginx 关闭请求和响应缓冲，设置 `proxy_buffer_size 64k` 与 `proxy_buffers 8 32k`。直达流量绕过 Nginx，这些参数只作用于反代路径。

[Koyeb 网关会去掉匹配的路径前缀](https://www.koyeb.com/docs/reference/edge-network#subpaths)。例如 `/xhttp/session/1` 到达 3030 时为 `/session/1`。所以六个直达入站的服务端 path 都是 `/`。Nginx 入口则把完整路径交给对应的 Socket。

Cloudflare Tunnel 可单独配置为直连本地 Socket。服务地址只填实际文件路径，去掉 Xray 监听配置中的权限后缀 `,0660`。例如普通 WS 的服务类型选 Unix，路径填 `/run/xray/vless_ws.sock`，客户端使用 `/ngws`。其余线路使用同一行的 Nginx 路径。隧道直接连接 Socket 时无需经过 Nginx，也不占用 Koyeb 公开端口。

### 从 /fast 版本迁移

- 保留 55555 的根路由，移除 33333–33336 对应的旧路由，按上表配置所需的 HTTP 端口。先确认实例允许的公开端口数量。
- 原来通过 Nginx 访问的客户端路径加上 `ng` 前缀。旧的 `/fast`、`/fast2cf`、`/fastenc`、`/fastenc2cf` 分别换成 `/xhttp`、`/xhttp2cf`、`/enc`、`/enc2cf`。
- 使用 Cloudflare Tunnel 直连 Socket 时，WS 的 11111、22222 改为表中对应的 Unix Socket。所有六条隧道线路都要同步核对路径匹配规则及客户端的 `/ng…` 路径。

### 其他 Nginx 路径

| 路径 | 用途 |
| --- | --- |
| `/`、`/healthz` | 根路径响应、Nginx 健康检查 |
| `/debug-network` | 查看 Nginx 收到的协议、地址及转发头。分享结果前请脱敏 |
| `/token`、`/v2/`、`/proxy/` | Docker Hub 认证、Registry API 和镜像层下载 |

注意公网访问范围。当前 `/proxy/` 从路径读取上游主机，脚本未限制为 Docker 域名。公开部署前建议在入口限制访问范围。

## 普通 XHTTP 和 ENC + Vision 怎么选

| 直达入口 | 客户端 VLESS 设置 | 适用场景 |
| --- | --- | --- |
| `/xhttp`、`/xhttp2cf` | `encryption: none`，不填 flow | 普通 XHTTP，作为性能对照 |
| `/enc`、`/enc2cf` | 配对的 `encryption` 和 `flow: xtls-rprx-vision` | 经过 CDN 或网关时，保护 VLESS 认证信息、目标地址及连接初期数据 |

客户端与 CDN 之间的 HTTPS 在边缘节点终止。若希望 VLESS 认证信息在中间节点仍受保护，优先选 `/enc`，需要 2cf 分流时选 `/enc2cf`。

服务端采用 `mlkem768x25519plus.native.600s`。ENC 可以加密数据流，保护范围并非固定在协议头。在 XHTTP 上，Vision 识别出符合条件的内层 TLS 1.3 流量并成功切换后，后续已加密的数据可以绕过 ENC，减少重复加密。未触发切换时仍有持续加解密开销，详见 [Xray 的 Vision 说明](https://xtls.github.io/config/outbounds/vless.html)。客户端到 CDN 使用 H3，无法据此判断被代理的连接是否满足条件。

### 如何比较性能

V5 的历史监控来自全程使用 ENC + Vision 的环境，缺少普通 XHTTP 对照组。不能从这些图表推算 V6 开启 ENC 后增加的 CPU 百分比。

在同一实例上交替测试 `/xhttp` 和 `/enc`。固定客户端、CDN 节点、IP 版本、XHTTP 模式和目标文件。比较的是 ENC 与 Vision 的组合效果。

- 短连接分别记录首次连接和后续连接的首字节时间，避免把握手成本算入稳定传输。
- 长连接比较吞吐量和单位流量 CPU 时间。读取 `/sys/fs/cgroup/cpu.stat`，用 `usage_usec` 的增量除以 1000，再除以传输的 MiB，得到整个容器的 CPU 毫秒/MiB。
- 同时记录 `nr_throttled`、`throttled_usec` 的增量和 `memory.current`。这些指标涵盖同容器的其他进程，测试期间尽量避免 Docker 拉取和其他大流量任务。

## 出站与故障回退

`2cf` 表示一组路由规则。通过 Nginx 还是通过直达端口接入，不改变同一行的出站选择。

1. WARP 注册成功时，本机 SOCKS 探测流量走 `wg`。
2. 业务流量先匹配全局规则。`domain:fcc.gov`、`geosite:google-gemini` 和 `geoip:cn` 走 `cf`。
3. WG 启用时，剩余的 2cf 流量中，命中 `geoip:cloudflare` 的目标优先走 `wg`，其余优先走 `cf`。两个均衡器的回退出口均为 `direct`。
4. 未匹配的流量默认直连。WARP 注册失败时只生成全局业务规则，2cf 入口仍可连接，此时与普通入口采用相同的分流策略。

## 检查和维护

- 在一次性测试容器中运行 `/bin/sh /路径/start_v6.sh --check`。它会安装依赖、尝试注册 WARP、写入并校验配置，然后退出。它不会启动服务或写入定时任务。
- 正常启动时，脚本先检查 Xray 进程和六个 Socket，再启动 Nginx 与 cloudflared。查看 `/var/log/xray/startup.log` 和 `/var/log/xray/error.log` 排查启动问题。
- 每 10 分钟巡检三个进程，每 15 分钟访问公网 `/healthz`。WG 启用时，每小时第 7、37 分钟通过本机 SOCKS 探测 Cloudflare，结果写入 `/var/log/xray/wg_cf_probe.log`。Xray 的 Observatory 另按 5 分钟周期运行。
- `/healthz` 成功只说明 Nginx 能响应。验证直达线路时，使用匹配的 WS 或 XHTTP 客户端完成实际请求，并分别核对普通和 2cf 线路的出口。

### 巡检和重启

Alpine BusyBox 下，脚本使用 `pgrep -x "/usr/local/bin/xray"` 和 `pgrep -x "/usr/local/bin/cloudflared"` 匹配启动路径。Nginx 使用 `pgrep -f "^nginx: master process"` 检查主进程。

手动重启 Xray 时执行 `/usr/local/bin/start_xray.sh restart`，现有连接会断开。首次启动、定时巡检和 WG 故障恢复共用文件锁。正常巡检发现进程和六个 Socket 都在时直接返回。确需重启时，脚本先确认旧进程退出，再清理清单中的六个 Socket 文件，最后启动 Xray 并检查文件是否就绪。运行中不要手动删除 Socket。

## 开发历史

| 阶段 | 主要变化 |
| --- | --- |
| V5 | 在空白 Alpine 容器中完成安装和配置。Nginx 按路径把 WS、XHTTP 转给本机 TCP 端口，同时提供 Docker Hub 反代。 |
| V5.1 | 四条本地 XHTTP 改用 Unix Socket，WS 继续使用回环 TCP。为 Nginx 的四个上游分别配置连接池，统一 Xray 启动、锁和 Socket 清理流程。 |
| V6 直达验证 | 保留本地入口，使用 `/fast` 和 33333 验证 Koyeb 网关直接转发到 Xray。 |
| [V6 双入口](https://github.com/FlyRideR1986/test-pwsh/commit/8bf4b426e3abed5c546d7388a39633fdc830fa07) | 将直达方式扩展到四条 XHTTP 线路。启动时由 jq 从对应本地入站生成直达配置，避免两套账号、加密和嗅探设置分别维护。 |
| V6 六条双入口 | WS 和 XHTTP 共用路径命名规则。Nginx 连接六个 Unix Socket，直达入口使用独立 TCP 端口。启动脚本在锁内确认旧进程退出后清理六个指定的 Socket。 |
| [V6 进程巡检](https://github.com/FlyRideR1986/test-pwsh/commit/62b59d398ffbe82ac09972d13c252f2258fac320) | Xray 和 cloudflared 统一按绝对启动路径匹配。部署采用五个公开端口，保留两条 WS 直达监听供切换。 |
