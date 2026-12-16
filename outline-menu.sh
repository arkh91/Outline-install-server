#!/usr/bin/env bash
#
# Menu to install, repair and uninstall the Outline server from arkh91/Outline-install-server.
# Usage: sudo bash outline-menu.sh

set -uo pipefail

INSTALLER_URL="${INSTALLER_URL:-https://raw.githubusercontent.com/arkh91/Outline-install-server/refs/heads/main/install_server.sh}"
export SHADOWBOX_DIR="${SHADOWBOX_DIR:-/opt/outline}"
export CONTAINER_NAME="${CONTAINER_NAME:-shadowbox}"
DEFAULT_API_PORT=11111
BACKUP_DIR="${BACKUP_DIR:-/root}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

PANEL_CONFIG="${SHADOWBOX_DIR}/panel/config.json"
SERVER_CONFIG="${SHADOWBOX_DIR}/persisted-state/shadowbox_server_config.json"
KEYS_CONFIG="${SHADOWBOX_DIR}/persisted-state/shadowbox_config.json"

# Usage: say "text" -> prints a status line
say() { printf '\n==> %s\n' "$*"; }

# Usage: warn "text" -> prints a warning to STDERR
warn() { printf 'WARNING: %s\n' "$*" >&2; }

# Usage: have docker -> succeeds when the program is installed
have() { command -v "$1" >/dev/null 2>&1; }

# Usage: ask_yes "Question?" -> succeeds only when the answer is y or yes
ask_yes() {
  local answer
  read -rp "$1 [y/N] " answer || return 1
  [[ "${answer,,}" == "y" || "${answer,,}" == "yes" ]]
}

# Usage: valid_port 8443 -> succeeds for a number from 1 to 65535
valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }

# Usage: json_get <file> <field> -> prints a top-level JSON value, or nothing
json_get() {
  [[ -f "$1" ]] || return 0
  python3 -I -c 'import json,sys
v = json.load(open(sys.argv[1])).get(sys.argv[2])
print("" if v is None else v)' "$1" "$2" 2>/dev/null
}

# Usage: key_ids -> prints the ID of every access key, one per line; fails when the key file is unreadable
key_ids() {
  [[ -f "${KEYS_CONFIG}" ]] || return 1
  python3 -I -c 'import json,sys
for k in json.load(open(sys.argv[1])).get("accessKeys", []): print(k["id"])' "${KEYS_CONFIG}" 2>/dev/null
}

# Usage: first_key_port -> prints the port of the first existing access key, or nothing
first_key_port() {
  [[ -f "${KEYS_CONFIG}" ]] || return 0
  python3 -I -c 'import json,sys
keys = json.load(open(sys.argv[1])).get("accessKeys", [])
print(keys[0].get("port", "") if keys else "")' "${KEYS_CONFIG}" 2>/dev/null
}

# Usage: is_ours <pid> -> succeeds when the process is this server's key panel or runs in its container
is_ours() {
  local cmd pids
  cmd="$(tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null)"
  [[ "${cmd}" == *"${SHADOWBOX_DIR}/panel/panel.py"* ]] && return 0
  have docker || return 1
  pids="$(docker top "${CONTAINER_NAME}" -eo pid 2>/dev/null | tr -d ' ')"
  grep -qx -- "$1" <<<"${pids}"
}

# Usage: port_free <port> <ss flags: -lt for TCP, -ltu for TCP+UDP> -> fails and shows who holds the port
port_free() {
  have ss || { warn "'ss' is missing, so port $1 was not checked."; return 0; }
  local lines line pid busy=0
  lines="$(ss -H -n -p "$2" "sport = :$1" 2>/dev/null)"
  [[ -n "${lines}" ]] || return 0
  while read -r line; do
    pid="$(grep -o 'pid=[0-9]*' <<<"${line}" | head -n 1 | cut -d= -f2)"
    [[ -n "${pid}" ]] && is_ours "${pid}" && continue
    busy=1
    warn "Port $1 is in use by: $( [[ -n "${pid}" ]] && ps -o pid=,args= -p "${pid}" || echo "${line}" )"
  done <<<"${lines}"
  (( ! busy ))
}

# Usage: port=$(ask_api_port <suggested> [key port]) -> asks until a valid, free port is given
ask_api_port() {
  local port
  while true; do
    read -rp "Management API port [$1]: " port || return 1
    port="${port:-$1}"
    if ! valid_port "${port}" || [[ "${port}" == "${2:-}" ]]; then
      warn "Invalid port, or same as the key port."
    elif port_free "${port}" -lt; then
      echo "${port}"
      return 0
    fi
  done
}

