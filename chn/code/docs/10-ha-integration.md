# 协议库 Driver 接入设计（替代旧 HA WebSocket 方案）

> 更新：2026-12-22
>
> 结论：**不运行 Home Assistant Core、不调用 HA API、不 import `homeassistant.*`。**
>
> 中心网关自己实现设备/能力/状态统一抽象；厂商协议通过可插拔 Driver 接入，Driver 可以在一个很薄的 Python `protocol-host` 进程中直接复用 HA Integration 所依赖的第三方协议库（如 `greeclimate`、`midea-local`、`yeelight`、`python-miio`、`python-kasa`、`aioshelly` 等）。

## 1. 最终目标

```text
OpenHarmony App（管理员 / 普通用户 / 访客）
                │ 加密 WebSocket
                ▼
        Node.js 中心网关（唯一状态权威源）
  ├─ 账号、角色、成员、ACL
  ├─ Device / Capability / State 统一模型
  ├─ 自动化、场景、持久化
  ├─ 状态推送、ACK、resync、TTL 补偿读
  └─ DriverCatalog / Driver SPI
        ├─ 原生 Node Driver
        │    ├─ LanDriver（HTTP/SSE 网关/模拟器）
        │    ├─ MqttDriver
        │    └─ SimDriver
        └─ Python protocol-host（薄协议进程，不是 HA）
             ├─ GreeAdapter      → greeclimate
             ├─ MockAdapter      → 无外部依赖，演示/测试
             ├─ MideaAdapter     → midea-local（规划）
             ├─ YeelightAdapter  → yeelight（规划）
             ├─ MiioAdapter      → python-miio（规划）
             ├─ KasaAdapter      → python-kasa（规划）
             └─ ...
```

原则：

1. 设备统一抽象、权限、自动化、状态权威都在 Node 中心网关；
2. Python 进程只做“发现设备、读取状态、下发能力、映射为规范状态”；
3. 协议库可直接复用，但不把 HA 的 `HomeAssistant` / `ConfigEntry` / `Entity` / `Coordinator` 搬进来；
4. App 只按设备类别和统一能力渲染，不按品牌写页面；
5. 新增协议 = 增加驱动描述 + 薄协议适配器，不改 Registry / ACL / 自动化 / App。

## 2. 为什么不运行 HA Core

- HA Integration 不是独立 SDK，深度依赖 `HomeAssistant`、配置项、实体注册表、事件总线等运行时；
- 为了接几个设备启动完整 HA，等于给项目套壳，增加 Python/HASS 配置、升级、资源占用和状态双权威问题；
- 我们的中心网关需要是唯一状态权威源，权限和推送必须由自己控制；
- 复用独立协议库已经能覆盖大部分局域网厂商协议，且依赖边界清晰。

## 3. 进程边界与 RPC

```text
Node ProtocolDriver
  │ spawn: python -u gateway/drivers/python/host.py --driver gree
  │ stdin/stdout NDJSON（不开放额外端口）
  ▼
Python protocol-host
  └─ adapters/gree.py → import greeclimate
```

协议（每行一个 JSON）：

```json
{"id":1,"method":"initialize","params":{"driver":"gree","config":{"host":"192.168.1.20"}}}
{"id":2,"method":"discover","params":{}}
{"id":3,"method":"attach","params":{"deviceId":"gree:502cc6xxxxxx","vendorRef":{...}}}
{"id":4,"method":"refreshState","params":{"deviceId":"gree:502cc6xxxxxx"}}
{"id":5,"method":"set","params":{"deviceId":"gree:502cc6xxxxxx","capability":"target_temp","value":24}}
{"id":6,"method":"shutdown","params":{}}
```

返回值：

```json
{"type":"response","id":5,"ok":true,"result":{"ok":true,"state":{"target_temp":24}}}
{"type":"response","id":5,"ok":false,"error":{"message":"设备响应超时","reason":"timeout"}}
```

异步事件（协议库回调 / 轮询）：

```json
{"type":"event","event":"state","data":{"deviceId":"gree:...","state":{"switch":true}}}
{"type":"event","event":"availability","data":{"deviceId":"gree:...","online":true}}
```

Node 侧处理：

