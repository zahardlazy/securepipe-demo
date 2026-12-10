# onprem/multihost/join-windows.ps1 - prepare a Windows PC as SecurePipe machine 2.
#
# Do not run this file by hand: on machine 1 run `bash onprem/multihost/invite.sh`.
# It prints one line for an Administrator PowerShell on machine 2. That line
# downloads this file at a pinned commit, checks its SHA-256 and runs it.
#
# What it does (every step is skipped when already done, so the same line can be
# pasted again, for example after the restart that a first WSL install asks for):
#   1. WSL + Ubuntu-24.04 (root only, no user to create)
#   2. %USERPROFILE%\.wslconfig: networkingMode=mirrored (memory=6GB if unset)
#   3. firewall: TCP 22 and UDP 51820 inbound to WSL
#   4. stops the Windows OpenSSH Server if it runs (port 22 belongs to WSL)
#   5. in Ubuntu: systemd, openssh-server, machine 1's public key for root
#   6. scheduled task that keeps Ubuntu running after logon (no window to keep open)
#   7. proves itself to machine 1: writes HMAC(Code, SSH host key fingerprint) to
#      /root/.securepipe-hello; machine 1 (invite.sh or the Nodes page) scans the LAN,
#      finds this PC and joins it with no further action here
# ServerKey is a public key; Code is a one-time random value from the invite.
param([Parameter(Mandatory = $true)][string]$ServerKey, [string]$Code = '')
$ErrorActionPreference = 'Stop'
$Distro = 'Ubuntu-24.04'
$WslGuid = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'   # fixed id of WSL in the Hyper-V firewall
$TaskName = 'SecurePipe node keepalive'

function Step([string]$m) { Write-Host "[machine 2] $m" -ForegroundColor Cyan }
function Fail([string]$m) { Write-Host "[machine 2] ERROR: $m" -ForegroundColor Red; exit 1 }

# Run a bash script as root in the distro. The script goes in on stdin (no
# Windows quoting involved); arguments are base64 so they carry no spaces.
function Invoke-WslRoot([string]$Script, [string[]]$B64Args = @()) {
    $out = ($Script -replace "`r", '') | & wsl.exe -d $Distro -u root --exec bash -c "tr -d '\r' | bash -s -- $($B64Args -join ' ')"
    if ($LASTEXITCODE -ne 0) { Fail "command in $Distro failed (exit $LASTEXITCODE): $($out -join ' ')" }
    $out
}
function B64([string]$s) { [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($s)) }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Fail 'open PowerShell with "Run as administrator" and paste the line again' }
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { Fail 'machine 2 must be x64 (amd64); k3s for this lab is amd64 only' }
if ($Code -and $Code -notmatch '^[0-9a-f]{32}$') { Fail 'Code must be the 32 hex characters from the invite line' }
if ($ServerKey -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+( [\w.@-]+)?$') { Fail 'ServerKey must be one ssh-ed25519 public key line' }

# --- 1. WSL and Ubuntu --------------------------------------------------------
# Windows PowerShell 5.1 turns a native program's stderr into an error under 'Stop'
$ErrorActionPreference = 'Continue'
$names = @(& wsl.exe -l -q 2>$null) | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ }
if ($names -notcontains $Distro) {
    Step "installing WSL and $Distro (first time only)"
    & wsl.exe --install -d $Distro --no-launch
    & wsl.exe -d $Distro -u root --exec true 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host '[machine 2] Restart Windows, open PowerShell as administrator and paste the same line again.' -ForegroundColor Yellow
        exit 3
    }
}
$ErrorActionPreference = 'Stop'
Step "$Distro present"

# --- 2. .wslconfig: mirrored networking ----------------------------------------
# Keys are merged into the [wsl2] section; other lines are kept as they are.
$cfg = Join-Path $env:USERPROFILE '.wslconfig'
$lines = [System.Collections.Generic.List[string]]::new()
if (Test-Path $cfg) { Get-Content $cfg | ForEach-Object { $lines.Add($_) } }
$start = -1
for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -ieq '[wsl2]') { $start = $i; break } }
if ($start -lt 0) { $lines.Add('[wsl2]'); $start = $lines.Count - 1 }
$end = $lines.Count
for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim().StartsWith('[')) { $end = $i; break } }
$restart = $false
foreach ($kv in @(@('networkingMode', 'mirrored', $true), @('memory', '6GB', $false))) {
    $k, $v, $force = $kv
    $found = -1
    for ($i = $start + 1; $i -lt $end; $i++) { if ($lines[$i] -match "^\s*$k\s*=") { $found = $i; break } }
    if ($found -lt 0) { $lines.Insert($end, "$k=$v"); $end++; $restart = $true }
    elseif ($force -and ($lines[$found] -replace '\s', '') -ine "$k=$v") { $lines[$found] = "$k=$v"; $restart = $true }
}
if ($restart) { [IO.File]::WriteAllLines($cfg, $lines); Step "$cfg updated (networkingMode=mirrored)" }