# Usage: port=$(ask_key_port <current>) -> asks until a valid, free key port is given; Enter keeps the current one
ask_key_port() {
  local port
  while true; do
    read -rp "Access key port [${1:-random}]: " port || return 1
    port="${port:-$1}"
    [[ -z "${port}" ]] && return 0
    if ! valid_port "${port}"; then
      warn "Invalid port."
    elif port_free "${port}" -ltu; then
      echo "${port}"
      return 0
    fi
  done
}

# Usage: move_keys <port> -> stops the container and puts every existing key on that port
move_keys() {
  if have docker; then docker stop "${CONTAINER_NAME}" >/dev/null 2>&1; fi
  python3 -I -c 'import json,sys
path, port = sys.argv[1], int(sys.argv[2])
with open(path) as f: data = json.load(f)
for key in data.get("accessKeys", []): key["port"] = port
with open(path, "w") as f: json.dump(data, f)' "${KEYS_CONFIG}" "$1"
}

# Usage: is_installed -> succeeds when any part of the server is present
is_installed() {
  [[ -d "${SHADOWBOX_DIR}/persisted-state" || -f "${UNIT_DIR}/outline-panel.service" ]]
}

# Usage: run_installer [installer flags...] -> downloads the installer to a file, then runs it
run_installer() {
  local tmp rc
  tmp="$(mktemp -d)" || return 1
  say "Downloading the installer"
  if have curl; then
    curl -fsSL "${INSTALLER_URL}" -o "${tmp}/install_server.sh"
  else
    wget -qO "${tmp}/install_server.sh" "${INSTALLER_URL}"
  fi
  rc=$?
  if (( rc != 0 )) || [[ ! -s "${tmp}/install_server.sh" ]] || ! bash -n "${tmp}/install_server.sh"; then
    warn "Download failed or the script is incomplete. Nothing was run."
    rm -rf "${tmp}"
    return 1
  fi
  if ! grep -q '^install_shadowbox()' "${tmp}/install_server.sh"; then
    warn "${INSTALLER_URL} is not the Outline installer. Nothing was run."
    rm -rf "${tmp}"
    return 1
  fi
  say "Installer SHA-256: $(sha256sum "${tmp}/install_server.sh" | cut -d' ' -f1)"
  if [[ -n "${MOVE_KEYS_TO:-}" ]] && ! move_keys "${MOVE_KEYS_TO}"; then
    warn "Could not move the keys. The installer was not run."
    rm -rf "${tmp}"
    return 1
  fi
  bash "${tmp}/install_server.sh" "$@"
  rc=$?
  rm -rf "${tmp}"
  return "${rc}"
}

# Usage: backup_data -> saves SHADOWBOX_DIR to a root-only archive in BACKUP_DIR
backup_data() {
  [[ -d "${SHADOWBOX_DIR}" ]] || return 0
  local file
  file="${BACKUP_DIR}/outline-backup-$(date +%Y%m%d-%H%M%S)-$$.tar.gz"
  ( umask 077; tar -czf "${file}" -C "$(dirname "${SHADOWBOX_DIR}")" "$(basename "${SHADOWBOX_DIR}")" ) || return 1
  say "Backup saved: ${file}"
}

# Usage: do_install -> asks for the ports and installs a new server
do_install() {
  if is_installed; then
    warn "A server already exists in ${SHADOWBOX_DIR}. Use Repair, or Uninstall first."
    return 1
  fi
  local api keys
  read -rp "Access key port [random]: " keys
  if [[ -n "${keys}" ]]; then
    valid_port "${keys}" || { warn "Invalid key port."; return 1; }
    port_free "${keys}" -ltu || return 1
  fi
  api="$(ask_api_port "${DEFAULT_API_PORT}" "${keys}")" || return 1
  local -a flags=("--api-port=${api}")
  [[ -n "${keys}" ]] && flags+=("--keys-port=${keys}")
  run_installer "${flags[@]}" && check_panel ||
    { warn "Install did not finish. Fix the cause shown above, then choose Full repair."; return 1; }
}

# Usage: check_panel -> succeeds when the key panel stays running; otherwise shows its last log lines
check_panel() {
  sleep "${PANEL_WAIT:-5}"
  systemctl is-active --quiet outline-panel.service && return 0
  warn "The key panel is not running. Last log lines:"
  journalctl -u outline-panel --no-pager -n 15 >&2
  return 1
}

# Usage: quick_repair -> restarts Docker, the network rules, the container and the panel; changes no settings
quick_repair() {
  local start="${SHADOWBOX_DIR}/persisted-state/start_container.sh"
  if [[ ! -x "${start}" || ! -f "${PANEL_CONFIG}" ]]; then
    warn "Files are missing. Use Full repair."
    return 1
  fi
  say "Restarting services"
  systemctl enable --now docker.service &&
    systemctl restart outline-panel-net.service &&
    "${start}" &&
    systemctl restart outline-panel.service ||
    { warn "Quick repair failed. Try Full repair."; return 1; }
  check_panel || return 1
  show_status
}

