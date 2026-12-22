# 管理员 / 普通用户双角色改造设计

> 状态：设计基线 v0.1（2026-12-01）
> 范围：局域网优先；不做云端与互联网访问。

## 1. 目标

在现有 wtx `demo1` 的 Node 网关 + ArkTS 客户端基础上改造成两个角色：

- **管理员（admin）**：设备/网关接入与管理、设备动态设置、设备与能力对普通用户的可见性、自动化、成员管理。
- **普通用户（member）**：只查看管理员允许的设备与数据，只操作管理员开放的控制能力；复用当前 wtx 的大部分页面和交互。

管理员界面参考米家/HA：设备网格、设备详情、动态设置、自动化、成员。普通用户界面沿用当前 wtx 首页、照明、空调、门禁、场景页面。

## 2. 总体架构

```text
ArkTS App
  ├─ 普通用户页面（复用现有 pages/*）
  └─ 管理员页面（设备网格 / 自动化 / 成员 / 我的）
        │  WebSocket + 加密信封
        ▼
Node 中心网关（gateway/）
  ├─ Auth / Session / UserStore       账号、角色、成员
  ├─ AclStore                          设备/能力/自动化可见性
  ├─ Registry                          设备、能力、状态
  ├─ DeviceService / Driver SPI        接入、发现、控制
  ├─ AutomationEngine / SceneService   场景与自动化
  └─ ApiService                        角色过滤 + 管理 API
        │  南向适配器（可插拔）
        ├─ LanDriver  ── HTTP/SSE ──► 本机/局域网模拟器（含调试网页）
        └─ ProtocolDriver ── stdio NDJSON ─► Python protocol-host
              └─ 厂商协议库（greeclimate 等，不运行 HA Core）
```

**关键原则**

1. 管理员/普通用户的差异只在网关的权限过滤和少量 UI 入口，不在两套后端。
2. 设备的“信息、控制、设置”完全由设备声明的能力（capability）决定，App 不预设。
3. 管理员永远拥有全量权限；普通用户权限由 ACL 决定。
4. 设备接入与协议解析放在 Driver；权限与业务放在 Service/API。
5. 先跑通自建 LAN 模拟器，再实现协议库 Driver（Python protocol-host，不运行 HA Core）。

### 2.1 状态推送与设备选择

```text
设备 → 设备网关 → 中心网关 → WebSocket → App
```

- App 不直接连接设备；初始使用 `device.list` 快照，之后消费网关推送；
- 中心网关按网关记录中的 `selectedDeviceIds` 只接入选中的设备；
- 管理员在“我的 → 网关 → 设备选择”修改选择，未选设备从中心网关移除；
- 设备状态变化推送 `state.batch`，包含 `deviceId`、`revision`、`updatedAt`、`changes` 和当前 `state`；
- 开锁记录通过 `access.logged` 推送，App 不本地写权威记录；
- 每个客户端连接维护 `eventSeq/outbox`，App 累计 ACK；ACK 后删除重发窗口；
- 客户端发现序号缺口时请求 `event.resync`，网关补发角色过滤后的 `state.snapshot`；
- 登录成功后网关主动推送一次 `state.snapshot`；
- 设备超过 TTL 没有状态变化时，中心网关按设备做补偿读（`state_request` 语义），不做全量周期轮询；
- 设备选择持久化在网关状态文件，重启后恢复。

## 3. 数据模型

### 3.1 角色

```ts
type Role = 'admin' | 'member';
```

- 首个管理员在网关首次启动时创建。
- 管理员可以创建/删除成员、重置密码、授予/撤销 admin。
- 普通成员不可访问任何 `admin.*` 方法。

### 3.2 能力（Capability）

在现有 `CapabilityDescriptor` 上增加可选字段（只增不改）：

```ts
interface CapabilityDescriptor {
  kind: string;
  valueType: 'boolean' | 'number' | 'enum';
  label?: string;          // 设备上报的展示名
  unit?: string;
  min?: number;
  max?: number;
  step?: number;
  enumValues?: string[];
  readable: boolean;
  writable: boolean;
  role?: 'info' | 'control' | 'setting'; // 信息 / 控制 / 设置
  description?: string;
}
```

- `role=info`：只读信息（温度、湿度、电量、门磁状态、光照等）。
- `role=control`：普通控制（开关、亮度、目标温度、风速、开锁等）。
- `role=setting`：设备自身设置（上报间隔、灵敏度、上电行为、温度单位等），只在管理员设备详情“设置”中出现。
- 设备没有声明某项能力，App 就不显示对应 UI；设备声明了新的能力，App 动态渲染。

