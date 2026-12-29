"""Built-in virtual protocol adapter used for demos and end-to-end tests.

It intentionally uses the same RPC contract as ``gree.py`` but needs no
external package or hardware, so the complete Node <-> Python protocol-host
path can be exercised deterministically.
"""

from __future__ import annotations

from typing import Any

from .base import ProtocolAdapter, ProtocolError
from .capabilities import AC_FAN_SPEEDS, AC_MODES, ac_capabilities

DEVICE_ID = "mock:ac-1"


class MockAdapter(ProtocolAdapter):
    driver_id = "mock"
    protocol = "lan"

    def __init__(self, config: dict[str, Any], log) -> None:
        super().__init__(config, log)
        poll = float(self.config.get("pollIntervalSec", 30) or 0)
        self.poll_interval = poll if poll > 0 else None
        self._state: dict[str, Any] = {
            "switch": False,
            "hvac_mode": "cool",
            "target_temp": 25,
            "fan_speed": "auto",
            "swing": False,
            "eco_mode": False,
            "sleep_mode": False,
            "temperature": 26.5,
        }
        self._attached: set[str] = set()

    def _descriptor(self) -> dict[str, Any]:
        return {
            "id": DEVICE_ID,
            "name": "演示协议空调",
            "category": "ac",
            "brand": "MockAir",
            "model": "PY-AC1",
            "vendorRef": {"virtual": True, "protocolDriver": "mock"},
            "capabilities": ac_capabilities(
                modes=AC_MODES,
                fan_speeds=AC_FAN_SPEEDS,
                swing=True,
                current_temperature=True,
                eco_mode=True,
                sleep_mode=True,
            ),
        }

    async def discover(self) -> list[dict[str, Any]]:
        return [self._descriptor()]

    async def attach(self, device_id: str, device_ref: dict[str, Any] | None) -> dict[str, Any] | None:
        if device_id != DEVICE_ID:
            raise ProtocolError(f"unknown mock device: {device_id}", reason="unsupported")
        self._attached.add(device_id)
        return dict(self._state)

    async def detach(self, device_id: str) -> None:
        self._attached.discard(device_id)

    async def get_state(self, device_id: str) -> dict[str, Any] | None:
        if device_id != DEVICE_ID or device_id not in self._attached:
            raise ProtocolError(f"unknown mock device: {device_id}", reason="offline")
        return dict(self._state)

    async def set_capability(self, device_id: str, capability: str, value: Any) -> dict[str, Any] | None:
        if device_id != DEVICE_ID or device_id not in self._attached:
            raise ProtocolError(f"unknown mock device: {device_id}", reason="offline")
        if capability in {"switch", "swing", "eco_mode", "sleep_mode"}:
            if not isinstance(value, bool):
                raise ProtocolError(f"{capability} expects boolean", reason="unsupported")
            self._state[capability] = value
        elif capability == "hvac_mode":
            if value not in AC_MODES:
                raise ProtocolError(f"unsupported hvac_mode: {value}", reason="unsupported")
            self._state[capability] = value
        elif capability == "fan_speed":
            if value not in AC_FAN_SPEEDS:
                raise ProtocolError(f"unsupported fan_speed: {value}", reason="unsupported")
            self._state[capability] = value
        elif capability == "target_temp":
            if not isinstance(value, (int, float)) or not 16 <= float(value) <= 30:
                raise ProtocolError("target_temp out of range", reason="unsupported")
            self._state[capability] = int(round(float(value)))
        else:
            raise ProtocolError(f"unsupported capability: {capability}", reason="unsupported")
        return dict(self._state)

    async def stop(self) -> None:
        await super().stop()
        self._attached.clear()


def create_adapter(config: dict[str, Any], log) -> MockAdapter:
    return MockAdapter(config, log)
