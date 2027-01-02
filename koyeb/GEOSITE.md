# GeoSite / GeoIP 使用说明

更新日期：2027-01-02（北京时间）。适用对象：Xray、Passwall2、SmartDNS，以及本目录的 [Koyeb V6 脚本](./start_v6.sh)。本文是规则选型与维护说明，不是可以直接替换现有路由配置的完整配置文件。

## 1. 先记住四个结论

- GeoSite 按**域名**匹配，GeoIP 按**目标 IP 网段**匹配；SmartDNS 选择用哪个 DNS 上游、返回哪个 IP，Xray / Passwall2 才选择实际连接从哪里出去。
- 当前 Loyalsoldier 的 `proxy-list` 覆盖了 `apple-cn`、`google-cn` 中全部已列域名，也覆盖微软三个名单的绝大部分；`direct-list` 却几乎完全没有覆盖这五个名单。要把苹果、微软设为国内优先，仍需要明确例外。
- `direct-list` 已包含 `tld-cn` 的全部 48 个顶级域名，包括 `cn`。不必为相同用途另加一遍 `tld-cn`。但 `.cn`、国内 DNS、国内 IP、直连可用性是四回事。
- 标准名单通常足够作为分流基础。扩展名单覆盖更广，也可能冲突更多；用明确的优先级和 IP 分流补漏，比单纯追求规则数量可靠。

## 2. 规则库与名字：先确认你用的是哪套数据

同一个 Xray 内核可以加载不同项目构建的 `geosite.dat` 和 `geoip.dat`。**文件名相同，不代表数据、标签和含义相同。**

