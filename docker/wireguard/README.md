# WireGuard (wg-easy)

## Status: inactive on the home setup — runs natively on Windows 11

### Why not Docker here

`netsh portproxy` (the bridge that forwards inbound ports from Windows to WSL2) is
TCP-only. WireGuard speaks UDP 51820, which portproxy cannot relay. Running the
container in WSL2 means the VPN port is unreachable from the internet.

The workaround for the home setup is to install the [native Windows WireGuard
client](https://www.wireguard.com/install/) and configure it as a server directly on
Windows, bypassing WSL2 entirely. The tunnel config lives on the Windows host, not in
this repo.

### What this directory is for

This `docker-compose.yml` is the target configuration for a **VPS migration**. On a
VPS (direct Linux host, no portproxy needed), `wg-easy` drops straight in:

```bash
cd docker/wireguard
cp .env.example .env   # fill in WG_HOST, PASSWORD_HASH, etc.
docker compose up -d
```

The web UI will be available at `vpn.example.com` via Traefik once the container
is running.

### Runtime data

Peer configs and keys are stored in the `wg-easy-data` Docker volume — not in this
directory. The `config/` path is gitignored.