### 3.3 设备 / 网关

```ts
interface DeviceRecord {
  id: string;
  name: string;
  category: 'light' | 'ac' | 'sensor' | 'lock' | 'cover' | string;
  brand?: string;
  model?: string;
  areaId?: string;
  online: boolean;
  capabilities: CapabilityDescriptor[];
  source: {
    type: 'lan' | 'ha' | 'mqtt';
    gatewayId?: string;
    endpoint?: string;
    externalId?: string;
  };
}

interface GatewayRecord {
  id: string;
  name: string;
  type: 'lan' | 'ha';
  endpoint: string;
  online: boolean;
  deviceIds: string[];
}
```

### 3.4 ACL

```ts
interface DeviceAcl {
  deviceId: string;
  visibleToMembers: boolean;       // 普通用户是否看到设备
  memberControls: string[];        // 普通用户可写的能力 kind
  memberSettings: string[];        // 默认空；设置项一般只给管理员
}

interface AutomationAcl {
  automationId: string;
  visibleToMembers: boolean;
  runnableByMembers: boolean;
}
```

- 管理员：全部设备、全部能力、全部设置、全部自动化。
- 普通用户：
  - `device.list` 只返回 `visibleToMembers=true` 的设备；
  - 设备返回的 `capabilities` 保留信息项，控制项按 `memberControls` 标记 `allowed=false` 或直接过滤；
  - `control.set` / `access.open` 在服务端再次校验，不能只靠 UI 隐藏；
  - `automation.list` 只返回可见自动化；`run` 需 `runnableByMembers`。

### 3.5 成员

```ts
interface Member {
  id: string;
  name: string;
  role: Role;
  displayName?: string;
  enabled: boolean;
  createdAt: number;
}
```

口令只保存 scrypt 哈希与盐，不落明文。成员删除后其会话立即失效。

## 4. 设备接入

### 4.1 管理员添加网关

1. 管理员输入 IP:端口，或点击“扫描局域网”。
2. 网关请求 `GET http://<ip>:<port>/api/manifest`。
3. 返回 `kind=gateway` 时，列出该网关下所有子设备；管理员确认后一次性导入。
4. 网关为每个子设备建立 `source={type:'lan', gatewayId, endpoint, externalId}`。
5. 中心网关订阅该网关的 SSE 事件流，实时更新状态；控制通过 `POST /api/control`。

### 4.2 管理员直接添加设备

同一协议，`kind=device`，manifest 中只有一个设备；确认后只导入该设备。

### 4.3 删除

- 删除网关：注销其下所有子设备并断开事件流。
- 删除单个设备：只注销该设备，不影响网关。
- 删除前检查自动化引用；有引用时提示或级联删除（第一版提示）。

## 5. 模拟器协议（LAN）

独立 Node 进程 `simulator/server.mjs`，默认端口 `9100`：

```text
GET  /                         调试网页（实时状态卡片 + 控制按钮）
GET  /api/manifest             网关/设备清单 + 能力 + 设置定义
GET  /api/state                当前状态快照
POST /api/control              { deviceId, capability, value }
GET  /api/events               SSE 状态事件流
```

`manifest` 示例：

```json
{
  "protocolVersion": 1,
  "kind": "gateway",
  "id": "sim-gateway-1",
  "name": "模拟家庭网关",
  "devices": [
    {
      "id": "sim-light-1",
      "name": "客厅灯",
      "category": "light",
      "area": "客厅",
      "capabilities": [
        { "kind": "switch", "valueType": "boolean", "label": "开关", "readable": true, "writable": true, "role": "control" },
        { "kind": "brightness", "valueType": "number", "label": "亮度", "unit": "%", "min": 1, "max": 100, "step": 1, "readable": true, "writable": true, "role": "control" },
        { "kind": "power_on_state", "valueType": "enum", "label": "上电行为", "enumValues": ["on", "off", "last"], "readable": true, "writable": true, "role": "setting" }
      ]
    }
  ]
}
```

首批模拟设备：

| 设备 | 信息能力 | 控制能力 | 设置能力 |
| --- | --- | --- | --- |
| 智能灯 | 在线、当前亮度 | 开关、亮度、色温 | 上电行为、最低亮度 |
| 空调 | 当前室温、在线 | 开关、目标温度、模式、风速 | 温度单位、摆风 |
| 温湿度传感器 | 温度、湿度、电量 | 无 | 上报间隔 |
| 门禁 | 锁状态、门状态、电量 | 开锁（需确认） | 自动回锁时间 |

## 6. API 增量

### 认证 / 成员

