"""Gree air-conditioner adapter backed by the independent ``greeclimate`` library.

The library is the same protocol dependency used by Home Assistant's Gree
integration, but this file imports only ``greeclimate`` — never
``homeassistant``.  Discovery, binding, polling, encryption and command
encoding stay inside the library; this adapter only maps its device model to
the central gateway's canonical capabilities.
"""

from __future__ import annotations

import asyncio
from ipaddress import IPv4Address
from typing import Any

from .base import ProtocolAdapter, ProtocolError
from .capabilities import AC_FAN_SPEEDS, AC_MODES, ac_capabilities

MODE_TO_CANON = {
    0: "auto",  # Mode.Auto
    1: "cool",
    2: "dry",
    3: "fan",
    4: "heat",
}
CANON_TO_MODE = {value: key for key, value in MODE_TO_CANON.items()}

FAN_TO_CANON = {
    0: "auto",  # FanSpeed.Auto
    1: "low",
    2: "medium_low",
    3: "medium",
    4: "medium_high",
    5: "high",
}
CANON_TO_FAN = {value: key for key, value in FAN_TO_CANON.items()}

MIN_TEMP = 16
MAX_TEMP = 30


class GreeAdapter(ProtocolAdapter):
    driver_id = "gree"
    protocol = "lan"

    def __init__(self, config: dict[str, Any], log) -> None:
        super().__init__(config, log)
        poll = float(self.config.get("pollIntervalSec", 30) or 0)
        self.poll_interval = poll if poll > 0 else 30.0
        self._scan_timeout = max(0.5, float(self.config.get("discoveryTimeoutSec", 2) or 2))
        self._state_timeout = max(0.5, float(self.config.get("stateTimeoutSec", 3) or 3))
        self._bind_timeout = max(0.5, float(self.config.get("bindTimeoutSec", 10) or 10))
        self._host = str(self.config.get("host") or "").strip()
        self._infos: dict[str, Any] = {}
        self._devices: dict[str, Any] = {}
        self._locks: dict[str, asyncio.Lock] = {}
        # greeclimate's update_state() only sends the status request; the DATA reply
        # arrives later through registered handlers. Wait for that reply before mapping.
        self._state_waiters: dict[str, set[asyncio.Event]] = {}
        self._lib: dict[str, Any] | None = None

    # ------------------------------------------------------------------ lib
    def _load_lib(self) -> dict[str, Any]:
        if self._lib is not None:
            return self._lib
        try:
            from greeclimate.air_conditioner import AirConditionerDevice
            from greeclimate.device import FanSpeed, Mode, VerticalSwing
            from greeclimate.discovery import Discovery
            from greeclimate.exceptions import DeviceNotBoundError, DeviceTimeoutError
            from greeclimate.deviceinfo import DeviceInfo
            from greeclimate.network import Response
        except ImportError as exc:  # pragma: no cover - environment dependent
            raise ProtocolError(
                "未安装格力协议库 greeclimate，请执行: python -m pip install -r gateway/drivers/python/requirements.txt",
                reason="internal",
            ) from exc
        self._lib = {
            "AirConditionerDevice": AirConditionerDevice,
            "FanSpeed": FanSpeed,
            "Mode": Mode,
            "VerticalSwing": VerticalSwing,
            "Discovery": Discovery,
            "DeviceNotBoundError": DeviceNotBoundError,
            "DeviceTimeoutError": DeviceTimeoutError,
            "DeviceInfo": DeviceInfo,
            "Response": Response,
        }
        return self._lib

    async def start(self) -> None:
        # Fail early with an actionable message if the protocol library is absent.
        self._load_lib()

    # --------------------------------------------------------------- helpers
    @staticmethod
    def _device_id(mac: str, ip: str) -> str:
        normalized = (mac or "").replace(":", "").replace("-", "").lower()
        return f"gree:{normalized or ip.replace('.', '-')}"

    def _descriptor(self, info: Any) -> dict[str, Any]:
        device_id = self._device_id(str(info.mac), str(info.ip))
        name = (info.name or "").strip() or f"格力空调 {str(info.mac)[-6:]}"
        return {
            "id": device_id,
            "name": name,
            "category": "ac",
            "brand": "gree",
            "model": info.model or "Gree Air Conditioner",
            "vendorRef": {
                "protocolDriver": "gree",
                "mac": info.mac,
                "ip": info.ip,
                "port": info.port,
                "name": info.name,
                "brand": info.brand,
                "model": info.model,
                "version": info.version,
            },
            "capabilities": self._capabilities(),
        }

    def _capabilities(self) -> list[dict[str, Any]]:
        return ac_capabilities(
            modes=AC_MODES,
            fan_speeds=AC_FAN_SPEEDS,
            min_temp=MIN_TEMP,
            max_temp=MAX_TEMP,
            swing=True,
            current_temperature=True,
            eco_mode=True,
            sleep_mode=True,
        )

    def _target(self) -> IPv4Address | None:
        host = self._host
        if not host:
            return None
        if host.startswith("[") and "]" in host:
            host = host[1:host.index("]")]
        elif host.count(":") == 1:
            host = host.split(":", 1)[0]
        try:
            return IPv4Address(host)
        except ValueError as exc:
            raise ProtocolError(f"无效的格力设备地址: {self._host}", reason="unsupported") from exc

    def _info_from_ref(self, device_ref: dict[str, Any] | None, device_id: str) -> Any | None:
        if device_id in self._infos:
            return self._infos[device_id]
        if not device_ref or not device_ref.get("ip") or not device_ref.get("mac"):
            return None
        info = self._load_lib()["DeviceInfo"](
            ip=device_ref.get("ip"),
            port=int(device_ref.get("port") or 7000),
            mac=device_ref.get("mac"),
            name=device_ref.get("name"),
            brand=device_ref.get("brand"),
            model=device_ref.get("model"),
            version=device_ref.get("version"),
        )
        self._infos[device_id] = info
        return info

    @staticmethod
    def _round_temp(value: Any, digits: int = 1) -> float:
        return round(float(value), digits)

    def _read_state(self, device: Any) -> dict[str, Any]:
        state: dict[str, Any] = {}
        try:
            power = device.power
            if power is not None:
                state["switch"] = bool(power)
            mode = device.mode
            if mode is not None and int(mode) in MODE_TO_CANON:
                state["hvac_mode"] = MODE_TO_CANON[int(mode)]
            fan = device.fan_speed
            if fan is not None and int(fan) in FAN_TO_CANON:
                state["fan_speed"] = FAN_TO_CANON[int(fan)]
            target = device.target_temperature
            if target is not None:
                value = int(round(float(target)))
                if MIN_TEMP <= value <= MAX_TEMP:
                    state["target_temp"] = value
            current = device.current_temperature
            if current is not None:
                state["temperature"] = self._round_temp(current, 1)
            swing = device.vertical_swing
            if swing is not None:
                state["swing"] = int(swing) != 0
            eco = device.power_save
            if eco is not None:
                state["eco_mode"] = bool(eco)
            sleep = device.sleep
            if sleep is not None:
                state["sleep_mode"] = bool(sleep)
        except Exception as exc:  # older firmware / partial status replies
            self.log("debug", f"Gree state mapping skipped a field: {exc}")
        return state

    def _schedule_push(self, device_id: str, device: Any) -> None:
        if self._closing:
            return
        try:
            state = self._read_state(device)
        except Exception:
            return
        if state:
            self.emit_state(device_id, state)
            self.emit_availability(device_id, True)

    def _map_error(self, exc: Exception) -> ProtocolError:
        if isinstance(exc, ProtocolError):
            return exc
        lib = self._lib or {}
        if lib.get("DeviceTimeoutError") and isinstance(exc, lib["DeviceTimeoutError"]):
            return ProtocolError("格力设备响应超时", reason="timeout")
        if lib.get("DeviceNotBoundError") and isinstance(exc, lib["DeviceNotBoundError"]):
            return ProtocolError("格力设备未连接或已离线", reason="offline")
        if isinstance(exc, asyncio.TimeoutError):
            return ProtocolError("格力设备响应超时", reason="timeout")
        return ProtocolError(str(exc) or "格力协议库调用失败", reason="internal")

    # ------------------------------------------------------------- discovery
    async def discover(self) -> list[dict[str, Any]]:
        lib = self._load_lib()
        target = self._target()
        discovery = lib["Discovery"](
            timeout=max(1, int(round(self._scan_timeout))),
            allow_loopback=bool(target and target.is_loopback),
        )
        try:
            if target is not None:
                await discovery.scan(wait_for=self._scan_timeout, target_addresses=[target])
            else:
                await discovery.scan(wait_for=self._scan_timeout)
            infos = list(discovery.devices)
        except Exception as exc:
            raise self._map_error(exc) from exc
        finally:
            try:
                discovery.close()
            except Exception:
                pass

        descriptors: list[dict[str, Any]] = []
        for info in infos:
            device_id = self._device_id(str(info.mac), str(info.ip))
            self._infos[device_id] = info
            descriptors.append(self._descriptor(info))
        if not descriptors:
            where = str(target) if target is not None else "局域网广播"
            raise ProtocolError(
                f"未发现格力设备（扫描目标: {where}）。请确认设备与网关在同一局域网，或填写设备 IP 后重试。",
                reason="offline",
            )
        return descriptors

    # ------------------------------------------------------------- lifecycle
    async def attach(self, device_id: str, device_ref: dict[str, Any] | None) -> dict[str, Any] | None:
        lib = self._load_lib()
        info = self._info_from_ref(device_ref, device_id)
        if info is None:
            raise ProtocolError(f"格力设备信息缺失: {device_id}，请刷新网关重新发现设备", reason="offline")
        try:
            device = lib["AirConditionerDevice"](info, bind_timeout=self._bind_timeout)
            lock = self._locks.setdefault(device_id, asyncio.Lock())
            waiters = self._state_waiters.setdefault(device_id, set())

            def on_update(
                *_args: Any,
                _device=device,
                _id=device_id,
                _waiters=waiters,
            ) -> None:
                for waiter in tuple(_waiters):
                    waiter.set()
                if not self._closing:
                    try:
                        asyncio.get_running_loop().create_task(self._push_from_handler(_id, _device))
                    except RuntimeError:
                        pass

            device.add_handler(lib["Response"].DATA, on_update)
            device.add_handler(lib["Response"].RESULT, on_update)
            await device.bind()
            self._devices[device_id] = device
            self._infos[device_id] = info
            async with lock:
                # bind() schedules an automatic initial status request; issue our own and
                # wait for a DATA/RESULT handler callback so the mapped state is fresh.
                state = await self._request_state_locked(device_id, device)
            return state or None
        except Exception as exc:
            raise self._map_error(exc) from exc

    async def _request_state_locked(self, device_id: str, device: Any) -> dict[str, Any]:
        waiters = self._state_waiters.setdefault(device_id, set())
        waiter = asyncio.Event()
        waiters.add(waiter)
        try:
            try:
                await device.update_state()
            except Exception as exc:
                raise self._map_error(exc) from exc
            try:
                await asyncio.wait_for(waiter.wait(), timeout=self._state_timeout)
            except asyncio.TimeoutError as exc:
                raise ProtocolError("格力设备状态响应超时", reason="timeout") from exc
            return self._read_state(device)
        finally:
            waiters.discard(waiter)

    async def _push_from_handler(self, device_id: str, device: Any) -> None:
        lock = self._locks.setdefault(device_id, asyncio.Lock())
        async with lock:
            if self._devices.get(device_id) is device:
                self._schedule_push(device_id, device)

    async def detach(self, device_id: str) -> None:
        device = self._devices.pop(device_id, None)
        self._locks.pop(device_id, None)
        waiters = self._state_waiters.pop(device_id, None)
        for waiter in tuple(waiters or ()):
            waiter.set()
        if device is not None:
            try:
                device.close()
            except Exception:
                pass

    async def get_state(self, device_id: str) -> dict[str, Any] | None:
        device = self._devices.get(device_id)
        if device is None:
            raise ProtocolError(f"格力设备未连接: {device_id}", reason="offline")
        lock = self._locks.setdefault(device_id, asyncio.Lock())
        try:
            async with lock:
                return await self._request_state_locked(device_id, device)
        except Exception as exc:
            raise self._map_error(exc) from exc

    async def set_capability(self, device_id: str, capability: str, value: Any) -> dict[str, Any] | None:
        lib = self._load_lib()
        device = self._devices.get(device_id)
        if device is None:
            raise ProtocolError(f"格力设备未连接: {device_id}", reason="offline")
        lock = self._locks.setdefault(device_id, asyncio.Lock())
        try:
            async with lock:
                if capability == "switch":
                    device.power = bool(value)
                elif capability == "target_temp":
                    numeric = float(value)
                    if not MIN_TEMP <= numeric <= MAX_TEMP:
                        raise ProtocolError("温度超出范围", reason="unsupported")
                    device.target_temperature = int(round(numeric))
                elif capability == "hvac_mode":
                    if value not in CANON_TO_MODE:
                        raise ProtocolError(f"不支持的模式: {value}", reason="unsupported")
                    device.mode = CANON_TO_MODE[value]
                elif capability == "fan_speed":
                    if value not in CANON_TO_FAN:
                        raise ProtocolError(f"不支持的风速: {value}", reason="unsupported")
                    device.fan_speed = CANON_TO_FAN[value]
                elif capability == "swing":
                    device.vertical_swing = (
                        int(lib["VerticalSwing"].FullSwing)
                        if bool(value)
                        else int(lib["VerticalSwing"].Default)
                    )
                elif capability == "eco_mode":
                    device.power_save = bool(value)
                elif capability == "sleep_mode":
                    device.sleep = bool(value)
                else:
                    raise ProtocolError(f"格力空调不支持能力: {capability}", reason="unsupported")

                await device.push_state_update()
                # Push updated properties locally; the next poll refreshes from the unit.
                state = self._read_state(device)
                return state or None
        except Exception as exc:
            raise self._map_error(exc) from exc

    async def stop(self) -> None:
        await super().stop()
        for device in list(self._devices.values()):
            try:
                device.close()
            except Exception:
                pass
        for waiters in self._state_waiters.values():
            for waiter in tuple(waiters):
                waiter.set()
        self._state_waiters.clear()
        self._devices.clear()
        self._infos.clear()
        self._locks.clear()


def create_adapter(config: dict[str, Any], log) -> GreeAdapter:
    return GreeAdapter(config, log)
