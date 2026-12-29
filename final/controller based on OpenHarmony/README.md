# 基于 OpenHarmony 操作系统的家居设备控制系统

第十五届中国软件杯大赛 A 组赛题 A9（出题企业：苏州未来网络研究院有限公司）

本地优先 · 三层加密 · 跨品牌空调兼容 · 无硬件可演示

> 2026-12 更新：控制中心已整合最新网关能力——协议库 Driver、本地面板、加密审计、家庭看板与告警、场景/自动化冲突检测与断网恢复、MQTT TLS、签名在线升级；自动化测试共 **155 项**（154 项通过，1 项在缺少 Python `greeclimate` 时自动跳过）。

---

## 快速开始

```bash
# 1. 一键演示（零依赖，Node ≥ 20；另接 3 台 MQTT 设备，共 12 台）
node control-center/scripts/demo.mjs

# 2. 启动控制中心（默认 9 台仿真设备 + 内置 MQTT Broker）
node control-center/gateway/main.mjs --broker --mqtt

# 3. 跑全部测试（155 项）
node control-center/scripts/test-all.mjs
```

启动控制中心时追加 `--panel-port 8780`，可同时启用仅本机（127.0.0.1）可访问的控制面板。

协议库 Driver 依赖 Python；其中格力适配器还需要可选的 `greeclimate` 包，未安装时相关用例自动跳过，默认功能不受影响：

```bash
python -m pip install -r control-center/gateway/drivers/python/requirements.txt
node control-center/simulator/vendor-gree.mjs        # 用真实 UDP 帧模拟格力空调
node control-center/gateway/main.mjs --gree 127.0.0.1
```

回环监听且未设置管理员口令时，才启用参考实现的三组演示账号：

| 账户 | 口令 | 权限 |
|---|---|---|
| admin | admin12345 | 全部 |
| member | member12345 | 控制 / 场景 |
| guest | guest12345 | 只读 |

**局域网 / 模拟器演示**需要显式指定管理员口令与密钥库口令（≥12 位且互不相同），
未启用 TLS 时还要加 `--allow-insecure-lan`（仅限可信演示网络）：

