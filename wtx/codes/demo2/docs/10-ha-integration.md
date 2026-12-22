# HA 接入详解：我们说的“复用 Home Assistant”到底是什么

> 结论：不是把 Home Assistant（HA）搬进鸿蒙 App，也不是让 App 直接连 HA。  
> 而是把 HA 放在局域网服务器上，作为**厂商设备接入层**；我们的 Node 中心网关通过 HA 的 WebSocket API 读取设备/实体、订阅状态、下发控制，并在自己的网关里完成账号、角色、设备可见性和控制权限。

## 1. 为什么需要 HA

智能家居最难的不是页面，而是设备接入：

- 小米/米家、格力、美的、海尔等厂商的网关和云协议各不相同；
- 同一类设备（灯、空调、门锁）在不同品牌下的能力、状态字段、控制命令不同；
- 还要处理配网、登录、令牌刷新、局域网/云端切换、离线、设备发现。

HA 已经把这些工作做完了：它有 1500+ 个集成（integration），其中大量是厂商网关/云设备。  
我们如果从零适配每个品牌，工作量会远大于课程项目本身。因此：

```text
厂商设备/网关
      │ 厂商协议
      ▼
Home Assistant（已有集成）
      │ WebSocket API
      ▼
我们的 Node 中心网关（账号、角色、ACL、设备模型、自动化）
      │ 加密 WebSocket
      ▼
OpenHarmony App（管理员 / 普通用户）
```

## 2. 不采用的做法

以下做法都不属于我们的“HA 接入”：

1. **把 HA 的 Python 源码移植到 OpenHarmony**  
   HA 依赖 Python 3.14、大量 C/Rust 扩展、Linux 服务、Docker、D-Bus、mDNS 等，移植成本极高，不适合课程项目。

2. **App 直接连 HA**  
   App 里保存 HA 长期令牌，普通用户就能绕过我们的权限，直接调用 HA 控制任意实体；HA 普通用户默认权限很大，无法满足“管理员可管理设备对谁可见、哪些控制端口开放”。

3. **复制 HA 的 UI**  
   我们只借鉴 HA 的设备/实体/区域模型和交互思路，手机端仍按米家式设备网格设计。

4. **把 HA 当作唯一数据源**  
   我们的网关仍然是业务真相源：账号、成员、ACL、自动化、设备别名、房间、可见性都在我们自己这里；HA 只是南向设备适配器。

## 3. HA 的数据模型

HA 的核心层次：

```text
ConfigEntry（一个集成/网关配置）
  └─ Device（网关本身、子设备）
       └─ Entity（light.kitchen、sensor.temperature ...）
            └─ State（on/off、brightness、temperature ...）
Area（房间）可以关联 Device/Entity
```

几个关键字段：

- `ConfigEntry`：一次集成配置，例如“米家账号”“MQTT Broker”“某品牌网关”。
- `Device`：物理/逻辑设备；子设备通过 `via_device_id` 指向网关设备。
- `Entity`：设备的一个能力，例如 `light.living_room`、`climate.bedroom_ac`、`lock.front_door`。
- `Area`：房间/区域。
- `State`：实体的当前状态和属性，例如 `state=on`、`brightness=180`。

这个模型和我们的 `Gateway → Device → Capability/Entity → State` 很接近，所以适合做映射。

## 4. 接入路线 A：HA WebSocket API（推荐）

### 4.1 管理员配置

管理员在 App 的“我的 → 添加 HA 网关”里填写：

```text
HA 地址：http://192.168.31.90:8124
长期令牌：<HA Long-Lived Access Token>
```

令牌只保存在 **Node 网关**，不会下发给 App，也不会出现在普通用户请求里。

### 4.2 建立连接

Node 网关连接：

```text
ws://<HA_HOST>:8124/api/websocket
```

握手：

```json
{"type":"auth_required","ha_version":"2026.11.0.dev0"}
{"type":"auth","access_token":"<token>"}
{"type":"auth_ok","ha_version":"2026.11.0.dev0"}
```

### 4.3 拉取设备与实体

管理员触发“发现设备”时，网关调用：

```json
{"id":1,"type":"config/device_registry/list"}
{"id":2,"type":"config/entity_registry/list"}
{"id":3,"type":"config/area_registry/list"}
{"id":4,"type":"get_states"}
```

把 HA 的 `device_id`、`entity_id`、`area_id`、`name`、`manufacturer`、`model`、`state`、`attributes` 拉回来。

### 4.4 映射成我们的设备/能力

