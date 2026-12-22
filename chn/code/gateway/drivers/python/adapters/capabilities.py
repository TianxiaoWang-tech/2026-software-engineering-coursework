"""Canonical capability descriptors shared by Python protocol adapters.

Field names intentionally match ``chn/code/contracts/model.d.ts`` so devices
discovered by Python protocol libraries enter the existing Registry/ACL/App
without any brand-specific handling on the Node side.
"""

from __future__ import annotations

from typing import Any


def capability(
    kind: str,
    label: str,
    value_type: str,
    *,
    unit: str | None = None,
    minimum: float | int | None = None,
    maximum: float | int | None = None,
    step: float | int | None = None,
    enum_values: list[str] | None = None,
    readable: bool = True,
    writable: bool = False,
    role: str = "info",
    description: str | None = None,
) -> dict[str, Any]:
    cap: dict[str, Any] = {
        "kind": kind,
        "label": label,
        "valueType": value_type,
        "readable": readable,
        "writable": writable,
        "role": role,
    }
    if unit is not None:
        cap["unit"] = unit
    if minimum is not None:
        cap["min"] = minimum
    if maximum is not None:
        cap["max"] = maximum
    if step is not None:
        cap["step"] = step
    if enum_values is not None:
        cap["enumValues"] = enum_values
    if description is not None:
        cap["description"] = description
    return cap


def boolean(kind: str, label: str, *, writable: bool = True, role: str = "control", description: str | None = None) -> dict[str, Any]:
    return capability(kind, label, "boolean", writable=writable, role=role, description=description)


def number(
    kind: str,
    label: str,
    *,
    unit: str | None = None,
    minimum: float | int | None = None,
    maximum: float | int | None = None,
    step: float | int | None = None,
    writable: bool = True,
    role: str = "control",
    description: str | None = None,
) -> dict[str, Any]:
    return capability(
        kind,
        label,
        "number",
        unit=unit,
        minimum=minimum,
        maximum=maximum,
        step=step,
        writable=writable,
        role=role,
        description=description,
    )


def enum(
    kind: str,
    label: str,
    values: list[str],
    *,
    writable: bool = True,
    role: str = "control",
    description: str | None = None,
) -> dict[str, Any]:
    return capability(
        kind,
        label,
        "enum",
        enum_values=values,
        writable=writable,
        role=role,
        description=description,
    )


# Canonical AC capability names shared with the Node gateway / OpenHarmony App.
AC_MODES = ["cool", "heat", "dry", "fan", "auto"]
AC_FAN_SPEEDS = ["auto", "low", "medium_low", "medium", "medium_high", "high"]


def ac_capabilities(
    *,
    modes: list[str] | None = None,
    fan_speeds: list[str] | None = None,
    min_temp: int = 16,
    max_temp: int = 30,
    temp_step: int = 1,
    swing: bool = True,
    current_temperature: bool = True,
    eco_mode: bool = False,
    sleep_mode: bool = False,
) -> list[dict[str, Any]]:
    caps = [
        boolean("switch", "开关"),
        enum("hvac_mode", "模式", modes or AC_MODES),
        number("target_temp", "目标温度", unit="℃", minimum=min_temp, maximum=max_temp, step=temp_step),
        enum("fan_speed", "风速", fan_speeds or AC_FAN_SPEEDS),
    ]
    if swing:
        caps.append(boolean("swing", "摆风"))
    if eco_mode:
        caps.append(boolean("eco_mode", "节能模式"))
    if sleep_mode:
        caps.append(boolean("sleep_mode", "睡眠模式"))
    if current_temperature:
        caps.append(
            number(
                "temperature",
                "当前室温",
                unit="℃",
                minimum=-20,
                maximum=60,
                step=0.1,
                writable=False,
                role="info",
            )
        )
    return caps
