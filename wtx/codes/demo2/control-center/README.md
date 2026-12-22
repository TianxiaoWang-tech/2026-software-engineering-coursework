# OpenHarmony 控制中心 Gateway

这个目录可以单独复制到网关主机运行。运行环境为 Node.js 20 或更高版本，无需安装 npm 依赖。网关在原有设备模型、MQTT 主题和 WebSocket v1 协议基础上，已包含管理员/普通用户/访客三种角色、成员管理、设备与自动化 ACL、局域网网关接入、动态能力与设置、网关侧持久化，以及管理员/普通用户两套移动端界面（见 `../mobile/`）。

## 主要功能

- **角色与权限**：`admin` / `member` / `guest`；管理员可创建成员、分配角色、禁用、重置密码；管理员可设置设备对普通用户的可见性与可控制能力（ACL）。
- **设备与网关管理**：`device.rename` / `device.remove`、`gateway.list` / `gateway.add` / `gateway.remove` / `gateway.refresh` / `gateway.devices` / `gateway.selectDevices`；可通过 `--lan http://host:port` 接入局域网模拟网关（`npm run sim:lan`）。
- **自动化**：`automation.list/save/remove/toggle/run`，支持每天定时/状态触发、动作列表与普通用户可见/可运行 ACL。
- **持久化**：成员、角色、ACL、设备改名、自动化、网关配置写入 `--data-dir`（默认 `.runtime`）下的 `gateway-state.json`；`--no-persist` 可关闭。
- **安全**：X25519 协商 + AES-256-GCM 信封 + 防重放；TLS（`wss://`）；密钥库保存在数据目录 `keys.json`。

## 同一局域网内演示

在网关主机进入本目录，设置至少 12 字符的管理员口令和密钥库口令，两者使用不同的值。可以在 Windows PowerShell 中启动：

```powershell
$env:GATEWAY_ADMIN_PASSWORD = '<管理员口令>'
$env:GATEWAY_KEYSTORE_PASSPHRASE = '<密钥库口令>'
node gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

Linux 上使用相同的参数：

```bash
export GATEWAY_ADMIN_PASSWORD='<管理员口令>'
export GATEWAY_KEYSTORE_PASSPHRASE='<密钥库口令>'
node gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

客户端用网关主机的实际 IP 连接，例如 `ws://192.168.1.50:8765`。若系统有入站防火墙，只需在可信局域网内放行配置的 TCP 端口。`--allow-insecure-lan` 适用于可信演示网络，WebSocket 本身在此模式下没有 TLS。默认模拟设备和场景由网关进程运行。

## TLS 部署

把证书和私钥放在网关主机上，沿用上述两个口令环境变量。证书的 SAN 需要包含客户端实际访问的主机名或 IP，客户端需要信任对应 CA。

```bash
node gateway/main.mjs --host 0.0.0.0 --port 8765 \
  --tls-cert /etc/control-center/server.pem \
  --tls-key /etc/control-center/server.key \
  --data-dir /var/lib/control-center
```

客户端使用 `wss://gateway.example.net:8765`。密钥库保存在数据目录的 `keys.json`。重启沿用相同的数据目录和口令，运行进程需要有该目录的写权限。设备列表、场景变更和审计日志仍由现有实现保存在内存中。

## 接入外部 MQTT

在启动命令后追加 `--mqtt --mqtt-host <Broker 地址> --broker-port 1883 --no-sim`。`--no-sim` 会关闭内置演示设备和场景。设备按 `home/discovery/<id>` 宣告，使用 `home/<id>/state`、`home/<id>/availability` 上报，并通过 `home/<id>/set` 和 `home/<id>/ack` 处理控制及回执。[设备与 API 契约](contracts/)

如果 Broker 要求用户名和口令，设置 `GATEWAY_MQTT_USERNAME`、`GATEWAY_MQTT_PASSWORD`。当前 MQTT 驱动用 TCP，适合可信设备网络。使用 `--broker --mqtt` 可启动仅监听 `127.0.0.1` 的内置演示 Broker。外部 Broker 在运行中断开时，MQTT 设备立即标离线，网关会重连并重新订阅。若首次启动时 Broker 不可达，入口报错退出。

## 从客户端主机验证

可用同一份目录里的 `scripts/check.mjs` 联调。设置 `GATEWAY_CLIENT_PASSWORD`，默认用户名是 `admin`，可通过 `GATEWAY_CLIENT_USER` 指定。第一条只登录和读取设备列表。第二条会控制网关内的模拟灯并核对最终上报状态。

```bash
node scripts/check.mjs wss://gateway.example.net:8765 --ca /path/to/ca.pem
node scripts/check.mjs ws://192.168.1.50:8765 --device sim-light-living --value true
```

`--ca` 只用于客户端系统尚未信任的 CA。使用 `http://<网关地址>:<端口>/healthz` 检查 WS 部署，使用 `https://` 检查 WSS 部署。网关就绪返回 `200`，MQTT 连接中断返回 `503`。

HSF SmartHome 在首页的「网关设置」可连接 `ws://` 或 `wss://`，可在同一入口切回本地模拟。非回环地址部署时，默认关闭远程解锁。要启用门禁解锁，另外设置 `GATEWAY_ACCESS_PIN` 为 4–8 位且与演示值不同的数字。[本仓库 App（mobile/）与控制中心联调步骤](../docs/控制中心联调与交付说明.md)

## 参数和测试

`node gateway/main.mjs --help` 列出命令行参数。常用参数也可以从环境变量传入，命令行优先。

| 参数 | 环境变量 | 默认值 |
| --- | --- | --- |
| `--host` | `GATEWAY_HOST` | `127.0.0.1` |
| `--port` | `GATEWAY_PORT` | `8765` |
| `--gateway-id` | `GATEWAY_ID` | `gateway-001` |
| `--data-dir` | `GATEWAY_DATA_DIR` | `.runtime`（相对于启动目录） |
| `--log` | `GATEWAY_LOG` | `info` |
| `--tls-cert` / `--tls-key` | `GATEWAY_TLS_CERT` / `GATEWAY_TLS_KEY` | 无 |
| `--mqtt-host` / `--broker-port` | `GATEWAY_MQTT_HOST` / `GATEWAY_MQTT_PORT` | `127.0.0.1` / `1883` |
| `--state` | 无 | `<data-dir>/gateway-state.json` |
| `--no-persist` | 无 | 关闭持久化 |
| `--lan` | 无 | 空（可重复，接入局域网模拟网关） |
| `--no-sim` | 无 | 关闭内置仿真设备与场景 |

只有回环监听且未设置管理员口令时，才启用参考实现原有的三组演示账号。部署账号默认名为 `admin`，可通过 `GATEWAY_ADMIN_NAME` 指定。

运行 `npm test` 可验证业务能力、角色与权限、局域网网关接入、持久化、模拟器、独立进程启动和外部 MQTT 重连（当前 **78 项全部通过**）。
