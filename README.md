# Outline server with key panel

`install_server.sh` installs the Outline server (Shadowbox), a patched `outline-ss-server` ("device guard") and a
service, `outline-panel`, that adds usage, online status, time limits, pause/resume, key editing and one device per key.
Keys stay normal Outline keys (`ss://` URLs work in the Outline Client), and **all keys share one port**.

## Requirements

- x86_64 Linux with systemd, run as root
- `curl` (the installer itself uses it)
- Docker (offered if missing); `python3`, `iproute2` and `iptables` are installed if missing

## Install

    sudo bash -c "$(wget -qO- https://raw.githubusercontent.com/arkh91/Outline-install-server/refs/heads/main/install_server.sh)" install_server.sh --api-port=11111 --keys-port=24443

| Flag | Meaning | Default |
|---|---|---|
| `--api-port` | Management API port | random |
| `--keys-port` | The one port all access keys use | chosen by Outline |
| `--hostname` | Host name or IP put into the API URL and access keys | detected public IPv4 |

The two ports must be different and free. Check with `ss -lntup`.

**Open in your cloud firewall:** the API port (TCP) and the key port (TCP **and** UDP).
ufw or firewalld is opened automatically if active.

The first run takes a few minutes because the device guard is compiled on your server. At the end the installer prints the
`{"apiUrl":...,"certSha256":...}` line for Outline Manager.

## Menu (install, repair, uninstall)

    sudo bash outline-menu.sh

`outline-menu.sh` can install, restart (quick repair), reinstall while keeping keys (full repair), uninstall, show status
and edit the panel settings with `vi`. It checks for busy ports before installing.

## Features

| Feature | Behaviour |
|---|---|
| Kept traffic | Each key gets an inner IP on the virtual interface `outline`; the kernel counts its traffic, saved to `state.json` |
| One device per key | Newest device wins, the older one is cut off. The older one may return once the newer has been gone 60 s |
| Online / last seen | Based on the key's last traffic; online = within 180 s |
| Live rate | `liveUploadBps`, `liveDownloadBps` per key |
| Time limit | Date, duration from now, duration after first connection, or none |
| Usage | `uploadBytes`, `downloadBytes`, `totalBytes`, optional data limit |
| Pause / resume | Drops the key's traffic in the firewall; stays paused across reboots |
| Edit | Name, traffic limit, time limit, paused, singleDevice |

## API

Base: `https://<host>:<api-port>/<secret>` (self-signed; pin `certSha256`). Unknown routes are forwarded to Shadowbox.

| Method & path | Purpose |
|---|---|
| `GET /access-keys` | All keys + totals (`/keys` is the same under `keys`) |
| `GET /access-keys/<id>` | One key |
| `GET /live` | Light polling: online + live rates |
| `GET /usage`, `/usage/<id>`, `/metrics/transfer`, `/server` | Usage, Outline-style totals, server info |
| `POST /access-keys` | Create: `{"name","traffic","expires"}` (all optional) |
| `PATCH /access-keys/<id>` | Edit any of `name`, `traffic`, `expires`/`expiresOn`/`expiresAfterFirstConnection`, `paused`, `singleDevice` |
| `POST /access-keys/<id>/pause` · `/resume` | Pause / resume |
| `PUT\|DELETE /access-keys/<id>/limit` (`/data-limit`) | Set / clear traffic limit |
| `PUT\|DELETE /access-keys/<id>/expiry` | Set / clear time limit |
| `POST /access-keys/<id>/reset-usage` | Zero the usage |
| `DELETE /access-keys/<id>` | Delete |

Values: `traffic` = `"20G"` (decimal), `"20GiB"`, bytes, or `"unlimited"`; `{"limit":{"bytes":N}}` also works.
`expires` (counted from now) = `"30d"`, `"12h"`, `"2w"`, `"1m"` (month), `"1y"`, `"never"` or a date; `expiresOn` = `"2026-12-31"` or `"2026-12-31 18:00"` (server time);
`expiresAfterFirstConnection` = `"30d"`.

## Operate

- Logs: `journalctl -u outline-panel -f`
- Settings: `vi /opt/outline/panel/config.json`, then `systemctl restart outline-panel-net outline-panel`
- Files: `/opt/outline/panel/` (`panel.py`, `config.json`, `state.json`), `/opt/outline/guard/`, `/opt/outline/access.txt`
- Services: `outline-panel`, and `outline-panel-net` (restores the interface and blocks at boot, before Docker)
- Automatic updates are off: the installer removes Watchtower, because a new image may not match the patched proxy.

### Running the installer again

- Keys, usage and limits are kept.
- The API secret and certificate change, so paste the new line into Outline Manager.
- Pass the same `--api-port` and `--keys-port` (and `--hostname`, if you used it).
- One additional key is created on every run; delete it if you do not need it.

## Troubleshooting

**`OSError: [Errno 98] Address already in use`** at "Waiting for key panel": another program holds the API port.
Find it with `ss -ltnp 'sport = :11111'` (use your port), then stop it or run the installer with another `--api-port`.

## Limits

- Devices behind the same public IP count as one device; IPv6 is grouped by /64.
- "Handshake" = last traffic (Shadowsocks has no handshake).
- IPv6-only destinations are not reachable through keys.
- The inner address pool is `10.250.0.0/16`. If your machine already routes it, set `EGRESS_POOL` to another private /16.