| 项目 | 内容及特点 |
| --- | --- |
| [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community) | 社区维护的原始域名分类，例如 `cn`、`geolocation-cn`、`tld-cn`、`apple`、`google` 以及 `@cn` 属性；支持 include 和多种匹配方式 |
| [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat) | 在社区数据与自定义规则上合并国内 DNS 名单、GFWList、广告、Windows 功能名单等；同时发布 DAT 和 TXT。本目录 Koyeb 脚本当前使用它 |
| [XTLS/Xray-rules-dat](https://github.com/XTLS/Xray-rules-dat) | 保留社区分类，并增加面向具体地区的标准、扩展名单；另有 full/lite GeoIP。不能直接将其分类名用于不含这些类的其他 DAT |
| [Loyalsoldier/geoip](https://github.com/Loyalsoldier/geoip) | IP/CIDR 分类及文本网段；SmartDNS 的 `cnip.txt` 来源可使用该项目 `text/cn.txt` |

### 2.1 社区域名分类

| 分类 | 含义 |
| --- | --- |
| `geosite:tld-cn` | 中国大陆相关顶级域名，包括 cn、baidu、alibaba 及中文顶级域名的 punycode 表示，不是网站名单 |
| `geosite:geolocation-cn` | 社区归为中国大陆相关的域名，如 baidu.com、jd.com 等 |
| `geosite:cn` | 原始社区版本等于上述两个集合的并集；Loyalsoldier 版本进一步合并国内 DNS 名单等 |
| `geosite:geolocation-!cn` | 社区分类的非中国大陆相关域名集合；感叹号是这个标签名称的一部分，不是对 `cn` 进行实时逻辑取反。两个集合可以重合，也可能都未收录 |
| `geosite:apple@cn`、`geosite:steam@cn` 等 | 筛选对应分类中带 `cn` 属性的规则，通常用于该品牌的国内相关服务；不是另一个带 `-cn` 名称的分类 |

原始 [cn 定义](https://github.com/v2fly/domain-list-community/blob/master/data/cn) 与 [tld-cn 定义](https://github.com/v2fly/domain-list-community/blob/master/data/tld-cn) 可直接查看。

### 2.2 Loyalsoldier 分类与文本文件的关系

| TXT 文件 | 对应 DAT 分类 | 来源与用途 |
| --- | --- | --- |
| `direct-list.txt` | `geosite:cn` | 社区/自定义国内分类 + dnsmasq-china-list 等；较广的国内 DNS 或直连候选 |
| `proxy-list.txt` | `geosite:geolocation-!cn` | 非 CN 相关、自定义代理、GFWList、Apple/Google DNS 名单等；广义代理候选，远大于 GFWList |
| `gfw.txt` | `geosite:gfw` | GFWList 转换所得；较窄的代理名单 |
| `china-list.txt` | `geosite:china-list` | dnsmasq-china-list 的 accelerated-domains.china.conf；适合优先国内 DNS 的候选 |
| `direct-tld-list.txt` | `geosite:tld-cn`（本次 48 个条目一致） | 从 direct-list 的后缀规则导出；不是另一个国内服务全集 |
| `greatfire-analyzer.txt` | `geosite:greatfire-analyzer` | GreatFire 检测记录转换而来，可用于更宽的代理候选；不是实时可用性监控 |
| `reject-list.txt` | `geosite:category-ads-all` | 多个广告规则源合并；按需要拦截，注意与正常服务冲突 |
| `apple-cn.txt` / `google-cn.txt` | `geosite:apple-cn` / `geosite:google-cn` | dnsmasq-china-list 的 Apple/Google 专用名单 |
| `win-spy.txt` / `win-extra.txt` / `win-update.txt` | 同名 geosite 分类 | WindowsSpyBlocker 的三份 hosts 名单 |

以上关系来自 [生成工作流](https://github.com/Loyalsoldier/v2ray-rules-dat/blob/master/.github/workflows/run.yml) 和 [规则库说明](https://github.com/Loyalsoldier/v2ray-rules-dat)。尤其注意：Apple / Google 两份专用名单被生成流程主动加入宽泛 proxy 分类，出现重合不是错误，而是为不同用户保留不同分流选择。

### 2.3 XTLS 标准版和扩展版

| 规则 | 构成 | 适用目的 |
| --- | --- | --- |
| `located-in-cn` | tld-cn + geolocation-cn | 国内白名单；同上游数据版本时，等价于原始 V2Fly cn |
| `blocked-in-cn` | GFWList（gfwlist-cn） | 标准代理黑名单 |
| `located-in-cn-expand` | located-in-cn + dnsmasq-china-list | 扩大国内候选名单 |
| `blocked-in-cn-expand` | blocked-in-cn + GreatFire 转换域名 | 扩大代理候选名单 |

扩展版是包含标准版的完整集合，不是仅包含新增条目的差集。标准 `geosite.dat` 不含 expand 类别；`geosite-expand.dat` 才包含。详见 [XTLS GeoSite 中文说明](https://github.com/XTLS/Xray-rules-dat/blob/geosite/README_zh-Hans.md) 和 [located-in-cn 原始定义](https://github.com/XTLS/Xray-rules-dat/blob/geosite/predata/std/located-in-cn)。

历史上传的四份解包文本曾统计如下（历史快照，不是本次 Loyalsoldier 数据）：

| 名单 | 标准 | 扩展 | 倍数 |
| --- | ---: | ---: | ---: |
| 黑名单 | 4,384 | 36,576 | 8.34 |
| 白名单 | 6,642 | 110,347 | 16.61 |

当时扩展黑白名单有 214 条完全相同的规则，例如 qq.com、sina.com、lenovo.com、aliyuncs.com、caixin.com。扩大覆盖并不等于扩大准确性。对比 Koyeb 的 Loyalsoldier `cn / geolocation-!cn` 时尤其不能假定它们与 XTLS 的标准/扩展名单逐条相等。

## 3. 实际覆盖统计（2027-01-02）

本次重新读取 Loyalsoldier 的 release 分支原始文本并计算，不直接沿用历史数字。

### 3.1 统计定义

- 忽略空行、注释、非普通域名表达式（例如 regexp）；剥离 full/domain 前缀和 `:@...` 属性，统一小写、去重。
- 按 **SmartDNS 清洗后纯后缀名单**口径：父域名匹配自身和以点分隔的子域名。例如 google.com 覆盖 dl.google.com，但不覆盖 fakegoogle.com。
- 表中的覆盖率 = 被列规则数 / 被比较名单去重后的条目数。不是域名流量占比、实际站点数，亦不是原生 DAT 全语义的逐条包含关系。
- 同一条域名出现在两个名单中会分别计数；不同方向的分母不同。保留精确匹配、正则或属性时，需另行比较实际匹配语义。
- `win-update` 当年早期样本为 514 条，现在 538 条；direct-list 历史统计 108,611，本次严格去重归一化 108,610。不要混用快照。

主要规模：direct-list **108,610**、proxy-list **27,069**、gfw **4,537**、direct-tld-list **48**、china-list **107,645**、greatfire-analyzer **38,074**、reject-list **223,271** 条。

### 3.2 五套专用规则被其他规则覆盖的情况

| 被比较名单 | 条目数 | direct-list 覆盖 | proxy-list 覆盖 | gfw 覆盖 | direct-tld-list 覆盖 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `apple-cn` | 165 | 0 / 165 (0.00%) | 165 / 165 (100.00%) | 0 / 165 (0.00%) | 0 / 165 (0.00%) |
| `google-cn` | 112 | 1 / 112 (0.89%) | 112 / 112 (100.00%) | 61 / 112 (54.46%) | 0 / 112 (0.00%) |
| `win-spy` | 347 | 0 / 347 (0.00%) | 329 / 347 (94.81%) | 0 / 347 (0.00%) | 0 / 347 (0.00%) |
| `win-extra` | 399 | 1 / 399 (0.25%) | 389 / 399 (97.49%) | 2 / 399 (0.50%) | 0 / 399 (0.00%) |
| `win-update` | 538 | 13 / 538 (2.42%) | 537 / 538 (99.81%) | 0 / 538 (0.00%) | 0 / 538 (0.00%) |
| `gfw` | 4,537 | 57 / 4,537 (1.26%) | 4,537 / 4,537 (100.00%) | 4,537 / 4,537 (100.00%) | 16 / 4,537 (0.35%) |
| `direct-tld-list` | 48 | 48 / 48 (100.00%) | 0 / 48 (0.00%) | 0 / 48 (0.00%) | 48 / 48 (100.00%) |
| **五套专用名单合计** | **1,561** | **15 / 1,561 (0.96%)** | **1,532 / 1,561 (98.14%)** | **63 / 1,561 (4.04%)** | **0 / 1,561 (0%)** |

解读：

- `proxy-list` 已覆盖全部 4,537 条 gfw；反向 gfw 仅覆盖 proxy-list 中 4,446 条（16.42%）。两者不是一个东西。
- `direct-list` 全部覆盖 direct-tld-list 的 48 条；同时与 gfw、proxy-list 有交叉。gfw 内有 57 条被 direct-list 后缀覆盖，proxy-list 内有 183 条被 direct-list 后缀覆盖；反方向 proxy-list 覆盖 direct-list 中 195 条。不要假定它们互斥。
- `china-list` 中 107,606 / 107,645 条由 direct-list 覆盖，尚有 39 条未覆盖。不能直接说两者完全相同，生成流程有自定义删减等环节。
- `greatfire-analyzer` 中 6,682 / 38,074 条已被 proxy-list 覆盖，3,555 条被 gfw 覆盖；这是独立的、更宽名单，不要当作已经完全包含在 proxy-list 中。

### 3.3 五套专用名单内部的重合

下表行是被比较名单，列是用于匹配的后缀规则；数字是被覆盖条目数。对角线省略。

| 被比较 → 用于匹配 | apple-cn | google-cn | win-spy | win-extra | win-update |
| --- | ---: | ---: | ---: | ---: | ---: |
| apple-cn | — | 0 | 0 | 0 | 0 |
| google-cn | 0 | — | 0 | 0 | 0 |
| win-spy | 0 | 0 | — | 12 | 0 |
| win-extra | 0 | 2 | 17 | — | 0 |
| win-update | 0 | 0 | 2 | 0 | — |

微软三套名单不能相互替代；即使选相同策略，合并成一个 domain-set 也仅是配置精简，不是删除其内容。

### 3.4 与 gfw 的冲突：哪些例外会实际改变分流

- Apple、win-spy、win-update：当前列出的域名未被 gfw 正向覆盖。
- Google：112 条中有 61 条（54.46%）被 gfw 的父域名覆盖。例如 fonts.googleapis.com → googleapis.com、fonts.gstatic.com → gstatic.com、dl.google.com → google.com、redirector.gvt1.com → gvt1.com。这包括字体、更新、连接检测、安全和其他后台接口，不只是普通静态下载。
- win-extra：`onedrive.live.com` 与 gfw 完全相同；`api.onedrive.com` 被 gfw 的 `onedrive.com` 覆盖。
- 反向重叠也可能存在。例如经普通后缀清洗的 google-cn 会覆盖 gfw 中的四个条目；如果原始规则为 full:recaptcha.net，它只匹配该名称本身，不能因有父子关系就按原始精确规则计算。

### 3.5 proxy-list 的全部 29 条专用名单遗漏

**win-spy（18 条）**

~~~text
adnexus.net
adnxs.com
aidps.atdmt.com
aka-cdn-ns.adtech.de
api.cortana.ai
c.atdmt.com
cdn.atdmt.com
cs1.wpc.v0cdn.net
db3aqu.atdmt.com
ec.atdmt.com
m.adnxs.com
oca.telemetry.microsoft.us
pre.footprintpredict.com
secure.adnxs.com
secure.flashtalking.com
sqm.telemetry.microsoft.com.nsatc.net
umwatsonc.telemetry.microsoft.us
view.atdmt.com
~~~

**win-extra（10 条）**

~~~text
a-0001.dc-msedge.net
a-0003.dc-msedge.net
arc.msn.com.nsatc.net
bingforbusiness.com
c-0001.dc-msedge.net
cbecloud.com
choice.microsoft.com.nsatc.net
feedback.microsoft-hohm.com
staging.to-do.officeppe.com
version.hybrid.api.here.com
~~~

**win-update（1 条）**

~~~text
fe3.delivery.dsp.mp.microsoft.com.nsatc.net
~~~

这些遗漏多涉及广告追踪、历史遥测或普通服务端点，少数涉及 Microsoft 边缘节点、Office/To Do、更新分发等。名单本身不证明端点目前仍在服务，也不能单凭域名决定屏蔽。若五套名单只是为了全部使用同一广义代理 DNS，Apple / Google 专用名单可省；微软未覆盖的 29 条可交给默认 DNS/IP 策略，或在必须同出口时保留三套。若要给苹果和微软不同策略，必须保留高优先级例外，而不是因为覆盖率高就删除。

## 4. .cn 与 Apple、Google、微软的关系

### 4.1 为什么 tld-cn 对这五套专用名单覆盖为 0%？

Loyalsoldier 的 apple-cn、google-cn 来自 dnsmasq-china-list 的 [apple.china.conf](https://github.com/felixonmars/dnsmasq-china-list/blob/master/apple.china.conf) 和 [google.china.conf](https://github.com/felixonmars/dnsmasq-china-list/blob/master/google.china.conf)。当前两份文本全部使用 full:，分别 165、112 条，没有以 .cn 结尾的条目。微软三套文本也没有落入这 48 个顶级域名的条目。

但 V2Fly 的 `apple@cn` 是 Apple 集合的带属性子集，包含一些 .cn 域名。它不是 Loyalsoldier 的 `apple-cn`。例如 apple.cn、apple.com.cn、apple-dns.cn 等可由 cn 后缀直接覆盖。microsoft.cn、google.cn、bing.com.cn、icloud.com.cn 等同理。仅看 `apple-cn` 中没有 .cn 就认为 Apple 没有 .cn 域名，是混淆了名单定义。

### 4.2 .cn 或 direct-list 命中是否保证返回大陆 IP？

**不保证。** 顶级域名只是 DNS 名称的一部分，CDN、Anycast、DNS 上游位置、ECS、CNAME 调度和服务迁移都能改变结果。国内域名可以用海外主机，海外后缀也可以使用国内 CDN。

历史公开 DNS 查询中，apple.com.cn 曾出现 17.253.144.10，microsoft.cn 曾出现 20.231.239.246，google.cn 曾出现 142.251.14.110；过去比较中这些地址未命中使用的 CNIP 名单。这些是历史样本，不是本次在家庭网络实时测试的结果，更不是永久固定的目标 IP。

### 4.3 direct-list 覆盖微软的 14 条都是什么？

| direct-list 父规则 | 覆盖条数 | 用途 |
| --- | ---: | --- |
| officecdn.microsoft.com | 1 | Office 安装及更新 |
| ctldl.windowsupdate.com | 1 | Windows 证书信任列表更新 |
| download.windowsupdate.com | 7 | Windows 更新下载 |
| dl.delivery.mp.microsoft.com | 5 | Windows 与应用内容分发 |

精确的 14 条如下（包含父域名本身）：

~~~text
au.download.windowsupdate.com
au.v4.download.windowsupdate.com
ctldl.windowsupdate.com
db5-dspcdn.tlu.dl.delivery.mp.microsoft.com
dl.delivery.mp.microsoft.com
download.windowsupdate.com
ds.download.windowsupdate.com
fg.ds.b1.download.windowsupdate.com
fg.v4.download.windowsupdate.com
msedge.b.tlu.dl.delivery.mp.microsoft.com
officecdn.microsoft.com
tlu.dl.delivery.mp.microsoft.com
v4.download.windowsupdate.com
www.download.windowsupdate.com
~~~

另外 Google 中的 qiao-cn.com 是 direct-list 覆盖的第 15 条。微软这 14 条都是更新/内容分发相关候选，没有覆盖 win-spy。微软的更新 CDN 全球调度，历史公开记录曾出现 officecdn.microsoft.com → 23.49.251.230、ctldl.windowsupdate.com → 199.232.210.172、download.windowsupdate.com → 104.117.76.138 等未命中当时 CNIP 的地址。即使优先国内解析，也可能得到境外 IP。不能以此断言大陆 DNS 在任何时刻都解析到这些地址；若要统计大陆 IP 返回率，必须从指定实际国内上游按时间和地区采样。

## 5. Windows 三套规则的正确用途

原始来源是 [WindowsSpyBlocker](https://github.com/crazy-max/WindowsSpyBlocker/tree/master/data/hosts)，本质是为限制特定 Windows 联网行为而制作，不是“中国大陆地址列表”。

| 分类 | 内容 | 是否适合全量拦截 |
| --- | --- | --- |
| win-spy | 遥测、广告、崩溃报告、诊断及混合功能服务 | 不建议。可能涉及推送、云端安全检测等正常功能 |
| win-update | 系统、证书、软件更新和分发 | 不建议。可能导致安全更新失效 |
| win-extra | OneDrive、Office、Bing、Outlook、网络检测及其他扩展服务 | 不建议。范围宽，可能影响正常工作 |

隐私控制优先使用 Windows 系统自带设置/组策略，再对明确不需要的端点选择性拦截。不能把“全量屏蔽 spy”当作一个无副作用的隐私开关。对于使用国内 DNS 的策略，三套可以分到同一组，但 win-extra 遇到 OneDrive 等具体服务异常时应按域名做例外。

## 6. Xray 原生匹配 vs SmartDNS 文本匹配

| 规则样例 | Xray 原生语义 |
| --- | --- |
| `full:example.com` | 仅完整域名 |
| `domain:example.com` | 完整域名及其子域名 |
| `example.com`（Xray routing.domain 数组中裸写） | 子字符串匹配；不是后缀匹配 |
| `regexp:...` | 正则匹配 |
| `geosite:apple-cn` | 从 geosite.dat 读取名称及每条原始匹配类型 |
| `geosite:apple@cn` | 只选择该分类中带 cn 属性的规则 |
| `ext:other.dat:cn` | 从指定外部 DAT 读取分类；须在 Xray 资源路径 |
| `geoip:cn` | 检查目标 IP 是否命中 geoip.dat 中该分类的 CIDR |

注意区别：社区的原始数据文件中裸域名一般表示后缀；Xray routing JSON 的裸字符串不是同一语义。SmartDNS 普通纯文本 `domain-set -type list` 的裸域名则用于后缀匹配。

过去清洗脚本去掉 `full:`、`domain:` 并丢弃 regexp，故意统一到 SmartDNS 后缀匹配，扩大了原来 full 规则的范围。当前上游还有 `full:foo.example:@cn` 等带属性条目，若只删除前缀，会留下无法作为正常域名匹配的属性尾缀。建议在纯后缀清洗时一并去掉属性、统一小写去重；若要保留 full 语义，先核对当前 SmartDNS 版本，再采用其精确匹配写法（历史普通文本测试中 `-.example.com` 可精确匹配）。不要直接把原始 GeoSite 文件不经核对塞入普通文本名单；SmartDNS 版本和 domain-set 类型不同，原始前缀的解析支持也可能变化。

**两种优先级不同：**

- SmartDNS：历史使用真实规则、本地模拟 DNS 上游测试表明，父子域名冲突由更具体的名称优先；完全相同名称冲突则后加载的同类规则覆盖先加载的规则。版本升级后应用实际测试复核。
- Xray：整个 routing.rules 按顺序判断，首条符合条件的规则决定出口。不是自动选最具体域名。一个规则的不同条件需要同时满足（例如 domain 与 ip），同一 domain 数组中多个选项为候选。
- 两者均需要让系统实际获得域名/IP；透明代理可能只看到 IP，sniffing / DNS 记录与规则的组合会影响是否命中域名规则。

历史 SmartDNS 模拟测试例子：

| 域名 | china 先加载、gfw 后加载 | gfw 先加载、china 后加载 |
| --- | --- | --- |
| fonts.googleapis.com | china | china |
| google.com | gfw | gfw |
| api.onedrive.com | china | china |
| onedrive.live.com | gfw | china |

此表是为对应专用名单设为 china 的测试；实际 Google 策略见下一节。

## 7. 推荐分流方案

### 7.1 两套 SmartDNS 的目标

| 规则 | 国内优先实例（zhilian） | IP 分流实例（daili） |
| --- | --- | --- |
| direct-list | china | 按国内解析策略使用；如希望纯 IP 判断，不宜无条件强制 |
| apple-cn | china，显式保留 | 若统一代理 DNS，proxy-list 已完全覆盖 |
| google-cn | 不设置强制 china；未知交给 test，明确 gfw 则 gfw | 若统一代理 DNS，proxy-list 已完全覆盖 |
| win-spy / win-extra / win-update | china，保留三套；按需为异常服务设例外 | proxy-list 基本覆盖，其余由 test/default 或显式策略处理 |
| gfw | gfw | 已被 proxy-list 覆盖，可省重复加载 |
| proxy-list | 通常不与较窄 gfw 同时无差别强制代理 | gfw（广义代理 DNS 场景） |
| tld-cn | direct-list 已覆盖 | 同用途无需重复添加 |
| 未命中域名 | test 或现有默认组 | test 或现有默认组 |

当前已讨论的习惯是 Apple 和微软三套优先国内 DNS、Google 不整体强制 china。**如果仅取消 google-cn 的 china 规则，并不等于所有 Google 域名都会进入 test**：仍可能命中 gfw、direct-list 或其他具体规则（例如 google.cn 命中 cn，也命中 gfw）；若明确希望整个专用集合交给 test，应单独配置其组并处理具体冲突。

对于 test 组，可以用国内与远程上游并行的方式，把 CNIP 白名单过滤只施加在国内上游，让国内上游返回的非 CNIP 地址被丢弃，远程上游保留合理结果，再按当前速度选择策略取结果。不要错误地把白名单过滤施加到远程上游或整组所有请求。国内上游可能无有效结果；首个返回、测速优选及缓存命中是不同策略，需要按实际配置判断。

### 7.2 Passwall2 / Xray 客户端分流

若要 Apple 和微软专用名单优先直连，它们的直连例外应排在宽泛代理名单之前。Google 不整体强制直连；如果某个 Google 服务必须使用固定出口，用更明确的单域名规则处理。局域网、已确认的阻断/放行规则应先按预期设定。

| 策略 | 常用分流思路 |
| --- | --- |
| 黑名单模式 | 自定义例外 → 明确代理名单（如 gfw） → 其他按实际默认策略直连 |
| 白名单模式 | 自定义例外 → 中国相关域名或 CNIP 直连 → 其他按默认代理 |
| 主要依赖 IP 的模式 | 局域网和必要域名例外 → 根据最终目标 IP 和 GeoIP 决定路径；无需无差别堆叠所有 GeoSite 分类 |

注意：把整个 direct-list 放在 gfw 之前，可能让已明确命中 gfw 的域名提前直连；相反，把宽泛 proxy-list 放在所有例外前，会让本来希望利用国内 CDN 的 Apple / Windows 流量提前代理。根据实际目的确定优先级，不存在适合所有用户的固定 universal 顺序。以生成后的 Xray JSON 为准，不只看 GUI 中规则名。

DNS 组与出口不同：即使 SmartDNS 选择 china 并返回境外 IP，Xray 仍会按自己的规则处理。若按 IP 白名单分流，境外 IP 会进入默认路径；若已有优先域名直连规则，则仍可能直连。反过来，DNS 由 gfw 组解析也可能得到大陆节点。

## 8. Koyeb V6 服务端的实际分流

本目录 [start_v6.sh](./start_v6.sh) 当前使用 Loyalsoldier 最新发布的 `geosite.dat`、`geoip.dat`，保存于 `/etc/xray/confs`，并通过 XRAY_LOCATION_ASSET 指定资源目录。客户端的直连代表从客户端网络出去，而 Koyeb 服务端的 direct 代表从 Koyeb 所在网络出去；不能把两端策略互相照搬。

根据脚本的路由配置，开启 WG 时按如下顺序判断：

| 优先级 | 条件 | 出站 |
| ---: | --- | --- |
| 1 | 本机 SOCKS 探测入站 | wg |
| 2 | domain:fcc.gov 或 geosite:google-gemini | cf |
| 3 | geoip:cn | cf |
| 4 | 2cf 入站且 geoip:cloudflare | wg_fallback |
| 5 | 其余 2cf 入站 | cf_fallback |
| 6 | 未命中 | direct（第一出站） |

两个均衡器均可回退 direct；WARP 注册失败时只生成全局域名和 CNIP 规则，未匹配流量 direct。Nginx 和直达入口同组路由策略一致。具体端口/路径参见 [README](./README.md)。

`domainStrategy: AsIs` 不会为了匹配 GeoIP 主动解析域名，所以 **只以域名作为目标、没有可供匹配的目标 IP 时，geoip:cn / geoip:cloudflare 不会自动命中**。现有 sniffing + routeOnly 可提供 HTTP/TLS/QUIC 可识别的域名参与路由，同时保持原连接目标；嗅探失败或 ECH 等情况下不能假设一定获得真实域名。是否开启 DNS 二次解析策略须结合实际路由、DNS 和性能需求判断。

`google-gemini` 是窄专题类别（社区当前通过 google-deepmind 保留兼容索引），不是整个 google、google-cn 或 GFWList。脚本不会因为下载了完整规则库，就自动应用其中所有分类。

### 8.1 GeoIP 的 cn 与 in-cn

不要把 GeoSite 的 tld-cn 与 GeoIP 的 cn 混淆。XTLS [GeoIP 中文说明](https://github.com/XTLS/Xray-rules-dat/blob/geoip/README_zh-Hans.md) 定义：

| 数据包 | geoip:cn | geoip:in-cn |
| --- | --- | --- |
| XTLS geoip-full.dat | IPInfo Lite 的中国地理分类 | 中国大陆分流用的直连候选集合 |
| XTLS geoip-lite.dat | in-cn 的兼容别名 | 同左，仍含 IPv4 和 IPv6 |
| Loyalsoldier geoip.dat | 该项目的 CNIP 数据，来源以其说明为准 | 不应假设存在此标签 |

XTLS 当前 in-cn 的 IPv4 合并 chnroutes2 和 china-operator-ip，IPv6 来自 china-operator-ip；不是实时测量每个 IP 直连速度。早期讨论中的来源已有变化。对于国内路由器，lite 足够作为 IP 白名单基础；如需按美国、日本等实际国家分类选出口，使用 full。海外服务端也不能将 in-cn 当作“从海外适合直连的 IP”。

Passwall2 规则管理可将 geoip-lite.dat 的下载地址保存为本地默认 geoip.dat；核对实际安装版本的更新脚本。Xray 原生支持 ext 外部数据，但历史 Passwall2 规则生成器未支持 ext，故优先设置正确的下载源，再使用普通分类名。更换规则库前还应确认 Koyeb 所需的 cloudflare、google-gemini 等标签均存在。

## 9. 维护和复核

1. 记录规则库项目、发布版本（或 blob SHA）、清洗方法、最终应用规则及更新时间。相同名字的名单不代表相同数据。
2. 下载到临时文件，确认成功、文件非空、解析和预期条数正常后再原子替换。失败保留旧文件，不要把 wget 失败的空输出重定向覆盖现有名单。确认 SmartDNS 已实际加载新配置；不能仅凭向进程发送 HUP 就断言重载成功。
3. 普通文本清洗可按第 6 节转换，并保留原始文件用于溯源。v2dat 可从 DAT 解包，例如 `v2dat unpack geosite -d ./geosite_txt -f cn geosite.dat`；以安装版本的 help 为准。也可查看 `geosite_*.txt` 或原始社区源码。
4. 规则重叠要算父域名覆盖而不只是相同文本。原生 DAT 如需完整比较，应保留 full、domain、regexp 和属性，不能把纯后缀覆盖率当作原生 DAT 匹配证明。
5. 测试实际 DNS 的 A/AAAA、CNAME 和实际目标 IP；用相同域名对比指定国内和远程上游，检查最终 IP 是否命中当前 cnip.txt。再检查应用实际连接和 Xray 的出站日志。一次公网 DNS 查询、一次测速或仅看域名后缀不能证明永久直连效果。
6. 对 gfw 与直连名单、OneDrive、Google 以及微软更新服务的冲突，优先核对具体生效规则；在变更规则库或升级软件后复测。

### 9.1 本次统计可追溯信息

以下是实际读取的 [Loyalsoldier release](https://github.com/Loyalsoldier/v2ray-rules-dat/tree/release) 各文件 blob SHA（release 分支会更新）。覆盖表使用这些文本进行逐项归一化与父域名查找。

| 文件 | Git blob SHA |
| --- | --- |
| `direct-list.txt` | `821e5a28750c6555e35b607a44f5be29fd4441de` |
| `proxy-list.txt` | `761671ac884d3adc1b3d65f2e154e6f633053789` |
| `apple-cn.txt` | `a4fb8284bb499ef76172b22c7c5da9ae5365f407` |
| `google-cn.txt` | `e8c68c58b57a9cedf8b9a4fb3778cf0385a5e049` |
| `win-spy.txt` | `3caeb6487c5662da884670f4cc211ae11a42e92a` |
| `win-extra.txt` | `4ecdea9bad7a61e89db3b229f4928c55894ec02f` |
| `win-update.txt` | `69587c76fa13724beff5d65cb8e8694f773f352e` |
| `gfw.txt` | `abdc125384f4cceea5d1fd7c02cded2d4c765cdc` |
| `direct-tld-list.txt` | `1c59027119fcc65e4db805971c161f5505f7b37a` |
| `china-list.txt` | `f98c5a8d101753c41fd6ec6f8e0e7ea240cb6245` |
| `greatfire-analyzer.txt` | `a39b05ee6407f649dde473b522097795d1f39981` |
| `reject-list.txt` | `81ae06c7de82841d243f7cfec07b575876fc0093` |

复算思路：读入去重名单，对于被比较域名，从完整名称开始依次删除最左侧标签，查找目标集合。任意一次命中即记作该条覆盖。例如 `dl.google.com → google.com → com`。对每一行重新按该行的分母计算。这种算法只针对普通后缀名单。此次未重跑家庭路由器实时 DNS 测试、未解包/逐条测试 DAT 正则，也未修改部署脚本或运行配置。

### 9.2 其他官方参考

- [Xray 路由配置](https://xtls.github.io/config/routing.html)
- [Xray 入站配置与嗅探](https://xtls.github.io/config/inbound.html)
- [SmartDNS 配置说明](https://pymumu.github.io/smartdns/configuration/)
- [dnsmasq-china-list](https://github.com/felixonmars/dnsmasq-china-list)
- [Passwall2 源码](https://github.com/Openwrt-Passwall/openwrt-passwall2)
- [V2Fly 原始域名分类库](https://github.com/v2fly/domain-list-community)
- [Loyalsoldier GeoIP 文本 CNIP](https://github.com/Loyalsoldier/geoip/blob/release/text/cn.txt)