# Usage: full_repair -> backs up, reruns the installer with the current ports and hostname, keeps existing keys
full_repair() {
  if ! is_installed; then
    warn "Nothing to repair. Use Install."
    return 1
  fi
  echo "Existing access keys are kept."
  echo "The API secret and certificate CHANGE: you must paste the new line into Outline Manager."
  ask_yes "Continue?" || return 0
  backup_data || { warn "Backup failed. Repair cancelled."; return 1; }

  local api keys host name
  api="$(json_get "${PANEL_CONFIG}" listen_port)"
  keys="$(json_get "${SERVER_CONFIG}" portForNewAccessKeys)"
  [[ -n "${keys}" ]] || keys="$(first_key_port)"
  host="$(json_get "${SERVER_CONFIG}" hostname)"
  name="$(json_get "${SERVER_CONFIG}" name)"

  api="${api:-${DEFAULT_API_PORT}}"
  local old_keys="${keys}" move=""
  keys="$(ask_key_port "${old_keys}")" || return 1
  if [[ -n "${old_keys}" && "${keys}" != "${old_keys}" ]]; then
    echo "Existing keys are on port ${old_keys}."
    echo "Moving them means every user needs a new access URL."
    if ask_yes "Move existing keys to port ${keys}?"; then
      move="${keys}"
    else
      echo "Only new keys will use ${keys}. Keep port ${old_keys} open in your firewall too."
    fi
  fi
  # Suggest the next port when another program holds the current API port.
  port_free "${api}" -lt || api="$(( api < 65535 ? api + 1 : api - 1 ))"
  api="$(ask_api_port "${api}" "${keys}")" || return 1

  local -a flags=("--api-port=${api}")
  [[ -n "${keys}" ]] && flags+=("--keys-port=${keys}")
  [[ -n "${host}" ]] && flags+=("--hostname=${host}")

  # The installer always creates one more key; remember the old IDs so it can be removed.
  local before had_list=0
  before="$(key_ids)" && had_list=1

  if ! { SB_DEFAULT_SERVER_NAME="${name}" MOVE_KEYS_TO="${move}" run_installer "${flags[@]}" && check_panel; }; then
    warn "Repair failed. Run Full repair again after fixing the cause."
    # Do not leave the server stopped if the keys were being moved.
    local start="${SHADOWBOX_DIR}/persisted-state/start_container.sh"
    [[ -n "${move}" && -x "${start}" ]] && "${start}" >/dev/null 2>&1
    return 1
  fi

  (( had_list )) && [[ -n "${before}" ]] && remove_extra_keys "${before}"
  return 0
}

# Usage: remove_extra_keys "<old IDs>" -> deletes keys whose ID is not in the old list
remove_extra_keys() {
  local port prefix id
  port="$(json_get "${PANEL_CONFIG}" listen_port)"
  prefix="$(json_get "${PANEL_CONFIG}" api_prefix)"
  for id in $(key_ids); do
    grep -qxF -- "${id}" <<<"$1" && continue
    if curl -ksf -X DELETE "https://localhost:${port}/${prefix}/access-keys/${id}"; then
      say "Removed the extra key the installer created (ID ${id})"
    else
      warn "Could not remove extra key ID ${id}. Delete it in Outline Manager."
    fi
  done
}

# Usage: remove_network <interface> <pool> -> removes the panel's iptables rules and virtual interface
remove_network() {
  local iface="$1" pool="$2" pair parent chain
  if have iptables; then
    for pair in OUTPUT:OUTLINE-OUT INPUT:OUTLINE-IN; do
      parent="${pair%:*}" chain="${pair#*:}"
      while iptables -w -D "${parent}" -j "${chain}" 2>/dev/null; do :; done
      iptables -w -F "${chain}" 2>/dev/null
      iptables -w -X "${chain}" 2>/dev/null
    done
    while iptables -w -t nat -D POSTROUTING -s "${pool}" ! -o "${iface}" -j MASQUERADE 2>/dev/null; do :; done
  fi
  have ip && ip link del "${iface}" 2>/dev/null
  return 0
}

# Usage: close_ports <api port> <key port> -> removes the matching ufw / firewalld rules
close_ports() {
  local rule
  for rule in ${1:+"$1/tcp"} ${2:+"$2/tcp" "$2/udp"}; do
    if have ufw; then ufw delete allow "${rule}" >/dev/null 2>&1; fi
    if have firewall-cmd; then firewall-cmd --permanent --remove-port="${rule}" >/dev/null 2>&1; fi
  done
  if have firewall-cmd; then firewall-cmd --reload >/dev/null 2>&1; fi
  return 0
}

