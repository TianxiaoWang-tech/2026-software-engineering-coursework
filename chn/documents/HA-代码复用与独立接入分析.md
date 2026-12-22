# HA 代码复用与独立接入分析

> 日期：2026-12-02（2026-12-22 更新最终方案）
>
> 目标：评估能否直接复用 Home Assistant 源码连接厂商设备，而不是启动 HA 并调用它的 API
>
> 最终结论：**不运行 HA Core、不调用 HA API、不 import HA Integration 框架；通过薄 Python protocol-host 直接复用 HA Integration 所依赖的独立协议库（如 greeclimate），由 Node 中心网关实现统一设备抽象、状态权威、ACL、自动化与 App 映射。**
>
> 早期“只提取协议逻辑再重写为 Node Driver”的结论修正为：“优先复用独立协议库；没有独立库的协议再从 HA 集成源码参考重写”。

## 1. 分析对象

本次分析以远程服务器上的 HA 源码和构建为准：

```text
服务器：chaos@10.124.39.205
源码：  /home/chaos/core
虚拟环境：/home/chaos/core/venv
配置：  /home/chaos/.homeassistant

版本：Home Assistant 2026.11.0.dev0
Python：3.14.2
commit：970de640419
```

当前 HA 没有运行，8123/8124 没有监听。历史启动方式：

```bash
cd /home/chaos/core
source venv/bin/activate
hass -c ~/.homeassistant
```

仓库内 `wtx/codes/demo1/core` 是另一个 HA 浅克隆（2026.12.0.dev0），仅作参考，不作为本次分析对象。

## 2. HA 为什么能接这么多厂商

HA 不是给所有厂商打补丁，而是用统一的 Integration 框架接入。

一个集成通常包含：

```text
manifest.json     声明依赖、IoT 类型、发现方式
config_flow.py    配置向导：IP、Token、OAuth
coordinator.py    轮询/推送、重连、状态更新
light.py          灯实体
climate.py        空调实体
sensor.py         传感器实体
switch.py         开关实体
第三方 Python 库   真正和设备/云通信
```

HA 负责：

- 设备发现；
- 配置与登录；
- 状态映射；
- 服务调用；
- 实体注册；
- 重连、轮询、推送；
- UI 和自动化。

厂商协议本身通常由第三方 Python 库实现，例如：

| 集成 | 主要依赖 |
|---|---|
| Gree | `greeclimate` |
| Midea | `midea-local` |
| Xiaomi Miio | `python-miio` / `micloud` |
| Yeelight | `yeelight` / `async-upnp-client` |
| TP-Link | `python-kasa` |
| Shelly | `aioshelly` |
| Tuya | Tuya device sharing SDK |

## 3. 为什么不能直接移植

HA Core 当前有约 1527 个组件，但集成代码不是独立 SDK，而是深度依赖 HA 运行时。

典型依赖：

- `HomeAssistant` / `hass`
- `ConfigEntry`
- `DataUpdateCoordinator`
- `Entity` / `EntityPlatform`
- `device_registry` / `entity_registry` / `area_registry`
- `EventBus`
- `ServiceRegistry`
- `asyncio` 事件循环

抽查结果：

| 集成 | Python 文件数 | HA import 数 | 主要外部依赖 |
|---|---:|---:|---|
| xiaomi_miio | 24 | 111 | python-miio / micloud / construct |
| midea | 18 | 66 | midea-local |
| gree | 7 | 24 | greeclimate |
| yeelight | 10 | 53 | yeelight / async-upnp-client |
| tuya | 26 | 111 | Tuya sharing SDK |
| shelly | 28 | 153 | aioshelly |
| tplink | 20 | 91 | python-kasa |

因此：

- 不能把 Python 集成直接 import 到 Node；
- 不能直接编译到 ArkTS；
- 不能只复制几个文件就脱离 HA 运行；
- 即使做 Python sidecar，也要带 Python 3.14、asyncio、C 扩展和 HA 核心抽象，仍然不符合“独立软件”。

## 4. 可移植性分级

| 类型 | 代表 | 独立重写难度 | 说明 |
|---|---|---:|---|
| 局域网 HTTP/JSON | Shelly、TP-Link Kasa | 低-中 | 协议清晰，Node 可直接实现 |
| 局域网 UDP/加密 | Gree、Xiaomi Miio | 中 | 需要处理发现、Token、加密 |
| 局域网 TCP/JSON | Yeelight | 低-中 | SSDP + TCP JSON，较适合先做 |
| 局域网/云混合 | Midea | 中 | 型号差异大，需要协议分支 |
| 云 OAuth/MQTT | Tuya | 高 | 云鉴权、Token 刷新、MQTT |
| Zigbee | ZHA | 很高 | 需要串口协调器和 zigpy |
| Z-Wave | Z-Wave JS | 很高 | 依赖外部驱动和串口 |
| Matter/Thread | Matter | 很高 | 需要 Matter SDK、Thread/BLE 栈 |
| HomeKit | HAP | 高 | 需要 HAP 协议栈 |
| 蓝牙 | BLE 设备 | 高 | 依赖系统蓝牙和原生权限 |

