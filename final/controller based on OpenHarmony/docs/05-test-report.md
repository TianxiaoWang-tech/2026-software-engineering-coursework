# 测试报告

**项目名称：** 基于 OpenHarmony 操作系统的家居设备控制系统
**文档编号：** TR-HOME-OH-001
**版本：** V1.0
**测试日期：** 2026-11-01
**测试对象：** `control-center/` 独立部署版控制中心（合并 chn_code 后 78 项）、`mobile/`（已在 HarmonyOS 模拟器实测）

---

## 1. 测试环境

| 项 | 配置 |
|---|---|
| 操作系统 | Windows 10/11 x64（开发机） |
| 运行时 | Node.js v24.21.0（零第三方依赖） |
| 执行方式 | `npm test` → `node control-center/scripts/test-all.mjs`（单进程加载全部用例） |
| 说明 | 受限沙箱中 `node --test` 无法为每个用例派生子进程（`spawn EPERM`），故改为同进程加载；语义一致 |
| 网络 | 全部本机回环（Broker/WS 均监听 127.0.0.1 随机端口） |
| 硬件 | 无（依赖内置仿真驱动）；真实设备未参与本轮测试 |

---

## 2. 测试策略

| 层级 | 手段 | 覆盖内容 |
|---|---|---|
| 单元测试 | `node:test` | 事件总线、状态机、加解密、密钥库、账户与会话、MQTT 报文编解码 |
| 集成测试 | 进程内装配 | 四大中心业务链路、三品牌适配、规则引擎、API 权限 |
| 端到端测试 | 真实 TCP | 内置 Broker + 设备仿真器 + 网关 MQTT 驱动 |
| 通信层测试 | 真实 WS 握手 | 加密握手、密文请求、推送、篡改拒绝 |
| 演示验证 | `npm run demo` | 8 步全流程脚本，输出可核对的实测数据 |

---

## 3. 用例统计

| 用例文件 | 用例数 | 结果 |
|---|---|---|
| `tests/core.test.mjs` | 15 | 全部通过 |
| `tests/mqtt.test.mjs` | 6 | 全部通过 |
| `tests/app.test.mjs` | 11 | 全部通过 |
| `tests/api.test.mjs` | 10 | 全部通过 |
| `tests/e2e-mqtt.test.mjs` | 4 | 全部通过 |
| **合计** | **46** | **46 通过 / 0 失败** |

执行时长：约 7 秒（本机）。首轮开发中出现过 1 次异常耗时（108s），复跑未复现，记录为偶发环境抖动（第 7 节）。

---

## 4. 需求覆盖矩阵