| HA domain | 我们的 category | 能力映射 |
| --- | --- | --- |
| `light` | `light` | `switch`、`brightness`（0–255 → 0–100）、`color_temp` |
| `climate` | `ac` | `switch`、`target_temp`、`hvac_mode`、`fan_speed`、`current_temp` |
| `lock` | `lock` | `lock`、`lock_state`、`battery`（如果有） |
| `sensor` | `sensor` | `temperature`、`humidity`、`battery`、`illuminance` |
| `binary_sensor` | `sensor` | `motion`、`smoke`、`door_state` |
| `cover` | `cover`（后续） | `position`、`open/close` |

一个 HA 设备可能对应多个实体；第一版可以按“一个 HA 设备 → 我们的一个设备，多个实体 → 多个能力”聚合，无法聚合的实体单独成设备。

### 4.5 状态订阅

连接成功后：

```json
{"id":10,"type":"subscribe_events","event_type":"state_changed"}
```

HA 会持续推送：

```json
{
  "type": "event",
  "event": {
    "event_type": "state_changed",
    "data": {
      "entity_id": "light.living_room",
      "new_state": {"state":"on","attributes":{"brightness":180}},
      "old_state": {"state":"off"}
    }
  }
}
```

Node 网关把 `new_state` 转成我们的 `registry.setState(deviceId, { capability: value })`，再通过我们的 WebSocket 推给 App。  
普通用户只会收到 ACL 允许的设备/能力事件。

### 4.6 控制

App 控制时只调用我们的 `control.set`。Node 网关校验 ACL 后，翻译成 HA 服务调用：

```json
{
  "id": 20,
  "type": "call_service",
  "domain": "light",
  "service": "turn_on",
  "target": {"entity_id": "light.living_room"},
  "service_data": {"brightness": 204}
}
```

HA 执行后，通过 `state_changed` 回报；我们的网关再更新本地状态。  
这样 App 不需要知道 HA 的服务名、字段名，也不需要持有 HA 令牌。

## 5. 接入路线 B：MQTT Discovery（可选）

如果希望“设备直接进 HA”，也可以让设备/模拟器发布 MQTT discovery：

```text
homeassistant/device/<gateway-id>/config
```

payload 示例：

```json
{
  "dev": {
    "ids": ["acme:gw1:light3"],
    "name": "Kitchen Light",
    "mf": "Acme",
    "mdl": "L1",
    "via_device": "acme:gw1"
  },
  "o": {"name": "acme-gateway"},
  "cmps": {
    "light": {
      "p": "light",
      "uniq_id": "acme-gw1-light3",
      "cmd_t": "acme/gw1/light3/set",
      "stat_t": "acme/gw1/light3/state"
    }
  }
}
```

HA 会自动创建设备和实体，Node 网关再通过路线 A 读取。  
这条路适合真实厂商网关/自建设备，不太适合当前纯软件模拟的第一版。

## 6. 我们的实现边界

### Node 网关负责

- 用户/成员/角色
- 设备对普通用户是否可见
- 每个设备的哪些控制能力对普通用户开放
- 设备别名、房间、自动化、场景
- HA 令牌管理
- 把 HA 设备映射成统一能力模型
- 在服务端强制执行 ACL

### HA 负责

- 厂商设备接入
- 厂商协议、登录、令牌刷新
- 设备/实体发现
- 设备状态上报
- 执行底层控制命令

### App 负责

- 登录、角色路由
- 管理员设备管理界面
- 普通用户设备查看/控制界面
- 不保存业务数据，不直连 HA

## 7. 代码落点（下一阶段）

新增：

```text
gateway/drivers/ha/driver.mjs     HA WebSocket 客户端 + 映射
gateway/services/gateways.mjs     gateway.add({ type: 'ha', endpoint, token })
gateway/services/persistence.mjs  保存 HA 地址/令牌/实体筛选
```

管理员 App 新增：

```text
我的 → 添加 HA 网关 → 输入地址/令牌 → 选择要导入的设备
```

导入后，HA 设备会出现在管理员设备网格；管理员再配置普通用户可见性和控制能力。

## 8. 安全与限制

- HA 令牌只保存在 Node 网关，不进入 App。
- 普通用户永远不直接调用 HA API。
- 第一版只支持局域网 HA，不做云端/互联网访问。
- HA 的 registry 列表接口对普通用户并不过滤，所以绝不能让 App 直连 HA。
- HA 的普通用户默认可以控制所有实体，因此必须由我们的 ACL 兜底。
- 第一版 HA 适配器只做常用 domain（light/climate/lock/sensor/binary_sensor）；未支持的实体不导入。