结论：

- “所有厂商都直接移植”不现实；
- 但可以按目标设备选择 2～3 个协议先做；
- 标准协议可以借助对应生态，不必复刻 HA。

## 5. HA 代码能复用什么

适合复用：

- 协议字段和命令含义；
- 设备发现方式；
- 配网/登录流程；
- 状态字段映射；
- 错误码和重连策略；
- 测试用例和真实报文样本。

不适合复用：

- HA 运行时；
- Python 集成目录；
- `ConfigEntry` / `Entity` / `Coordinator` 等抽象；
- 依赖 HA 事件循环的代码。

推荐做法：

```text
阅读 HA 集成源码
  → 提取协议
  → 用 Node 实现独立 Driver
  → 接入现有 Registry / ACL / 自动化 / App
```

## 6. 推荐架构（2026-12-22 定稿）

保持现有 Driver SPI，不启动 HA Core；通过薄 Python `protocol-host` 复用独立协议库：

```text
Node 中心网关（统一抽象 + 状态权威 + ACL + 持久化 + 推送）
  ├─ LanDriver        已有（Node）
  ├─ MqttDriver       已有（Node）
  ├─ SimDriver        已有（Node）
  └─ DriverCatalog / ProtocolDriver
        └─ Python protocol-host（stdio NDJSON RPC，不是 HA）
              ├─ GreeAdapter      → greeclimate
              ├─ MockAdapter      → 内置演示/测试
              ├─ MideaAdapter     → midea-local（规划）
              ├─ YeelightAdapter  → yeelight（规划）
              ├─ MiioAdapter      → python-miio（规划）
              └─ KasaAdapter      → python-kasa（规划）
```

Python 进程只承担 `discover / attach / get_state / set_capability / detach / stop`，不持有用户、权限、自动化、持久化或状态权威。Node 的 `ProtocolDriver` 将协议库返回的设备映射成规范 `DeviceDescriptor` / capability / state，后续统一进入 Registry，继续复用：

- ACL；
- 自动化；
- 场景；
- 状态推送与 ACK/resync；
- 持久化；
- 管理员/普通用户/访客 App 页面。

管理员通过 `gateway.drivers` 获取驱动清单和配置 schema，再通过 `gateway.add({type, config, name})` 接入。已落地 `gree`（`greeclimate==4.3.6`）与内置 `mock` 驱动。

## 7. 实施建议

### 第一批：局域网空调

- Gree：UDP 发现 + 加密；
- Midea：局域网协议；
- 目标：接入现有空调模型和温度联动。

### 第二批：灯类

- Yeelight：SSDP + TCP JSON；
- Xiaomi Miio：UDP + Token；
- 目标：开关、亮度、色温、模式。

### 第三批：云/复杂协议

- Tuya：OAuth + 云 MQTT；
- 仅在确有设备时做。

### 不建议当前做

- ZHA / Zigbee；
- Z-Wave；
- Matter / Thread；
- HomeKit；
- BLE。

这些需要硬件和原生协议栈，不适合作为课程项目的第一批 Driver。

## 8. 风险

- 厂商协议会变，维护成本高；
- 云 API 可能封禁第三方客户端；
- 部分协议需要真实设备才能验证；
- 第三方 Python 库许可证需要逐个确认；
- HA 代码是 Apache 2.0，但依赖库不一定；
- 不能把 HA 源码直接复制进交付物而不做许可证审查。

## 9. 当前结论

```text
不启动 HA Core、不调用 HA API：已确定
通过 Python protocol-host 复用独立协议库：已落地（Gree + Mock）
直接复制 HA Integration 框架代码到 Node/ArkTS：仍然不可行
由 Node 中心网关实现统一抽象/ACL/状态权威/App 映射：已落地
一次性支持所有厂商协议：不现实，按独立协议库逐个扩展
Zigbee / Z-Wave / Matter / BLE：需要硬件或系统栈，后续单独评估
```

下一步按同一 Driver SPI 扩展 Midea、Yeelight、Miio、Kasa、Shelly 等协议库适配器；每次新增只需协议适配器 + Catalog 描述，不改上层 ACL、自动化与 App 协议。