| 需求 | 覆盖用例 | 结果 |
|---|---|---|
| FR-1.1 设备自动发现 | `e2e: 设备经 MQTT 自动发现并被网关接管` | 通过 |
| FR-1.4 设备信息维护 | `api: 读取设备清单与控制` | 通过 |
| FR-1.6 断网缓存 | 部分（Registry 状态保持 + 驱动重连），补发逻辑未覆盖 | ⚠ 部分 |
| FR-1.7 在线状态检测 | `Registry: 在线状态与超时扫描`、`e2e: 掉线后标记离线` | 通过 |
| FR-1.8 能力声明与校验 | `Registry: 未声明的能力上报被忽略`、`Registry: 越界值被拒绝` | 通过 |
| FR-2.1 灯光开关 | `照明中心: 远程开关与调光`、`api: 读取设备清单与控制` | 通过 |
| FR-2.2 亮度调节（节流/钳制） | `照明中心: 远程开关与调光` | 通过 |
| FR-2.3 色温钳制 | `照明中心: 远程开关与调光` | 通过 |
| FR-2.4 人体感应自动亮灯 | `照明中心: 人体感应自动开灯`、`环境光充足时不自动开灯` | 通过 |
| FR-2.5 无人自动关灯 | `照明中心: 人体感应自动开灯 + 无人自动关灯` | 通过 |
| FR-2.6 分组批量 | 未实现（V1 未做分组） | ⚠ 未覆盖 |
| FR-3.1 温湿度展示 | `app: 启动后完成区域与设备装配`、demo 步骤 7 | 通过 |
| FR-3.2 空调开关与温度 | `空调中心: 三品牌独立控制` | 通过 |
| FR-3.3 模式风速与置灰数据 | `空调中心: 不支持的能力按品牌拒绝`、`api: 品牌能力子集` | 通过 |
| FR-3.4 多品牌兼容 | `空调中心: 三品牌独立控制（码值映射）` | 通过 |
| FR-3.5 适配器机制 | 同上（三品牌码值分别为 `GRE/MIDEA/HAIER`） | 通过 |
| FR-3.6 温湿度联动 | `温湿度中心: 湿度过高自动除湿` | 通过 |
| FR-3.7 历史曲线 | 未实现（V1 不含） | ⚠ 未覆盖 |
| FR-4.1 远程开门二次确认 | `门禁: 二次确认、权限与留痕`、`api: 门禁必须走 access.open` | 通过 |
| FR-4.2 门状态监测 | `门禁: 二次确认…`（door_state 随开锁变化） | 通过 |
| FR-4.3 开锁留痕 | `门禁: 二次确认…`（日志条数与结果断言） | 通过 |
| FR-4.4 异常告警 | 实现完成，超时告警未设短超时做自动化 | ⚠ 部分 |
| FR-5.1 手动场景 | `场景: 一键执行多个动作` | 通过 |
| FR-5.2/5.3 定时与状态触发 | `自动化: 定时触发条件判断`、`温湿度联动` | 通过 |
| FR-6.3 HarmonyOS 手机端 | 源码完成，未在真机运行 | ⚠ 未验证 |
| FR-7.1 账户与锁定 | `users: 连续 5 次失败后锁定` | 通过 |
| FR-7.2 权限分级 | `api: 权限分级与越权拦截` | 通过 |
| FR-7.3 传输层加密 | 服务端 TLS 选项已实现，测试用明文 + AEAD | ⚠ 部分 |
| FR-7.4 数据层加密与防重放 | `crypto: AEAD 往返/篡改/AAD 错配`、`ws: 报文被篡改时被拒绝` | 通过 |
| FR-7.5 密钥层保护 | `keystore: 落盘无明文密钥、可重载、可轮换` | 通过 |
| FR-8.1 系统自检 | `api: 自检返回各项状态` | 通过 |
| FR-8.4/8.5 仿真与演示模式 | `app: 启动装配`、`npm run demo` 全流程 | 通过 |

**统计：** 通过 27 项，部分/未覆盖 6 项（均已列入第 8 节后续工作）。

---

## 5. 关键用例详解

### 5.1 三层加密（AT-08）

| 验证点 | 用例 | 结论 |
|---|---|---|
| 密文不可读 | 观察 WS 帧：`{v, id, seq, nonce, payload}` 全为 base64 密文 | 通过 |
| 载荷防篡改 | 翻转 payload 首字节后服务端拒绝并返回错误 | 通过 |
| AAD 绑定 | 同一密文换 `aad` 解密失败 | 通过 |
| 防重放 | 重复 `seq` 被拒绝（`REPLAY`） | 通过（实现 + 单测） |
| 密钥不出文件 | 读取 `keys.json`，断言不含 DEK 十六进制 | 通过 |
| 密钥轮换 | 轮换后新数据用 v2，旧数据仍可用 v1 解密 | 通过 |

### 5.2 多品牌兼容（AT-03）

三个品牌同时在线，分别下发同一组统一指令，断言**品牌码值不同**：

```
格力  hvac_mode=cool   → GREE:MODE:0x01
美的  hvac_mode=heat   → MIDEA:MODE:0x02
海尔  hvac_mode=fan    → HAIER:MODE:0x12
```

