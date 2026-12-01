"""Kleines lokales Admin-Tool für Mitsubishi-Klimaanlagen (MAC-577IF-2E).

Spricht direkt per HTTP mit dem WLAN-Adapter im LAN (kein MELCloud) und nutzt
dafür die Bibliothek ``pymitsubishi``.

Umgebungsvariablen:
  ADMIN_USER / ADMIN_PASSWORD  HTTP-Basic-Auth für die Oberfläche (optional, empfohlen)
  ALLOW_PUBLIC_TARGETS=1       erlaubt auch Ziel-IPs außerhalb privater Netze (Standard: aus)
"""

from __future__ import annotations

import ipaddress
import os
import secrets
import socket
import threading
import time
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.security import HTTPBasic, HTTPBasicCredentials
from pydantic import BaseModel, Field
from pymitsubishi import (
    DriveMode,
    HorizontalWindDirection,
    MitsubishiController,
    VerticalWindDirection,
    WindSpeed,
)

STATIC = Path(__file__).parent / "static"
ADMIN_USER = os.environ.get("ADMIN_USER", "admin")
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "")
ALLOW_PUBLIC = os.environ.get("ALLOW_PUBLIC_TARGETS") == "1"

_basic = HTTPBasic(auto_error=False)


def require_auth(creds: HTTPBasicCredentials | None = Depends(_basic)) -> None:
    if not ADMIN_PASSWORD:
        return
    ok = (
        creds is not None
        and secrets.compare_digest(creds.username.encode(), ADMIN_USER.encode())
        and secrets.compare_digest(creds.password.encode(), ADMIN_PASSWORD.encode())
    )
    if not ok:
        raise HTTPException(401, "Anmeldung erforderlich", headers={"WWW-Authenticate": "Basic"})


app = FastAPI(title="Mitsubishi Admin", dependencies=[Depends(require_auth)])


# --- Ziel-Validierung --------------------------------------------------------
def validate_host(raw: str) -> str:
    """Akzeptiert 'ip', 'ip:port' oder Hostname; Ziel muss im privaten Netz liegen."""
    raw = raw.strip()
    if not raw or any(c in raw for c in "/@?# \t"):
        raise HTTPException(400, "Ungültige Adresse")
    host, port = raw, None
    if raw.count(":") == 1:
        host, port = raw.split(":")
        if not port.isdigit() or not 0 < int(port) < 65536:
            raise HTTPException(400, "Ungültiger Port")
    try:
        infos = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except socket.gaierror:
        raise HTTPException(400, f"Adresse '{host}' nicht auflösbar") from None
    for info in infos:
        ip = ipaddress.ip_address(info[4][0])
        if not ALLOW_PUBLIC and not (ip.is_private or ip.is_loopback or ip.is_link_local):
            raise HTTPException(400, "Nur Adressen im lokalen Netz erlaubt (ALLOW_PUBLIC_TARGETS=1 hebt das auf)")
    return raw


# --- Verbindungs-Cache -------------------------------------------------------
class Session:
    def __init__(self, host: str) -> None:
        self.ctrl = MitsubishiController.create(host)
        self.lock = threading.Lock()
        self.last_used = time.time()


_sessions: dict[str, Session] = {}
_sessions_lock = threading.Lock()


def get_session(host: str, create: bool = False) -> Session:
    host = validate_host(host)
    with _sessions_lock:
        s = _sessions.get(host)
        if s is None:
            if not create:
                raise HTTPException(409, "Nicht verbunden – bitte zuerst verbinden")
            s = _sessions[host] = Session(host)
        s.last_used = time.time()
        return s


def drop_session(host: str) -> None:
    with _sessions_lock:
        s = _sessions.pop(host, None)
    if s:
        s.ctrl.api.close()


# --- Zustand → JSON ----------------------------------------------------------
def _name(v: Any) -> Any:
    return v.name if hasattr(v, "name") else v


