# 开发总结 07：协议库 Driver 接入

> 日期：2026-12-22  
> 目标：中心网关自己实现统一抽象，通过薄 Python 协议进程复用 HA Integration 所依赖的独立协议库，不运行 HA Core、不调用 HA API。最终支持接入各类 HA 可接入的厂家协议，并统一映射到管理员/普通用户 App。

## 1. 本次落地内容

### 1.1 多驱动目录与网关管理

- 新增 `gateway/drivers/catalog.mjs`：
  - 注册 `lan`、`gree`、`mock` 驱动清单与配置 schema；
  - 管理员可通过 `gateway.drivers` 获取可选接入方式；
  - `gateway.add` 兼容旧 `{endpoint}`，新增 `{type, config, name}`。
- 重构 `gateway/services/gateways.mjs`：
  - 不再写死 `LanDriver`，按驱动目录创建 Node 原生或协议库驱动；
  - `GatewayRecord` 持久化 `type/config/selectedDeviceIds`，重启自动恢复所有类型网关；
  - 网关/设备重复、设备选择、删除生命周期保持原有行为。
- `gateway/services/api.mjs`：
  - 新增管理员方法 `gateway.drivers`；
  - `gateway.add` 透传 `type/config`。
- `gateway/domains/climate/climate.mjs`：
  - 协议库设备标记 `vendorRef.protocolDriver`，跳过旧的示例红外码表适配器，直接走统一能力控制。

### 1.2 Node 通用协议库 Driver

新增 `gateway/drivers/protocol/driver.mjs`：

- 按需 spawn Python `protocol-host`，通过 stdin/stdout NDJSON RPC 通信，不开放网络端口；
- 实现 Driver SPI：`start/stop/discover/refresh/attach/detach/refreshState/set`；
- 把设备描述符统一规范化为中心网关 `DeviceDescriptor`；
- 处理状态/在线事件、请求超时、进程崩溃离线、自动重启并重新 attach；
- 自动探测真实可用的 Python（跳过 Windows Store 占位别名），支持 `GATEWAY_PYTHON`。

### 1.3 Python 薄协议进程

新增 `gateway/drivers/python/`：

- `host.py`：NDJSON RPC 主循环、设备缓存、attach 集合、定时轮询、事件/日志输出；
- `adapters/base.py`：适配器基类与错误 reason 映射；
- `adapters/capabilities.py`：统一能力描述（空调、当前温度等）；
- `adapters/gree.py`：复用 `greeclimate==4.3.6`，实现格力空调发现/绑定/轮询/控制；
- `adapters/mock.py`：内置虚拟空调，无外部依赖，用于演示与端到端测试；
- `requirements.txt`：可选协议库依赖（当前为 `greeclimate==4.3.6`）。

### 1.4 App 管理员接入界面

- `AddGatewayPage.ets`：从 `gateway.drivers` 动态读取接入方式，按配置 schema 渲染字段；
- 支持局域网网关/设备、格力空调、演示协议，以及后续新增驱动；
- `GatewayClient.ets`：新增 `listGatewayDrivers()`，扩展 `addGateway` 支持 `type/config`；
- `Types.ets`：增加驱动清单/配置字段类型与协议设备字段；
- `AdminProfilePage.ets`：显示“网关 / 协议接入”列表；
- `ClimatePage.ets`：补齐 `medium_low/medium_high` 风速标签与按设备 profile 限制温度步进。

### 1.5 文档

- 重写 `chn/code/docs/10-ha-integration.md` 为协议库 Driver 方案；
- 更新 `chn/documents/HA-代码复用与独立接入分析.md` 结论；
- 本文档。

## 2. 测试

新增 `tests/protocol-driver.test.mjs`：

1. 管理员读取驱动目录、普通用户越权被拒；
2. 通过 `type: 'mock'` 添加协议网关，验证设备进入 Registry、能力/状态/品牌字段正确；
3. 控制温度/模式/风速/摆风/节能，状态回流 Registry；
4. ACL 仅开放 `switch` 后，普通用户控制其他能力被拒绝、开关可控制；
5. TTL 补偿读经过同一协议驱动；
6. 删除网关后设备移除、Python 进程退出；
7. 协议网关配置持久化并在重启后自动恢复。

原有 78 项测试全部保持通过。

## 3. 使用方式

```powershell
# 推荐：项目本地 venv 安装可选协议库（演示 mock 驱动不需要）
python -m venv .runtime\venv
.\.runtime\venv\Scripts\python.exe -m pip install -r gateway\drivers\python\requirements.txt

# 启动全部设备网关与中心网关：
# 局域网模拟网关(9100) + 独立书房灯(9101) + 格力协议模拟网关(UDP 7000) + 中心网关(8765)
.\start-all.ps1
```

`start-all.ps1` 会自动完成 7 台设备的接入（LAN 4 + 独立灯 1 + 格力模拟 2），停止时由 `stop-all.ps1` 一并清理格力模拟网关及协议子进程。安装 `greeclimate` 后中心网关通过 `--gree 127.0.0.1` 自动添加协议网关；未安装时只跳过格力模拟网关并提示安装命令。

管理员 App：`+ 添加` → 选择“演示协议（无需硬件）”或“格力空调（greeclimate）” → 接入 → 配置设备选择/ACL/自动化。

## 4. 真实开源协议模拟设备联调

新增 `simulator/vendor-gree.mjs` 与 `simulator/vendor-gree.config.json`：

- 基于开源 `greeclimate==4.3.6` 自带的 `gree_emulator`；
- 监听 `127.0.0.1:7000`（格力局域网协议 UDP），模拟“客厅格力空调”“主卧格力空调”两台设备；
- 通过真实协议帧完成扫描发现、绑定、AES-GCM/ECB 加解密、状态查询与控制。

联调结果（`tests/gree-emulator.test.mjs`）：

```text
启动模拟网关（gree_emulator）
→ 中心网关 gateway.add(type=gree, config.host=127.0.0.1)
→ greeclimate 发现 2 台设备
→ 管理员只选择客厅空调接入
→ 控制 switch=true / hvac_mode=cool / target_temp=23 / fan_speed=high / swing=true
→ Registry 状态更新为 23℃ 等目标值
→ TTL 补偿读通过真实 update_state 往返后仍为 23℃
→ 删除网关后 Python 协议进程退出
```

联调过程中发现并修复了一个真实库使用问题：`greeclimate` 的 `update_state()` 只负责发送状态请求，状态要等稍后到达的 `DATA` 回调；适配器现在为每次状态请求注册等待器，等待回调后再映射状态，避免读到旧值。另为 V2 固件绑定增加 `bindTimeoutSec` 配置。

## 5. 后续扩展

- 按同样方式新增 `midea`、`yeelight`、`miio`、`kasa`、`shelly` 等独立协议库适配器；
- 添加新设备类别（开关/插座/窗帘/传感器）时只补能力模板和对应页面；
- 云协议/需要账号 Token 的驱动需补充凭据加密存储与刷新流程；
- Zigbee / Z-Wave / Matter / BLE 需要额外硬件/协议栈，后续作为独立 Transport Driver 评估。