# --- 3. firewall ----------------------------------------------------------------
foreach ($r in @(@('SSH-WSL', 'TCP', '22'), @('WG-WSL', 'UDP', '51820'))) {
    $name, $proto, $port = $r
    if (-not (Get-NetFirewallHyperVRule -Name $name -ErrorAction SilentlyContinue)) {
        New-NetFirewallHyperVRule -Name $name -DisplayName "SecurePipe $name" -Direction Inbound `
            -VMCreatorId $WslGuid -Protocol $proto -LocalPorts $port | Out-Null
        Step "firewall: $proto $port open to WSL"
    }
}
if (-not (Get-NetFirewallRule -Name 'WG-WSL-HOST' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name 'WG-WSL-HOST' -DisplayName 'SecurePipe WireGuard (all network profiles)' `
        -Direction Inbound -Protocol UDP -LocalPort 51820 -Action Allow -Profile Any | Out-Null
    Step 'firewall: UDP 51820 open on every network profile (home Wi-Fi is often "Public")'
}

# --- 4. port 22 must reach WSL, not Windows ---------------------------------------
$winSshd = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($winSshd -and $winSshd.Status -eq 'Running') {
    Stop-Service sshd; Set-Service sshd -StartupType Manual
    Step 'stopped the Windows OpenSSH Server (set to Manual): port 22 now reaches Ubuntu'
}

# --- 5. inside Ubuntu ---------------------------------------------------------------
$sysd = Invoke-WslRoot @'
if grep -qs '^systemd=true' /etc/wsl.conf; then echo ok; else printf '\n[boot]\nsystemd=true\n' >> /etc/wsl.conf; echo changed; fi
'@
if ($sysd -contains 'changed') { $restart = $true }
if ($restart) {
    Step 'restarting WSL so the settings take effect'
    & wsl.exe --shutdown
    Start-Sleep -Seconds 3
}
Invoke-WslRoot @'
set -e
export DEBIAN_FRONTEND=noninteractive
command -v sshd >/dev/null || { apt-get update -qq; apt-get install -y -qq openssh-server >/dev/null; }
systemctl enable -q --now ssh
install -d -m 700 /root/.ssh
touch /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
key=$(echo "$1" | base64 -d)
# compare the key itself, not the comment after it
awk -v k="$(echo "$key" | cut -d' ' -f2)" '$2 == k {f=1} END {exit !f}' /root/.ssh/authorized_keys || echo "$key" >> /root/.ssh/authorized_keys
'@ @((B64 $ServerKey)) | Out-Null
Step "SSH ready in $Distro (root, key of machine 1 only)"

# --- 6. keep Ubuntu running without an open window ------------------------------------
$me = "$env:USERDOMAIN\$env:USERNAME"
$action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless wsl.exe -d $Distro -u root --exec /bin/sleep infinity"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden
$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
if ((Get-ScheduledTask -TaskName $TaskName).State -ne 'Running') { Start-ScheduledTask -TaskName $TaskName }
Step "task '$TaskName' keeps $Distro running after every logon"

# --- 7. hand-off to machine 1 -------------------------------------------------------------
$route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1
if (-not $route) { Fail 'no default route: connect this PC to the same Wi-Fi as machine 1' }
$ip = (Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $route.InterfaceIndex | Select-Object -First 1).IPAddress
$seen = Invoke-WslRoot 'ip -4 -o addr | awk ''{print $4}'' | cut -d/ -f1'
if ($seen -notcontains $ip) { Fail "Ubuntu does not see $($ip): mirrored networking is not active (needs Windows 11 22H2 or newer)" }
$fp = (Invoke-WslRoot "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print `$2}'") | Select-Object -First 1
Write-Host ''
if ($Code) {
    Invoke-WslRoot @'
set -e
code=$(echo "$1" | base64 -d)
fp=$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
umask 077; printf %s "$fp" | openssl dgst -sha256 -hmac "$code" | awk '{print $NF}' > /root/.securepipe-hello
'@ @((B64 $Code)) | Out-Null
    Write-Host "[machine 2] READY ($ip). Machine 1 finds this PC by itself and joins it: nothing else to do here." -ForegroundColor Green
    Write-Host '[machine 2] You can close this window. Progress shows on machine 1.' -ForegroundColor Green
} else {
    $line = "cd ~/securepipe-demo/onprem && HOSTKEY=$fp bash multihost/add-node.sh ssh root@$ip && bash multihost/verify-node.sh"
    try { Set-Clipboard -Value $line } catch { }
    Write-Host '[machine 2] READY. On machine 1 (Ubuntu / WSL bash) paste this line (already in the clipboard):' -ForegroundColor Green
    Write-Host ''
    Write-Host $line
}
Write-Host ''
