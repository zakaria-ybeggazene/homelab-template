# Homelab

Personal home server running Docker services on Windows 11 / WSL2 Ubuntu 24.04.

## Quick start (clone onto a new machine / VPS)

```bash
git clone https://github.com/<you>/homelab-template.git ~/homelab
cd ~/homelab
bash scripts/bootstrap.sh
```

## Architecture

See [docs/architecture.svg](docs/architecture.svg) for a full diagram and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for a detailed writeup.

### Infrastructure

| Service | Role | Notes |
|---|---|---|
| **Traefik v3** | Reverse proxy, TLS termination | Wildcard Let's Encrypt cert via Cloudflare DNS challenge |
| **CrowdSec** | Intrusion detection / IP banning | Bouncer runs as Traefik middleware |
| **Watchtower** | Automatic Docker image updates | Nightly pulls |
| **ddns-updater** | Dynamic DNS | Keeps Cloudflare A records in sync with home IP |
| **WireGuard** | VPN | Runs natively on Windows 11 (not Docker) — see [docker/wireguard/README.md](docker/wireguard/README.md) |

### Services

| Service | URL | Access |
|---|---|---|
| **Ghost** | `blog.example.com` | Public (Cloudflare proxied) |
| **Actual Budget** | `finance.example.com:8443` | VPN only |
| **Stirling PDF** | `docs.example.com:8443` | VPN only |
| **Personal website** | `example.com` | Public |
| **www redirect** | `www.example.com` → `blog.example.com` | Public |

## Repository layout

```
docker/          # one subdirectory per infrastructure component
services/        # one subdirectory per user-facing service
scripts/         # bootstrap, backup, Windows startup
docs/            # architecture diagram, setup notes, blog post
```

## Setup guide

See [docs/HOMELAB_SETUP.md](docs/HOMELAB_SETUP.md) for the full step-by-step installation guide.
