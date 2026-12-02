# MQTT 设备侧加密联调

2026-12-02 · `chn/code` · [FR-7.3](../../chn/code/02-需求规格说明书.md)

## 部署

网关与设备模拟器分别通过 MQTT 3.1.1 over TLS 连接外部 Broker。两端使用 TLS 1.2 或更新版本，校验服务端证书和主机名。未配置私有 CA 时使用 Node.js 默认信任库。现有 App 至网关的 WSS 配置见[主线联调说明](主线网关跨主机加密联调.md)。

在 Broker 主机上准备与实际连接地址匹配的证书。证书 SAN 需包含下方命令使用的 DNS 名或 IP。以 Mosquitto 2.0 为例，在配置中启用 TLS 监听，并使用 `mosquitto_passwd` 分别创建网关、模拟器账号。证书链中服务端证书在前，私钥与密码文件留在 Broker 主机。用 `mosquitto -c <配置路径> -v` 启动服务。[Mosquitto 配置手册](https://mosquitto.org/man/mosquitto-conf-5.html)

```conf
listener 8883
certfile /etc/mosquitto/certs/broker-chain.pem
keyfile /etc/mosquitto/certs/broker-key.pem
tls_version tlsv1.2
allow_anonymous false
password_file /etc/mosquitto/passwd
```

网关账号需订阅 `home/discovery/+`、`home/+/state`、`home/+/availability`、`home/+/ack`，可向 `home/<设备ID>/set` 和自身的 `gateway/<客户端ID>/availability` 发布。模拟器账号仅需访问它模拟的设备主题，读取 `set`，发布 discovery、state、availability、ack。可据此设置 Broker 的主题 ACL。

网关和模拟器各自在终端设置对应账号的 `MQTT_USERNAME` 和 `MQTT_PASSWORD`。从各自的 `chn/code` 目录运行以下命令，将地址和路径替换为实际值。网关同时启用 App WSS 时，追加上一份联调说明中的监听、证书和数据目录参数。

```powershell
# 网关主机
node gateway/main.mjs --mqtt-tls --mqtt-host broker.example --mqtt-port 8883 --mqtt-ca ./broker-ca.pem --no-sim

# 模拟器主机
node simulators/run.mjs --host broker.example --port 8883 --tls --ca ./broker-ca.pem
```

TLS 模式的默认端口为 8883。网关初次遇到连接拒绝或超时时会继续提供本地服务并尝试重连，证书和账号校验失败会返回错误。模拟器首次连接失败时返回错误。连接成功后再断开，两端自动重连。网关恢复订阅，模拟器重新宣告设备、上报当前状态，并忽略 Broker 重发的保留控制报文。本机演示可用 `node gateway/main.mjs --broker` 和 `node simulators/run.mjs`，默认使用本机 1883。[定时灯光断网恢复](定时灯光断网恢复与验收.md)

## 验收

| 操作 | 预期 |
| --- | --- |
| 使用受信任 CA 和正确账号连接 Broker | 网关和模拟器均显示 `mqtts://`，网关发现 `mqtt-light-1` |
| 使用错误 CA、与 SAN 不匹配的地址或错误口令 | 拒绝连接，启动命令返回失败 |
| 开灯并查询实际灯态 | 收到开灯回执和状态上报 |
| 仅停止 Broker，尝试关灯，再启动 Broker | 灯具暂时离线，关灯请求失败。恢复后同一设备仍为开启状态 |
| 恢复后再次下发关灯命令 | 收到关灯回执并读回关闭状态 |

Windows 下 `node scripts/test-all.mjs` 共 74 项通过。另在 WSL 的三个隔离网络环境中运行实际 Mosquitto 2.0.18、网关和模拟器，通过网关的 WSS 参考客户端完成上述验收。其中 Broker 关闭了会话持久化，重启后的灯态来自仍在运行的模拟器重新上报。鸿蒙 HAP 与物理设备尚待目标环境验收。
