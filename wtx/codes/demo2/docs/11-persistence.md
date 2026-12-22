# 持久化设计：状态在网关，客户端只用临时数据

## 1. 原则

- **网关是唯一业务持久化点**：成员、密码哈希、ACL、网关配置、自动化、设备别名等保存在网关本地。
- **客户端不落盘业务数据**：App 只在内存中保存当前会话、设备快照和页面状态；重启后重新登录、重新向网关请求。
- **客户端只保存一个连接偏好**：登录页的网关地址 `gatewayHost` 用 `PersistentStorage` 记住，方便下次登录；它不是业务数据，也不包含账号/设备/ACL。
- **普通用户/管理员都只是请求数据**：两类账号走同一套 WebSocket API，区别只在网关返回的视图和可执行操作。

## 2. 网关持久化

默认文件：

```text
<网关工作目录>/.runtime/gateway-state.json
```

内容：

```json
{
  "version": 1,
  "users": [],
  "acl": {},
  "gateways": [],
  "automations": [],
  "scenes": [],
  "deviceOverrides": [],
  "removedDevices": []
}
```

### 2.1 users

保存：

- id、name、displayName
- role（admin/member）
- enabled
- passwordHash、salt（scrypt 加盐哈希，绝不保存明文）
- createdAt、updatedAt

启动时如果存在 users，则不再创建默认账号；否则创建：

```text
admin  / admin12345
member / member12345
```

### 2.2 acl

保存：

- 每台设备是否对普通用户可见
- 普通用户可控制的 capability 列表
- 自动化的可见/可运行标记
- 场景的可见/可运行标记

### 2.3 gateways

保存网关的接入配置，不保存运行时驱动对象：

```json
[
  { "name": "客厅模拟网关", "endpoint": "http://192.168.1.100:9100", "type": "lan" }
]
```

网关重启后按 endpoint 重新连接；连接失败只记录日志，不影响其他设备。

### 2.4 automations / scenes

保存管理员创建的自动化与场景定义，包括触发条件、动作顺序、是否启用。

### 2.5 deviceOverrides

保存管理员改过的设备名称、区域：

```json
[{ "id": "sim-light-1", "name": "客厅主灯", "areaId": "living" }]
```

设备本身由驱动重新发现，启动后再套用这些覆盖值。

### 2.6 removedDevices

管理员删除设备后记录 tombstone，避免网关刷新时又自动加回来。  
删除整个网关时会清除该网关下设备的 tombstone，便于以后重新接入。

## 3. 写入策略

- 变更事件触发 `schedulePersist()`，默认 200ms 合并写入。
- 网关退出/`stop()` 前执行 `persistNow()`。
- 写入使用“临时文件 + rename”，避免写一半导致 JSON 损坏。
- 文件损坏时记录警告并回退到默认状态，不阻塞网关启动。

## 4. 客户端数据

App 只持久化一个连接偏好：

```text
gatewayHost = 上次登录成功的网关 IP
```

它通过 ArkUI `PersistentStorage` 保存，用于下次打开 App 时预填登录页。  
第一次安装/清除应用数据后：

- 登录页 IP 为空；
- 输入框显示灰色示例 `192.168.1.100`；
- 登录成功后写入 `gatewayHost`；
- 下次启动自动带回上次的 IP。

除此之外，客户端不写业务数据：

- 登录 token、role、用户名：内存
- 设备列表、状态：内存
- 当前选中的设备 ID：`AppStorage`（应用运行期内存）
- 页面滚动位置/表单：组件状态

因此：

- 杀掉 App 后需要重新登录；
- 换一台手机登录同一账号，会从网关重新拉取最新数据；
- 普通用户看不到的数据不会缓存在客户端；
- 修改密码/被删除/被降权后，网关吊销会话，客户端下一次请求会被拒绝。

## 5. 重置

开发时想恢复初始状态：

```powershell
.\start-all.ps1 -ResetState
```

或删除：

```text
.runtime/gateway-state.json
```

注意：`.runtime/keys.json` 是网关通信密钥库，和业务状态分开；重置业务状态不需要删除密钥库。