# Usage: do_uninstall -> removes the services, container, network rules and data (Docker itself stays)
do_uninstall() {
  echo "This removes the Outline server. All access keys will stop working."
  local answer
  read -rp "Type UNINSTALL to continue: " answer
  [[ "${answer}" == "UNINSTALL" ]] || { echo "Cancelled."; return 0; }

  # Read the settings before the files are deleted.
  local api keys iface pool unit
  api="$(json_get "${PANEL_CONFIG}" listen_port)"
  keys="$(json_get "${SERVER_CONFIG}" portForNewAccessKeys)"
  iface="$(json_get "${PANEL_CONFIG}" egress_interface)"
  pool="$(json_get "${PANEL_CONFIG}" egress_pool)"

  if ask_yes "Save a backup first?"; then
    backup_data || { warn "Backup failed. Uninstall cancelled."; return 1; }
  fi

  say "Removing services"
  for unit in outline-panel outline-panel-net outline-panel-firewall; do
    systemctl disable --now "${unit}.service" >/dev/null 2>&1
    rm -f "${UNIT_DIR}/${unit}.service"
  done
  systemctl daemon-reload

  say "Removing the container"
  if have docker; then docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1; fi

  say "Removing network rules"
  remove_network "${iface:-outline}" "${pool:-10.250.0.0/16}"

  if [[ -n "${api}${keys}" ]] && ask_yes "Close firewall ports (API ${api:-?}, keys ${keys:-?})?"; then
    close_ports "${api}" "${keys}"
  fi

  # Delete only a folder that looks like an Outline folder.
  if [[ -d "${SHADOWBOX_DIR}/persisted-state" || -d "${SHADOWBOX_DIR}/panel" || -d "${SHADOWBOX_DIR}/guard" ]]; then
    say "Deleting Outline data"
    rm -rf -- "${SHADOWBOX_DIR}/persisted-state" "${SHADOWBOX_DIR}/panel" "${SHADOWBOX_DIR}/guard"
    rm -f -- "${SHADOWBOX_DIR}/access.txt" "${SHADOWBOX_DIR}/access.txt.bak"
    rmdir -- "${SHADOWBOX_DIR}" 2>/dev/null || warn "${SHADOWBOX_DIR} has other files and was kept."
  fi
  say "Uninstalled. Docker and its images were left in place."
}

# Usage: show_status -> prints the state of the services, the container and the Manager line
show_status() {
  local unit url cert
  for unit in docker outline-panel-net outline-panel; do
    printf '%-20s %s\n' "${unit}" "$(systemctl is-active "${unit}.service" 2>/dev/null)"
  done
  have docker && docker ps -a --filter "name=^${CONTAINER_NAME}$" --format 'container            {{.Status}}'
  if [[ -f "${SHADOWBOX_DIR}/access.txt" ]]; then
    url="$(sed -n 's/^apiUrl://p' "${SHADOWBOX_DIR}/access.txt" | tail -n 1)"
    cert="$(sed -n 's/^certSha256://p' "${SHADOWBOX_DIR}/access.txt" | tail -n 1)"
    [[ -n "${url}" ]] || { warn "The last install did not finish. Run Full repair."; return 1; }
    printf '\nOutline Manager line:\n{"apiUrl":"%s","certSha256":"%s"}\n' "${url}" "${cert}"
  fi
}

# Usage: edit_settings -> opens the panel config in vi, then restarts the panel
edit_settings() {
  [[ -f "${PANEL_CONFIG}" ]] || { warn "No settings file yet."; return 1; }
  cp -p "${PANEL_CONFIG}" "${PANEL_CONFIG}.bak" || return 1
  vi "${PANEL_CONFIG}"
  if ! python3 -I -m json.tool "${PANEL_CONFIG}" >/dev/null 2>&1; then
    warn "Invalid JSON. The previous settings were restored."
    cp -p "${PANEL_CONFIG}.bak" "${PANEL_CONFIG}"
    return 1
  fi
  systemctl restart outline-panel-net.service outline-panel.service
}

# Usage: main -> shows the menu until the user quits
main() {
  if (( EUID != 0 )); then
    echo "Run as root: sudo bash $0" >&2
    exit 1
  fi
  local choice
  while true; do
    cat <<'EOF'

===== Outline Server Menu =====
 1) Install
 2) Quick repair (restart services)
 3) Full repair (reinstall, keep keys)
 4) Uninstall
 5) Status
 6) Edit panel settings (vi)
 0) Exit
EOF
    read -rp "Choose: " choice || break
    case "${choice}" in
      1) do_install ;;
      2) quick_repair ;;
      3) full_repair ;;
      4) do_uninstall ;;
      5) show_status ;;
      6) edit_settings ;;
      0) break ;;
      *) echo "Unknown choice." ;;
    esac
  done
}

# Run the menu only when executed, not when sourced.
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
  main
fi
