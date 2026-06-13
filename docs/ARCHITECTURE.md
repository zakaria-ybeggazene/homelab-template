# Homelab Architecture — How Every Part Works and Connects

This document explains the complete architecture of the homelab: what each component does, why it's there, and how the pieces connect. It reflects the final, hardened state of the system after the networking and security revisions.

It assumes the domain `example.com`. Adjust to your own.

---

## Table of contents

1. [The two traffic paths](#the-two-traffic-paths)
2. [Layer 1 — Clients](#layer-1--clients)
3. [Layer 2 — Cloudflare DNS (the split)](#layer-2--cloudflare-dns-the-split)
4. [Layer 3 — home router router](#layer-3--bbox-router)
5. [Layer 4 — Windows 11 host](#layer-4--windows-11-host)
6. [Layer 5 — WSL2 + Docker](#layer-5--wsl2--docker)
7. [Layer 6 — Traefik, the ingress](#layer-6--traefik-the-ingress)
8. [Layer 7 — The services](#layer-7--the-services)
9. [The infrastructure containers](#the-infrastructure-containers)
10. [Complete Cloudflare configuration](#complete-cloudflare-configuration)
11. [Security hardening summary](#security-hardening-summary)
12. [Request walkthroughs](#request-walkthroughs)

---

## The two traffic paths

Everything in this homelab reduces to two distinct paths, and understanding them is the key to understanding the whole system.

The public path carries traffic to the blog. A visitor's browser resolves `blog.example.com` and is handed a Cloudflare IP, because that one subdomain is proxied (orange cloud). The browser talks to Cloudflare's edge; Cloudflare talks to the home origin. This path gets DDoS protection and hides the home IP, and it's acceptable for the blog because blog content is public — there is nothing private for Cloudflare to see.

The private path carries traffic to everything else: budget tracking, photos, dashboards. These subdomains are grey-cloud (DNS-only). They're reachable only through a WireGuard VPN tunnel. A VPN client resolves `finance.example.com` via CoreDNS (running on the WireGuard server at `10.8.0.1`) and receives `10.8.0.1` — the WireGuard server address itself, which Windows owns. The request travels through the encrypted tunnel to `10.8.0.1:8443`, the portproxy relay forwards it to WSL2, and Traefik handles it from there. From the public internet, a WireGuard server looks like nothing more than occasional UDP packets — there's no web surface to attack.

The design principle: Cloudflare proxy where content is public and DDoS resilience matters; WireGuard where content is private and exposure must be zero. Never put private traffic through a third party that can read it.

---

## Layer 1 — Clients

There are two kinds of client, matching the two paths.

A plain browser, anywhere in the world, reaches the public blog. No VPN, no login, no special software — it's a public website.

A smartphone (or laptop) with the WireGuard app installed reaches the private services. When the WireGuard tunnel is active, the device behaves as though it's on the home network: it can reach private subdomains that resolve to the home IP, with the traffic flowing through the encrypted tunnel rather than across the open internet.

---

## Layer 2 — Cloudflare DNS (the split)

Cloudflare plays two different roles depending on the subdomain, and this split is the heart of the privacy design.

For the blog subdomain (`blog.example.com`), the DNS record is proxied — the orange cloud is on. The published DNS answer is a Cloudflare IP, not the home IP. Traffic flows through Cloudflare's network, which provides volumetric DDoS absorption, edge caching of static assets, and concealment of the home IP. Because the blog is public content, Cloudflare terminating TLS to inspect and cache it carries no privacy cost.

For every other subdomain, the DNS records are DNS-only — grey cloud. Cloudflare answers the DNS query with the real home IP and then steps out of the way entirely. It never sees the traffic. This preserves end-to-end encryption between client and home server for private services.

It is important to understand what grey cloud does and does not do. Grey cloud means Cloudflare's proxy is bypassed — nothing more. A grey-cloud subdomain still resolves to the home IP. If the router forwarded that port to Traefik, anyone who knew the subdomain could reach the service directly from the internet. Grey cloud is not access control; it is CDN bypass. The actual privacy of private services comes from a different mechanism: a second Traefik entrypoint on a port the router never forwards, described in Layer 6.

Cloudflare is also the DNS API provider that two automated systems depend on: the `ddns-updater` container (which keeps the grey-cloud A records pointing at the current dynamic home IP) and Traefik (which proves domain ownership to Let's Encrypt via the DNS-01 challenge to obtain the wildcard certificate). Both use the same scoped API token.

---

## Layer 3 — home router router

The home router does one job in this architecture: forward exactly the traffic the homelab needs, and nothing more.

It forwards inbound TCP 443 (HTTPS) to the Windows machine, where the portproxy relays it into WSL2. It forwards inbound UDP 51820 to the Windows machine, where native WireGuard terminates the VPN tunnel. TCP 80 is optionally forwarded purely to redirect plain-HTTP visitors to HTTPS; it isn't required for certificates because those use the DNS-01 challenge.

A DHCP reservation pins the Windows machine to a fixed local IP so the forwarding rules never break when leases renew. Everything else inbound is dropped by the router's default deny.

---

## Layer 4 — Windows 11 host

This is the layer that changed most during the build, because of how WSL2 networking interacts with VS Code.

The machine runs WSL2 in the default NAT networking mode. (Mirrored mode was tried first because it makes WSL2 ports appear directly on the Windows network interfaces, but it broke VS Code's Remote-WSL connection, which relies on the shared loopback.) In NAT mode, WSL2 sits behind a private virtual switch with its own IP that changes on every restart, so two bridges are needed to connect the outside world to the containers inside WSL2.

The first bridge is a `netsh portproxy` relay for TCP. A startup script, run by Task Scheduler at login with administrator rights, boots WSL2, waits for its network to come up, detects the current eth0 IP, and rebuilds the portproxy rules to forward TCP 80/443 from the Windows interface straight to that WSL2 IP. A critical detail learned the hard way: the relay must target the WSL2 eth0 IP directly. An earlier version relayed via `127.0.0.1` and relied on WSL2's localhost forwarding — a double relay that re-segmented TLS records and produced Cloudflare 525 errors and browser certificate-verification failures. The single direct relay fixed it. The eth0 IP is detected with `ip route get 1.1.1.1` (the source address of the default route is always eth0, never a Docker bridge), and the multi-line `wsl` output is joined into one string before regex matching, because PowerShell's `-match` doesn't populate `$Matches` when run against an array.

The second bridge is native WireGuard for UDP. `netsh portproxy` is TCP-only — there's no built-in UDP equivalent on Windows — so WireGuard runs as the native Windows WireGuard client in server mode rather than inside Docker. It binds UDP 51820 directly on the Windows host, terminates VPN tunnels, and routes connected clients toward the services. This is the one component that differs from the eventual VPS deployment; on the VPS (a real Linux host), WireGuard returns to a Docker container with no portproxy needed at all.

The third native component is CoreDNS, running as a Windows service (via NSSM) bound to `10.8.0.1:53`. The same constraint that forced WireGuard native applies here: `netsh portproxy` is TCP-only, so UDP port 53 cannot be relayed from the WireGuard interface into a WSL2 container. CoreDNS implements split DNS for VPN clients: it returns `10.8.0.1` for all `*.example.com` A queries (so requests stay inside the tunnel rather than routing back out to the public WAN IP) and forwards everything else to `1.1.1.1`. Without split DNS, a VPN client resolving `finance.example.com` via a public resolver would get the home's WAN IP, send the packet to `WAN_IP:8443`, which Windows doesn't own, causing it to be routed back out to the home router and dropped.

The startup script also ensures Windows Firewall has inbound allow rules for TCP 80, TCP 443, UDP 51820, and UDP 53, and it logs every run to a timestamped file for debugging. It also includes a CoreDNS health-check that starts the service if it failed to bind on boot (the WireGuard interface must exist before CoreDNS can bind to `10.8.0.1`).

---

## Layer 5 — WSL2 + Docker

Inside WSL2 runs Ubuntu 24.04 LTS with Docker Engine installed natively — not Docker Desktop. This was a deliberate choice: Docker Engine in WSL2 behaves identically to Docker on a real Linux server, so the entire stack is portable to a VPS with no rework. systemd is enabled in WSL2, so the Docker daemon starts automatically, and every container is set to `restart: unless-stopped` so the whole homelab recovers on its own after a reboot.

All containers share a single Docker network called `proxy`. This is how Traefik discovers and routes to them, and how they reach each other by container name. A UFW firewall inside WSL2 denies all inbound traffic except the ports the homelab actually uses, providing defense in depth in case a container ever misbinds to a public interface.

---

## Layer 6 — Traefik, the ingress

Traefik v3 is the single entry point for all HTTP/S traffic. Both paths — the blue public path and the green private path — converge here.

It performs three core functions. It terminates TLS using a single wildcard certificate for `*.example.com`, obtained automatically from Let's Encrypt via the Cloudflare DNS-01 challenge and renewed without intervention. It routes by hostname: it reads labels off each running container and sends `blog.example.com` to Ghost, `finance.example.com` to Actual Budget, and so on — adding a service is just a matter of deploying it with the right labels. And it applies middleware chains: security headers, rate limiting, request body size limits, and the CrowdSec bouncer that blocks banned IPs at the edge before they reach any application.

**The two entrypoints.** Traefik listens on two ports, and this split is what separates public from private at the network level — not DNS proxy status.

- `websecure` on port `:443` is for public services. The home router router forwards TCP 443 from the internet to Windows, so this port is reachable by anyone.
- `internal` on port `:8443` is for private and admin services. The router has no forwarding rule for 8443, so internet clients can never initiate a connection to it. A Windows Firewall rule adds another layer, restricting TCP 8443 to the WireGuard subnet (`10.8.0.0/24`) and the local LAN (`192.168.1.0/24`). Even if the router configuration changed accidentally, the firewall blocks unauthenticated access.

The wildcard TLS certificate covers both ports — `https://finance.example.com:8443` gets the same valid Let's Encrypt certificate as any port-443 service. VPN clients simply connect to the subdomain with the port explicitly in the URL and get a green padlock over an encrypted tunnel.

This approach was reached after discovering that a `Traefik ipAllowList` middleware — which would allow only requests from the WireGuard subnet — does not work in this architecture. The `netsh portproxy` relay that bridges the Windows host to WSL2 rewrites the source IP; Traefik always sees the WSL2 gateway IP regardless of where the original request originated. IP-based middleware cannot distinguish a VPN client from an internet attacker when both arrive through the same relay. Closing the port at the router is the only reliable boundary.

One configuration detail is essential now that the blog is proxied: Traefik's entry points declare Cloudflare's published IP ranges as `forwardedHeaders.trustedIPs`. Without this, every request arriving from Cloudflare's proxy would appear to originate from a Cloudflare IP, and Traefik would record that instead of the real visitor IP. That would poison CrowdSec's decisions (it would ban Cloudflare's edge) and break per-IP rate limiting. With the trusted ranges configured, Traefik reads the real client IP from the `CF-Connecting-IP` / `X-Forwarded-For` header that Cloudflare sets, and the security layers see true client addresses.

---

## Layer 7 — The services

Services fall into three groups by exposure.

The public service is Ghost, the blog and personal website at `blog.example.com`. It's the only service reachable from the open internet, sitting behind the Cloudflare proxy and Traefik's public middleware chain. Its admin panel (`/ghost`) is split onto a separate Traefik router with a much stricter rate limit, so the writing interface is protected against brute-force login attempts while staying invisible to ordinary readers.

The private services — Actual Budget for personal finance, and others like photo backup, dashboards, and media as they're added — are grey-cloud and reachable only through the WireGuard tunnel. They carry sensitive data and have no business being exposed publicly. Grey cloud plays no role in keeping them private (see Layer 2 and Layer 6); the isolation comes entirely from routing them through Traefik's `internal` entrypoint on port 8443, which the router never forwards and the firewall restricts to the VPN subnet and LAN.

The infrastructure containers are the machinery that keeps the whole system running, described next.

---

## The infrastructure containers

Four containers do no user-facing work but keep everything else healthy.

Traefik is the ingress, already covered. The `ddns-updater` container polls the public IP every few minutes and updates the grey-cloud Cloudflare A records whenever the dynamic home IP changes, so DNS never goes stale. CrowdSec reads Traefik's access logs, detects malicious patterns (port scans, credential stuffing, CVE probing, bad user agents), and feeds bans to a bouncer that Traefik consults on every request. Watchtower checks nightly for updated container images and applies them automatically, keeping dependencies patched.

---

## Complete Cloudflare configuration

Every change made in the Cloudflare dashboard, in order, with nothing omitted:

1. Created a Cloudflare account and registered `example.com` through Cloudflare Registrar (at-cost pricing, registrar and DNS in one place).

2. Created the base DNS records under DNS → Records:
   - `A` record for `example.com` (apex), pointing to a placeholder IP, set to DNS only (grey cloud).
   - `A` record for `*` (wildcard), pointing to a placeholder IP, set to DNS only (grey cloud). The placeholder is fine because `ddns-updater` overwrites both with the real home IP within minutes.

3. Noted the Zone ID from the domain's overview page (needed by `ddns-updater`).

4. Created a scoped API token under My Profile → API Tokens, using the "Edit zone DNS" template, with permissions `Zone / DNS / Edit` plus `Zone / Zone / Read`, restricted to the single zone `example.com`. This one token is used by both Traefik (for the Let's Encrypt DNS-01 challenge) and `ddns-updater`.

5. Switched the blog subdomain to proxied. Changed the DNS record for `zakaria` (the blog's subdomain) from grey cloud to orange cloud (proxied). Left every other record grey cloud. This is the entire "split" — one record proxied, all others DNS-only.

6. Set the SSL/TLS encryption mode to Full (strict), under SSL/TLS → Overview. This is mandatory once a subdomain is proxied: it makes Cloudflare connect to the origin over HTTPS and validate the origin's certificate. The origin presents a valid Let's Encrypt certificate via Traefik, so strict validation succeeds. (Flexible mode would have Cloudflare talk to the origin over plain HTTP, causing redirect loops and an insecure hop; Full without strict would skip validation. Full strict is the correct setting.)

7. Enabled Always Use HTTPS, under SSL/TLS → Edge Certificates, so any plain-HTTP request to the proxied blog is upgraded to HTTPS at Cloudflare's edge.

8. Set Minimum TLS Version to 1.2 at the Cloudflare edge (SSL/TLS → Edge Certificates), matching the origin's TLS policy enforced by Traefik.

Note that the SSL/TLS settings are zone-wide, but they only affect proxied traffic. Since the blog is the only proxied record, these settings effectively apply to it alone; the grey-cloud subdomains are untouched by Cloudflare's edge because their traffic never passes through Cloudflare.

---

## Security hardening summary

Hardening was applied in two places: the repository (Traefik and Docker configuration, committed to git) and the Cloudflare dashboard.

In the repository:

- Rate limiting was tightened from a permissive 100 req/s to 20 req/s globally, with a separate strict 5 req/s limit on the Ghost admin path.
- Traefik responding timeouts (read 30s, write 30s, idle 120s) were added to both entry points to mitigate Slowloris-style slow-connection attacks.
- A request body size limit (10 MB) was added to reject memory-exhausting payloads.
- Server identification headers (`X-Powered-By`, `Server`, `X-Runtime`) are stripped, so scanners can't fingerprint the Ghost and Node.js versions.
- TLS was pinned to a 1.2 minimum with a strong cipher suite list and SNI strict mode.
- The Ghost admin panel was split onto its own Traefik router with the strict rate limit, separate from the public blog router.
- Additional CrowdSec collections (http-probing, http-bad-user-agent, http-sensitive-files, http-crawl-non_statics) were installed to catch scanners earlier.
- A UFW firewall in WSL2 denies all inbound except 80, 443, and 51820/udp.
- Windows Firewall inbound rules were added for the same three ports.
- Cloudflare's IP ranges were added to Traefik's `forwardedHeaders.trustedIPs` so the security layers see real client IPs through the proxy.

In Cloudflare: SSL/TLS Full (strict), Always Use HTTPS, and Minimum TLS 1.2 at the edge (covered above), which together give the proxied blog edge-level DDoS protection and a clean TLS posture.

---

## Request walkthroughs

To tie it together, here are the two complete journeys.

A public blog visit: the browser resolves `blog.example.com` and receives a Cloudflare IP (proxied). It establishes TLS with Cloudflare's edge. Cloudflare connects over HTTPS to the origin (the home IP, validated under Full strict), which means the home router forwards TCP 443 to the Windows host, the portproxy relays it directly to the WSL2 eth0 IP, and Traefik receives it. Traefik reads the real visitor IP from Cloudflare's forwarded header, runs the request through the public middleware chain (security headers, rate limit, body limit, CrowdSec check), and routes it to the Ghost container, which returns the page.

A private service access: the phone, with WireGuard active, sends a DNS query for `finance.example.com` to `10.8.0.1` (CoreDNS, running natively on the Windows host). CoreDNS returns `10.8.0.1` — the WireGuard server address itself, which Windows owns. The request is therefore addressed to `https://finance.example.com:8443` with `dst=10.8.0.1`, and it travels through the encrypted WireGuard tunnel. The home router forwards UDP 51820 to the Windows host, where native WireGuard terminates the tunnel and delivers the decrypted packet to Windows' own network stack (since Windows owns `10.8.0.1`). The portproxy relay forwards TCP 8443 to the WSL2 eth0 IP. Traefik's `internal` entrypoint receives it, terminates TLS with the wildcard certificate, and routes to the Actual Budget container. At no point does this traffic touch Cloudflare beyond the CoreDNS DNS lookup resolution path. From the open internet, port 8443 is simply closed — the router has no forwarding rule for it, and the Windows Firewall rule blocks it for any address outside the WireGuard subnet and local LAN.