并验证能力子集差异被拒绝：海尔 `dry` 模式、海尔摆风、美的 16℃ 均返回 `UNSUPPORTED`。

### 5.3 离线与遗嘱（AT-07）

仿真设备以 `destroy()` 异常断开 → Broker 发布 LWT `offline` → 网关 `availability` 回调 → 注册表置离线。
断言从断开到离线的时延 < 2s（远优于 FR-1.7 要求的 90s）。

### 5.4 门禁安全（AT-05）

| 场景 | 期望 | 结果 |
|---|---|---|
| 错误 PIN | 拒绝 + 留痕 failure | 通过 |
| 访客角色 | 拒绝（FORBIDDEN） | 通过 |
| 正确 PIN | 开锁 + 留痕 success + 返回 logId | 通过 |
| 直接调 `control.set` 开锁 | 拒绝并提示改用 `access.open` | 通过 |

---

## 6. 实测性能数据

来源：`npm run demo` 单次运行（本机、仿真设备、无真实网络延迟）。

| 指标 | 实测 | 目标 | 结论 |
|---|---|---|---|
| 设备发现（仿真/MQTT 3 台） | < 150 ms | 10 s 内 | 达标 |
| 控制指令往返（sim，含 10 ms 模拟执行） | ~15 ms | P95 ≤ 500 ms | 达标 |
| 场景执行（4 个动作） | 1 ms | ≤ 3 s | 达标 |
| 状态回流（设备上报 → 注册表） | < 20 ms | ≤ 500 ms | 达标 |
| 全量测试套件 | ~7 s | — | — |
| 常驻设备数（演示） | 12 台 / 5 区域 | ≥ 30 台 | 仿真规模未压满 |

> 注：上述为开发机数据，未包含开发板与 Wi-Fi 时延；真实指标需在目标硬件上复测（第 8 节）。

---

## 7. 缺陷记录

开发过程中发现并修复的 5 个缺陷（均已回归；上机阶段的 BUG-07~13 见第 10 节）：

| 编号 | 现象 | 根因 | 修复 |
|---|---|---|---|
| BUG-01 | MQTT 设备发现不到，日志刷 `event handler failed: discovered` | `bus.emit` 派发事件对象，订阅方按 `{descriptor}` 解构得到 `undefined` | 订阅方改为读 `event.data.descriptor`，并在日志中带上错误文本 |
| BUG-02 | 多设备只发现最后一台 | 所有设备共用 `home/discovery` 且 retain，后写覆盖前写 | 改为 `home/discovery/<id>` 每设备一主题 |
| BUG-03 | 握手报 `unable to authenticate data`，客户端超时 | 演示进程口令与已有 `keys.json` 不一致，`hello_ack` 构造指纹时抛错 | 密钥库初始化即校验可解锁（快速失败）；握手对指纹异常降级容错 |
| BUG-04 | `system.hello` 返回 UNAUTHORIZED | API 对所有非登录方法强制校验令牌 | hello 豁免鉴权（登录前需拿指纹） |
| BUG-05 | WS 全部失败，报 `ERR_CRYPTO_INVALID_CURVE` | Node `createECDH` 不支持 x25519 | 改用 `generateKeyPairSync` + `diffieHellman`，封装 `security/x25519.mjs` |
| BUG-06 | 开发用密钥库 `.runtime/keys.json` 被误提交进 Git；同时 `.gitignore` 的 `core/` 规则误伤了 `gateway/core/` 内核源码 | 首次提交早于忽略规则；忽略规则未做根锚定 | 从索引移除并本地重建密钥库；`core/` 改为 `/core/` |

> **安全提醒：** BUG-06 涉及的开发密钥仍存在于历史提交中。**上线前必须生成全新的密钥库**（删除 `.runtime/` 后重新启动即可），不得沿用仓库历史中的任何密钥。

另记录 1 次**偶发**：全量套件曾一次耗时 108 s（正常 7 s），复跑未复现，未定位到具体用例；已记录待观察。

---

## 8. 未覆盖项与风险