def serialize(ctrl: MitsubishiController) -> dict[str, Any]:
    st = ctrl.state
    if st is None:
        return {}
    out: dict[str, Any] = {
        "mac": st.mac,
        "serial": st.serial,
        "rssi": st.rssi,
        "cloud_connect": st.cloud_connect,
        "is_atw": ctrl.is_atw,
    }
    g = st.general
    if g:
        out["general"] = {
            "power": _name(g.power_on_off),
            "mode": _name(g.drive_mode),
            "temperature": g.temperature,
            "fan": _name(g.wind_speed),
            "vane_v": _name(g.vertical_wind_direction),
            "vane_h": _name(g.horizontal_wind_direction),
            "dehumidifier": g.dehum_setting,
            "power_saving": g.is_power_saving,
        }
    s = st.sensors
    if s:
        out["sensors"] = {
            "room_temperature": s.room_temperature,
            "outside_temperature": s.outside_temperature,
            "runtime_minutes": s.runtime_minutes,
        }
    e = st.energy
    if e:
        out["energy"] = {"operating": e.operating, "power_watt": e.power_watt, "energy_kwh": e.energy_hecto_watt_hour / 10}
    er = st.errors
    if er:
        out["errors"] = {"abnormal": er.is_abnormal_state, "code": f"0x{er.error_code:04x}"}
    return out


def device_call(host: str, fn, create: bool = False):
    s = get_session(host, create=create)
    try:
        with s.lock:
            return fn(s)
    except HTTPException:
        raise
    except Exception as exc:  # Netzwerk-/Protokollfehler → verständliche Meldung
        raise HTTPException(502, f"Gerät nicht erreichbar oder unerwartete Antwort: {exc}") from exc


# --- API ---------------------------------------------------------------------
class HostBody(BaseModel):
    host: str


class ControlBody(BaseModel):
    host: str
    power: str | None = None
    mode: str | None = None
    temperature: float | None = Field(default=None, ge=16, le=31)
    fan: str | None = None
    vane_v: str | None = None
    vane_h: str | None = None
    dehumidifier: int | None = Field(default=None, ge=0, le=100)
    power_saving: bool | None = None


def _enum(cls, value: str):
    try:
        return cls[value.upper()]
    except KeyError:
        raise HTTPException(400, f"Ungültiger Wert '{value}' für {cls.__name__}") from None


@app.get("/api/options")
def options():
    return {
        "mode": [m.name for m in DriveMode],
        "fan": [m.name for m in WindSpeed],
        "vane_v": [m.name for m in VerticalWindDirection],
        "vane_h": [m.name for m in HorizontalWindDirection],
        "temperature": {"min": 16, "max": 31, "step": 0.5},
    }


@app.post("/api/connect")
def connect(body: HostBody):
    host = validate_host(body.host)
    drop_session(host)

    def go(s: Session):
        s.ctrl.fetch_status()
        return serialize(s.ctrl)

    try:
        return {"host": host, **device_call(host, go, create=True)}
    except HTTPException:
        drop_session(host)
        raise


@app.get("/api/state")
def state(host: str):
    return device_call(host, lambda s: (s.ctrl.fetch_status(), serialize(s.ctrl))[1])


@app.post("/api/control")
def control(body: ControlBody):
    def go(s: Session):
        c = s.ctrl
        cs = c.changeset()
        from pymitsubishi import PowerOnOff

        if body.power is not None:
            cs.set_power(_enum(PowerOnOff, body.power))
        if body.mode is not None:
            cs.set_mode(_enum(DriveMode, body.mode))
        if body.temperature is not None:
            cs.set_temperature(body.temperature)
        if body.fan is not None:
            cs.set_fan_speed(_enum(WindSpeed, body.fan))
        if body.vane_v is not None:
            cs.set_vertical_vane(_enum(VerticalWindDirection, body.vane_v))
        if body.vane_h is not None:
            cs.set_horizontal_vane(_enum(HorizontalWindDirection, body.vane_h))
        if body.dehumidifier is not None:
            cs.set_dehumidifier(body.dehumidifier)
        if body.power_saving is not None:
            cs.set_power_saving(body.power_saving)
        if cs.empty:
            raise HTTPException(400, "Keine Änderung angegeben")
        c.apply_changeset(cs)
        return serialize(c)

    return device_call(body.host, go)


@app.post("/api/buzzer")
def buzzer(body: HostBody):
    return device_call(body.host, lambda s: (s.ctrl.send_buzzer_command(), serialize(s.ctrl))[1])


@app.post("/api/reboot")
def reboot(body: HostBody):
    device_call(body.host, lambda s: s.ctrl.api.send_reboot_request())
    drop_session(validate_host(body.host))
    return {"ok": True}


@app.post("/api/disconnect")
def disconnect(body: HostBody):
    drop_session(validate_host(body.host))
    return {"ok": True}


@app.get("/")
def index():
    return FileResponse(STATIC / "index.html")