```text
auth.login            -> { token, role, user }
auth.me               -> { user }
member.list           admin
member.create         admin
member.update         admin
member.delete         admin
member.resetPassword  admin
```

### 设备 / 网关

```text
device.list           member: 按 ACL 过滤；admin: 全量
device.get            member: 校验可见性
device.rename         admin
device.remove         admin
gateway.list          admin
gateway.add           admin (LAN 探测 + 导入)
gateway.remove        admin
gateway.refresh       admin
device.setVisibility  admin
device.setControls    admin
device.setSetting     admin
```

### 自动化 / 场景

```text
automation.list       member: 过滤；admin: 全量
automation.save       admin
automation.delete     admin
automation.toggle     admin
automation.acl.set    admin
automation.run        member: 需 runnableByMembers
scene.*               同理
```

### 控制

```text
control.set           校验设备可见 + 能力在 memberControls 中
access.open           校验设备可见 + lock 控制权 + confirm
```

## 7. 管理端 UI

新增页面：

- `AdminHomePage.ets`：底部 Tab：设备 / 自动化 / 成员 / 我的。
- `AdminDeviceGrid`：两列设备卡片，顶部“+”添加。
- `AddGatewayPage.ets`：扫描/输入 IP，展示 manifest，选择导入。
- `AdminDeviceDetail.ets`：
  - 名称、房间、品牌型号、在线状态；
  - 动态信息区：遍历 `role=info` 能力；
  - “设置”按钮：遍历 `role=setting` 能力，动态渲染开关/滑杆/枚举；
  - 权限区：设备对普通用户可见开关、每个 `role=control` 能力的可见/可控复选框；
  - 删除设备/网关。
- `AdminAutomationPage.ets`：列表、新建/删除、启用开关、普通用户可见/可运行。
- `AdminAutomationDetailPage.ets`：自动化详情页，可修改名称、触发方式、时间、动作、启用状态和 ACL。
- `AdminMembersPage.ets`：成员列表、创建（管理员/普通用户/访客）、重置密码、删除、角色切换。
- `AdminProfilePage.ets`：网关信息、协议接入列表、退出登录。

普通用户 Shell：

- `LoginPage` 根据 role 跳转：管理员进入 `AdminHomePage`，普通用户进入 `MemberHomePage`；
- `MemberHomePage.ets`：底部固定“设备 / 自动化 / 我的”三个 Tab；
  - 设备：复用 `LightingPage`、`ClimatePage`、`AccessPage`，只展示 ACL 可见设备；
  - 自动化：展示管理员开放的场景/自动化，显示“执行 / 已停用 / 权限不足”；
  - 我的：角色、权限说明、修改口令、退出登录；
- 所有页面根据网关返回的 `capabilities` / `allowed` 字段动态隐藏或禁用控制项；
- 权限不足统一返回 `权限不足：...`，成员端点击“权限不足”会提示具体原因。

## 8. 协议库 Driver 接入（替代旧 HA WebSocket 方案）

不运行 HA Core、不调用 HA API；中心网关通过 `DriverCatalog` + `ProtocolDriver` 接入厂商协议：

1. 管理员调用 `gateway.drivers` 获取可选接入方式与配置 schema；
2. `gateway.add({ type, config, name })` 由中心网关按需启动薄 Python `protocol-host`；
3. Python 适配器只调用独立协议库（如 `greeclimate`），返回规范设备/能力/状态；
4. 设备统一进入 Registry，继续复用 ACL、房间、自动化、推送与持久化；
5. 详见 `docs/10-ha-integration.md`。当前已实现 `lan`、`gree`、`mock` 三类驱动。

## 9. 实施阶段

1. **P1 基础**
   - 模拟器（4 设备 + 调试网页 + SSE）
   - LanDriver + 网关添加/删除/状态同步
   - ACL + 成员 + 角色过滤
   - Node 测试
2. **P2 管理端**
   - 设备网格、添加网关、详情、动态设置、可见性/控制权限
   - 成员页面
3. **P3 普通端**
   - 登录角色跳转
   - 现有页面按能力/权限过滤
4. **P4 自动化**
   - 管理端自动化 CRUD
   - 普通端可见/可运行
5. **P5 协议库 Driver**
   - DriverCatalog + ProtocolDriver + Python protocol-host
   - Gree（greeclimate）+ Mock 驱动 + 统一能力映射
6. **P6 构建**
   - `node scripts/test-all.mjs`
   - hvigor 构建 HAP，模拟器安装验证

## 10. 默认账号

```text
admin  / admin12345   (管理员)
member / member12345  (普通用户)
```