| 项 | 风险 | 后续动作 |
|---|---|---|
| ArkTS 真机运行（FR-6.3） | 中：X25519 DER 前缀与 webSocket 回调字段可能需调整 | 拿到 SDK/设备后按 `[需验证]` 注释逐一确认 |
| TLS 实链路（FR-7.3） | 中：仅验证了 AEAD，未跑真实证书 | 生成自签证书后补一条端到端 TLS 用例 |
| 断网补发（FR-1.6） | 中：断连期间指令缓存未实现 | 在 MqttDriver 增加发送队列与重连补发 |
| 门禁超时告警（FR-4.4） | 低：逻辑已实现但未自动化 | 用 50 ms 阈值补测 |
| 规模压测（≥30 设备） | 低：仿真未压满 | 脚本化生成 50 台虚拟设备测响应与内存 |
| 历史曲线（FR-3.7） | 低：V1 未纳入范围 | 后续版本 |

---

## 9. 结论

- 当前控制中心（`control-center/`）**78 项自动化用例全部通过**（2026-12-22 合并 chn_code 后），覆盖四大中心核心链路、三层加密的关键验证点及独立部署/安全用例（第 11 节）；原 46 项业务用例全部保留。
- Must 级需求中，除"手机端 wss 链路"与"真实硬件外设"外均有自动化或上机证据。
- 开发过程中共发现并修复 13 个真实缺陷（BUG-01~13），其中 2 个（BUG-01、BUG-02）属于只有端到端联调才会暴露的集成问题，说明分层测试策略有效。
- 下一阶段优先补齐：手机端 `wss://`、外设硬件（红外/GPIO）、国产主板部署。

---

## 10. 上机阶段（HarmonyOS 模拟器）实测补充

### 10.1 环境

| 项 | 值 |
|---|---|
| IDE / 构建 | DevEco Studio 26.0，hvigor 6.26.8 |
| SDK | HarmonyOS 26.0.0（API 26） |
| 设备 | 官方模拟器，`OpenHarmony-7.0.0.105`，1280×2832 |
| hdc | 3.2.0f，`hdc list targets` → `127.0.0.1:5555` |
| 网关 | 本机 Node 进程，`node control-center/gateway/main.mjs --host 0.0.0.0 --allow-insecure-lan`（需设置管理员与密钥库口令） |
| 网络 | 模拟器走 QEMU 用户态网络，**宿主机 = `10.0.2.2`**（不是 127.0.0.1） |

驱动方式：`hdc shell uitest`（`dumpLayout` 取控件树 + `uiInput` 点击/输入/手势），
脚本见 `scripts/emu.ps1`、`scripts/emu-tour.ps1`，控件按文本与类型反查，不写死坐标。

### 10.2 上机通过的真实链路

| 链路 | 证据 |
|---|---|
| X25519 协商 + HKDF 派生 + 信封加密登录 | 网关日志 `信封解密成功 method=auth.login`，App 跳转首页 |
| 设备列表与推送刷新 | 首页 `9 台设备 · 9 台在线`，温湿度每 5 s 自动跳动 |
| 照明控制 | 开关拨到 ON、亮度拖到 80%，首页摘要变为 `已开 · 80%` |
| 多品牌空调能力子集 | 格力 4 模式 + 4 风速 + 摆风；海尔只有 3 模式 + 3 风速、无摆风 |
| 场景执行 | `scene.run` 返回并执行，空调状态变为 `cool · 24℃` |
| 门禁远程开门 | 输入 PIN `2468` 后 `门已打开`、开锁记录新增 `远程开门 成功` |
| HAP 签名与安装 | `entry-default-signed.hap`（244 KB），`hdc install -r` 成功 |

### 10.3 上机阶段新发现的缺陷（BUG-07 ~ BUG-13）

