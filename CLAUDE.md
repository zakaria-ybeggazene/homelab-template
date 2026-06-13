# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A personal homelab running on Windows 11 / WSL2 Ubuntu 24.04. All services run as Docker Compose stacks managed from `~/homelab`. The stack is designed to be portable to a VPS with minimal changes.

## Common commands

All commands run inside WSL2 unless noted.

```bash
# Start/stop a specific stack
cd docker/traefik && docker compose up -d
cd docker/traefik && docker compose down

# Follow logs for a container
docker logs -f traefik

# Check all running containers
docker ps

# Restart the full homelab after changes
docker compose -f docker/traefik/docker-compose.yml restart

# Run the backup script (requires RESTIC_* and AWS_* env vars)
bash scripts/backup.sh

# Regenerate Traefik dashboard password hash
echo $(htpasswd -nbB admin 'yourpassword') | sed -e s/\\$/\\$\\$/g
```

On the **Windows host**, the startup script re-runs portproxy after WSL2 restarts:
```powershell
# Run as Administrator
powershell -File scripts/wsl-startup.ps1
```

## Repository layout

```
docker/          # Infrastructure components (Traefik, CrowdSec, Watchtower, ddns-updater, WireGuard, CoreDNS)
services/        # User-facing services (Ghost, Actual Budget, Stirling PDF, website)
scripts/         # bootstrap.sh, backup.sh, wsl-startup.ps1
docs/            # Architecture diagram, setup notes, blog post
```

Each subdirectory has its own `docker-compose.yml` and a `.env` file (gitignored — copy from `.env.example` to create).

## Architecture

### Network topology

Two traffic paths exist:

1. **Public path** — `blog.example.com` is Cloudflare-proxied (orange cloud). Browser → Cloudflare edge → home IP → Traefik → Ghost.
2. **Private path** — all other subdomains are DNS-only (grey cloud). Accessible only through the WireGuard VPN tunnel. Traffic never passes through Cloudflare beyond the DNS lookup.

### Networking layers (home setup)

```
Internet
  → home router router (port-forwards TCP 80/443 and UDP 51820 to Windows host)
  → Windows 11 (netsh portproxy relays TCP 80/443 → WSL2 eth0 IP)
  → WSL2 Ubuntu 24.04
  → Docker `proxy` network
  → Traefik (single ingress for all HTTPS)
  → individual service containers
```

WireGuard runs **natively on Windows** (not in Docker) because `netsh portproxy` is TCP-only and cannot relay UDP 51820. The `docker/wireguard/` compose file is for a future VPS migration where portproxy isn't needed.

### Key architectural constraints

- **WSL2 NAT mode** (not mirrored) is required — mirrored mode breaks VS Code Remote-WSL. This means the WSL2 eth0 IP changes on every restart, which is why `wsl-startup.ps1` re-detects it on each boot using `ip route get 1.1.1.1` (the `src` address is always eth0, never a Docker bridge).
- **Single-hop portproxy** — the relay targets WSL2 eth0 directly. An earlier double-relay via `127.0.0.1` corrupted TLS records and caused Cloudflare 525 errors.
- **`proxy` Docker network** — all containers must join this external network to be reachable by Traefik. Create it once: `docker network create proxy`.
- **Cloudflare trusted IPs** — Traefik's `forwardedHeaders.trustedIPs` includes Cloudflare's published IP ranges so that CrowdSec and rate limiting see real client IPs, not Cloudflare edge IPs.

### Traefik middleware chains

Defined in `docker/traefik/config/dynamic/middlewares.yml`:
- `public-chain` — secure headers + 20 req/s rate limit + 10 MB body limit + CrowdSec bouncer (used by Ghost public blog)
- `admin-chain` — secure headers + 5 req/s rate limit + 10 MB body limit, no CrowdSec bouncer (used by Ghost `/ghost` admin path)
- `vpn-chain` — secure headers + 10 MB body limit, no rate limiter (used by VPN-only services like Actual Budget)
- `vpn-pdf-chain` — secure headers + 100 MB body limit (used by Stirling PDF; real PDFs exceed 10 MB)
- `secure-headers` — standalone headers middleware

Static routers (www redirect) are defined in `docker/traefik/config/dynamic/routers.yml`.

### Adding a new service

1. Create `services/<name>/docker-compose.yml` with `restart: unless-stopped` and the `proxy` network (external).
2. Add Traefik labels: `traefik.enable=true`, router rule, entrypoint, middleware chain, and service port.
   - Public services: `entrypoints=websecure`, `middlewares=public-chain@file`
   - VPN-only services: `entrypoints=internal`, `middlewares=vpn-chain@file` (or `vpn-pdf-chain@file` if large uploads needed)
3. Add a grey-cloud DNS A record in Cloudflare pointing to the home IP (ddns-updater will keep it current).
4. `docker compose up -d` from the service directory.

VPN-only services are accessible at `https://<subdomain>.example.com:8443` when connected to WireGuard.

> **Windows PC access:** The Windows machine is the WireGuard server, not a client — it doesn't use CoreDNS. For each new VPN-only service, add a line to `C:\Windows\System32\drivers\etc\hosts` (as Administrator):
> ```
> 127.0.0.1   newapp.example.com
> ```
> This routes requests through the loopback → portproxy → WSL2:8443 → Traefik. VPN clients and Docker containers are unaffected.

### Secrets management

All secrets live in `.env` files (gitignored). Every directory with secrets has a `.env.example` showing required keys. The single Cloudflare API token (Zone DNS Edit + Zone Read, scoped to `example.com`) is shared by both Traefik (for Let's Encrypt DNS-01 challenge) and ddns-updater.

### Backup

`scripts/backup.sh` uses restic to snapshot named Docker volumes to S3. Requires `RESTIC_REPOSITORY`, `RESTIC_PASSWORD`, `AWS_ACCESS_KEY_ID`, and `AWS_SECRET_ACCESS_KEY` as environment variables. Retention: 30 daily + 12 monthly snapshots.