```powershell
$env:GATEWAY_ADMIN_PASSWORD = '<至少 12 位>'
$env:GATEWAY_KEYSTORE_PASSPHRASE = '<至少 12 位，且与上面不同>'
$env:GATEWAY_ACCESS_PIN = '<4–8 位非 2468 的数字>'   # 仅演示远程开门时设置
node control-center/gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

控制中心（`control-center/`）是唯一维护的网关源码，可独立部署、拷贝到其他主机运行。TLS、MQTT TLS、本地面板、协议库 Driver、在线升级和完整参数表见 [control-center/README.md](control-center/README.md)。

---

## 目录结构

```
.
├── control-center/                # 控制中心（独立部署网关，ESM + 零依赖，唯一维护源码）
│   ├── contracts/                 #   四份接口契约（model / driver / adapter / api）
│   ├── gateway/                   #   网关核心
│   │   ├── core/                  #     事件总线、状态机、能力目录、日志、错误
│   │   ├── drivers/mqtt/          #     自研 MQTT 3.1.1（packet/client/broker/driver）与 MQTT TLS 选项
│   │   ├── drivers/sim/           #     仿真驱动（默认 9 台设备）
│   │   ├── drivers/lan/           #     局域网模拟网关驱动
│   │   ├── drivers/protocol/      #     通用协议库 Driver（NDJSON RPC）
│   │   ├── drivers/python/        #     Python protocol-host 与格力/mock 适配器（可选依赖）
│   │   ├── drivers/catalog.mjs    #     驱动目录与接入配置
│   │   ├── adapters/ac-{gree,midea,haier}/   # 三品牌适配器
│   │   ├── panel/                 #     本地面板页面（仅 127.0.0.1）
│   │   ├── services/              #     统一控制、API/WS、家庭看板、审计、面板、升级等
│   │   ├── security/              #     AEAD、KEK/DEK 密钥库、X25519、账户、会话
│   │   ├── domains/{lighting,climate,access,rules}/  # 四大中心业务
│   │   ├── app.mjs                #     组合根（角色、ACL、持久化、网关管理）
│   │   └── main.mjs               #     进程入口（TLS / healthz / --lan / --gree / --panel-port 等）
│   ├── simulator/                 #   局域网模拟网关（debug.html、vendor-gree.mjs）
│   ├── simulators/                #   设备仿真器（MQTT 灯/温湿度/空调）
│   ├── scripts/                   #   demo、test-all、check、showcase、run-gateway、pack-gateway-release
│   └── tests/                     #   155 项自动化用例
│
├── mobile/                        # HarmonyOS App（ArkTS，已编译签名并在模拟器验证）
│   └── entry/src/main/ets/        #   管理员/普通用户双端、14 个页面 + 加密客户端
│
├── scripts/                       # 模拟器联调（emu*.ps1）、构建设备同步（sync-build.ps1）
├── docs/                          # 设计/手册/测试报告/双角色设计/HA接入/持久化/缺陷审计
├── prompts/                       # AI 提示词记录（A/B/C/D 各自独占）
├── 01~04 *.md                     # 需求与协作文档
├── _archive/legacy-gateway/       # 旧版网关与对应契约/测试/仿真器（只读留档，不再维护）
└── _backup-团队版-20261101/        # 团队 V1.3/V2.1 文档留档
```

---

## 文档索引

| 文档 | 版本 | 说明 |
|---|---|---|
| [项目前景与范围说明](01-项目前景与范围说明.md) | V2.0 | 背景、定位、范围、评分对照 |
| [需求规格说明书](02-需求规格说明书.md) | V2.0 | 50 条 FR + 16 条 NFR + 验收场景 |
| [团队分工与协作规范](03-团队分工与协作规范.md) | V1.0 | A/B/C/D 分工、目录所有权、契约冻结 |
| [AI 使用与提示词提交规范](04-AI使用与提示词提交规范.md) | V1.0 | 提示词记录格式与聚合机制 |
| [控制中心 README](control-center/README.md) | — | 独立部署、TLS、MQTT TLS、协议库 Driver、本地面板、在线升级、完整参数与测试 |
| [总体设计](docs/03-design.md) | V1.0 | 架构、机制、时序、ADR、追溯 |
| [使用手册](docs/04-manual.md) | V1.0 | 硬件清单、部署、操作、排障 |
| [测试报告](docs/05-test-report.md) | V1.0 | 用例覆盖矩阵、性能实测、缺陷记录 |
| [控制中心联调与交付说明](docs/控制中心联调与交付说明.md) | V1.0 | 独立部署版启动、口令/PIN、TLS、模拟器联调、MQTT 接入 |
| [管理员/普通用户双角色设计](docs/09-admin-user-design.md) | v0.1 | 角色、可见性、ACL、成员管理 |
| [HA 接入说明](docs/10-ha-integration.md) | — | 以 Home Assistant 作为厂商设备接入层 |
| [持久化设计](docs/11-persistence.md) | — | 网关侧持久化，客户端只存连接偏好 |
| [逻辑 Bug 自检与修复记录](docs/12-bug-audit.md) | — | 缺陷自检与修复记录 |
| [HAP 构建指南](docs/08-build-guide.md) | — | DevEco / hvigor 构建与复现步骤 |
| [PPT 大纲](docs/06-slides.md) | V1.0 | 方案介绍结构与讲解节奏 |
| [视频脚本](docs/07-video-script.md) | V1.0 | 演示视频分镜与旁白 |
| [HA 移植可行性分析](HA移植OpenHarmony可行性分析.md) | V1.0 | 选题依据 |

---

## 能力一览

| 模块 | 已实现 | 验证方式 |
|---|---|---|
| 照明 | 开关/调光/色温、人体感应自动亮灯、无人自动关灯 | 自动化用例 + 演示 |
| 温湿度 | 采集展示、阈值联动除湿/制冷（防抖） | 自动化用例 |
| 空调 | 格力/美的/海尔统一控制、能力子集置灰 | 码值断言 |
| 门禁 | 二次确认、访客拦截、留痕、自动上锁、未关告警 | 自动化用例 |
| 安全 | X25519 协商 + AES-256-GCM 信封 + 防重放 + KEK/DEK 轮换 + 加密审计 | 篡改/重放/落盘检查 |
| 角色与管理 | 管理员/普通用户/访客、成员管理、设备与自动化 ACL、自动化、持久化 | 自动化用例 + 模拟器 UI 验证 |
| 扩展接入 | 局域网模拟网关、Python 协议库 Driver（格力 `greeclimate` / mock）、外部 MQTT（含 TLS） | 局域网/协议/MQTT 自动化用例 |
| 看板与运维 | 家庭看板与告警、本地面板、场景撤销/重试、睡眠倒计时、离线自动化恢复、签名在线升级 | 自动化用例 + 面板用例 |

**架构约束（三条"零改动"）：** 新增协议 → 只实现 Driver SPI；新增品牌 → 只加适配器；新增设备类型 → 只加能力描述。

---

## 协作约定

- 目录单一所有权（见 03 号文档），**不得跨目录修改**
- 契约冻结后只增不改；变更走评审
- 提交信息：`[FR-x.y] 说明`；AI 产出附 `[ai:<记录id>]`
- 每条 AI 产出在 `prompts/<姓名>/` 留一条记录（见 04 号文档）

## 分支

| 分支 | 用途 |
|---|---|
| `main` | 可交付 |
| `develop` | 每周集成 |
| `feat/a-*` … `feat/d-*` | 各人开发 |

---

## 当前状态

| 项 | 状态 |
|---|---|
| 网关全链路（默认 9 台仿真设备 / 3 品牌 / 4 中心；一键演示另接 3 台 MQTT 设备共 12 台） | ✅ 可运行（`control-center/`） |
| 自动化测试 | ✅ 155 项：154 项通过，1 项在未安装 `greeclimate` 时自动跳过 |
| 协议库 Driver | ✅ `gateway.drivers` + Python protocol-host + 格力/mock 适配器；`vendor-gree.mjs` 提供真实 UDP 协议帧模拟 |
| 看板、审计与运维 | ✅ 家庭看板/告警、加密审计、本地面板、在线升级与失败回退已实现并通过自动化测试 |
| ArkTS 客户端 | ✅ 已编译成签名 HAP，并在官方模拟器（API 26）上跑通管理员/普通用户双端登录与 UI 页面 |
| 管理员/普通用户双角色 | ✅ 管理员端（设备管理/自动化/成员/我的）与普通用户端（设备/自动化/我的）已合并到 `mobile/` |
| TLS 实链路 | ✅ 控制中心支持 `--tls-cert/--tls-key`；手机端已支持 `wss://`（登录页 TLS 开关 + 自签 CA `caPath`）；MQTT 支持 `--mqtt-tls` 与 `--mqtt-ca` |
| 开发板部署 | ⚠ 待硬件 |

上机截图见 [使用手册 第 9 节](docs/04-manual.md)；构建与复现步骤见 [HAP 构建指南 第 8 节](docs/08-build-guide.md)。