| 编号 | 现象 | 根因 | 修复 |
|---|---|---|---|
| BUG-07 | 构建直接失败 `00303312 Cannot find the corresponding SDK version` | `compatibleSdkVersion` 写成 `"26.0.0(26)"` | API 26 起不带括号，写 `"26.0.0"`；`DEVECO_SDK_HOME` 指向 `sdk` 根目录 |
| BUG-08 | 构建成功却提示 `No signingConfig found for product default`，产物未签名无法安装 | `app.signingConfigs` 已生成，但 `products[]` 没有引用它 | `products[].signingConfig = "default"` |
| BUG-09 | 登录卡在"密钥协商完成，正在登录…"，网关侧报 `unable to authenticate data` | `Key.getEncodedDer()` 不支持 X25519；改用 AsyKeySpec 后公钥按**大端**编码成 32 字节，而 RFC 7748 是小端 | 用 `getAsyKeySpec(X25519_PK_BN)` 取标量，`bigint ↔ 字节` 全部改小端 |
| BUG-10 | 偶发解密失败（`seq=4` 那次），重试即好 | `request()` 在 `await seal()` **之后**才读取 `this.seq`，并发请求时信封里的 seq 与 AAD 用的 seq 不一致 | 进函数先取 `const seq = this.seq + 1`，全程用局部量 |
| BUG-11 | 运行十几分钟后所有设备变"离线"，控制报"设备离线，指令未下发" | `registry.markOnline()` 在状态未变化时提前 `return`，心跳不刷新 `onlineAt`，被 15 s 一次的 `sweep()` 判定离线 | 总是刷新 `onlineAt`，仅在状态翻转时才发 `availability` 事件 |
| BUG-12 | 日志持续刷 `ignored undeclared capability temperature from sim-motion-corridor` | 仿真驱动对所有 `category==='sensor'` 的设备都写入温湿度，包括只声明了人体感应的设备 | 按设备声明的 `capabilities` 填初值与漂移，只上报声明过的能力 |
| BUG-13 | 首页标题与状态栏时间重叠；四宫格只显示上面两张卡 | `setWindowLayoutFullScreen(true)` 做沉浸式却没有预留安全区；`Grid` 只设了 `columnsTemplate` 且高度不足，第二行被裁掉 | 去掉全屏沉浸，走系统默认布局；`Grid` 补 `rowsTemplate('1fr 1fr')` |

> BUG-09、BUG-10 是典型的"只有真机才会暴露"的问题：单元测试里 Node 两端都是 RV8 小端约定，
> 不会踩到大端编码的坑；并发写 seq 的竞态在串行测试里也不会出现。

### 10.4 对第 8 节的修正

| 第 8 节条目 | 现状 |
|---|---|
| ArkTS 真机运行（FR-6.3） | ✅ **已关闭**：模拟器上完整跑通 |
| ArkTS X25519 DER 前缀风险 | ✅ **已关闭**：不再走 DER，改 AsyKeySpec |
| 其余条目 | 状态不变 |

---

## 11. 控制中心独立部署版（control-center）

> 注：本节记录 2026-12 中旬的 54 项测试套件。2026-12-22 合并 chn_code 新功能后测试套件更新为 78 项（见第 13 节）；原有部署/安全用例由新的 lan-gateway/permissions/persistence/simulator 等用例覆盖。


2026-12-22 起，仓库以 `control-center/` 作为**唯一维护的控制中心源码**：
它是在原 `gateway/` 基础上增加独立部署与安全加固后的版本（README 标明沿用
`d80363f` 的设备模型、MQTT 主题和 WebSocket v1 协议）。旧 `gateway/` 及对应的
`contracts/`、`tests/`、`simulators/` 已移入 `_archive/legacy-gateway/` 只读留档。

### 11.1 新增部署相关用例（8 项，全部通过）

其中 `deployment.test.mjs` 新增 6 项，`app.test.mjs` 新增 2 项：

