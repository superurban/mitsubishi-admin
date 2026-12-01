#!/usr/bin/env bash
# Mitsubishi Admin – Installation im Container (läuft über ct/mitsubishi-admin.sh).
# License: MIT | Source: https://github.com/superurban/mitsubishi-admin

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y python3 python3-venv ca-certificates curl openssl
msg_ok "Installed Dependencies"

msg_info "Installing Mitsubishi-Admin"
mkdir -p /opt/mitsubishi-admin
SRC=$(mktemp -d)
curl -fsSL "https://api.github.com/repos/superurban/mitsubishi-admin/tarball/main" | tar xz -C "$SRC" --strip-components=1
cp -r "$SRC/app" "$SRC/requirements.txt" /opt/mitsubishi-admin/
rm -rf "$SRC"
python3 -m venv /opt/mitsubishi-admin/.venv
$STD /opt/mitsubishi-admin/.venv/bin/pip install --upgrade pip
$STD /opt/mitsubishi-admin/.venv/bin/pip install -r /opt/mitsubishi-admin/requirements.txt
useradd --system --home /opt/mitsubishi-admin --shell /usr/sbin/nologin mitsubishi
msg_ok "Installed Mitsubishi-Admin"

msg_info "Creating Credentials"
ADMIN_PASSWORD=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 20)
cat <<EOT >/etc/mitsubishi-admin.env
ADMIN_USER=admin
ADMIN_PASSWORD=${ADMIN_PASSWORD}
ALLOW_PUBLIC_TARGETS=0
EOT
chmod 600 /etc/mitsubishi-admin.env
{
  echo "Mitsubishi-Admin"
  echo "Benutzer: admin"
  echo "Passwort: ${ADMIN_PASSWORD}"
} >~/mitsubishi-admin.creds
chmod 600 ~/mitsubishi-admin.creds
msg_ok "Created Credentials"

msg_info "Creating Service"
cat <<EOT >/etc/systemd/system/mitsubishi-admin.service
[Unit]
Description=Mitsubishi Admin
After=network-online.target
Wants=network-online.target

[Service]
User=mitsubishi
WorkingDirectory=/opt/mitsubishi-admin
EnvironmentFile=/etc/mitsubishi-admin.env
ExecStart=/opt/mitsubishi-admin/.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 8080
Restart=on-failure
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOT
systemctl enable -q --now mitsubishi-admin
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc
