#!/usr/bin/env bash
# Mitsubishi Admin – LXC-Container auf einem Proxmox-VE-Host anlegen (oder aktualisieren).
#
# Auf dem Proxmox-HOST als root ausführen:
#
#   Installieren:   ./mitsubishi-admin-lxc.sh
#   Aktualisieren:  ./mitsubishi-admin-lxc.sh update <CTID>
#
# Quelltext: liegt das Skript in einem ausgecheckten Repo (../app vorhanden), wird dieses
# verwendet. Sonst wird das (private) Repo mit GITHUB_TOKEN geklont (Token braucht nur
# Leserechte auf dieses Repo). Das Token landet NICHT im Container.
#
# Einstellungen per Umgebungsvariable (alle optional):
#   CTID, CT_HOSTNAME=mitsubishi-admin, STORAGE (Container-Storage), TEMPLATE_STORAGE=local,
#   DISK_GB=2, RAM_MB=512, CORES=1, BRIDGE=vmbr0, VLAN, IP=dhcp | 192.168.1.60/24, GW,
#   DNS, PORT=8080, ADMIN_USER=admin, ADMIN_PASSWORD (sonst zufällig), ALLOW_PUBLIC_TARGETS=0,
#   REPO=superurban/mitsubishi-admin, GITHUB_TOKEN, BRANCH=main
set -Eeuo pipefail

APP_DIR=/opt/mitsubishi-admin
SERVICE=mitsubishi-admin
REPO=${REPO:-superurban/mitsubishi-admin}
BRANCH=${BRANCH:-main}

msg()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mFehler:\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "Abbruch in Zeile $LINENO (Befehl: $BASH_COMMAND)"' ERR

[[ $EUID -eq 0 ]] || die "Bitte als root auf dem Proxmox-Host ausführen."
command -v pct >/dev/null && command -v pveam >/dev/null || die "pct/pveam nicht gefunden – das Skript gehört auf einen Proxmox-VE-Host."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# --- Quelltext beschaffen ----------------------------------------------------
fetch_source() {
  local here
  here=$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)
  if [[ -d "$here/../app" && -f "$here/../requirements.txt" ]]; then
    msg "Verwende lokalen Quelltext aus $here/.."
    SRC=$(cd "$here/.." && pwd)
  else
    command -v git >/dev/null || die "git fehlt (apt install git) oder Skript aus dem ausgecheckten Repo starten."
    local url="https://github.com/$REPO.git"
    [[ -n ${GITHUB_TOKEN:-} ]] || die "Privates Repo: bitte GITHUB_TOKEN setzen (oder Skript aus einem Checkout starten)."
    msg "Klone $REPO ($BRANCH)"
    GIT_TERMINAL_PROMPT=0 git -c "http.extraheader=Authorization: Basic $(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 -w0)" \
      clone --depth 1 --branch "$BRANCH" "$url" "$WORK/src" >/dev/null 2>&1 || die "Klonen fehlgeschlagen (Token/Repo-Name prüfen)."
    SRC="$WORK/src"
  fi
  tar czf "$WORK/app.tgz" -C "$SRC" app requirements.txt
}

install_app() {  # $1 = CTID  – Code einspielen, venv aktualisieren
  local ct=$1
  pct push "$ct" "$WORK/app.tgz" /tmp/app.tgz
  pct exec "$ct" -- bash -c "
    set -e
    mkdir -p $APP_DIR
    rm -rf $APP_DIR/app
    tar xzf /tmp/app.tgz -C $APP_DIR && rm /tmp/app.tgz
    [ -d $APP_DIR/.venv ] || python3 -m venv $APP_DIR/.venv
    $APP_DIR/.venv/bin/pip install --quiet --upgrade pip
    $APP_DIR/.venv/bin/pip install --quiet --upgrade -r $APP_DIR/requirements.txt
  "
}

# --- Update-Modus ------------------------------------------------------------
if [[ ${1:-} == update ]]; then
  CTID=${2:-${CTID:-}}
  [[ -n $CTID ]] || die "Aufruf: $0 update <CTID>"
  pct status "$CTID" | grep -q running || die "Container $CTID läuft nicht."
  fetch_source
  msg "Aktualisiere Container $CTID"
  install_app "$CTID"
  pct exec "$CTID" -- systemctl restart "$SERVICE"
  msg "Fertig – Dienst neu gestartet."
  exit 0
fi

# --- Installation ------------------------------------------------------------
CTID=${CTID:-$(pvesh get /cluster/nextid)}
CT_HOSTNAME=${CT_HOSTNAME:-mitsubishi-admin}
TEMPLATE_STORAGE=${TEMPLATE_STORAGE:-local}
DISK_GB=${DISK_GB:-2}
RAM_MB=${RAM_MB:-512}
CORES=${CORES:-1}
BRIDGE=${BRIDGE:-vmbr0}
IP=${IP:-dhcp}
PORT=${PORT:-8080}
ADMIN_USER=${ADMIN_USER:-admin}
ALLOW_PUBLIC_TARGETS=${ALLOW_PUBLIC_TARGETS:-0}
[[ $PORT =~ ^[0-9]+$ ]] || die "PORT ungültig"
pct status "$CTID" >/dev/null 2>&1 && die "CTID $CTID ist bereits vergeben (CTID=… setzen)."