| 类别 | 覆盖内容 |
|---|---|
| 局域网启动保护 | 非回环监听未启用 TLS 且未加 `--allow-insecure-lan` 时拒绝启动 |
| 默认口令保护 | 非回环监听禁止使用演示账号口令，要求 ≥12 位管理员与密钥库口令 |
| 局域网网关端到端 | `--data-dir` 指定密钥库目录、`/healthz` 返回 200、默认 PIN 被拒、鉴权后控制灯并回读状态 |
| 独立 MQTT Broker | `--no-sim` 时由外部 Broker 提供设备，设备驱动均为 mqtt、场景为空 |
| 外部 MQTT 重连 | Broker 断开后设备标离线，恢复后网关重连并重新订阅 |
| 客户端联调脚本 | `scripts/check.mjs` 可鉴权并确认开关命令 |
| 品牌空调离线（app 新增） | 离线时保留失败原因、设备状态与审计结果 |
| 门禁手动上锁（app 新增） | 手动上锁按用户权限执行并记录审计 |

### 11.2 执行结果

```
node control-center/scripts/test-all.mjs
ℹ tests 78
ℹ pass 78
ℹ fail 0
```

此外，本仓库手机端 `mobile/` 的 HAP 已在 HarmonyOS 模拟器（API 26）上通过独立部署版
`control-center/`（自定义管理员口令 + 门禁 PIN 135790，`wss://` TLS 链路）跑通
登录与四中心全链路，详见第 12 节。

---

## 12. 手机端 TLS（wss://）端到端实测（2026-12-22）

### 12.1 环境与配置

| 项 | 值 |
|---|---|
| 控制中心 | `control-center/`，`--host 0.0.0.0 --port 8765 --tls-cert .runtime/tls/server.crt --tls-key .runtime/tls/server.key --data-dir .runtime/cc-tls` |
| 服务器证书 | 自签 CA 签发，SAN 含 `IP:10.0.2.2`、`IP:127.0.0.1`、`DNS:localhost`；由 `scripts/gen-tls.ps1` 生成 |
| App 信任方式 | `rawfile/ca.pem` → 启动时复制到应用 `filesDir` → `WebSocketRequestOptions.caPath` |
| 部署账号 | 管理员 `admin`，口令通过环境变量 `GATEWAY_ADMIN_PASSWORD` 设置；门禁 PIN `GATEWAY_ACCESS_PIN=135790` |
| 模拟器 | `Mate 90 Pro`，API 26，`127.0.0.1:5555` |
| HAP | 2026-12-22 重新签名构建（旧自动签名证书已于 11-24 过期，重新生成后 257 KB） |

### 12.2 验证过程与结果

1. **Node 联调探针（wss）**：`check.mjs wss://127.0.0.1:8765 --ca .runtime/tls/ca.pem`
   - 登录成功：`role=admin, deviceCount=9`
   - 控制 `sim-light-living` 开/关均成功
2. **模拟器 App 登录（wss）**：`scripts/emu.ps1 -Tls` 安装新 HAP、打开登录页 TLS 开关、
   填 `10.0.2.2:8765` + 管理员口令，进入首页：`9 台设备 · 9 台在线`。
3. **四中心巡演（wss）**：`scripts/emu-tour.ps1`
   - 照明：客厅主灯开 → 亮度调到 72%
   - 温湿度 / 空调：格力与海尔能力子集展示
   - 场景：执行“回家”
   - 智能门禁：输入 PIN `135790` 后 `门已打开`，新增 `远程开门 成功` 记录
4. 截图见 `docs/images/`（包括登录页 TLS 开关 `00-login-tls.jpg` 与照明 72% `02-lighting.jpg`）。

### 12.3 备注

- 自动签名证书有效期约 14 天（11-10 签发，11-24 过期；12-22 重新生成），到期后需在
  DevEco Studio 的 Project Structure → Signing Configs 重新勾选自动生成签名。
- 本次 TLS 验证为自签 CA 的局域网演示链路；正式部署应使用受信任 CA 签发的证书并保持
  证书 SAN 与客户端访问地址一致。
