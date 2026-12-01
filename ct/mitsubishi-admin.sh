#!/usr/bin/env bash
# Mitsubishi Admin – LXC-Installer im Format der Proxmox VE Community Scripts.
# Engine (build.func) kommt von community-scripts/core, ct/ und install/ aus diesem Repo.
#
# Auf dem Proxmox-Host:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/superurban/mitsubishi-admin/main/ct/mitsubishi-admin.sh)"
# Update: denselben Befehl IM Container ausführen.
#
# License: MIT | Source: https://github.com/superurban/mitsubishi-admin
export COMMUNITY_SCRIPTS_URL="${COMMUNITY_SCRIPTS_URL:-https://raw.githubusercontent.com/superurban/mitsubishi-admin/main}"
source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")

APP="Mitsubishi-Admin"
var_tags="${var_tags:-klima;mitsubishi}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/mitsubishi-admin ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  msg_info "Stopping service"
  systemctl stop mitsubishi-admin
  msg_ok "Stopped service"

  msg_info "Updating ${APP}"
  rm -rf /opt/mitsubishi-admin/app
  SRC=$(mktemp -d)
  curl -fsSL "https://api.github.com/repos/superurban/mitsubishi-admin/tarball/main" | tar xz -C "$SRC" --strip-components=1
  cp -r "$SRC/app" "$SRC/requirements.txt" /opt/mitsubishi-admin/
  rm -rf "$SRC"
  $STD /opt/mitsubishi-admin/.venv/bin/pip install --upgrade -r /opt/mitsubishi-admin/requirements.txt
  msg_ok "Updated ${APP}"

  msg_info "Starting service"
  systemctl start mitsubishi-admin
  msg_ok "Started service"
  msg_ok "Updated successfully!"
  exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:8080${CL}"
echo -e "${INFO}${YW}Login: admin / Passwort steht im Container unter ~/mitsubishi-admin.creds${CL}"
