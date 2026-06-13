# Home Server Setup Guide

## Windows 11 + WSL2 + Docker + Traefik + WireGuard

**Author:** _Your Name_  
**Last updated:** _2026-05_  
**Stack:** Windows 11 · WSL2 Ubuntu 24.04 LTS · Docker Engine · Traefik v3 · WireGuard · CrowdSec · Cloudflare DNS

---

## Table of Contents

1. [Overview & Architecture](#overview--architecture)
2. [Part 1 — Cloudflare: Domain Registration & API Token](#part-1--cloudflare-domain-registration--api-token)
3. [Part 2 — WSL2 Configuration](#part-2--wsl2-configuration)
4. [Part 3 — Docker Engine Installation](#part-3--docker-engine-installation)
5. [Part 4 — Windows Auto-Start on Boot](#part-4--windows-auto-start-on-boot)
6. [Part 5 — Project Structure & Git Repository](#part-5--project-structure--git-repository)
7. [Part 6 — Core: Traefik v3 (Reverse Proxy + TLS)](#part-6--core-traefik-v3-reverse-proxy--tls)
8. [Part 7 — Core: DDNS Updater](#part-7--core-ddns-updater)
9. [Part 8 — Core: WireGuard VPN](#part-8--core-wireguard-vpn)
10. [Part 9 — Security: CrowdSec](#part-9--security-crowdsec)
11. [Part 10 — Core: Watchtower (Auto-updates)](#part-10--core-watchtower-auto-updates)
12. [Part 11 — First Service: Personal Website](#part-11--first-service-personal-website)
13. [Part 12 — home router Router: Port Forwarding](#part-12--bbox-router-port-forwarding)
14. [Part 13 — Validation & Testing](#part-13--validation--testing)
15. [Part 14 — Pattern: Adding a New Service](#part-14--pattern-adding-a-new-service)
16. [Part 15 — Backup Strategy](#part-15--backup-strategy)
17. [Part 16 — VPN-Only Isolation: The Internal Entrypoint](#part-16--vpn-only-isolation-the-internal-entrypoint)
18. [Part 17 — Split DNS: CoreDNS for VPN Clients](#part-17--split-dns-coredns-for-vpn-clients)
19. [Part 18 — Stirling PDF (VPN-only) + www Redirect](#part-18--stirling-pdf-vpn-only--www-redirect)
20. [Appendix A — VPS Migration](#appendix-a--vps-migration)
21. [Appendix B — Troubleshooting](#appendix-b--troubleshooting)

---

## Overview & Architecture

```
Internet
   │
   │  DNS lookup: *.yourdomain.com → <your home IP>   (Cloudflare DNS-only, no proxy)
   │  DDNS: ddns-updater container keeps A record current when home IP changes
   │
   ├─── HTTPS :443 ──────────────────────────────────────────────────────────┐
   │                                                                          │
   └─── WireGuard UDP :51820 ─────────────────────────────┐                 │
                                                            │                 │
                                              home router Router   │                 │
                                           (NAT/PAT rules)  │                 │
                                                            │                 │
                                         Windows 11 Host    │                 │
                                      ┌─ WSL2 Ubuntu 24.04 ─┼─────────────── ┤
                                      │                      │                │
                                      │  ┌──────────────┐   │   ┌─────────┐  │
                                      │  │  WireGuard   │◄──┘   │ Traefik │◄─┘
                                      │  │  :51820/udp  │       │ :80/:443│
                                      │  └──────┬───────┘       └────┬────┘
                                      │         │ (VPN tunnel)       │ (routes by subdomain)
                                      │         ▼                    ▼
                                      │  ┌─────────────────────────────────────────────┐
                                      │  │           Docker proxy network               │
                                      │  │                                              │
                                      │  │  [website]  [jellyfin]  [immich]  [...]     │
                                      │  │                                              │
                                      │  │  [crowdsec] [watchtower] [ddns-updater]     │
                                      │  └─────────────────────────────────────────────┘
                                      └────────────────────────────────────────────────────
```

**Design principles:**

- All services in Docker Compose — identical setup on home server and future VPS
- Traefik as the single ingress: wildcard TLS cert, subdomain-based routing
- Two entrypoints: `:443` for public services, `:8443` (VPN-only) for private/admin services — see Part 16
- Cloudflare for DNS only — traffic is end-to-end encrypted, Cloudflare never sees content
- Secrets in `.env` files, never committed to git

> **A note on "grey-cloud = private":** It's tempting to think that a grey-cloud (DNS-only) Cloudflare record keeps a service private. It doesn't. Grey-cloud just means Cloudflare doesn't proxy the traffic — the record still resolves to your public home IP, which the router port-forwards to Traefik. Anyone who knows the subdomain can reach the service. True VPN isolation requires network-level enforcement — which is why we use a separate Traefik entrypoint on port 8443 that the router never exposes. See Part 16.

**Placeholders used throughout this guide — replace everywhere:**

| Placeholder           | Replace with                             |
| --------------------- | ---------------------------------------- |
| `yourdomain.com`      | Your actual domain (e.g. `smith.com`)    |
| `firstname`           | Your first name subdomain (e.g. `john`)  |
| `your@email.com`      | Your real email (used for Let's Encrypt) |
| `YOUR_CF_ZONE_ID`     | Cloudflare Zone ID (found in dashboard)  |
| `YOUR_CF_API_TOKEN`   | Cloudflare API token (created in Part 1) |
| `YourWindowsUsername` | Your Windows login username              |

---

## Part 1 — Cloudflare: Domain Registration & API Token

### 1.1 Create a Cloudflare account

Go to [cloudflare.com](https://cloudflare.com) and create a free account.

### 1.2 Register your domain

1. In the Cloudflare dashboard, click **Domain Registration** → **Register Domains**
2. Search for `yourdomain.com`
3. Purchase it (Cloudflare sells at wholesale cost, no markup)
4. Your domain automatically appears in your account with Cloudflare as both registrar and nameserver — no NS delegation step needed

### 1.3 Configure initial DNS records

Once the domain is registered, go to **DNS** → **Records** and ensure you have:

| Type | Name             | Content                 | Proxy status | TTL  |
| ---- | ---------------- | ----------------------- | ------------ | ---- |
| A    | `yourdomain.com` | `1.2.3.4` (placeholder) | DNS only 🔘  | Auto |
| A    | `*`              | `1.2.3.4` (placeholder) | DNS only 🔘  | Auto |

> **Critical:** The proxy toggle must show the **grey cloud** (DNS only), never the orange cloud.  
> The `1.2.3.4` value is a placeholder — the DDNS updater container will overwrite it with your real IP automatically.

### 1.4 Note your Zone ID

In the Cloudflare dashboard, click on your domain. In the right sidebar under **API**, copy the **Zone ID**. Save it — you'll need it for the DDNS updater config.

### 1.5 Create a scoped API token

This token is used by both Traefik (for Let's Encrypt DNS challenge) and the DDNS updater.

1. Go to **My Profile** → **API Tokens** → **Create Token**
2. Click **Use template** next to **Edit zone DNS**
3. Configure:
   - **Token name:** `homelab-dns-token`
   - **Permissions:** `Zone / DNS / Edit` (pre-filled)
   - Add permission: `Zone / Zone / Read`
   - **Zone Resources:** Include → Specific zone → `yourdomain.com`
4. Click **Continue to summary** → **Create Token**
5. **Copy the token now** — it is shown only once. Store it in your password manager.

### 1.6 Cloudflare proxy split and SSL hardening (return here after Part 11)

> **Come back to this section** once Traefik is serving your blog (after Parts 11 and 12). You need the origin certificate working before making this change.

The initial setup keeps all DNS records as grey cloud (DNS-only). Once your blog is live, flip that one subdomain from grey cloud to orange cloud (Cloudflare-proxied):

1. In Cloudflare DNS → Records, find the `A` record for your blog's subdomain (e.g. `firstname`)
2. Click the grey cloud icon to toggle it orange. Click **Save**.

Leave every other record grey cloud. This one toggle is the entire "proxy split."

**Why orange cloud for the blog?** Cloudflare's proxy absorbs volumetric DDoS traffic, caches static assets at the edge, and hides your home IP from the public. Blog content is public anyway, so there is no privacy cost to running it through Cloudflare.

**Why grey cloud for everything else?** Private services must stay end-to-end encrypted between your device and your home server. Grey cloud means Cloudflare steps out after the DNS lookup — it never sees the traffic. Note: grey-cloud alone does not make a service private. Any subdomain still resolves to your public IP, and the router still forwards it to Traefik. True isolation requires a port the router never forwards — that is the `internal` entrypoint on port 8443 covered in Part 16.

After switching the blog to orange cloud, configure the SSL/TLS settings in Cloudflare:

1. **SSL/TLS → Overview → Encryption mode: Full (strict)**  
   Cloudflare connects to your origin over HTTPS and validates the Let's Encrypt certificate Traefik serves. Full (strict) is the only correct choice: Flexible sends traffic to the origin over plain HTTP (creating a redirect loop and an insecure hop); Full without strict skips certificate validation.

2. **SSL/TLS → Edge Certificates → Always Use HTTPS: On**  
   Upgrades any plain-HTTP request to HTTPS at Cloudflare's edge before it reaches your origin.

3. **SSL/TLS → Edge Certificates → Minimum TLS Version: TLS 1.2**  
   Matches the TLS 1.2 minimum you will enforce at the Traefik level (Part 6).

> These settings are zone-wide but only affect proxied traffic. Grey-cloud subdomains are untouched by Cloudflare's edge; the settings are effectively scoped to your blog alone.

---

## Part 2 — WSL2 Configuration

You already have a clean Ubuntu 24.04 LTS WSL2 instance. Run all commands below inside WSL2 unless marked **[Windows]**.

### 2.1 Configure WSL2 networking — NAT mode (the default)

**[Windows]** The first instinct is to enable WSL2's mirrored networking mode. Mirrored mode makes WSL2 share Windows' network interfaces directly — ports bound inside WSL2 appear on the Windows IP automatically, no manual bridging needed. It sounds cleaner. Do not use it.

Mirrored mode breaks VS Code's Remote-WSL extension. Remote-WSL relies on the shared loopback to reach into WSL2, and mirrored mode's interface-sharing changes that behavior. After enabling it, opening a WSL2 window inside VS Code stops working. If you develop in WSL2, this is an immediate hard stop.

The default NAT mode is the right choice. Leave it alone.

Create or edit `C:\Users\YourWindowsUsername\.wslconfig`:

```ini
[wsl2]
memory=6GB
processors=4
localhostForwarding=true
# networkingMode=mirrored  ← do NOT set this; it breaks VS Code Remote-WSL
```

> **Note:** Adjust `memory` and `processors` based on your machine's specs. A safe rule: leave at least 4GB free for Windows.  
> `localhostForwarding=true` is the default — it lets you reach WSL2 ports from Windows via `localhost`, which is useful for local testing.

**The trade-off of NAT mode:** WSL2 gets its own internal IP on a virtual switch, and that IP changes on every restart. Inbound traffic from the internet cannot reach WSL2 automatically — you need a startup script that detects the current WSL2 IP and rebuilds the `netsh portproxy` forwarding rules each boot. Part 4 covers exactly this.

After creating the file, restart WSL completely:

```powershell
# [Windows] PowerShell — shutdown all WSL instances
wsl --shutdown
# Then reopen your Ubuntu terminal
```

### 2.2 Enable systemd in WSL2

Inside WSL2, edit (or create) `/etc/wsl.conf`:

```bash
sudo nano /etc/wsl.conf
```

Paste the following:

```ini
[boot]
systemd=true

[network]
hostname=homelab
generateResolvConf=true

[user]
default=your-ubuntu-username
```

> Replace `your-ubuntu-username` with the username you use in WSL2 (run `whoami` to check).

Restart WSL again for systemd to activate:

```powershell
# [Windows] PowerShell
wsl --shutdown
```

Reopen Ubuntu. Verify systemd is running:

```bash
systemctl --no-pager status
# Should show: State: running
```

### 2.3 Limit systemd journal size

By default systemd's journal can grow large. Cap it:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
sudo tee /etc/systemd/journald.conf.d/00-size-limit.conf << 'EOF'
[Journal]
SystemMaxUse=200M
RuntimeMaxUse=50M
EOF

sudo systemctl restart systemd-journald
```

### 2.4 Update and install base packages

```bash
sudo apt-get update && sudo apt-get upgrade -y

sudo apt-get install -y \
  curl \
  wget \
  git \
  nano \
  htop \
  ca-certificates \
  gnupg \
  lsb-release \
  apache2-utils \
  jq \
  unzip \
  net-tools
```

### 2.5 Configure Git identity

```bash
git config --global user.name "Your Name"
git config --global user.email "your@email.com"
git config --global init.defaultBranch main
git config --global pull.rebase false
```

---

## Part 3 — Docker Engine Installation

> Install Docker Engine directly in WSL2 — **not** Docker Desktop.

### 3.1 Remove any old Docker packages

```bash
sudo apt-get remove -y \
  docker \
  docker-engine \
  docker.io \
  containerd \
  runc \
  docker-compose \
  docker-doc \
  podman-docker \
  2>/dev/null || true
```

### 3.2 Add Docker's official apt repository

```bash
# Add Docker's GPG key
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
  sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg

# Add the repository
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

sudo apt-get update
```

### 3.3 Install Docker Engine and Compose

```bash
sudo apt-get install -y \
  docker-ce \
  docker-ce-cli \
  containerd.io \
  docker-buildx-plugin \
  docker-compose-plugin
```

### 3.4 Post-installation setup

```bash
# Add your user to the docker group (avoids needing sudo for every docker command)
sudo usermod -aG docker $USER

# Enable Docker to start automatically with systemd
sudo systemctl enable docker
sudo systemctl enable containerd

# Start Docker now
sudo systemctl start docker
```

> Log out of WSL and back in for the group membership to take effect, or run `newgrp docker` to apply it in the current session.

### 3.5 Configure Docker daemon

```bash
sudo nano /etc/docker/daemon.json
```

```json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  },
  "features": {
    "containerd-snapshotter": true
  }
}
```

```bash
sudo systemctl restart docker
```

### 3.6 Verify installation

```bash
docker version
docker compose version
# Run a test container
docker run --rm hello-world
```

---

## Part 4 — Windows Auto-Start on Boot

WSL2 with systemd does not start automatically when Windows boots. In NAT mode (Part 2.1), a simple "start WSL" task is not enough either: WSL2's internal IP changes on every restart, so the `netsh portproxy` rules that forward internet traffic into WSL2 need to be rebuilt each time. The startup script does both jobs.

### 4.1 The startup script (wsl-startup.ps1)

The script `scripts/wsl-startup.ps1` is already in the repo. It runs at login with administrator rights and performs these steps in order:

1. **Boots WSL2** and waits until the network interface is up.
2. **Detects the current eth0 IP** using `ip route get 1.1.1.1`. The source address of the default route is always eth0 — it is never a Docker bridge (`docker0`, `br-*`). Using `hostname -I` is unreliable here because it returns all IPs including Docker bridges.
3. **Rebuilds portproxy rules** targeting the eth0 IP directly — a single relay for TCP 80, 443, and 8443. A previous version relayed via `127.0.0.1` and WSL2's localhost forwarding (a double relay). That worked at the HTTP level but silently corrupted TLS records, causing Cloudflare 525 errors and Firefox "authenticity could not be verified" failures. Pointing portproxy straight at the eth0 IP fixed it.
4. **Sets Windows Firewall rules** (idempotent): open TCP 80, 443, and UDP 51820; restrict TCP 8443 to the WireGuard subnet (10.8.0.0/24) and the local LAN (192.168.1.0/24).
5. **Logs every run** to `%USERPROFILE%\wsl-startup.log` using `Out-File`. Write-Host through a pipe fails silently under Task Scheduler and produces no log.

> **A note on the IP detection:** PowerShell's `-match` operator, when run against an array (which is what `wsl` returns when its output spans multiple lines), does NOT populate the `$Matches` capture variable. The script joins the output into a single string with `-join " "` before matching. Without this join the IP detection returns empty silently — every version of the script before v4 had this bug.

### 4.2 Register the script with Task Scheduler

**[Windows]** Copy `scripts/wsl-startup.ps1` to `%USERPROFILE%\wsl-startup.ps1`, then open PowerShell as Administrator and run:

```powershell
$scriptPath = "$env:USERPROFILE\wsl-startup.ps1"
Register-ScheduledTask `
  -TaskName  "WSL2 Homelab Startup" `
  -Action    (New-ScheduledTaskAction -Execute "powershell.exe" `
                -Argument "-NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`"") `
  -Trigger   (New-ScheduledTaskTrigger -AtLogOn) `
  -Settings  (New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries) `
  -Principal (New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Highest -LogonType Interactive) `
  -Force
```

This runs the script hidden at every login, with administrator rights. Because systemd is enabled inside WSL2, Docker starts automatically. Because containers have `restart: unless-stopped`, every service comes back up with no manual action needed.

### 4.2 Keep Windows awake

A home server needs Windows to never sleep. Run this once in PowerShell as Administrator:

```powershell
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
```

Or: Settings → System → Power → Sleep → **Never** (on AC power).

---

## Part 5 — Project Structure & Git Repository

### 5.1 Create the project directory structure

All commands in WSL2:

```bash
# Base directory in your home folder
mkdir -p ~/homelab

cd ~/homelab

# Core infrastructure services
mkdir -p docker/traefik/config/dynamic
mkdir -p docker/ddns-updater/config
mkdir -p docker/wireguard
mkdir -p docker/crowdsec
mkdir -p docker/watchtower

# Application services
mkdir -p services/website/html
mkdir -p services/website/config

# Scripts and docs
mkdir -p scripts
mkdir -p docs
```

Final structure:

```
~/homelab/
├── README.md
├── CLAUDE.md
├── docs/
│   ├── ARCHITECTURE.md
│   └── HOMELAB_SETUP.md      ← this file
├── .gitignore
├── docker/                   ← core infrastructure (always running)
│   ├── traefik/
│   │   ├── docker-compose.yml
│   │   ├── .env
│   │   ├── .env.example
│   │   └── config/
│   │       ├── traefik.yml
│   │       └── dynamic/
│   │           └── middlewares.yml
│   ├── ddns-updater/
│   │   ├── docker-compose.yml
│   │   ├── .env
│   │   ├── .env.example
│   │   └── config/
│   │       └── config.json
│   ├── wireguard/
│   │   ├── docker-compose.yml
│   │   ├── .env
│   │   └── .env.example
│   ├── crowdsec/
│   │   ├── docker-compose.yml
│   │   ├── .env
│   │   ├── .env.example
│   │   └── acquis.yaml
│   └── watchtower/
│       ├── docker-compose.yml
│       ├── .env
│       └── .env.example
├── services/                 ← actual hosted services (add one per service)
│   └── website/
│       ├── docker-compose.yml
│       ├── .env.example
│       └── html/
│           └── index.html
└── scripts/
    ├── bootstrap.sh
    └── backup.sh
```

### 5.2 Create .gitignore

```bash
cat > ~/homelab/.gitignore << 'EOF'
# --- Secrets: never commit these ---
**/.env
!**/.env.example

# --- Let's Encrypt (stored in Docker volumes, not files) ---
**/acme.json

# --- Runtime data (Docker volumes handle these) ---
**/data/
**/db/
**/config/data/

# --- DDNS config contains API token ---
docker/ddns-updater/config/config.json

# --- WireGuard runtime keys ---
docker/wireguard/config/

# --- CrowdSec runtime DB ---
docker/crowdsec/db/

# --- OS files ---
.DS_Store
Thumbs.db
*.swp
*.swo

# --- Logs ---
*.log
EOF
```

> **Important:** The DDNS updater config (`config.json`) is gitignored because it contains your API token. A `config.json.example` file will be committed instead.

### 5.3 Create README

````bash
cat > ~/homelab/README.md << 'EOF'
# Homelab

Personal home server running Docker services on Windows 11 / WSL2 Ubuntu 24.04.

## Quick start (clone onto a new machine / VPS)

```bash
git clone https://github.com/yourusername/homelab.git ~/homelab
cd ~/homelab
bash scripts/bootstrap.sh
````

## Architecture

- **Traefik v3** — reverse proxy, TLS termination, wildcard Let's Encrypt cert
- **WireGuard** — VPN for private services
- **CrowdSec** — intrusion detection / IP banning
- **Watchtower** — automatic Docker image updates
- **ddns-updater** — keeps Cloudflare DNS in sync with dynamic home IP

## Adding a new service

1. Create `services/<name>/docker-compose.yml` with `restart: unless-stopped` and the external `proxy` network.
2. Add Traefik labels: `traefik.enable=true`, a router rule, an entrypoint, a middleware chain, and the service port.
   - Public services: `entrypoints=websecure`, `middlewares=public-chain@file`
   - VPN-only services: `entrypoints=internal`, `middlewares=vpn-chain@file` (use `vpn-pdf-chain@file` for large uploads)
3. Add a grey-cloud DNS A record in Cloudflare pointing at the home IP (ddns-updater keeps it current).
4. Run `docker compose up -d` from the service directory.

VPN-only services are reachable at `https://<subdomain>.example.com:8443` while connected to WireGuard.

> **Windows PC access:** The Windows machine is the WireGuard server, not a client — it doesn't use CoreDNS. For each new VPN-only service, add a line to `C:\Windows\System32\drivers\etc\hosts` (as Administrator):
>
>     127.0.0.1   newapp.example.com
>
> This routes requests through the loopback → portproxy → WSL2:8443 → Traefik. VPN clients and Docker containers are unaffected.

## Setup guide

See [HOMELAB_SETUP.md](HOMELAB_SETUP.md) for the full step-by-step installation guide.
EOF

````

### 5.4 Initialise local git repository

```bash
cd ~/homelab
git init
git add .gitignore README.md
git commit -m "chore: initial repo structure"
````

### 5.5 Create GitHub private repository and push

**Option A — via GitHub CLI (recommended):**

```bash
# Install GitHub CLI
curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | \
  sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] \
  https://cli.github.com/packages stable main" | \
  sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
sudo apt-get update && sudo apt-get install -y gh

# Authenticate
gh auth login
# Choose: GitHub.com → HTTPS → Yes → Login with a web browser

# Create private repo and push
cd ~/homelab
gh repo create homelab --private --source=. --push
```

**Option B — manually:**

1. Go to github.com → New repository → Name: `homelab` → Private → Create
2. In WSL2:

```bash
cd ~/homelab
git remote add origin https://github.com/yourusername/homelab.git
git branch -M main
git push -u origin main
```

---

## Part 6 — Core: Traefik v3 (Reverse Proxy + TLS)

Traefik is the first container to deploy. It creates the shared Docker network, manages TLS certificates, and routes all HTTP/S traffic to the right service by subdomain.

### 6.1 Create the shared Docker network

All services communicate through this network. Create it once:

```bash
docker network create proxy
```

This is an external network — it exists independently of any Compose file.

### 6.2 Traefik static configuration

```bash
cat > ~/homelab/docker/traefik/config/traefik.yml << 'EOF'
# Traefik v3 static configuration

api:
  dashboard: true
  insecure: false

log:
  level: INFO
  filePath: "/var/log/traefik/traefik.log"

accessLog:
  filePath: "/var/log/traefik/access.log"
  bufferingSize: 100
  filters:
    statusCodes:
      - "400-599"

entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true
    # Trust Cloudflare's IP ranges so Traefik reads real client IPs
    # from X-Forwarded-For / CF-Connecting-IP headers.
    # Without this, every request through the Cloudflare proxy looks
    # like it came from a Cloudflare edge IP — CrowdSec would ban
    # Cloudflare instead of real attackers, and per-IP rate limiting
    # becomes meaningless.
    # Source: https://www.cloudflare.com/ips/ — update if ranges change.
    forwardedHeaders:
      trustedIPs: &cloudflareIPs
        - "173.245.48.0/20"
        - "103.21.244.0/22"
        - "103.22.200.0/22"
        - "103.31.4.0/22"
        - "141.101.64.0/18"
        - "108.162.192.0/18"
        - "190.93.240.0/20"
        - "188.114.96.0/20"
        - "197.234.240.0/22"
        - "198.41.128.0/17"
        - "162.158.0.0/15"
        - "104.16.0.0/13"
        - "104.24.0.0/14"
        - "172.64.0.0/13"
        - "131.0.72.0/22"
        - "2400:cb00::/32"
        - "2606:4700::/32"
        - "2803:f800::/32"
        - "2405:b500::/32"
        - "2405:8100::/32"
        - "2a06:98c0::/29"
        - "2c0f:f248::/32"
    transport:
      respondingTimeouts:
        readTimeout: "30s"
        writeTimeout: "30s"
        idleTimeout: "120s"

  websecure:
    address: ":443"
    http:
      tls:
        certResolver: letsencrypt
        domains:
          - main: "yourdomain.com"       # CHANGE THIS
            sans:
              - "*.yourdomain.com"       # CHANGE THIS
    forwardedHeaders:
      trustedIPs: *cloudflareIPs         # reuse the same list via YAML anchor
    transport:
      respondingTimeouts:
        readTimeout: "30s"
        writeTimeout: "30s"
        idleTimeout: "120s"

  # VPN-only entrypoint — private and admin services (see Part 16).
  # The router forwards :443 from the internet but NOT :8443.
  # A Windows Firewall rule further restricts :8443 to the WireGuard
  # subnet (10.8.0.0/24) and the local LAN.
  internal:
    address: ":8443"
    http:
      tls:
        certResolver: letsencrypt
        domains:
          - main: "yourdomain.com"       # CHANGE THIS
            sans:
              - "*.yourdomain.com"       # CHANGE THIS

certificatesResolvers:
  letsencrypt:
    acme:
      email: "your@email.com"            # CHANGE THIS
      storage: "/letsencrypt/acme.json"
      dnsChallenge:
        provider: cloudflare
        resolvers:
          - "1.1.1.1:53"
          - "8.8.8.8:53"
        delayBeforeCheck: "10"

providers:
  docker:
    exposedByDefault: false
    network: proxy
  file:
    directory: "/etc/traefik/dynamic"
    watch: true
EOF
```

> **Edit this file** and replace `yourdomain.com` and `your@email.com` with your real values.
>
> **Why `forwardedHeaders.trustedIPs`?** When the blog subdomain is proxied through Cloudflare (Part 1.6), every request arrives from a Cloudflare edge IP, not from the real visitor. Trusting Cloudflare's published ranges lets Traefik read the actual client IP from the `CF-Connecting-IP` / `X-Forwarded-For` header Cloudflare injects. Without it, CrowdSec would ban Cloudflare's edge IPs and per-IP rate limiting would be ineffective. The YAML anchor (`&cloudflareIPs` / `*cloudflareIPs`) avoids duplicating the list across the two entry points.

### 6.3 Traefik dynamic configuration (middlewares)

```bash
cat > ~/homelab/docker/traefik/config/dynamic/middlewares.yml << 'EOF'
http:
  middlewares:

    # Security headers applied to all public services
    secure-headers:
      headers:
        stsSeconds: 31536000
        stsIncludeSubdomains: true
        stsPreload: true
        forceSTSHeader: true
        contentTypeNosniff: true
        browserXssFilter: true
        referrerPolicy: "strict-origin-when-cross-origin"
        customFrameOptionsValue: "SAMEORIGIN"
        permissionsPolicy: "camera=(), microphone=(), geolocation=()"

    # Rate limiting — 100 req/s average, burst of 200
    rate-limit:
      rateLimit:
        average: 100
        burst: 200
        period: "1s"

    # CrowdSec bouncer — blocks banned IPs (deployed in Part 9)
    # This middleware is defined here so Traefik loads it at startup;
    # the bouncer container must be running for it to actually work.
    crowdsec-bouncer:
      forwardAuth:
        address: "http://crowdsec-bouncer:8080/api/v1/forwardAuth"
        trustForwardHeader: true

    # Combination middleware for public services
    public-chain:
      chain:
        middlewares:
          - secure-headers
          - rate-limit
          - crowdsec-bouncer
EOF
```

### 6.4 Generate Traefik dashboard credentials

The Traefik dashboard is password-protected with HTTP Basic Auth. Generate a bcrypt hash:

```bash
# Replace 'admin' with your chosen username and 'your_password' with a strong password
htpasswd -nbB admin "your_password"
# Output example: admin:$2y$05$LDkE4VQNzCVBFd.Vo3TGSuVm4K/AgPvs8ZHpVe7r8VJmL4J5GDDqK
```

> You will need this output in the next step. Keep the full string including the username prefix.

### 6.5 Traefik environment file

```bash
cat > ~/homelab/docker/traefik/.env.example << 'EOF'
# Cloudflare API token (Zone:DNS:Edit + Zone:Zone:Read for yourdomain.com)
CF_DNS_API_TOKEN=your_cloudflare_api_token_here

# Traefik dashboard basic auth (generated with htpasswd -nbB)
# Escape each $ with $$ in this file
TRAEFIK_DASHBOARD_AUTH=admin:$$2y$$05$$replace_with_your_hash_here
EOF
```

Now create the actual `.env` (this one is gitignored):

```bash
cp ~/homelab/docker/traefik/.env.example ~/homelab/docker/traefik/.env
nano ~/homelab/docker/traefik/.env
```

Fill in:

1. `CF_DNS_API_TOKEN` — the Cloudflare API token from Part 1.5
2. `TRAEFIK_DASHBOARD_AUTH` — the `htpasswd` output from 6.4, with every `$` doubled to `$$`

Example (the `$$` escaping is critical in Docker Compose env files):

```
TRAEFIK_DASHBOARD_AUTH=admin:$$2y$$05$$LDkE4VQNzCVBFd.Vo3TGSuVm4K/AgPvs8ZHpVe7r8VJmL4J5GDDqK
```

### 6.6 Traefik Docker Compose

```bash
cat > ~/homelab/docker/traefik/docker-compose.yml << 'EOF'
services:
  traefik:
    image: traefik:v3
    container_name: traefik
    restart: unless-stopped
    networks:
      - proxy
    ports:
      - "80:80"
      - "443:443"
      - "8443:8443"    # VPN-only internal entrypoint (see Part 16)
    environment:
      - CF_DNS_API_TOKEN=${CF_DNS_API_TOKEN}
    volumes:
      # Docker socket — read-only for security
      - /var/run/docker.sock:/var/run/docker.sock:ro
      # Static config
      - ./config/traefik.yml:/etc/traefik/traefik.yml:ro
      # Dynamic config directory (watched for changes)
      - ./config/dynamic:/etc/traefik/dynamic:ro
      # Let's Encrypt certificate storage
      - traefik-letsencrypt:/letsencrypt
      # Access logs (shared with CrowdSec for analysis)
      - traefik-logs:/var/log/traefik
    labels:
      - "traefik.enable=true"

      # Dashboard router — VPN-only (internal entrypoint, port 8443)
      # Access: https://traefik.yourdomain.com:8443 while connected to WireGuard
      - "traefik.http.routers.traefik-dashboard.rule=Host(`traefik.yourdomain.com`)"
      - "traefik.http.routers.traefik-dashboard.entrypoints=internal"
      - "traefik.http.routers.traefik-dashboard.service=api@internal"
      - "traefik.http.routers.traefik-dashboard.middlewares=dashboard-auth"

      # Dashboard auth middleware (basic auth)
      - "traefik.http.middlewares.dashboard-auth.basicauth.users=${TRAEFIK_DASHBOARD_AUTH}"

volumes:
  traefik-letsencrypt:
    name: traefik-letsencrypt
  traefik-logs:
    name: traefik-logs

networks:
  proxy:
    external: true
EOF
```

> **Edit the label:** Replace `traefik.yourdomain.com` with your actual domain.

### 6.7 Deploy Traefik

```bash
cd ~/homelab/docker/traefik
docker compose up -d

# Watch startup logs — should see certificate request after ~30 seconds
docker compose logs -f
```

Expected log output after a minute or so:

```
traefik  | time="..." level=info msg="Configuration loaded from file: /etc/traefik/traefik.yml"
traefik  | time="..." level=info msg="Starting certificate renewal job"
traefik  | time="..." level=info msg="Obtained certificate for domain"
```

> **Troubleshooting:** If cert acquisition fails, check that:
>
> - Your Cloudflare API token has the correct permissions (Zone:DNS:Edit)
> - The `CF_DNS_API_TOKEN` in `.env` is correct
> - Your DNS A records exist in Cloudflare (even with placeholder IP is fine)
> - Let's Encrypt rate limits: max 5 certificates per domain per week. If you hit the limit during testing, add `caServer: "https://acme-staging-v02.api.letsencrypt.org/directory"` to the ACME section of `traefik.yml` to use the staging CA.

### 6.8 Commit Traefik config (without secrets)

```bash
cd ~/homelab
git add docker/traefik/config/ docker/traefik/docker-compose.yml docker/traefik/.env.example
git commit -m "feat: add Traefik v3 with Cloudflare DNS-01 wildcard TLS"
git push
```

---

## Part 7 — Core: DDNS Updater

The DDNS updater runs as a Docker container and keeps your Cloudflare A records pointing to your current home IP. It checks every 5 minutes and only calls the API when the IP actually changes.

### 7.1 DDNS config file

```bash
cat > ~/homelab/docker/ddns-updater/config/config.json.example << 'EOF'
{
  "settings": [
    {
      "provider": "cloudflare",
      "zone_identifier": "YOUR_CF_ZONE_ID",
      "domain": "yourdomain.com",
      "host": "@",
      "ttl": 300,
      "proxied": false,
      "token": "YOUR_CF_API_TOKEN"
    },
    {
      "provider": "cloudflare",
      "zone_identifier": "YOUR_CF_ZONE_ID",
      "domain": "yourdomain.com",
      "host": "*",
      "ttl": 300,
      "proxied": false,
      "token": "YOUR_CF_API_TOKEN"
    }
  ]
}
EOF
```

Create the real config (gitignored):

```bash
cp ~/homelab/docker/ddns-updater/config/config.json.example \
   ~/homelab/docker/ddns-updater/config/config.json

nano ~/homelab/docker/ddns-updater/config/config.json
```

Replace:

- `YOUR_CF_ZONE_ID` — your Cloudflare Zone ID from Part 1.4
- `YOUR_CF_API_TOKEN` — your Cloudflare API token from Part 1.5
- `yourdomain.com` — your actual domain

The two entries update both the apex record (`@` = `yourdomain.com`) and the wildcard (`*` = `*.yourdomain.com`).

### 7.2 DDNS Docker Compose

```bash
cat > ~/homelab/docker/ddns-updater/docker-compose.yml << 'EOF'
services:
  ddns-updater:
    image: qmcgaw/ddns-updater:latest
    container_name: ddns-updater
    restart: unless-stopped
    networks:
      - proxy
    volumes:
      - ./config:/updater/data
    environment:
      - PERIOD=5m
      - UPDATE_COOLDOWN_PERIOD=5m
      - PUBLICIP_FETCHERS=all
      - PUBLICIP_HTTP_PROVIDERS=all
      - PUBLICIPV4_HTTP_PROVIDERS=all
      - LOG_LEVEL=info
      - LOG_CALLER=hidden
      - SHOUTRRR_ADDRESSES=
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.ddns.rule=Host(`ddns.yourdomain.com`)"
      - "traefik.http.routers.ddns.entrypoints=websecure"
      - "traefik.http.routers.ddns.middlewares=dashboard-auth@docker"
      - "traefik.http.services.ddns.loadbalancer.server.port=8000"

networks:
  proxy:
    external: true
EOF
```

> Replace `ddns.yourdomain.com` with your actual domain. The ddns-updater has a small web UI showing the current IP and update history.

### 7.3 Deploy DDNS updater

```bash
cd ~/homelab/docker/ddns-updater
docker compose up -d
docker compose logs -f
```

Look for lines like:

```
ddns-updater | {"level":"info","message":"IP address is the same","ip":"x.x.x.x"}
# or, if IP was updated:
ddns-updater | {"level":"info","message":"DNS record updated","ip":"x.x.x.x"}
```

### 7.4 Commit

```bash
cd ~/homelab
git add docker/ddns-updater/docker-compose.yml docker/ddns-updater/config/config.json.example
git commit -m "feat: add DDNS updater for Cloudflare dynamic IP"
git push
```

---

## Part 8 — Core: WireGuard VPN

WireGuard provides the VPN tunnel for private services. The natural approach would be to run `wg-easy` in a Docker container alongside everything else. On a home setup with NAT networking, that doesn't work — and the reason is instructive.

`netsh portproxy` is TCP-only. It can relay TCP 80/443 from the Windows host into WSL2, but it has no UDP equivalent. WireGuard runs on UDP 51820. There is no built-in Windows mechanism to relay UDP from the public interface into WSL2. Running `wg-easy` in Docker means the VPN port is effectively unreachable from outside, regardless of the home router port-forwarding rule.

The solution is to run WireGuard as the native Windows WireGuard client in server mode. It binds UDP 51820 directly on the Windows host — no relay needed. From outside, the home router forwards UDP 51820 straight to Windows, and WireGuard terminates the tunnel there.

> The `docker/wireguard/docker-compose.yml` in this repo is kept for the VPS migration (Appendix A). On a VPS there is no portproxy — WireGuard returns to a Docker container as originally intended.

### 8.1 Install WireGuard on Windows

**[Windows]** Download and install the official WireGuard client from [wireguard.com/install](https://www.wireguard.com/install/). Choose the Windows installer. This installs both the GUI and the `wg` / `wg-quick` command-line tools.

### 8.2 Create a server configuration

WireGuard needs a server private key and a config file. Generate a key pair:

**[Windows]** In PowerShell:

```powershell
wg genkey | Tee-Object -Variable privateKey | wg pubkey
# First line printed: public key
# $privateKey contains the private key
```

Create `C:\ProgramData\WireGuard\wg0.conf` (or wherever you keep configs):

```ini
[Interface]
Address = 10.8.0.1/24
ListenPort = 51820
PrivateKey = <server_private_key>
DNS = 1.1.1.1

# Add one [Peer] block per client — fill these in from step 8.4
# [Peer]
# PublicKey = <client_public_key>
# AllowedIPs = 10.8.0.2/32
```

### 8.3 Add a Windows Firewall rule for WireGuard

**[Windows]** Open PowerShell as Administrator:

```powershell
New-NetFirewallRule -DisplayName "WireGuard" -Direction Inbound `
  -Protocol UDP -LocalPort 51820 -Action Allow
```

> The startup script (`wsl-startup.ps1`) adds this rule automatically — you only need to do this manually if you're not using the startup script yet.

### 8.4 Add VPN clients

For each device (phone, laptop):

1. Generate a client key pair on the device using the WireGuard app, or generate one on Windows:
   ```powershell
   wg genkey | Tee-Object -Variable clientPriv | wg pubkey
   ```
2. Add a `[Peer]` block to `wg0.conf` with the client's public key and an IP from the `10.8.0.0/24` range (e.g. `10.8.0.2/32` for the first client).
3. On the client device, create a WireGuard config pointing to your domain on UDP 51820:
   ```ini
   [Interface]
   Address = 10.8.0.2/32
   PrivateKey = <client_private_key>
   DNS = 1.1.1.1

   [Peer]
   PublicKey = <server_public_key>
   Endpoint = yourdomain.com:51820
   AllowedIPs = 0.0.0.0/0, ::/0
   PersistentKeepalive = 25
   ```
4. On your phone, you can import this as a QR code: paste the config into a QR generator or use `qrencode` in WSL2.

### 8.5 Start the WireGuard tunnel

**[Windows]** Open the WireGuard GUI → **Import tunnel** → select `wg0.conf` → **Activate**.

Or from PowerShell as Administrator:

```powershell
wg-quick up wg0
```

To start WireGuard automatically at boot: in the WireGuard GUI, right-click the tunnel → **Edit** → check **Launch WireGuard at startup**.

### 8.6 Verify

From a connected client (phone on mobile data, Wi-Fi off):

```
ping 10.8.0.1
# Should reach the WireGuard server
```

Then try `https://budget.yourdomain.com:8443` — it should load over the VPN.

### 8.7 Commit the Docker Compose file (for VPS reference)

```bash
cd ~/homelab
git add docker/wireguard/docker-compose.yml docker/wireguard/.env.example
git commit -m "feat: add WireGuard VPN (native Windows; Docker Compose kept for VPS)"
git push
```

---

## Part 9 — Security: CrowdSec

CrowdSec reads Traefik's access logs, detects malicious patterns, and bans offending IPs. The Traefik bouncer enforces bans at the reverse proxy level before requests reach your services.

**Deployment order is important:** deploy CrowdSec first, generate the bouncer API key, then deploy the bouncer.

### 9.1 Log acquisition config

CrowdSec needs to know where to find Traefik's access logs:

```bash
cat > ~/homelab/docker/crowdsec/acquis.yaml << 'EOF'
---
filenames:
  - /var/log/traefik/access.log
labels:
  type: traefik
EOF
```

### 9.2 CrowdSec environment file

```bash
cat > ~/homelab/docker/crowdsec/.env.example << 'EOF'
# Bouncer API key — generated after first CrowdSec deploy (see Part 9.5)
CROWDSEC_BOUNCER_API_KEY=replace_after_deploy
EOF

cp ~/homelab/docker/crowdsec/.env.example ~/homelab/docker/crowdsec/.env
```

### 9.3 CrowdSec Docker Compose

```bash
cat > ~/homelab/docker/crowdsec/docker-compose.yml << 'EOF'
services:
  crowdsec:
    image: crowdsecurity/crowdsec:latest
    container_name: crowdsec
    restart: unless-stopped
    networks:
      - proxy
    environment:
      - GID=${GID:-1000}
      # Install Traefik and Linux detection collections
      - COLLECTIONS=crowdsecurity/traefik crowdsecurity/linux crowdsecurity/http-cve
    volumes:
      # CrowdSec database and config persistence
      - crowdsec-db:/var/lib/crowdsec/data
      - crowdsec-config:/etc/crowdsec
      # Log acquisition config
      - ./acquis.yaml:/etc/crowdsec/acquis.yaml:ro
      # Traefik access logs (read-only) — shared named volume from Traefik
      - traefik-logs:/var/log/traefik:ro

  crowdsec-bouncer:
    image: fbonalair/traefik-crowdsec-bouncer:latest
    container_name: crowdsec-bouncer
    restart: unless-stopped
    networks:
      - proxy
    environment:
      - CROWDSEC_BOUNCER_API_KEY=${CROWDSEC_BOUNCER_API_KEY}
      - CROWDSEC_AGENT_HOST=crowdsec:8080
      - GIN_MODE=release
    depends_on:
      - crowdsec

volumes:
  crowdsec-db:
    name: crowdsec-db
  crowdsec-config:
    name: crowdsec-config
  traefik-logs:
    external: true
    name: traefik-logs

networks:
  proxy:
    external: true
EOF
```

### 9.4 Deploy CrowdSec (first pass — without bouncer)

Deploy only the crowdsec service first (not the bouncer yet — it needs the API key):

```bash
cd ~/homelab/docker/crowdsec
docker compose up -d crowdsec

# Wait for CrowdSec to fully start (~15 seconds)
docker compose logs crowdsec
```

### 9.5 Generate the bouncer API key

```bash
# Generate a bouncer key
docker exec crowdsec cscli bouncers add traefik-bouncer

# Output (example):
# Api key for 'traefik-bouncer':
#   abc123xyz789...
# Please keep this key in a secure location.
```

Copy that API key. Edit your `.env`:

```bash
nano ~/homelab/docker/crowdsec/.env
# Set: CROWDSEC_BOUNCER_API_KEY=abc123xyz789...
```

### 9.6 Deploy the bouncer

```bash
docker compose up -d crowdsec-bouncer
docker compose logs -f crowdsec-bouncer
```

Look for:

```
crowdsec-bouncer | {"level":"info","msg":"CrowdSec bouncer is ready"}
```

### 9.7 Verify CrowdSec is working

```bash
# Check collections installed
docker exec crowdsec cscli collections list

# Check decisions (empty = no bans yet, which is fine)
docker exec crowdsec cscli decisions list

# Check alerts
docker exec crowdsec cscli alerts list

# Manually ban a test IP to verify the chain works
docker exec crowdsec cscli decisions add --ip 1.2.3.4 --reason "test"
docker exec crowdsec cscli decisions list
# Remove it
docker exec crowdsec cscli decisions delete --ip 1.2.3.4
```

### 9.8 Commit

```bash
cd ~/homelab
git add docker/crowdsec/docker-compose.yml docker/crowdsec/acquis.yaml docker/crowdsec/.env.example
git commit -m "feat: add CrowdSec intrusion detection + Traefik bouncer"
git push
```

---

## Part 10 — Core: Watchtower (Auto-updates)

Watchtower monitors your running containers and automatically pulls updated images, recreating containers when a new version is available. Scheduled to run at 4:00 AM daily.

### 10.1 Watchtower environment file

```bash
cat > ~/homelab/docker/watchtower/.env.example << 'EOF'
# Email notifications (optional — uses your Migadu SMTP or any SMTP)
WATCHTOWER_NOTIFICATION_EMAIL_FROM=homelab@yourdomain.com
WATCHTOWER_NOTIFICATION_EMAIL_TO=your@email.com
WATCHTOWER_NOTIFICATION_EMAIL_SERVER=smtp.migadu.com
WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PORT=587
WATCHTOWER_NOTIFICATION_EMAIL_SERVER_USER=homelab@yourdomain.com
WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PASSWORD=your_smtp_password
EOF

cp ~/homelab/docker/watchtower/.env.example ~/homelab/docker/watchtower/.env
nano ~/homelab/docker/watchtower/.env
```

### 10.2 Watchtower Docker Compose

```bash
cat > ~/homelab/docker/watchtower/docker-compose.yml << 'EOF'
services:
  watchtower:
    image: containrrr/watchtower:latest
    container_name: watchtower
    restart: unless-stopped
    networks:
      - proxy
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
    environment:
      # Delete old images after update
      - WATCHTOWER_CLEANUP=true
      # Run daily at 04:00 (cron format: seconds minutes hours day month weekday)
      - WATCHTOWER_SCHEDULE=0 0 4 * * *
      # Send email notifications when updates are applied
      - WATCHTOWER_NOTIFICATIONS=email
      - WATCHTOWER_NOTIFICATION_EMAIL_FROM=${WATCHTOWER_NOTIFICATION_EMAIL_FROM}
      - WATCHTOWER_NOTIFICATION_EMAIL_TO=${WATCHTOWER_NOTIFICATION_EMAIL_TO}
      - WATCHTOWER_NOTIFICATION_EMAIL_SERVER=${WATCHTOWER_NOTIFICATION_EMAIL_SERVER}
      - WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PORT=${WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PORT}
      - WATCHTOWER_NOTIFICATION_EMAIL_SERVER_USER=${WATCHTOWER_NOTIFICATION_EMAIL_SERVER_USER}
      - WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PASSWORD=${WATCHTOWER_NOTIFICATION_EMAIL_SERVER_PASSWORD}
      # Only notify when updates actually happen
      - WATCHTOWER_NOTIFICATION_EMAIL_DELAY=2
      # Exclude certain containers from auto-update (comma-separated names)
      # - WATCHTOWER_IGNORE_LABELS=
    labels:
      # Prevent Watchtower from updating itself automatically
      - "com.centurylinklabs.watchtower.enable=false"

networks:
  proxy:
    external: true
EOF
```

> **Email is optional.** If you don't have SMTP set up yet, remove all `WATCHTOWER_NOTIFICATION_*` environment variables.

> **Excluding a container from auto-update:** Add this label to any container you want Watchtower to skip:
> `com.centurylinklabs.watchtower.enable=false`

### 10.3 Deploy Watchtower

```bash
cd ~/homelab/docker/watchtower
docker compose up -d
docker compose logs -f
```

### 10.4 Commit

```bash
cd ~/homelab
git add docker/watchtower/docker-compose.yml docker/watchtower/.env.example
git commit -m "feat: add Watchtower for automatic container updates"
git push
```

---

## Part 11 — First Service: Personal Website

A simple nginx container serving a static HTML placeholder page, routed by Traefik to `firstname.yourdomain.com`.

### 11.1 Create a placeholder HTML page

```bash
cat > ~/homelab/services/website/html/index.html << 'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Your Name — Coming Soon</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #f8f8f8;
      color: #1a1a1a;
    }
    .card {
      text-align: center;
      padding: 3rem 4rem;
      background: white;
      border-radius: 12px;
      border: 1px solid #e5e5e5;
    }
    h1 { font-size: 2rem; font-weight: 600; margin-bottom: 0.5rem; }
    p  { font-size: 1rem; color: #666; margin-top: 0.75rem; }
    .dot { display: inline-block; width: 8px; height: 8px;
           background: #22c55e; border-radius: 50%;
           margin-right: 8px; animation: pulse 2s infinite; }
    @keyframes pulse {
      0%, 100% { opacity: 1; } 50% { opacity: 0.3; }
    }
  </style>
</head>
<body>
  <div class="card">
    <h1>Your Name</h1>
    <p><span class="dot" aria-hidden="true"></span>Server is running</p>
    <p>Personal site coming soon.</p>
  </div>
</body>
</html>
EOF
```

### 11.2 Website Docker Compose

```bash
cat > ~/homelab/services/website/docker-compose.yml << 'EOF'
services:
  website:
    image: nginx:alpine
    container_name: website
    restart: unless-stopped
    networks:
      - proxy
    volumes:
      - ./html:/usr/share/nginx/html:ro
    labels:
      - "traefik.enable=true"

      # Route: firstname.yourdomain.com → this container
      - "traefik.http.routers.website.rule=Host(`firstname.yourdomain.com`)"
      - "traefik.http.routers.website.entrypoints=websecure"

      # Apply security headers and CrowdSec protection
      - "traefik.http.routers.website.middlewares=public-chain@file"

      # nginx listens on port 80 internally
      - "traefik.http.services.website.loadbalancer.server.port=80"

networks:
  proxy:
    external: true
EOF
```

> Replace `firstname.yourdomain.com` with your actual subdomain.

### 11.3 Deploy the website

```bash
cd ~/homelab/services/website
docker compose up -d
docker compose logs -f
```

### 11.4 Commit

```bash
cd ~/homelab
git add services/website/
git commit -m "feat: add personal website placeholder"
git push
```

---

## Part 12 — home router Router: Port Forwarding

Now expose the two required ports from your home router to your Windows/WSL2 machine.

### 12.1 Find your Windows machine's local IP

**[Windows]** In PowerShell:

```powershell
ipconfig
# Look for your Ethernet or Wi-Fi adapter — note the IPv4 Address
# Example: 192.168.1.42
```

Or from WSL2 (note: in NAT mode the WSL2 IP differs from the Windows host IP — the router needs the Windows host IP for its port-forwarding rules):

```bash
# Shows WSL2's internal IP — NOT the same as the Windows host IP in NAT mode
hostname -I | awk '{print $1}'
```

### 12.2 Set a static local IP (recommended)

To prevent the home router from changing your machine's local IP (which would break port forwarding), assign a DHCP reservation in the home router Manager:

1. Open a browser and go to `http://192.168.1.254` (or `http://192.168.1.1`)
2. Go to **Réseau** → **DHCP** → **Baux statiques** (or **Réservations DHCP**)
3. Find your machine's MAC address in the lease table
4. Create a reservation: assign a fixed IP (e.g. `192.168.1.42`) to your machine's MAC address
5. Restart your machine or release/renew the DHCP lease

### 12.3 Configure NAT/PAT rules

In the home router Manager:

1. Go to **Configuration** → **Réseau** → **NAT / PAT**
   (On some home router firmware: **Paramètres avancés** → **NAT / PAT**)
2. Add the following rules:

| Rule name       | Protocol | External port | Internal IP  | Internal port |
| --------------- | -------- | ------------- | ------------ | ------------- |
| `traefik-https` | TCP      | 443           | 192.168.1.42 | 443           |
| `traefik-http`  | TCP      | 80            | 192.168.1.42 | 80            |
| `wireguard`     | UDP      | 51820         | 192.168.1.42 | 51820         |

3. Save and apply.

> **Port 80:** Some your ISP residential lines block inbound port 80. If it's blocked, the redirect from HTTP to HTTPS won't work for external visitors, but everything else still functions (Let's Encrypt uses DNS-01 challenge, so port 80 isn't needed for certs). You can skip port 80 forwarding if it's blocked — visitors who type `http://` will simply get a timeout instead of a redirect, but `https://` works fine.

### 12.4 Verify connectivity

From outside your home network (e.g. your phone on mobile data, not Wi-Fi):

```bash
# Check HTTPS reaches Traefik
curl -I https://firstname.yourdomain.com

# Expected: HTTP/2 200 (or 301 redirect if you test the apex domain)
```

Or open `https://firstname.yourdomain.com` in your phone's browser — you should see your placeholder page with a valid HTTPS certificate.

---

## Part 13 — Validation & Testing

Run through each of these checks after the full setup:

### 13.1 DNS propagation

```bash
# Check A records are pointing to your home IP
dig yourdomain.com A +short
dig anything.yourdomain.com A +short   # wildcard
# Both should return your home IP

# Check with Cloudflare's resolver
dig @1.1.1.1 yourdomain.com A +short
```

### 13.2 TLS certificate

```bash
# Check the wildcard cert is valid and issued by Let's Encrypt
echo | openssl s_client -connect firstname.yourdomain.com:443 -servername firstname.yourdomain.com 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates
# Subject should show *.yourdomain.com
# Issuer: Let's Encrypt

# Online check (from your phone browser):
# https://firstname.yourdomain.com  — padlock should be green
```

### 13.3 HTTP to HTTPS redirect

```bash
curl -I http://firstname.yourdomain.com
# Expected: 301 Moved Permanently → https://...
```

### 13.4 Traefik dashboard

Open `https://traefik.yourdomain.com` in a browser. You should see the Traefik dashboard after entering your admin credentials. Verify:

- All routers show status **Enabled**
- The certificate resolver shows the wildcard cert

### 13.5 DDNS updater

```bash
docker logs ddns-updater | tail -20
# Should show your current public IP and "no update needed" or "updated"

# Cross-check your public IP
curl https://ipinfo.io/ip
```

### 13.6 WireGuard VPN

1. On your smartphone, connect to WireGuard
2. Disable Wi-Fi (stay on mobile data only)
3. Browse to `https://vpn.yourdomain.com:8443` — the wg-easy web UI should load (requires VPN)
4. Browse to `https://traefik.yourdomain.com:8443` — the Traefik dashboard should load (requires VPN)
5. **Verify isolation:** disconnect from WireGuard and try `https://traefik.yourdomain.com:8443` — it should time out or be refused, confirming that port 8443 is not reachable from the public internet

> **Why port 8443?** See Part 16 for the full reasoning. The short version: grey-cloud DNS records still resolve to your public IP, so `entrypoints=websecure` (port 443) would expose admin services to anyone. Port 8443 is never forwarded by the router, and a Windows Firewall rule restricts it to the WireGuard subnet.

> **DNS gotcha:** The VPN tunnel being up is not enough. If the VPN client uses a public resolver (e.g. `1.1.1.1`), it resolves `budget.yourdomain.com` to the home's public WAN IP — which Windows doesn't own. The packet routes back out to the home router and drops. Fix this with CoreDNS split DNS (Part 17): VPN clients use `10.8.0.1` as DNS, which returns `10.8.0.1` for all `*.yourdomain.com` queries so the packet stays inside the tunnel.

### 13.7 CrowdSec

```bash
# Check CrowdSec is parsing Traefik logs
docker exec crowdsec cscli metrics

# Should show non-zero "Lines read" for the traefik source
```

### 13.8 Container status overview

```bash
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
```

Expected output:

```
NAMES                STATUS          IMAGE
traefik              Up X hours      traefik:v3
ddns-updater         Up X hours      qmcgaw/ddns-updater:latest
wireguard            Up X hours      ghcr.io/wg-easy/wg-easy:latest
crowdsec             Up X hours      crowdsecurity/crowdsec:latest
crowdsec-bouncer     Up X hours      fbonalair/traefik-crowdsec-bouncer:latest
watchtower           Up X hours      containrrr/watchtower:latest
website              Up X hours      nginx:alpine
```

---

## Part 14 — Pattern: Adding a New Service

Every new service follows the same pattern. This example adds Jellyfin.

### 14.1 Create the service directory

```bash
mkdir -p ~/homelab/services/jellyfin
```

### 14.2 Write docker-compose.yml

```bash
cat > ~/homelab/services/jellyfin/docker-compose.yml << 'EOF'
services:
  jellyfin:
    image: jellyfin/jellyfin:latest
    container_name: jellyfin
    restart: unless-stopped
    networks:
      - proxy
    volumes:
      - jellyfin-config:/config
      - jellyfin-cache:/cache
      # Mount your media directories (adjust paths to where your media lives)
      - /mnt/c/Users/YourWindowsUsername/Videos:/media/videos:ro
      - /mnt/c/Users/YourWindowsUsername/Music:/media/music:ro
    environment:
      - JELLYFIN_PublishedServerUrl=https://stream.yourdomain.com
    labels:
      - "traefik.enable=true"

      # --- Option A: Private (VPN only) ---
      # Do NOT add this service to public DNS.
      # Access via VPN: https://stream.yourdomain.com only works from WireGuard

      # --- Option B: Public with auth (accessible from internet) ---
      - "traefik.http.routers.jellyfin.rule=Host(`stream.yourdomain.com`)"
      - "traefik.http.routers.jellyfin.entrypoints=websecure"
      # No crowdsec-bouncer in middleware chain here since Jellyfin has its own auth
      - "traefik.http.routers.jellyfin.middlewares=secure-headers@file,rate-limit@file"
      - "traefik.http.services.jellyfin.loadbalancer.server.port=8096"

volumes:
  jellyfin-config:
    name: jellyfin-config
  jellyfin-cache:
    name: jellyfin-cache

networks:
  proxy:
    external: true
EOF
```

### 14.3 Add DNS record for the subdomain

In Cloudflare dashboard → DNS → Records, add:

| Type | Name     | Content          | Proxy       |
| ---- | -------- | ---------------- | ----------- |
| A    | `stream` | `<your home IP>` | DNS only 🔘 |

Or — since you have a wildcard A record (`*` → your IP), no extra DNS record is needed. The wildcard covers all subdomains automatically.

### 14.4 Deploy and verify

```bash
cd ~/homelab/services/jellyfin
docker compose up -d
docker compose logs -f

# Verify routing
curl -I https://stream.yourdomain.com
```

### 14.5 Choosing public vs private per service

Use `entrypoints=websecure` (port 443) for public services and `entrypoints=internal` (port 8443) for VPN-only services. See Part 16 for why grey-cloud DNS alone is not sufficient to keep a service private.

| Service type                             | Entrypoint   | Middleware          | Notes                                              |
| ---------------------------------------- | ------------ | ------------------- | -------------------------------------------------- |
| Personal website / blog                  | `websecure`  | `public-chain@file` | CrowdSec + rate limit + secure headers             |
| Ghost admin path (`/ghost`)              | `websecure`  | `admin-chain@file`  | Strict rate limit; Ghost handles its own auth      |
| Media server (Jellyfin)                  | `websecure`  | `public-chain@file` | Jellyfin has its own auth; or move to `internal`   |
| Photos (Immich)                          | `internal`   | `vpn-chain@file`    | Financial/personal data; VPN-only recommended      |
| Budget / finance (Actual Budget)         | `internal`   | `vpn-chain@file`    | Sensitive data; never expose to public internet    |
| File sync (Nextcloud)                    | `websecure`  | `public-chain@file` | Needs internet access for mobile sync             |
| Password manager (Vaultwarden)           | `websecure`  | `public-chain@file` | Must be reachable from anywhere; Vaultwarden auth  |
| Dev tools, dashboards                    | `internal`   | `vpn-chain@file`    | Admin surface; no reason to expose publicly        |
| Admin UIs (Traefik, wg-easy, ddns)       | `internal`   | `dashboard-auth`    | VPN-only + basic auth as defence-in-depth          |
| Document processing (Stirling PDF)       | `internal`   | `vpn-pdf-chain@file`| Use vpn-pdf-chain for 100 MB body limit            |

### 14.6 Windows hosts file (for local PC access to VPN-only services)

VPN clients use CoreDNS (Part 17) to resolve `*.yourdomain.com` to `10.8.0.1`. The **Windows PC itself** is the WireGuard server, not a client — it must not use CoreDNS for its own DNS. Instead, add a line to the Windows hosts file for each VPN-only service you want to access directly from the PC.

**[Windows]** Open `C:\Windows\System32\drivers\etc\hosts` as Administrator and add one line per new internal service:

```
127.0.0.1   newservice.yourdomain.com
```

This routes the request through the loopback → portproxy → WSL2:8443 → Traefik. Do this every time you add a new `entrypoints=internal` service. VPN clients and Docker containers are unaffected (they don't read the Windows hosts file).

---

## Part 15 — Backup Strategy

### 15.1 What needs backing up

| Data                                 | Location                     | Strategy                                            |
| ------------------------------------ | ---------------------------- | --------------------------------------------------- |
| Config files (Compose, YAML)         | `~/homelab/` git repo        | Git push → GitHub                                   |
| Secrets (`.env` files)               | Not in git                   | Encrypted archive in password manager               |
| Docker volumes (databases, app data) | Docker managed               | Restic to cloud storage                             |
| TLS certificates                     | `traefik-letsencrypt` volume | Low priority — Let's Encrypt reissues automatically |
| Media files                          | Your local drive             | Out of scope — handle separately                    |

### 15.2 Backup Docker volumes with Restic

Install restic in WSL2:

```bash
sudo apt-get install -y restic
```

Create a backup script:

```bash
cat > ~/homelab/scripts/backup.sh << 'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

# --- Configuration ---
# Set these as environment variables or fill in directly (gitignored)
RESTIC_REPOSITORY="${RESTIC_REPOSITORY:-s3:s3.amazonaws.com/your-backup-bucket}"
RESTIC_PASSWORD="${RESTIC_PASSWORD:-}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-}"

BACKUP_DIR="/tmp/homelab-backup-$$"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

echo "=== Homelab backup started: $TIMESTAMP ==="

mkdir -p "$BACKUP_DIR"

# Volumes to back up — add/remove as needed
VOLUMES=(
  "crowdsec-db"
  "crowdsec-config"
  "wg-easy-data"
  "jellyfin-config"
  "nextcloud-db"
  "nextcloud-data"
  "vaultwarden-data"
)

for VOLUME in "${VOLUMES[@]}"; do
  if docker volume inspect "$VOLUME" > /dev/null 2>&1; then
    echo "Backing up volume: $VOLUME"
    mkdir -p "$BACKUP_DIR/$VOLUME"
    docker run --rm \
      -v "${VOLUME}:/source:ro" \
      -v "${BACKUP_DIR}/${VOLUME}:/dest" \
      alpine \
      sh -c "cp -a /source/. /dest/"
  else
    echo "Skipping $VOLUME (not found)"
  fi
done

# Run restic backup
export RESTIC_REPOSITORY RESTIC_PASSWORD
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

restic backup "$BACKUP_DIR" \
  --tag "homelab" \
  --tag "$TIMESTAMP" \
  --verbose

# Keep last 30 daily, 12 monthly snapshots
restic forget \
  --keep-daily 30 \
  --keep-monthly 12 \
  --prune

# Cleanup
rm -rf "$BACKUP_DIR"

echo "=== Backup completed: $(date +%Y%m%d-%H%M%S) ==="
SCRIPT

chmod +x ~/homelab/scripts/backup.sh
```

> You can use any Restic-compatible backend: Backblaze B2 (cheapest), S3, Hetzner Storage Box, or a local NAS. See [restic documentation](https://restic.readthedocs.io/en/stable/030_preparing_a_new_repo.html) for backend-specific env vars.

### 15.3 Back up your secrets

Your `.env` files are not in git. Back them up separately:

```bash
# Create an encrypted archive of all .env files
tar czf - $(find ~/homelab -name ".env" -not -name ".env.example") | \
  gpg --symmetric --cipher-algo AES256 -o ~/homelab-secrets-$(date +%Y%m%d).tar.gz.gpg

# Store the encrypted file in your password manager as an attachment, or in cloud storage
```

### 15.4 Schedule backups via systemd timer

```bash
sudo tee /etc/systemd/system/homelab-backup.service << 'EOF'
[Unit]
Description=Homelab Docker volume backup
After=docker.service

[Service]
Type=oneshot
User=your-ubuntu-username
Environment="RESTIC_REPOSITORY=s3:..."
Environment="RESTIC_PASSWORD=..."
ExecStart=/home/your-ubuntu-username/homelab/scripts/backup.sh
StandardOutput=journal
StandardError=journal
EOF

sudo tee /etc/systemd/system/homelab-backup.timer << 'EOF'
[Unit]
Description=Run homelab backup daily at 03:00

[Timer]
OnCalendar=*-*-* 03:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

sudo systemctl enable --now homelab-backup.timer
sudo systemctl status homelab-backup.timer
```

---

## Part 16 — VPN-Only Isolation: The Internal Entrypoint

### 16.1 The grey-cloud misconception

When we first deployed private services like Actual Budget and the Traefik dashboard, they used `entrypoints=websecure` (port 443) with a grey-cloud Cloudflare DNS record. The assumption was: grey-cloud = Cloudflare doesn't proxy it = service is private.

**That assumption is wrong.**

Grey-cloud only means Cloudflare doesn't intercept and proxy the traffic. The DNS record still resolves to your public home IP. The home router router still port-forwards 443 to Windows, which portproxies it to WSL2, which hands it to Traefik. Anyone who knows `budget.yourdomain.com` can reach Actual Budget directly from the internet. The only thing stopping them was… nothing, beyond HTTPS itself.

For the Traefik dashboard this meant basic auth (`dashboard-auth`) was the only barrier. For Actual Budget there was no auth at all — just `secure-headers`. Neither is acceptable for a financial tracker.

### 16.2 Why IP allowlists don't work here

The natural next idea is to add a Traefik `ipAllowList` middleware that only permits traffic from the WireGuard subnet (`10.8.0.0/24`). This doesn't work in this architecture.

The reason is `netsh portproxy`. When a TCP connection arrives on Windows and is relayed to WSL2, the portproxy rewrites the source IP. Traefik always sees the Windows WSL2 gateway IP as the client — whether the original request came from a VPN client, the local LAN, or the open internet. There is no way for Traefik to distinguish them based on IP.

### 16.3 The solution: a separate entrypoint on a port the router never forwards

The fix exploits a simpler property: if the home router router never port-forwards a port, internet clients can never initiate a connection to it.

We add a second Traefik entrypoint — `internal` on port `:8443` — and configure all private/admin services to use it. We keep the wildcard TLS certificate (it works on any port), so `https://budget.yourdomain.com:8443` gets a valid certificate just like port 443 does.

The access control is layered:

1. **Router (primary):** The home router has port-forwarding rules only for TCP 80, TCP 443, and UDP 51820. Port 8443 is not listed, so internet traffic is dropped at the router — it never reaches Windows at all.
2. **Windows Firewall (defence-in-depth):** A firewall rule restricts inbound TCP 8443 to the WireGuard subnet (`10.8.0.0/24`) and the local LAN (`192.168.1.0/24`). This means even if the router configuration were changed accidentally, the Windows Firewall would block unauthenticated internet access.
3. **Portproxy (transport):** `wsl-startup.ps1` adds a portproxy rule for port 8443 alongside 80 and 443, so VPN clients and LAN machines can reach WSL2.

The VPN client workflow: connect WireGuard → DNS resolves `budget.yourdomain.com` to your public IP → request travels through the VPN tunnel → arrives at Windows → portproxy relays to WSL2:8443 → Traefik's `internal` entrypoint → Actual Budget. Disconnect from VPN and the same URL times out.

### 16.4 What moves to `internal`

All services with an admin surface or sensitive data should use `entrypoints=internal`:

- `traefik-dashboard` — Traefik API and routing overview
- `wireguard-ui` (wg-easy) — VPN client management
- `ddns-updater` — DNS update history and current IP
- `actual-budget` — personal finance data
- Any future admin UI (Portainer, monitoring, etc.)

Public services stay on `entrypoints=websecure` (port 443):

- `ghost` — public blog
- `website` — personal static site
- Any future service that needs to be reachable without VPN (Jellyfin, Vaultwarden, etc.)

### 16.5 Middleware for VPN-only services

Two chains are available for VPN-only services, both defined in `docker/traefik/config/dynamic/middlewares.yml`:

- **`vpn-chain@file`** — secure headers + 10 MB body limit. Used by most private services (Actual Budget, dashboards, admin UIs).
- **`vpn-pdf-chain@file`** — secure headers + 100 MB body limit. Used by document processing services (Stirling PDF). Real PDFs — scanned contracts, tax forms with embedded images — frequently exceed 10 MB.

Both chains deliberately have **no rate limiter**. Access is already gated at the network level by WireGuard, and modern single-page apps fire 30–50 parallel HTTP requests on first load. A per-IP rate limit of even 20 req/s will 429 those requests, causing assets to load with the wrong MIME type and breaking the app entirely. Rate limiting VPN clients protects nothing; it only breaks things.

```yaml
# In middlewares.yml
vpn-chain:
  chain:
    middlewares:
      - secure-headers
      - body-limit          # 10 MB

vpn-pdf-chain:
  chain:
    middlewares:
      - secure-headers
      - pdf-body-limit      # 100 MB
```

### 16.6 Accessing services on port 8443

Connect to WireGuard first, then use port 8443 explicitly:

| Service            | URL (on VPN)                              |
| ------------------ | ----------------------------------------- |
| Traefik dashboard  | `https://traefik.yourdomain.com:8443`     |
| wg-easy VPN UI     | `https://vpn.yourdomain.com:8443`         |
| Actual Budget      | `https://budget.yourdomain.com:8443`      |
| DDNS updater       | `https://ddns.yourdomain.com:8443`        |

Browsers will show a valid certificate (same wildcard cert from Let's Encrypt) and a green padlock. Bookmarking these URLs with the port is the simplest way to remember them.

### 16.7 NAT mode portproxy update

The `wsl-startup.ps1` startup script (Part 4) already includes port 8443 in its portproxy list and adds the restricted firewall rule. Port 8443 is in the `$TcpPorts` array, and a separate firewall rule block creates the `Homelab Internal (VPN+LAN)` rule restricted to `10.8.0.0/24` and `192.168.1.0/24`.

If your local LAN uses a different subnet, update `$internalRuleName` rule's `-RemoteAddress` in the script.

### 16.8 VPS migration note

On a VPS there is no router. Replace the router-level protection with a UFW rule:

```bash
# Allow port 8443 only from WireGuard subnet
sudo ufw allow in on wg0 to any port 8443 proto tcp
# (Do NOT add a general 'ufw allow 8443' rule)
```

The `wg0` interface restriction ensures only packets arriving through the WireGuard tunnel can reach port 8443 — equivalent to the router not forwarding the port at home.

---

## Part 17 — Split DNS: CoreDNS for VPN Clients

### 17.1 The routing problem

After configuring WireGuard and the port-8443 internal entrypoint, you might find that `https://budget.yourdomain.com:8443` times out on a connected VPN client even though the tunnel is up. The cause is in the DNS resolution, not the firewall.

When a VPN client uses a public DNS resolver (e.g. `1.1.1.1`), it resolves `budget.yourdomain.com` to the home's public WAN IP (e.g. `90.x.x.x`). The client then sends the packet with `dst=90.x.x.x:8443` through the WireGuard tunnel. Windows receives the decrypted packet but doesn't own `90.x.x.x` — the home router router does. Windows routes it back out to its default gateway. The home router has no port-forward rule for 8443 and drops it. The portproxy relay in WSL2 never sees it.

The fix is split DNS: VPN clients use a DNS server that returns `10.8.0.1` (the WireGuard server address, which Windows *does* own) for all `*.yourdomain.com` queries, and forwards everything else to a real resolver. The packet then goes to `10.8.0.1:8443`, which the portproxy relay picks up normally.

**Why CoreDNS must run natively on Windows:** `netsh portproxy` is TCP-only. DNS uses UDP port 53. There is no way to relay UDP 53 from the WireGuard interface (`10.8.0.1`) into a container in WSL2. This is the same constraint that keeps WireGuard itself native — same root cause, same solution.

### 17.2 Create `docker/coredns/Corefile`

This file is the source of truth for both the Windows home setup and a future VPS Docker deployment.

```
example.com {
    template IN A {
        answer "{{ .Name }} 60 IN A 10.8.0.1"
    }
    # NOERROR with no data → iOS skips IPv6 immediately instead of timing out
    template IN AAAA {
        rcode NOERROR
    }
    log
}

. {
    forward . 1.1.1.1 1.0.0.1
    cache 300
    log
}
```

Every `*.yourdomain.com` A query returns `10.8.0.1`. The AAAA block returns `NOERROR` with no address record — this tells iOS not to wait for an IPv6 response before using IPv4, avoiding a multi-second delay. All other queries forward to Cloudflare's resolvers.

Note: the public blog subdomain (`zakaria.yourdomain.com`) also returns `10.8.0.1` for VPN clients. This is intentional — the blog loads via `10.8.0.1:443` → portproxy → Traefik `websecure`. Cloudflare CDN is bypassed for VPN clients, which is fine for personal use.

### 17.3 One-time Windows setup

Run the following in PowerShell **as Administrator** on the Windows host. This installs CoreDNS as a persistent Windows service via NSSM.

```powershell
# 1. Download CoreDNS Windows binary
$ver = "1.12.1"
Invoke-WebRequest `
  "https://github.com/coredns/coredns/releases/download/v$ver/coredns_${ver}_windows_amd64.tgz" `
  -OutFile "$env:USERPROFILE\Downloads\coredns.tgz"
New-Item -ItemType Directory -Force -Path "C:\ProgramData\CoreDNS"
tar -xzf "$env:USERPROFILE\Downloads\coredns.tgz" -C "C:\ProgramData\CoreDNS"

# 2. Copy Corefile from repo (adjust WSL username if needed)
Copy-Item "\\wsl$\Ubuntu-24.04\home\zakaria\homelab\docker\coredns\Corefile" `
    "C:\ProgramData\CoreDNS\Corefile"

# 3. Download NSSM (service wrapper — handles logging and restarts)
Invoke-WebRequest "https://nssm.cc/ci/nssm-2.24-103-gdee49fc.zip" `
    -OutFile "$env:USERPROFILE\Downloads\nssm.zip"
Expand-Archive "$env:USERPROFILE\Downloads\nssm.zip" -DestinationPath "$env:USERPROFILE\Downloads\nssm"
Copy-Item "$env:USERPROFILE\Downloads\nssm\nssm-2.24-103-gdee49fc\win64\nssm.exe" `
    "C:\ProgramData\CoreDNS\nssm.exe"

# 4. Register and start the service
$nssm = "C:\ProgramData\CoreDNS\nssm.exe"
& $nssm install CoreDNS "C:\ProgramData\CoreDNS\coredns.exe"
& $nssm set CoreDNS AppParameters '-conf "C:\ProgramData\CoreDNS\Corefile"'
& $nssm set CoreDNS AppDirectory  "C:\ProgramData\CoreDNS"
& $nssm set CoreDNS DisplayName   "CoreDNS (Split DNS for WireGuard VPN)"
& $nssm set CoreDNS Start         SERVICE_AUTO_START
& $nssm set CoreDNS AppStdout     "C:\ProgramData\CoreDNS\coredns.log"
& $nssm set CoreDNS AppStderr     "C:\ProgramData\CoreDNS\coredns.log"
& $nssm set CoreDNS AppRotateFiles 1
& $nssm set CoreDNS AppRotateSeconds 86400
& $nssm start CoreDNS
```

**Start ordering:** CoreDNS binds to `10.8.0.1:53`, which only exists once WireGuard is up. The WireGuard GUI is configured to "Launch at startup" — it runs before NSSM services. The `wsl-startup.ps1` health-check (step 5) handles any race condition by restarting CoreDNS if it failed to bind on boot.

### 17.4 `wsl-startup.ps1` changes

The startup script (v5) includes two CoreDNS-related additions:

**Firewall rule** — added to the `$fwRules` array:
```powershell
@{ Name = "Homelab CoreDNS"; Protocol = "UDP"; Port = 53 }
```
This allows UDP 53 inbound on the `10.8.0.1` interface. Because `10.8.0.1` is only reachable through the WireGuard tunnel, no `RemoteAddress` restriction is needed (unlike the 8443 rule).

**CoreDNS health-check** — section `── 5.` of the script starts the service if stopped and logs its status. This handles the WireGuard/CoreDNS startup race described above.

These changes are already in `scripts/wsl-startup.ps1`. No manual edits required.

### 17.5 Update VPN client configs

Apply this change only to **VPN clients** (iPhone, laptop) — devices that connect to the WireGuard server from outside. Do **not** add `DNS = 10.8.0.1` to the Windows WG server's own `[Interface]` section (see §17.8).

**iPhone — WireGuard iOS app:** Edit the tunnel → Interface section → DNS field:

```
DNS = 10.8.0.1
```

Save → deactivate tunnel → reactivate tunnel.

**Other clients:** same change in the `[Interface]` section of their WireGuard config file.

### 17.8 Accessing private services from the Windows PC itself

The Windows machine is the WireGuard **server**, not a client. Setting `DNS = 10.8.0.1` in the server's `[Interface]` section causes Windows' own system DNS to route through CoreDNS. This cascades into WSL2 (which inherits Windows DNS via the Hyper-V gateway), and from there into every Docker container. The ddns-updater container would then resolve `*.example.com` via CoreDNS, receive `10.8.0.1`, believe the Cloudflare A records are wrong, and attempt to "fix" them every five minutes in an infinite loop.

For Windows-local browser access to private services, use the Windows **hosts file** instead. Open `C:\Windows\System32\drivers\etc\hosts` in Notepad as Administrator and add:

```
# Homelab private services — direct WSL2 loopback (portproxy on 127.0.0.1:8443)
127.0.0.1   budget.yourdomain.com
127.0.0.1   pdf.yourdomain.com
127.0.0.1   traefik.yourdomain.com
127.0.0.1   ddns.yourdomain.com
127.0.0.1   vpn.yourdomain.com
```

> **Why `127.0.0.1` and not `10.8.0.1`?** Both work for port 8443, but `127.0.0.1` is the safer loopback address. Portproxy with `listenaddress=0.0.0.0` intercepts connections on all interfaces including loopback, and `127.0.0.1` avoids any routing ambiguity with the WireGuard interface. The earlier `127.0.0.1`-relayed TLS corruption bug (fixed in v3 → v4 of the startup script) was a *double* relay issue, not a loopback issue; a single relay from `127.0.0.1:8443` → WSL2 is fine.

The hosts file entries have no effect on VPN clients (they use CoreDNS) and do not affect WSL2 or Docker containers (they don't read the Windows hosts file).

> **Isolation check:** when WireGuard is inactive, `https://budget.yourdomain.com:8443` should time out — the portproxy is running but the Windows Firewall rule restricts port 8443 to the WireGuard subnet and LAN. The hosts file only gives you the right IP; the firewall still enforces access control.

### 17.6 VPS migration

On the VPS, `wg-easy` pushes the DNS setting to all clients automatically. Set in `docker/wireguard/.env`:

```
WG_DEFAULT_DNS=10.8.0.1
```

CoreDNS runs as a Docker container using host networking (so it can bind to the `wg0` interface IP):

```bash
cd docker/coredns && docker compose up -d
```

### 17.7 Verification

```powershell
# CoreDNS service is running
Get-Service CoreDNS               # Status = Running

# Split DNS overrides work
Resolve-DnsName budget.yourdomain.com -Server 10.8.0.1 -Type A
# → Address = 10.8.0.1

Resolve-DnsName google.com -Server 10.8.0.1 -Type A
# → Google's real IPs (not 10.8.0.1)

Resolve-DnsName budget.yourdomain.com -Server 10.8.0.1 -Type AAAA
# → Empty answer, NOERROR (not NXDOMAIN, not 10.8.0.1)

# Firewall rule exists
Get-NetFirewallRule -DisplayName "Homelab CoreDNS"
```

**iPhone test (mobile data, Wi-Fi off):**

1. Connect WireGuard → `https://budget.yourdomain.com:8443` → Actual Budget loads ✓
2. `https://zakaria.yourdomain.com` (no port) → blog loads ✓
3. Disconnect VPN → `https://budget.yourdomain.com:8443` → times out ✓ (isolation preserved)

---

## Part 18 — Stirling PDF (VPN-only) + www Redirect

### 18.1 Why Stirling PDF behind the VPN

Stirling PDF is a self-hosted web app with over 50 PDF operations (merge, split, compress, OCR, redact, sign, and more). Documents are processed in-container — nothing is sent to a third party.

Because the primary use case is sensitive documents (payslips, contracts, tax forms), it must not be publicly accessible:

- **Orange cloud (Cloudflare proxy):** Cloudflare terminates TLS at its edge and can read document content in plaintext. Not acceptable for financial documents.
- **Grey cloud, public:** Traffic goes directly to your server, but the port is still forwarded by the router. Anyone who finds `docs.example.com` can reach the service. Not acceptable either.
- **VPN-only (`internal` entrypoint, port 8443):** The router never forwards port 8443. The service is unreachable from the internet regardless of DNS. This is the right model.

### 18.2 The pdf-body-limit middleware

The standard `vpn-chain` uses a 10 MB body limit. Real-world PDFs — scanned documents with embedded images, multi-page forms — routinely exceed this. The `vpn-pdf-chain` uses a separate `pdf-body-limit` middleware at 100 MB.

Add to `docker/traefik/config/dynamic/middlewares.yml` (already done in this repo):

```yaml
pdf-body-limit:
  buffering:
    maxRequestBodyBytes: 104857600   # 100 MB
    memRequestBodyBytes: 10485760    # 10 MB in memory; rest streamed to disk

vpn-pdf-chain:
  chain:
    middlewares:
      - secure-headers
      - pdf-body-limit
```

Traefik hot-reloads the dynamic config file — no restart needed after this change.

### 18.3 Stirling PDF service

The compose file is at `services/stirling-pdf/docker-compose.yml`:

```yaml
services:
  stirling-pdf:
    image: stirlingtools/stirling-pdf:latest
    container_name: stirling-pdf
    restart: unless-stopped
    networks:
      - proxy
    volumes:
      - stirling-pdf-configs:/configs
      - stirling-pdf-logs:/logs
      - /tmp/stirling-pdf:/tmp
    environment:
      - DOCKER_ENABLE_SECURITY=true
      - SECURITY_ENABLELOGIN=true
      - SECURITY_INITIALLOGIN_USERNAME=${STIRLING_ADMIN_USER}
      - SECURITY_INITIALLOGIN_PASSWORD=${STIRLING_ADMIN_PASSWORD}
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.stirling-pdf.rule=Host(`pdf.yourdomain.com`)"
      - "traefik.http.routers.stirling-pdf.entrypoints=internal"
      - "traefik.http.routers.stirling-pdf.middlewares=vpn-pdf-chain@file"
      - "traefik.http.services.stirling-pdf.loadbalancer.server.port=8080"
```

> **Password handling:** `SECURITY_INITIALLOGIN_PASSWORD` must be plain text. Stirling PDF's backend bcrypt-hashes the value internally when creating the admin account on first container start. After that, the account persists in the `stirling-pdf-configs` volume and the env var value is no longer read. Setting strict permissions (`chmod 600 .env`) is the appropriate protection.

### 18.4 Deploy Stirling PDF

```bash
# Create .env from the example
cp services/stirling-pdf/.env.example services/stirling-pdf/.env
nano services/stirling-pdf/.env         # set a real password
chmod 600 services/stirling-pdf/.env

# Start the container
cd services/stirling-pdf && docker compose up -d
docker compose logs -f
```

### 18.5 DNS record for Stirling PDF

Add a grey-cloud DNS A record in Cloudflare:

| Type | Name  | Content          | Proxy status | TTL  |
| ---- | ----- | ---------------- | ------------ | ---- |
| A    | `pdf` | `<your home IP>` | DNS only 🔘  | Auto |

The service is accessible only via VPN: `https://pdf.yourdomain.com:8443`

### 18.6 www redirect

`www.yourdomain.com` is not covered by the wildcard record's implicit routing — Traefik will return 404 unless a router explicitly handles it. The fix is a pure Traefik redirect defined in `docker/traefik/config/dynamic/routers.yml`:

```yaml
http:
  middlewares:
    www-redirect:
      redirectRegex:
        regex: "^https://www\\.yourdomain\\.com(.*)"
        replacement: "https://firstname.yourdomain.com${1}"
        permanent: true

  routers:
    www-redirect-router:
      rule: "Host(`www.yourdomain.com`)"
      entrypoints:
        - websecure
      middlewares:
        - www-redirect
      service: ghost@docker   # never reached — redirect fires first
      tls: {}
```

Traefik hot-reloads this file immediately. Add the DNS A record for `www` in Cloudflare (orange or grey cloud — the redirect itself is harmless to proxy):

| Type | Name  | Content          | Proxy status       | TTL  |
| ---- | ----- | ---------------- | ------------------ | ---- |
| A    | `www` | `<your home IP>` | Proxied or DNS-only | Auto |

### 18.7 Service access table update

| Service           | URL (on VPN)                              |
| ----------------- | ----------------------------------------- |
| Traefik dashboard | `https://traefik.yourdomain.com:8443`     |
| Actual Budget     | `https://budget.yourdomain.com:8443`      |
| Stirling PDF      | `https://pdf.yourdomain.com:8443`         |
| DDNS updater      | `https://ddns.yourdomain.com:8443`        |

---



The entire setup is designed to be portable. Migration is essentially: clone → fill secrets → start.

### A.1 Provision a VPS

Recommended: [Hetzner Cloud](https://hetzner.com/cloud) CX22 (2 vCPU, 4GB RAM, ~€4/month, datacenter in Germany or Finland).

During provisioning:

- OS: Ubuntu 24.04 LTS
- Add your SSH public key

### A.2 Initial VPS setup

```bash
# From your local machine — SSH into the VPS
ssh root@<vps-ip>

# Create a non-root user
adduser yourusername
usermod -aG sudo yourusername

# Set up SSH key for the new user
mkdir -p /home/yourusername/.ssh
cp ~/.ssh/authorized_keys /home/yourusername/.ssh/
chown -R yourusername:yourusername /home/yourusername/.ssh
chmod 700 /home/yourusername/.ssh
chmod 600 /home/yourusername/.ssh/authorized_keys

# Disable root SSH login
sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin no/' /etc/ssh/sshd_config
systemctl restart sshd

# Log in as your user from now on
exit
ssh yourusername@<vps-ip>
```

### A.3 Install Docker Engine

Identical to Part 3 — run the exact same commands on the VPS.

### A.4 Clone your homelab repo

```bash
git clone https://github.com/yourusername/homelab.git ~/homelab
```

### A.5 Restore secrets

Copy your `.env` files from your encrypted backup to the appropriate locations in `~/homelab`.

### A.6 Update configuration for VPS

Changes needed:

1. In `docker/traefik/config/traefik.yml` — no changes (domain is the same)
2. In `docker/wireguard/.env` — `WG_HOST` stays the same (same domain)
3. home router port forwarding — no longer needed (VPS is directly internet-facing)
4. WSL2 configuration — not applicable

### A.7 Start services

```bash
cd ~/homelab
docker network create proxy
bash scripts/bootstrap.sh
```

### A.8 Update DNS

In Cloudflare, update the A records to point to your VPS IP. DNS propagation takes up to 5 minutes. Your services are now running on the VPS.

---

## Appendix B — Troubleshooting

### Traefik: certificate not issued

```bash
docker logs traefik 2>&1 | grep -i "acme\|error\|certificate"
```

Common causes:

- Wrong `CF_DNS_API_TOKEN` in `.env`
- Token missing `Zone:Zone:Read` permission
- Let's Encrypt rate limit (5 certs/domain/week) — switch to staging CA temporarily
- DNS not propagated yet — wait 2 minutes and restart Traefik

### Traefik: 404 for a service

```bash
# Check Traefik sees the container
docker exec traefik traefik version

# List all routers
curl -s http://localhost:8080/api/http/routers | jq '.[].name'
# (Traefik API is available on :8080 internally if api.insecure is enabled temporarily)

# Check the container is on the proxy network
docker inspect <container_name> | jq '.[].NetworkSettings.Networks'
```

Common causes:

- Container not on `proxy` network
- `traefik.enable=true` label missing
- Wrong port in `loadbalancer.server.port`
- Typo in the `Host()` rule

### WireGuard: clients can't connect

```bash
docker logs wireguard
```

Common causes:

- UDP port 51820 not forwarded in home router
- `WG_HOST` is wrong (should be the domain, not an internal IP)
- Windows Firewall blocking UDP 51820 — add an inbound rule:

**[Windows]** PowerShell as Administrator:

```powershell
New-NetFirewallRule -DisplayName "WireGuard" -Direction Inbound `
  -Protocol UDP -LocalPort 51820 -Action Allow
```

### CrowdSec: bouncer returning 500 errors

```bash
docker logs crowdsec-bouncer
docker logs crowdsec
```

Common causes:

- Wrong or missing `CROWDSEC_BOUNCER_API_KEY` — regenerate: `docker exec crowdsec cscli bouncers add traefik-bouncer-2`
- CrowdSec container not yet fully started when bouncer came up — `docker compose restart crowdsec-bouncer`

### WSL2: Docker not starting after Windows reboot

```bash
# In WSL2
sudo systemctl status docker
sudo systemctl start docker
```

If Task Scheduler didn't fire, start WSL manually:

```powershell
# [Windows] PowerShell
wsl -d Ubuntu-24.04
```

### WSL2: portproxy not forwarding traffic after reboot

Check whether the startup script ran successfully:

```powershell
# [Windows] PowerShell — view the startup log
Get-Content "$env:USERPROFILE\wsl-startup.log" | Select-Object -Last 40
```

Check current portproxy state:

```powershell
netsh interface portproxy show all
```

If there are no rules, WSL2 may not have been running when the script fired. Start WSL manually and re-run the script:

```powershell
wsl -d Ubuntu-24.04
powershell -File "$env:USERPROFILE\wsl-startup.ps1"
```

Common causes: Task Scheduler task not running as Administrator (check the task's principal), or WSL2 took longer than 45 seconds to start (increase `$MaxRetries` in the script).

### DDNS: IP not updating

```bash
docker logs ddns-updater | tail -30
```

Common causes:

- Wrong Zone ID in `config.json`
- API token doesn't have DNS Edit permission for the zone
- `proxied: true` accidentally set (must be `false`)

---

## Bootstrap Script

For automated deployment from scratch (used during VPS migration):

```bash
cat > ~/homelab/scripts/bootstrap.sh << 'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

HOMELAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "================================================"
echo "  Homelab Bootstrap"
echo "  Directory: $HOMELAB_DIR"
echo "================================================"

# 1. Check Docker
if ! docker info > /dev/null 2>&1; then
  echo "ERROR: Docker is not running. Install Docker Engine first."
  exit 1
fi

# 2. Create shared network
echo ""
echo "→ Creating Docker network 'proxy'..."
docker network create proxy 2>/dev/null && echo "  Created." || echo "  Already exists."

# 3. Check all .env files exist
echo ""
echo "→ Checking .env files..."
MISSING=0
for env_example in $(find "$HOMELAB_DIR" -name ".env.example"); do
  env_file="${env_example%.example}"
  if [ ! -f "$env_file" ]; then
    echo "  MISSING: $env_file"
    echo "  Copy from: $env_example"
    MISSING=1
  fi
done

if [ "$MISSING" -eq 1 ]; then
  echo ""
  echo "ERROR: Missing .env files. Copy from .env.example and fill in secrets."
  exit 1
fi

echo "  All .env files present."

# 4. Deploy infrastructure in order
INFRA_SERVICES=(
  "docker/traefik"
  "docker/ddns-updater"
  "docker/crowdsec"
  "docker/watchtower"
  "docker/wireguard"
)

echo ""
echo "→ Deploying infrastructure..."
for svc in "${INFRA_SERVICES[@]}"; do
  svc_path="$HOMELAB_DIR/$svc"
  svc_name=$(basename "$svc")
  if [ -f "$svc_path/docker-compose.yml" ]; then
    echo "  Starting $svc_name..."
    (cd "$svc_path" && docker compose up -d)
  fi
done

# 5. Generate CrowdSec bouncer key if needed
echo ""
echo "→ Checking CrowdSec bouncer key..."
sleep 5  # Give CrowdSec time to start
if docker exec crowdsec cscli bouncers list 2>/dev/null | grep -q "traefik-bouncer"; then
  echo "  Bouncer key already registered."
else
  echo "  Generating new bouncer key..."
  BOUNCER_KEY=$(docker exec crowdsec cscli bouncers add traefik-bouncer -o raw 2>/dev/null || true)
  if [ -n "$BOUNCER_KEY" ]; then
    echo ""
    echo "  *** BOUNCER API KEY GENERATED ***"
    echo "  $BOUNCER_KEY"
    echo ""
    echo "  Add this to: docker/crowdsec/.env"
    echo "  CROWDSEC_BOUNCER_API_KEY=$BOUNCER_KEY"
    echo ""
    echo "  Then run: docker compose -f docker/crowdsec/docker-compose.yml restart crowdsec-bouncer"
  fi
fi

# 6. Deploy application services
echo ""
echo "→ Deploying services..."
for svc_path in "$HOMELAB_DIR"/services/*/; do
  svc_name=$(basename "$svc_path")
  if [ -f "$svc_path/docker-compose.yml" ]; then
    echo "  Starting $svc_name..."
    (cd "$svc_path" && docker compose up -d)
  fi
done

echo ""
echo "================================================"
echo "  Bootstrap complete!"
echo ""
echo "  Check status: docker ps"
echo "  View logs:    docker compose logs -f"
echo "================================================"
SCRIPT

chmod +x ~/homelab/scripts/bootstrap.sh
```

Commit the bootstrap script:

```bash
cd ~/homelab
git add scripts/bootstrap.sh
git commit -m "feat: add bootstrap script for VPS migration"
git push
```

---

_End of guide. Last section to push to GitHub:_

```bash
cd ~/homelab
# Add this setup guide itself
git add docs/HOMELAB_SETUP.md
git commit -m "docs: add comprehensive homelab setup guide"
git push
```