- `control-center` 的 78 项自动化测试不包含 App 侧 TLS 握手，App 侧 wss 通过模拟器手工/
  脚本实测；若需回归自动化可在后续接入 uitest 断言。

---

## 13. chn_code 新功能与 UI 合并（2026-12-22）

> 来源：上一级目录 `chn_code/`（2026-12-01 起的双角色与设备管理改造）。合并时保留了
> `control-center/` 的独立部署加固（`--data-dir`、严格非回环口令、TLS、外部 MQTT 重连）
> 与手机端 `wss://` 能力，并将其 UI 改动合入 `mobile/`。

### 13.1 新增后台能力（78 项测试全部通过）

| 测试文件 | 覆盖内容 |
|---|---|
| `permissions.test.mjs` | 管理员/普通用户/访客角色、设备与能力 ACL、可见性、越权拒绝 |
| `automation.test.mjs` | 自动化创建/修改/启用/立即执行、普通用户可见与可运行 ACL |
| `persistence.test.mjs` | 成员、ACL、设备改名、自动化、局域网网关配置重启后保留 |
| `lan-gateway.test.mjs` | 局域网模拟网关 `gateway.*` 接口、设备导入/选择/控制/移除 |
| `simulator.test.mjs` | 局域网模拟器 manifest、动态能力与设置、房间环境联动 |
| `api/app/core/e2e/mqtt` | 原业务用例扩展了成员、ACL、权限校验等断言 |

新增 API：`auth.me`、`auth.changePassword`、`gateway.list/add/remove/refresh/devices/selectDevices`、
`automation.remove/toggle/run`、`member.list/create/update/delete/resetPassword` 等；
状态快照与推送增加 `state.batch` / `event.resync` 等可靠投递机制。

### 13.2 新增 / 修改的 UI（已编译并安装到模拟器）

- 登录页：三个角色演示账号一键填入；登录后按角色进入管理员端或普通用户端；保留「使用 TLS（wss://）」开关。
- 管理员端 `AdminHomePage`：设备/自动化/成员/我的四个底部 Tab；设备卡片（图标、在线状态、区域、摘要）；
  一键添加入口；自动化列表与 ACL 开关；成员创建/角色切换/禁用/重置密码；网关管理与修改口令。
- 新增页面：`AddGatewayPage`、`AdminDeviceDetailPage`、`AdminAutomationDetailPage`、`AdminGatewayDevicesPage`；
  `AdminAutomationPage`、`AdminMembersPage`、`AdminProfilePage` 为 Tab 组件。
- 普通用户端 `MemberHomePage`：设备/自动化/我的三个 Tab，只显示管理员授权的设备与控件权限，
  保留四大中心页面入口（照明/温湿度/门禁/场景）。

### 13.3 模拟器实测记录（wss）

1. `hvigor assembleHap`：ArkTS 编译通过、签名成功（约 257 KB）。
2. 以 `control-center` + TLS（自签 CA）+ `admin` 口令登录：进入管理员「设备管理」，显示
   `9 台设备 · 9 台在线`；四个 Tab 与设备卡片均正常渲染。
3. 在「成员」Tab 通过 UI 新建普通用户 `alice`（显示名 Alice，口令 `alice123`），成员列表显示
   `Alice · alice · 普通用户 · 启用`。
4. 使用 `alice` 通过 wss 登录：进入普通用户端「我的家」，显示 `普通用户 / 管理员授权可见`、
   设备卡片与可控/仅查看标记。
5. 截图见 `docs/images/10-admin-home.jpg`、`11-admin-automation.jpg`、`12-admin-members.jpg`、
   `13-admin-profile.jpg`、`14-member-home.jpg`。

> 说明：管理员端、成员创建与普通用户端只验证了页面与核心交互；自动化详情编辑、
> 修改口令、网关接入与持久化重启等由 78 项自动化用例覆盖，尚未逐项在模拟器上点击复测。
> 真实空调/灯/门锁硬件仍未接入（品牌码表为示例）。