- `state` 只写入 Registry（经 `emitState`），并自动走 ACL 过滤、`state.batch` 推送、持久化；
- `availability` 只更新设备在线状态；
- 进程崩溃或超时：Node 将设备标离线并自动重启协议进程、重新 attach 已选设备；
- 请求超时默认 20 秒（`ProtocolDriver` 可配置），控制失败在 API 层返回 `OFFLINE` / `TIMEOUT` / `UNSUPPORTED`。

## 4. 统一模型映射

Python 适配器返回的 `DeviceDescriptor` 与 Node 内置设备完全一致：

```json
{
  "id": "gree:502cc6xxxxxx",
  "name": "客厅空调",
  "category": "ac",
  "brand": "gree",
  "model": "Gree Air Conditioner",
  "vendorRef": {"mac":"502cc6xxxxxx","ip":"192.168.1.20","port":7000,"protocolDriver":"gree"},
  "capabilities": [
    {"kind":"switch","label":"开关","valueType":"boolean","readable":true,"writable":true,"role":"control"},
    {"kind":"hvac_mode","label":"模式","valueType":"enum","enumValues":["cool","heat","dry","fan","auto"],"readable":true,"writable":true,"role":"control"},
    {"kind":"target_temp","label":"目标温度","valueType":"number","min":16,"max":30,"step":1,"unit":"℃","readable":true,"writable":true,"role":"control"},
    {"kind":"fan_speed","label":"风速","valueType":"enum","enumValues":["auto","low","medium_low","medium","medium_high","high"],"readable":true,"writable":true,"role":"control"},
    {"kind":"swing","label":"摆风","valueType":"boolean","readable":true,"writable":true,"role":"control"},
    {"kind":"temperature","label":"当前室温","valueType":"number","unit":"℃","readable":true,"writable":false,"role":"info"}
  ]
}
```

与 HA 概念的对应（只借鉴设计，不依赖代码）：

| HA 概念 | 我们的实现 |
|---|---|
| Integration | Driver（Catalog 中注册） |
| ConfigEntry | GatewayRecord 的 `type` + `config` |
| Device | `DeviceDescriptor` / Registry Device |
| Entity | `CapabilityDescriptor` / Registry Entity |
| State | `StateMap` |
| Service Call | `control.set(deviceId, capability, value)` |
| Coordinator 轮询 | Python host 按 `pollIntervalSec` 定向轮询 + Node TTL 补偿读 |
| Area | `areaId` |

上层控制统一经 `ControlService`：

```text
App control.set
  → ApiService 权限校验
  → ControlService 能力/范围/在线校验
  → ProtocolDriver.set
  → Python adapter → 协议库
  → state 回流 Registry → ACL 过滤推送 App
```

协议库设备通过 `vendorRef.protocolDriver` 标记，`ClimateService` 不会再用旧的示例红外码表适配器拦截，而是直接使用设备声明的统一能力。

## 5. 管理员与普通用户界面

### 管理员

`gateway.drivers` 返回可用接入方式（含配置 schema）：

```json
{
  "drivers": [
    {"id":"lan","label":"局域网网关 / 设备","source":"node","configSchema":[...]},
    {"id":"gree","label":"格力空调（greeclimate）","source":"python","library":"greeclimate==4.3.6","configSchema":[...]},
    {"id":"mock","label":"演示协议（无需硬件）","source":"python","configSchema":[...]}
  ]
}
```

`gateway.add` 支持旧参数与新参数：

```json
{"endpoint":"http://127.0.0.1:9100","name":"模拟网关"}
```

```json
{"type":"gree","name":"客厅空调","config":{"host":"192.168.1.20","pollIntervalSec":30}}
```

管理员 App 的“添加网关 / 协议设备”页按驱动清单动态渲染配置项；添加成功后可在“设备选择”中勾选要导入的设备，再配置房间、ACL、自动化。

### 普通用户 / 访客

- 普通用户仍通过现有设备页面查看/控制 ACL 允许的能力；
- 访客只读；
- 协议设备与模拟设备无差别：默认进入统一设备网格、空调页、自动化动作目标。

## 6. 已实现驱动与扩展方式

### 已实现

