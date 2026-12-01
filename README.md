# Mitsubishi Admin

Kleines Web-Admin-Tool für Mitsubishi-Klimaanlagen mit WLAN-Adapter **MAC-577IF-2E**.
IP-Adresse eingeben, verbinden, steuern – komplett lokal, ohne MELCloud.

Basis: [`pymitsubishi`](https://github.com/pymitsubishi) (HTTP `/smart`, AES mit statischem Schlüssel).

## Funktionen
- Status: Raum-/Außentemperatur, Leistung, Verdichter, MAC/Seriennummer, Fehlercode
- Steuern: Ein/Aus, Modus, Solltemperatur (16–31 °C, 0,5-Schritte), Lüfter, Lamellen vertikal/horizontal,
  Entfeuchtung, Energiesparen, Signalton, Adapter-Neustart
- Automatische Aktualisierung alle 15 s und 5,5 s nach jeder Änderung (das Gerät übernimmt verzögert)
- Optionaler Passwortschutz, Zieladressen nur im privaten Netz (Schutz vor Missbrauch als Proxy)

## Lokal starten
```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
ADMIN_PASSWORD=geheim .venv/bin/uvicorn app.main:app --port 8080
```
Dann <http://localhost:8080>. Ohne `ADMIN_PASSWORD` ist die Oberfläche **nicht** geschützt.

| Variable | Bedeutung |
|---|---|
| `ADMIN_USER` / `ADMIN_PASSWORD` | HTTP-Basic-Auth (Standardbenutzer `admin`) |
| `ALLOW_PUBLIC_TARGETS=1` | auch Ziel-IPs außerhalb privater Netze erlauben (Standard: aus) |

## Proxmox (LXC-Container)

### Empfohlen: im Stil der Proxmox VE Community Scripts
Nutzt die Engine von [community-scripts](https://github.com/community-scripts/core) (Menü mit
Standard-/Erweiterten Einstellungen, passendes Template, Nesting usw.); `ct/` und `install/` kommen aus diesem Repo.
Auf dem Proxmox-Host als root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/superurban/mitsubishi-admin/main/ct/mitsubishi-admin.sh)"
```
Standard: Debian 13, 1 CPU, 512 MB RAM, 2 GB Disk, Port 8080. Zugangsdaten stehen im Container unter
`~/mitsubishi-admin.creds`. **Update:** denselben Befehl im Container ausführen.

Hinweis: Die Engine fragt beim Start nach optionaler Diagnose-/Telemetrie-Übermittlung an community-scripts.

### Alternative: eigenständiges Skript (ohne Fremd-Engine)
```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/superurban/mitsubishi-admin/main/proxmox/mitsubishi-admin-lxc.sh)"
```
Legt einen unprivilegierten Debian-Container an (512 MB RAM, 2 GB Disk, DHCP), richtet einen
systemd-Dienst auf Port 8080 ein und zeigt am Ende Adresse, Benutzer und das generierte Passwort an.

Anpassen per Variablen, z. B.:
```bash
CTID=210 STORAGE=local-zfs IP=192.168.10.60/24 GW=192.168.10.1 BRIDGE=vmbr1 ./proxmox/mitsubishi-admin-lxc.sh
```
Aktualisieren (neuer Code, venv-Update, Neustart): `./proxmox/mitsubishi-admin-lxc.sh update <CTID>`

Der Container muss die Klimaanlage im LAN erreichen (gleiches Netz/VLAN oder Routing).

## Tests
```bash
.venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m pytest
```
Die Tests laufen gegen `tests/mock_adapter.py`, einen Fake des Adapters. Zum Ausprobieren der Oberfläche
ohne Anlage: `python -m tests.mock_adapter` starten und die ausgegebene Adresse eintragen.

## Hinweise
- Gegen eine echte Anlage ist das **noch nicht getestet** – nur gegen den Mock. Zuerst nur lesen/Temperatur ändern.
- `pymitsubishi` ist auf `<0.7` gepinnt; neuere Versionen können die API ändern.
- Die Vertikal-Lamelle verhält sich laut Upstream-Issue bei manchen Geräten nicht wie erwartet.
- Die `/unitinfo`-Admin-Seite des Adapters (hartkodierte Zugangsdaten) wird bewusst **nicht** genutzt.
- Nur für eigene Geräte verwenden.
