# Koyeb 单容器部署

[启动脚本 start_v6.sh](./start_v6.sh) 在一个 Alpine 容器里运行 Xray、Nginx 和 cloudflared。Nginx 负责按路径分流、Docker Hub 反代和健康检查。两条 WebSocket 和四条 XHTTP 线路也可以由 Koyeb 网关直接转到 Xray，两种方式可以同时使用。

只想用一个公开端口时，配置 `55555` 即可。想让常用线路绕过 Nginx 时，按需添加对应的直达端口。两种入口共用同一组用户和出站策略。

## 部署前准备

使用 `alpine:latest` 的 Linux amd64 镜像，以 root 运行。脚本从 BusyBox `/bin/sh` 开始，通过 `apk` 安装 curl、jq、unzip、Nginx、WireGuard 工具和 CA 证书。启动时会下载二进制文件和规则库，具体版本以启动日志为准。

**先在私有副本中替换示例 UUID 和 ENC 密钥。** 检查各入站的 `clients` 列表，确保每个启用的账号都由你控制。客户端使用配对的 `encryption`。请勿将真实凭据提交到公开仓库。

| 必填变量 | 用途 |
| --- | --- |
| `CLOUDFLARED_TOKEN` | Cloudflare Tunnel 的连接令牌 |
| `KOYEB_PUBLIC_DOMAIN` | Koyeb 公网域名，不含协议、端口和路径。用于 cf 出站拨号和访问 /healthz |
| `CF_SNI` | cf 出站的 TLS 服务名 |
| `CF_UUID` | cf 出站连接远端 VLESS 服务时的认证 ID |

可选变量包括 `GOMAXPROCS=1`、`GOGC=200` 和 `MTU=1200`。前两项传给 Xray 和 cloudflared，各进程独立生效。MTU 用于 WireGuard。脚本以 0.1 vCPU、512 MiB 的小实例为调优参考。

将私有脚本放入容器后执行 `/bin/sh /路径/start_v6.sh`。脚本会写入 Xray 配置、Nginx 主配置和 root 的 crontab，适合独立容器。前台进程为 crond。

## Koyeb 端口与路径

在 **Exposed ports** 中选择 HTTP，勾选 **Public HTTPS access**。下表中的端口是容器端口，客户端从公网使用 HTTPS 443。

| 容器端口 | Koyeb Path | 处理程序 | 健康检查 |
| ---: | --- | --- | --- |
| 55555 | `/` | Nginx，负责下表左列及其他 HTTP 服务 | HTTP `/healthz` |
| 1010 | `/ws` | Xray WebSocket | TCP |
| 2020 | `/ws2cf` | Xray WebSocket，2cf 分流 | TCP |
| 3030 | `/ngws` | `/ws` | `vless_ws.sock` | `koyeb_ws` |
| `/ngws2cf` | `/ws2cf` | `vless_ws_cf.sock` | `koyeb_ws_cf` |
| `/ngxhttp` | `/xhttp` | `vless_xhttp.sock` | `koyeb_xhttp` |
| `/ngxhttp2cf` | `/xhttp2cf` | `vless_xhttp_cf.sock` | `koyeb_xhttp_cf` |
| `/ngenc` | `/enc` | `vless_enc_xhttp.sock` | `koyeb_enc_xhttp` |
| `/ngenc2cf` | `/enc2cf` | `vless_enc_xhttp_cf.sock` | `koyeb_enc_xhttp_cf` |

同一公网域名下，切换同一行的入口只需修改客户端路径。例如将 `/ngenc` 改为 `/enc`，保留 UUID、加密和 Vision 设置。WS 在升级后独占上游连接，只有四个 XHTTP 上游配置了空闲连接池。

[Koyeb 网关会去掉匹配的路径前缀](https://www.koyeb.com/docs/reference/edge-network#subpaths)。例如 `/xhttp/session/1` 到达 3030 时为 `/session/1`。所以六个直达入站的服务端 path 都是 `/`。Nginx 入口则把完整路径交给对应的 Socket。

Cloudflare Tunnel 可单独配置为直连本地 Socket。服务地址只填实际文件路径，去掉 Xray 监听配置中的权限后缀 `,0660`。直接访问 Socket 时需使用左列路径。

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

## 开发历史

| 阶段 | 主要变化 |
| --- | --- |
| V5 | 在空白 Alpine 容器中完成安装和配置。Nginx 按路径把 WS、XHTTP 转给本机 TCP 端口，同时提供 Docker Hub 反代。 |
| V5.1 | 四条本地 XHTTP 改用 Unix Socket，WS 继续使用回环 TCP。为 Nginx 的四个上游分别配置连接池，统一 Xray 启动、锁和 Socket 清理流程。 |
| V6 直达验证 | 保留本地入口，使用 `/fast` 和 33333 验证 Koyeb 网关直接转发到 Xray。 |
| [V6 双入口](https://github.com/FlyRideR1986/test-pwsh/commit/8bf4b426e3abed5c546d7388a39633fdc830fa07) | 将直达方式扩展到四条 XHTTP 线路。启动时由 jq 从对应本地入站生成直达配置，避免两套账号、加密和嗅探设置分别维护。 |
| V6 六条双入口 | WS 和 XHTTP 共用路径命名规则。Nginx 连接六个 Unix Socket，直达入口使用独立 TCP 端口。启动脚本在锁内确认旧进程退出后清理六个指定的 Socket。 |
