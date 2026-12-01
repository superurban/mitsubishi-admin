import pytest
from fastapi.testclient import TestClient

from app.main import app
from tests.mock_adapter import State, start


@pytest.fixture()
def dev():
    st = State()
    srv, addr = start(st)
    yield st, addr
    srv.shutdown()


def test_connect_and_control(dev):
    st, addr = dev
    c = TestClient(app)
    r = c.post("/api/connect", json={"host": addr})
    assert r.status_code == 200, r.text
    d = r.json()
    assert d["general"]["power"] == "OFF" and d["general"]["mode"] == "COOLER"
    assert d["sensors"]["room_temperature"] == 23.0
    assert d["serial"] == "MOCK0001"

    r = c.post("/api/control", json={"host": addr, "power": "ON", "mode": "HEATER", "temperature": 24.5, "fan": "S2"})
    assert r.status_code == 200, r.text
    g = r.json()["general"]
    assert (g["power"], g["mode"], g["temperature"], g["fan"]) == ("ON", "HEATER", 24.5, "S2")
    assert st.power == 1 and st.temp == 24.5

    r = c.post("/api/control", json={"host": addr, "vane_v": "SWING", "vane_h": "LEFT_RIGHT", "dehumidifier": 40, "power_saving": True})
    g = r.json()["general"]
    assert g["vane_v"] == "SWING" and g["vane_h"] == "LEFT_RIGHT" and g["dehumidifier"] == 40 and g["power_saving"]

    assert c.get("/api/state", params={"host": addr}).json()["general"]["temperature"] == 24.5
    assert c.post("/api/buzzer", json={"host": addr}).status_code == 200


def test_validation(dev):
    _, addr = dev
    c = TestClient(app)
    assert c.post("/api/control", json={"host": addr, "power": "ON"}).status_code == 409  # nicht verbunden
    assert c.post("/api/connect", json={"host": "8.8.8.8"}).status_code == 400  # öffentliche IP
    assert c.post("/api/connect", json={"host": "http://x/y"}).status_code == 400
    c.post("/api/connect", json={"host": addr})
    assert c.post("/api/control", json={"host": addr, "temperature": 99}).status_code == 422
    assert c.post("/api/control", json={"host": addr, "mode": "NOPE"}).status_code == 400
    assert c.post("/api/control", json={"host": addr}).status_code == 400
