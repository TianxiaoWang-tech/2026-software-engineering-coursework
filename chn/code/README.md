# 基于 OpenHarmony 操作系统的家居设备控制系统

> 2026-12 更新：已加入管理员/普通用户双角色、设备管理、动态能力/设置、ACL、成员管理、自动化、局域网模拟器、网关侧持久化，以及协议库 Driver（Python protocol-host，复用 greeclimate 等厂商协议库，不运行 HA Core）。
> Windows 一键启动见 [START-WINDOWS.md](START-WINDOWS.md)。

第十五届中国软件杯大赛 A 组赛题 A9（出题企业：苏州未来网络研究院有限公司）

本地优先 · 三层加密 · 跨品牌空调兼容 · 无硬件可演示

---

## 快速开始

```bash
# 1. 一键演示（零依赖，Node ≥ 20）
node scripts/demo.mjs

# 2. 启动网关（含内置 MQTT Broker 与仿真家庭）
node gateway/main.mjs --broker --mqtt

# 3. 跑全部测试（111 项，含可选协议库用例）
node scripts/test-all.mjs
```

启动后默认监听 `ws://127.0.0.1:8765`。跨主机 WSS 部署、App 登录和单灯复测见[主线网关联调说明](../../wlq/documents/主线网关跨主机加密联调.md)。本地演示账户如下。

| 账户 | 口令 | 权限 |
|---|---|---|
| admin | admin12345 | 全部 |
| member | member12345 | 控制 / 场景 |
| guest | guest12345 | 只读 |

### 安全部署

默认 `127.0.0.1` 演示模式不要求额外口令。监听局域网时：

```powershell
$env:GATEWAY_ADMIN_PASSWORD = '至少12位管理员口令'
$env:GATEWAY_KEYSTORE_PASSPHRASE = '至少12位且不同的密钥库口令'
$env:GATEWAY_ACCESS_PIN = '4到8位数字'
node gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

生产/可信局域网建议使用 TLS：

```powershell
node gateway/main.mjs --host 0.0.0.0 --port 8765 `
  --tls-cert server.crt --tls-key server.key
```

- 非回环监听必须使用 TLS，或显式加 `--allow-insecure-lan`；
- 非回环监听强制管理员口令 ≥12 位；
- 密钥库口令 ≥12 位且不能与管理员口令相同；
- `/healthz` 返回网关、设备、在线数、客户端和 MQTT 状态；
- 设置管理员口令后默认演示账号关闭，只创建管理员。

---

## 目录结构

