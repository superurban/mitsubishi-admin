"""Minimaler, zustandsbehafteter Fake des MAC-577IF-2E (/smart) für Tests ohne echte Anlage."""

from __future__ import annotations

import threading
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, HTTPServer

from pymitsubishi import MitsubishiAPI
from pymitsubishi.mitsubishi_parser import calc_fcc

CRYPTO = MitsubishiAPI("mock")  # nur für encrypt/decrypt


def _pkt(body: bytes) -> str:
    return (b"\xfc" + body + bytes([calc_fcc(body)])).hex()


class State:
    def __init__(self) -> None:
        self.power, self.mode, self.temp = 0, 3, 22.0
        self.wind, self.vane_v, self.vane_h = 0, 0, 3
        self.dehum, self.psave = 0, 0
        self.commands: list[str] = []

    def codes(self) -> list[str]:
        general = bytes([0x62, 1, 0x30, 0x10, 0x02, 0, 0, self.power, self.mode, 31 - int(self.temp),
                         self.wind, self.vane_v, 0, 0, self.vane_h, 0x80 + int(self.temp * 2),
                         self.dehum, self.psave, 0, 0])
        sensors = bytes([0x62, 1, 0x30, 0x10, 0x03, 0, 0, 14, 0, 0x80 + 2 * 9, 0x80 + 2 * 23, 0, 0,
                         0, 0, 0, 0, 0, 0, 0])
        energy = bytes([0x62, 1, 0x30, 0x10, 0x06, 0, 0, 0, 1 if self.power else 0, 0x01, 0x2C, 0, 0x2A,
                        0, 0, 0x42, 0, 0, 0, 0])
        errors = bytes([0x62, 1, 0x30, 0x10, 0x04, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        return [_pkt(general), _pkt(sensors), _pkt(energy), _pkt(errors)]

    def apply(self, b: bytes) -> None:
        self.commands.append(b.hex())
        if b[5] == 0x01:
            flags = int.from_bytes(b[6:8], "big")
            if flags & 0x0100: self.power = b[8]
            if flags & 0x0200: self.mode = b[9]
            if flags & 0x0400: self.temp = (b[19] - 0x80) / 2
            if flags & 0x0800: self.wind = b[11]
            if flags & 0x1000: self.vane_v = b[12]
            if flags & 0x0001: self.vane_h = b[18]
        elif b[5] == 0x08:
            if b[6] & 0x04: self.dehum = b[9]
            if b[6] & 0x08: self.psave = 1 if b[10] else 0


def make_server(state: State, port: int = 0) -> HTTPServer:
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass

        def do_POST(self):
            if self.path != "/smart":
                self.send_error(404); return
            raw = self.rfile.read(int(self.headers["Content-Length"])).decode()
            req = CRYPTO.decrypt_payload(ET.fromstring(raw).text)
            for v in ET.fromstring(req).findall(".//CODE/VALUE"):
                state.apply(bytes.fromhex(v.text))
            codes = "".join(f"<VALUE>{c}</VALUE>" for c in state.codes())
            inner = f"<LSV><MAC>70:61:BE:00:00:01</MAC><SERIAL>MOCK0001</SERIAL><CODE>{codes}</CODE></LSV>"
            body = f'<?xml version="1.0" encoding="UTF-8"?><ESV>{CRYPTO.encrypt_payload(inner)}</ESV>'.encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    return HTTPServer(("127.0.0.1", port), H)


def start(state: State) -> tuple[HTTPServer, str]:
    srv = make_server(state)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"127.0.0.1:{srv.server_address[1]}"


if __name__ == "__main__":
    srv, addr = start(State())
    print("Mock-Adapter läuft auf", addr)
    threading.Event().wait()