if [[ -z ${STORAGE:-} ]]; then
  STORAGE=$(pvesm status --content rootdir | awk 'NR>1 && $3=="active"{print $1; exit}')
  [[ -n $STORAGE ]] || die "Kein Storage für Container gefunden (STORAGE=… setzen)."
fi
if [[ -z ${ADMIN_PASSWORD:-} ]]; then
  ADMIN_PASSWORD=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)
  GENERATED=1
fi

fetch_source

msg "Suche Debian-Template"
pveam update >/dev/null
TEMPLATE=$(pveam available --section system | awk '{print $2}' | grep -E '^debian-1[2-9]-standard' | sort -V | tail -1)
[[ -n $TEMPLATE ]] || die "Kein Debian-Template gefunden."
if ! pveam list "$TEMPLATE_STORAGE" | grep -q "$TEMPLATE"; then
  msg "Lade $TEMPLATE"
  pveam download "$TEMPLATE_STORAGE" "$TEMPLATE" >/dev/null
fi

NET="name=eth0,bridge=$BRIDGE,ip=$IP"
[[ $IP != dhcp && -n ${GW:-} ]] && NET+=",gw=$GW"
[[ -n ${VLAN:-} ]] && NET+=",tag=$VLAN"
EXTRA=()
[[ -n ${DNS:-} ]] && EXTRA+=(--nameserver "$DNS")

msg "Erstelle Container $CTID ($CT_HOSTNAME) auf $STORAGE"
pct create "$CTID" "$TEMPLATE_STORAGE:vztmpl/$TEMPLATE" \
  --hostname "$CT_HOSTNAME" --unprivileged 1 --onboot 1 \
  --cores "$CORES" --memory "$RAM_MB" --swap 256 \
  --rootfs "$STORAGE:$DISK_GB" --net0 "$NET" \
  --tags mitsubishi --description "Mitsubishi Admin (lokale Klima-Steuerung)" \
  "${EXTRA[@]}" >/dev/null
pct start "$CTID"

msg "Warte auf Netzwerk"
for _ in $(seq 1 60); do
  pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1 && break
  sleep 2
done
pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1 || die "Container hat keine Netzwerkverbindung/DNS."

msg "Installiere Pakete"
pct exec "$CTID" -- bash -c "export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq python3 python3-venv ca-certificates >/dev/null"

msg "Installiere Anwendung"
pct exec "$CTID" -- bash -c "id mitsubishi >/dev/null 2>&1 || useradd --system --home $APP_DIR --shell /usr/sbin/nologin mitsubishi"
install_app "$CTID"

# Zugangsdaten + Dienst (Dateien auf dem Host erzeugen, dann in den Container schieben)
umask 077
cat > "$WORK/env" <<EOF
ADMIN_USER=$ADMIN_USER
ADMIN_PASSWORD=$ADMIN_PASSWORD
ALLOW_PUBLIC_TARGETS=$ALLOW_PUBLIC_TARGETS
EOF
umask 022
cat > "$WORK/unit" <<EOF
[Unit]
Description=Mitsubishi Admin
After=network-online.target
Wants=network-online.target

[Service]
User=mitsubishi
WorkingDirectory=$APP_DIR
EnvironmentFile=/etc/$SERVICE.env
ExecStart=$APP_DIR/.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port $PORT
Restart=on-failure
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
pct push "$CTID" "$WORK/env" /etc/$SERVICE.env --perms 0600
pct push "$CTID" "$WORK/unit" /etc/systemd/system/$SERVICE.service
pct exec "$CTID" -- bash -c "systemctl daemon-reload && systemctl enable --now $SERVICE"

sleep 2
pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE" || die "Dienst läuft nicht – 'pct exec $CTID -- journalctl -u $SERVICE' prüfen."

ADDR=$(pct exec "$CTID" -- hostname -I 2>/dev/null | awk '{print $1}')
echo
msg "Fertig."
echo "   Adresse:    http://${ADDR:-<Container-IP>}:$PORT"
echo "   Benutzer:   $ADMIN_USER"
if [[ ${GENERATED:-0} == 1 ]]; then
  echo "   Passwort:   $ADMIN_PASSWORD   (nur jetzt angezeigt; steht in /etc/$SERVICE.env im Container)"
fi
echo "   Update:     $0 update $CTID"
echo
echo "   Hinweis: Der Container muss die Klimaanlage im LAN erreichen (gleiches Netz/VLAN oder Routing)."