```
.
├── contracts/                     # 四份接口契约（冻结 v1.0，全员只读）
│   ├── model.d.ts                 #   实体/设备/区域/能力/场景/自动化
│   ├── driver.d.ts                #   驱动 SPI
│   ├── ac-adapter.d.ts            #   品牌空调适配器 SPI
│   └── gateway-api.d.ts           #   双端协议（含加密信封）
│
├── gateway/                       # 网关端（参考实现，ESM + 零依赖）
│   ├── core/                      #   事件总线、状态机、能力目录、日志、错误
│   ├── drivers/mqtt/              #   自研 MQTT 3.1.1（packet/client/broker/driver）
│   ├── drivers/sim/               #   仿真驱动（与真机同 SPI）
│   ├── drivers/catalog.mjs        #   驱动目录 / 接入配置 schema
│   ├── drivers/protocol/          #   通用协议库 Driver（NDJSON RPC）
│   ├── drivers/python/            #   薄 protocol-host + 格力/演示适配器
│   ├── adapters/ac-{gree,midea,haier}/   # 三品牌适配器
│   ├── services/                  #   统一控制、设备生命周期、API、WS 服务与客户端
│   ├── security/                  #   AEAD、KEK/DEK 密钥库、X25519、账户、会话
│   ├── domains/{lighting,climate,access,rules}/  # 四大中心业务
│   ├── app.mjs                    #   组合根
│   └── main.mjs                   #   进程入口
│
├── mobile/                        # HarmonyOS App（ArkTS）
│   └── entry/src/main/ets/        #   6 页面 + 加密客户端
│
├── simulators/                    # 设备仿真器（MQTT 灯/温湿度/空调）
├── scripts/                       # test-all.mjs、demo.mjs
├── tests/                         # 111 项自动化用例（含格力开源协议模拟设备联调）
├── docs/                          # 设计/手册/测试报告/PPT 大纲/视频脚本
├── prompts/                       # AI 提示词记录（A/B/C/D 各自独占）
├── 01~04 *.md                     # 需求与协作文档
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
| [总体设计](docs/03-design.md) | V1.0 | 架构、机制、时序、ADR、追溯 |
| [使用手册](docs/04-manual.md) | V1.0 | 硬件清单、部署、操作、排障 |
| [测试报告](docs/05-test-report.md) | V1.0 | 46 用例覆盖矩阵、性能实测、缺陷记录 |
| [PPT 大纲](docs/06-slides.md) | V1.0 | 11 页方案介绍结构与讲解节奏 |
| [视频脚本](docs/07-video-script.md) | V1.0 | 11 个镜头的分镜与旁白 |
| [HA 移植可行性分析](HA移植OpenHarmony可行性分析.md) | V1.0 | 选题依据 |

---

## 能力一览

| 中心 | 已实现 | 验证方式 |
|---|---|---|
| 照明 | 开关/调光/色温、人体感应自动亮灯、无人自动关灯 | 自动化用例 + 演示 |
| 温湿度 | 采集展示、阈值联动除湿/制冷（防抖） | 自动化用例 |
| 空调 | 格力/美的/海尔统一控制、能力子集置灰 | 码值断言 |
| 门禁 | 二次确认、访客拦截、留痕、自动上锁、未关告警 | 自动化用例 |
| 安全 | X25519 协商 + AES-256-GCM 信封 + 防重放 + KEK/DEK 轮换 | 篡改/重放/落盘检查 |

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
| 网关全链路（12 设备 / 3 品牌 / 4 中心） | ✅ 可运行 |
| 协议库 Driver | ✅ `gateway.drivers` + `ProtocolDriver` + Python protocol-host；已含格力（greeclimate）与演示协议，App 可按接入方式动态配置 |
| 格力协议模拟联调 | ✅ `simulator/vendor-gree.mjs`（gree_emulator，UDP 7000 真实协议帧）+ `gree` Driver 发现/选择/控制/补偿读通过 |
| 自动化测试 | ✅ 111 项（当前 110 通过 + 1 项按依赖跳过） |
| ArkTS 客户端 | ✅ 已编译成 HAP，并在官方模拟器（API 26）上跑通登录→四中心全链路 |
| 普通用户端 | ✅ `MemberHomePage`：设备 / 自动化 / 我的，含权限说明与退出登录 |
| 自动化详情 | ✅ `AdminAutomationDetailPage`：详情、修改触发方式/动作/启用状态/普通用户 ACL |
| 成员角色 | ✅ 新建成员可选管理员 / 普通用户 / 访客只读 |
| 网关推送 | 设备选择、`state.batch` 版本号、累计 ACK、重连快照、resync、TTL 补偿读 |
| TLS 实链路 | Gateway WSS 和客户端通信逻辑已跨隔离网络联调。目标系统 HAP 待复验 |
| MQTT TLS | 网关、独立模拟器接入外部 Broker，已验证鉴权和重启恢复。见 [部署与验收](../../wlq/documents/MQTT设备侧加密联调.md) |
| 本地面板 | 使用 `--panel-port 8780` 启用，见 [集成与本地面板验收](../../wlq/documents/A9集成与本地面板验收.md) |
| 审计与开锁记录 | 加密落盘、按权限查询和管理员导出。见 [审计与权限验收](../../wlq/documents/A9审计与权限验收.md) |
| V1.4 仿真验收 | 七个用例的复测步骤、状态加密与网关在线升级。见 [V1.4 需求验收](../../wlq/documents/A9需求V1.4验收.md) |
| 开发板部署 | ⚠ 待硬件 |

上机截图见 [使用手册 第 9 节](docs/04-manual.md)；构建与复现步骤见 [HAP 构建指南 第 8 节](docs/08-build-guide.md)。
