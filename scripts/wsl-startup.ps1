# wsl-startup.ps1  v5
# Runs at Windows login (as Administrator via Task Scheduler).
#
# v5 changes vs v4:
#   - Firewall: added UDP 53 (CoreDNS split-DNS for WireGuard VPN clients).
#   - Health-check: starts CoreDNS service if stopped (race with WireGuard
#     interface coming up handled here so NSSM ordering isn't brittle).
#   - See Part 17 of docs/HOMELAB_SETUP.md for the one-time CoreDNS/NSSM setup.
#
# v4 change vs v3:
#   - FIX: -join the 'ip route' output before -match. wsl returns multiple lines
#     as a PowerShell array; -match on an array does NOT populate $Matches, so
#     IP detection silently returned empty. Joining to one string fixes it.
#
# v3 changes vs v2:
#   - portproxy now targets the WSL2 eth0 IP DIRECTLY (single relay).
#     v2 used 127.0.0.1 + localhostForwarding (double relay), which corrupted
#     TLS records -> Cloudflare 525 and Firefox "authenticity could not be verified".
#   - eth0 IP detected via 'ip route get 1.1.1.1' (returns the source IP for
#     outbound traffic = always eth0, never a Docker bridge like docker0/br-*).
#     'hostname -I' returns ALL IPs including Docker bridges and is unreliable here.
#   - Log() uses Out-File (Write-Host pipe failed silently under Task Scheduler).

param(
    # Run 'wsl --list' to confirm. Use "default" to omit the -d flag.
    [string]$DistroName  = "Ubuntu-24.04",
    # 8443 is the VPN-only internal entrypoint for Traefik. The home router router does NOT
    # forward this port from the internet — the firewall rule below further restricts
    # it to the WireGuard subnet + LAN only.
    [int[]]$TcpPorts     = @(80, 443, 8443),
    [int]$MaxRetries     = 15,
    [int]$RetryDelaySec  = 3
)

$LogFile = "$env:USERPROFILE\wsl-startup.log"
function Log($msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    "$ts  $msg" | Out-File -FilePath $LogFile -Append -Encoding UTF8
}

Log "=== WSL2 homelab startup (v5) ==="

$distroArg = if ($DistroName -eq "default") { @() } else { @("-d", $DistroName) }

# ── 1. Start WSL2 synchronously ────────────────────────────────────────────────
Log "Starting WSL2 distro: $DistroName"
try {
    $null = wsl @distroArg --exec dbus-launch true 2>&1
    Log "WSL2 shell is responsive."
} catch {
    Log "WARNING: WSL2 probe failed: $_"
}

# ── 2. Detect eth0 IP (ignores Docker bridge interfaces) ───────────────────────
# 'ip route get 1.1.1.1' -> "1.1.1.1 via X dev eth0 src <ETH0_IP> ..."
# The src address is eth0's IP. Docker bridges never serve the default route.
$wslIp = $null
for ($i = 1; $i -le $MaxRetries; $i++) {
    try {
        $route = (wsl @distroArg -- ip -4 route get 1.1.1.1 2>$null) -join " "
        if ($route -match 'src\s+(\d+\.\d+\.\d+\.\d+)') {
            $wslIp = $Matches[1]
            break
        }
    } catch {}
    Log "  Waiting for WSL2 eth0 network... ($i/$MaxRetries)"
    Start-Sleep -Seconds $RetryDelaySec
}

if (-not $wslIp) {
    Log "ERROR: Could not determine WSL2 eth0 IP after $MaxRetries attempts."
    Log "  Debug: run 'wsl -- ip -4 route get 1.1.1.1' manually."
    exit 1
}
Log "WSL2 eth0 IP: $wslIp"

# ── 3. portproxy directly to eth0 (single relay) ───────────────────────────────
netsh interface portproxy reset | Out-Null
foreach ($port in $TcpPorts) {
    $r = netsh interface portproxy add v4tov4 `
        listenaddress=0.0.0.0 listenport=$port `
        connectaddress=$wslIp connectport=$port 2>&1
    if ($LASTEXITCODE -eq 0) {
        Log "  OK  TCP $port -> ${wslIp}:$port"
    } else {
        Log "  ERR TCP $port -> $r"
    }
}

# ── 4. Firewall rules (idempotent) ─────────────────────────────────────────────
$fwRules = @(
    @{ Name = "Homelab HTTP";      Protocol = "TCP"; Port = 80    },
    @{ Name = "Homelab HTTPS";     Protocol = "TCP"; Port = 443   },
    @{ Name = "Homelab WireGuard"; Protocol = "UDP"; Port = 51820 },
    @{ Name = "Homelab CoreDNS";   Protocol = "UDP"; Port = 53    }
)
foreach ($rule in $fwRules) {
    if (-not (Get-NetFirewallRule -DisplayName $rule.Name -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $rule.Name -Direction Inbound `
            -Protocol $rule.Protocol -LocalPort $rule.Port -Action Allow | Out-Null
        Log "  Firewall rule added: $($rule.Name)"
    }
}

# Port 8443 — Traefik internal entrypoint (VPN-only private services).
# Restricted to WireGuard subnet (10.8.0.0/24) + local LAN (192.168.1.0/24).
# The home router router never forwards this port, so this rule is defence-in-depth.
# If your LAN subnet differs from 192.168.1.0/24, update the RemoteAddress below.
$internalRuleName = "Homelab Internal (VPN+LAN)"
if (-not (Get-NetFirewallRule -DisplayName $internalRuleName -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName $internalRuleName -Direction Inbound `
        -Protocol TCP -LocalPort 8443 -Action Allow `
        -RemoteAddress @("10.8.0.0/24", "192.168.1.0/24") | Out-Null
    Log "  Firewall rule added: $internalRuleName (10.8.0.0/24, 192.168.1.0/24)"
}

# ── 5. Ensure CoreDNS is running ───────────────────────────────────────────────
# CoreDNS binds to 10.8.0.1:53 — that IP only exists when WireGuard is up.
# NSSM auto-starts it at boot, but may fail if WireGuard interface isn't ready yet.
# This check starts it if stopped.
$coreDnsSvc = Get-Service -Name "CoreDNS" -ErrorAction SilentlyContinue
if ($coreDnsSvc) {
    if ($coreDnsSvc.Status -ne "Running") {
        Log "CoreDNS not running — starting it..."
        Start-Service -Name "CoreDNS" -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $coreDnsSvc.Refresh()
    }
    Log "CoreDNS status: $($coreDnsSvc.Status)"
} else {
    Log "WARNING: CoreDNS service not installed. Run the one-time setup (Part 17)."
}

# ── 6. Summary ─────────────────────────────────────────────────────────────────
Log "Active portproxy rules:"
(netsh interface portproxy show all) | Where-Object { $_ -match '\S' } |
    ForEach-Object { Log "  $_" }
Log "=== Startup complete ==="