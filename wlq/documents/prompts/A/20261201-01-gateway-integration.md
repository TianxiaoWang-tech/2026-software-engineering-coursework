---
id: A-20261201-01
owner: A
date: 2026-12-01
requirement: [FR-1.1, FR-1.3, FR-1.7, FR-1.8, FR-2.4, FR-3.5, FR-4.1, FR-7.3, FR-7.4, FR-8.1, FR-8.4, FR-8.6]
module: wlq/codes/control-center
model: Codex (GPT-6)
round: 2
status: adopted
---

## 意图

基于已有 Gateway 实现可在另一台主机运行的控制中心，并完善失败回执、设备联调和交付说明。

## 上下文

基线来自 Git 提交 `d80363f` 中的 `wtx/codes`。复用其中的设备模型、驱动 SPI、MQTT 设备主题和 WebSocket v1 信封协议。相关契约位于 `wlq/codes/control-center/contracts/`。

## 提示词原文

> 你现在要在代码基础上完善控制中心，就是能在另一个主机上跑的gateway，可以参照这个gateway里面的配置和参数来做，主代码有问题可以提出然后修改

> 执行，其它部分你也可以完成，但是要有说明文档

## 输出与人工修改

- **采纳**　独立启动、WSS、外部 MQTT 配置与重连、失败回执和门禁联调。
- **人工修改**　无人工修改记录。

## 证据

- 源码与测试位于 `wlq/codes/control-center/`，部署和联调见 `wlq/documents/控制中心联调与交付说明.md`。
- 网关 54 项测试通过。跨隔离网络使用外部 MQTT 模拟灯验证了开关和状态回传。真实设备结果待目标环境验收。