| 驱动 | 类型 | 说明 |
|---|---|---|
| `lan` | Node 原生 | HTTP manifest + SSE 局域网网关/模拟器 |
| `gree` | Python 协议库 | `greeclimate==4.3.6`：UDP 发现/绑定、加密、状态轮询、控制 |
| `mock` | Python 内置 | 虚拟空调，无外部依赖，用于演示和端到端测试 |

### 新增一个品牌 Driver

1. 在 `gateway/drivers/python/requirements.txt` 增加独立协议库依赖；
2. 新建 `gateway/drivers/python/adapters/<id>.py`，实现：
   - `start()`：懒加载协议库并给出明确缺失提示；
   - `discover()`：返回规范 `DeviceDescriptor` 列表；
   - `attach(device_id, vendorRef)` / `detach(device_id)`；
   - `get_state(device_id)`；
   - `set_capability(device_id, capability, value)`；
   - `stop()`；
3. 在 `gateway/drivers/catalog.mjs` 的 `PROTOCOL_DRIVER_MANIFESTS` 注册展示信息与 `configSchema`；
4. 增加协议层/模拟测试，不需要改 App 页面或 ACL 规则。

### 协议覆盖路线

- 第一批局域网空调：Gree（已实现）、Midea、Haier；
- 第二批灯与开关：Yeelight、Xiaomi Miio、TP-Link Kasa、Shelly；
- 第三批复杂/云协议：Tuya 等按需；
- Zigbee / Z-Wave / Matter / Thread / BLE 需要额外硬件或系统协议栈，后续作为独立 Transport Driver 评估，不与局域网协议库混在一起。

## 7. 部署与使用

Python protocol-host 只使用标准库即可运行；只有选择具体协议库驱动时才需要安装依赖：

```powershell
python -m pip install -r gateway/drivers/python/requirements.txt
```

- 默认自动探测可用的 Python：优先项目内 `.runtime/venv`，跳过 Windows Store 占位别名；
- 可用环境变量 `GATEWAY_PYTHON` 指定解释器；
- `start-all.ps1` 无需额外进程，`protocol-host` 由 Node 在管理员添加对应网关时按需启动；
- 未安装 `greeclimate` 时，添加格力驱动会返回明确错误提示；内置 `mock` 驱动不需要任何额外依赖，可直接验证完整链路。

### 格力真实协议模拟设备联调

`simulator/vendor-gree.mjs` 包装 `greeclimate` 自带的开源 `gree_emulator`，模拟真实格力空调的局域网报文体、发现/绑定/加密和控制流程：

```powershell
python -m venv .runtime\venv
.\.runtime\venv\Scripts\python.exe -m pip install -r gateway\drivers\python\requirements.txt
node simulator\vendor-gree.mjs        # 默认读取 simulator/vendor-gree.config.json，UDP 127.0.0.1:7000
```

配置中有两台模拟空调（客厅/主卧）。管理员添加 `gree` 驱动并填写 `host: 127.0.0.1`，中心网关通过 `ProtocolDriver → protocol-host → greeclimate` 完成：

```text
UDP 扫描发现 2 台设备 → 选择 1 台接入 → 开关/模式/23℃/高风/摆风控制
→ 状态回流 Registry → TTL 补偿读（等待 DATA 响应）→ 删除网关释放协议进程
```

注意：`greeclimate` 的 `update_state()` 只发送状态请求，状态由稍后到达的 `DATA` 回调更新；我们的 `adapters/gree.py` 已通过状态等待器等待响应后再映射状态，避免读到旧值。`gree_emulator` 的 V2 固件绑定需要先尝试 V1 再回退 V2，可通过 `bindTimeoutSec` 调整绑定超时。

## 8. 安全与限制

- 协议进程通过 stdio 通信，不监听网络端口；
- 协议进程不保存账号、ACL、自动化或持久化数据；
- App 永远不直接连接厂商设备或 Python 进程；
- `config` 中如出现密码/令牌，`toPublic` 会按 `secret` 字段脱敏；落盘加密可后续接入现有 `FileKeyStore`；
- 当前先做局域网协议；云协议需要外网账号/Token 刷新，需单独确认范围和凭据管理；
- 需逐个确认第三方协议库的许可证与在目标 Windows/Python 版本下的兼容性（例如 `greeclimate` 为 GPLv3，课程/分发前需确认合规）；
- 没有真实设备时只能验证协议层/模拟数据，真实红外/局域网设备需现场联调。
