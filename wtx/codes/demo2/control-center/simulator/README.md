# 局域网模拟器

用于在没有真实厂商设备的情况下，模拟一个局域网网关/设备，并给中心网关提供可发现的物模型、实时状态和控制接口。自带调试网页。

## 启动

```bash
# 网关模式：灯、空调、温湿度、门锁 4 台设备
node simulator/run.mjs

# 自定义端口
node simulator/run.mjs --port 9100

# 单设备模式（模拟直连设备）
node simulator/run.mjs --mode device --device ac --port 9101
```

启动后终端会打印本机局域网地址，例如：

```text
http://192.168.31.100:9100
```

浏览器打开该地址即可看到调试网页；中心网关的管理员“添加网关”填写同一地址即可。

## 接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/` | 调试网页（实时状态 + 控制/设置） |
| GET | `/api/manifest` | 网关/设备清单、能力、设置定义 |
| GET | `/api/state` | 当前状态快照 |
| GET | `/api/devices/:id` | 单个设备详情 |
| POST | `/api/control` | `{ deviceId, capability, value }` |
| POST | `/api/devices/:id/control` | 同上，设备 ID 在路径中 |
| POST | `/api/availability` | `{ deviceId, online }`，模拟掉线/上线 |
| GET | `/api/events` | SSE 状态事件流 |

## 设备与能力

设备定义在 `catalog.mjs`。每台设备的能力分为：

- `role=info`：只读信息，例如温度、湿度、电量、锁状态；
- `role=control`：普通控制，例如开关、亮度、目标温度；
- `role=setting`：设备自身设置，例如上报间隔、上电行为、温度单位。

中心网关和 App 不应预设设备类型；它们只按设备上报的能力渲染。

## 安全说明

模拟器只用于局域网演示，接口无鉴权。真实设备/网关接入应由中心网关负责认证与权限控制。
