<#
.SYNOPSIS
    mac-win-remote-kit - Windows host one-stop setup

.DESCRIPTION
    Configures a Windows PC as a remotely controllable host for a macOS controller:
      Step 1  Tailscale (install via winget if missing, service Automatic + Running, unattended mode)
      Step 2  Windows OpenSSH Server (install if missing, sshd Automatic + Running, firewall TCP 22)
      Step 3  Power: never sleep / never hibernate on AC power (unless -SkipPowerConfig)
      Step 4  Sunshine streaming server (optional, asks Y/N unless -SkipSunshine)
      Step 5  Deploy the macOS SSH public key (administrators_authorized_keys with strict ACL,
              plus %USERPROFILE%\.ssh\authorized_keys for non-admin compatibility)

    The script re-launches itself elevated (one UAC "Yes" click) when not run as Administrator.
    It is idempotent: running it again will not duplicate keys or break existing settings.

.PARAMETER PublicKey
    The full macOS public key line, e.g. "ssh-ed25519 AAAA... comment".
    If omitted, the script asks for it interactively (press Enter to skip).

.PARAMETER SkipSunshine
    Do not ask about / install Sunshine.

.PARAMETER SkipPowerConfig
    Do not change AC power settings.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1 -PublicKey "ssh-ed25519 AAAA... mac-controller" -SkipSunshine
#>
[CmdletBinding()]
param(
    [string]$PublicKey = "",
    [switch]$SkipSunshine,
    [switch]$SkipPowerConfig
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Write-Step([string]$Text) {
    Write-Host ""
    Write-Host "=== $Text ===" -ForegroundColor Cyan
}
function Write-Ok([string]$Text)   { Write-Host "  [OK]   $Text" -ForegroundColor Green }
function Write-Info([string]$Text) { Write-Host "  [INFO] $Text" -ForegroundColor Gray }
function Write-Warn2([string]$Text) { Write-Host "  [WARN] $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host "  [FAIL] $Text" -ForegroundColor Red }

function Test-IsElevated {
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-TailscaleExe {
    $cmd = Get-Command tailscale.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        (Join-Path $env:ProgramFiles "Tailscale\tailscale.exe"),
        (Join-Path ${env:ProgramFiles(x86)} "Tailscale\tailscale.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return $null
}

function Install-WithWinget([string]$Id, [string]$Name) {
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Write-Warn2 "winget is not available. Please install $Name manually and run this script again."
        return $false
    }
    Write-Info "Installing $Name ($Id) with winget ..."
    & winget.exe install --id $Id -e --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        Write-Warn2 "winget returned exit code $LASTEXITCODE while installing $Name. Please review the output above."
        return $false
    }
    return $true
}

# Append a public key to a file if not already present. Writes UTF-8 without BOM, LF line endings.
function Add-PublicKeyToFile([string]$Path, [string]$Key) {
    $lines = @()
    if (Test-Path $Path) {
        $lines = @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue | Where-Object { $_ -ne $null })
    }
    $keyBody = ($Key -split '\s+')[0..1] -join ' '   # compare "type + base64", ignore comment
    foreach ($line in $lines) {
        $parts = ($line.Trim() -split '\s+')
        if ($parts.Count -ge 2 -and (($parts[0..1] -join ' ') -eq $keyBody)) {
            Write-Info "Public key already present in $Path, skipping."
            return
        }
    }
    $out = @($lines | Where-Object { $_.Trim() -ne "" }) + $Key.Trim()
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, (($out -join "`n") + "`n"), $utf8NoBom)
    Write-Ok "Public key written to $Path"
}

# ---------------------------------------------------------------------------
# 0. Elevation: relaunch as Administrator (user clicks "Yes" on the UAC prompt once)
# ---------------------------------------------------------------------------
if (-not (Test-IsElevated)) {
    Write-Host "This script requires Administrator privileges. Requesting elevation - please click Yes in the UAC prompt." -ForegroundColor Yellow
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-NoExit", "-File", "`"$PSCommandPath`"")
    if ($PublicKey)      { $argList += @("-PublicKey", "`"$PublicKey`"") }
    if ($SkipSunshine)   { $argList += "-SkipSunshine" }
    if ($SkipPowerConfig){ $argList += "-SkipPowerConfig" }
    try {
        Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $argList | Out-Null
    } catch {
        Write-Fail "Could not obtain Administrator privileges (the UAC prompt may have been cancelled). Right-click PowerShell, choose 'Run as administrator', and try again."
    }
    exit
}

Write-Host ""
Write-Host "mac-win-remote-kit : Windows host setup" -ForegroundColor White
Write-Host "Computer: $env:COMPUTERNAME    User: $env:USERNAME"

$summary = [ordered]@{}

# ---------------------------------------------------------------------------
# Step 1. Tailscale
# ---------------------------------------------------------------------------
Write-Step "Step 1/5  Tailscale"
$ts = Get-TailscaleExe
if (-not $ts) {
    Write-Info "Tailscale not detected, attempting to install it."
    [void](Install-WithWinget "Tailscale.Tailscale" "Tailscale")
    Start-Sleep -Seconds 3
    $ts = Get-TailscaleExe
}

$tsIp = ""
$tsName = ""
if (-not $ts) {
    Write-Fail "tailscale.exe still not found. Install it manually from https://tailscale.com/download and run this script again."
    $summary["Tailscale"] = "Not installed"
} else {
    Write-Ok "Tailscale is installed: $ts"
    $svc = Get-Service -Name "Tailscale" -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.StartType -ne "Automatic") { Set-Service -Name "Tailscale" -StartupType Automatic }
        if ($svc.Status -ne "Running") { Start-Service -Name "Tailscale"; Start-Sleep -Seconds 2 }
        $svc = Get-Service -Name "Tailscale"
        Write-Ok "Tailscale service status: $($svc.Status), startup type: $((Get-Service Tailscale).StartType)"
    } else {
        Write-Warn2 "Tailscale service not found."
    }

    # Enable unattended mode first (works even before login)
    & $ts set --unattended=true 2>$null
    if ($LASTEXITCODE -eq 0) { Write-Ok "Unattended mode enabled (stays online after sign-out or reboot)." }

    $state = ""
    try {
        $json = (& $ts status --json 2>$null) | Out-String | ConvertFrom-Json
        $state = [string]$json.BackendState
    } catch { $state = "" }

    if ($state -ne "Running") {
        Write-Info "Current Tailscale state: $state. Starting the sign-in flow."
        Write-Host "  If a login URL appears below, open it in your browser and sign in (all devices must use the same account)." -ForegroundColor Yellow
        # Run "tailscale up" with a timeout so the script never hangs forever.
        $p = Start-Process -FilePath $ts -ArgumentList @("up", "--unattended") -NoNewWindow -PassThru
        $deadline = (Get-Date).AddMinutes(5)
        while (-not $p.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 3
            try {
                $json = (& $ts status --json 2>$null) | Out-String | ConvertFrom-Json
                if ([string]$json.BackendState -eq "Running") { break }
            } catch { }
        }
        if (-not $p.HasExited) {
            try { $p.Kill() } catch { }
            Read-Host "  Press Enter to continue once you have signed in via the browser" | Out-Null
        }
        & $ts set --unattended=true 2>$null
    }

    try {
        $json = (& $ts status --json 2>$null) | Out-String | ConvertFrom-Json
        $state = [string]$json.BackendState
        if ($json.Self) {
            $tsName = [string]$json.Self.HostName
            if ($json.Self.DNSName) { $tsName = ([string]$json.Self.DNSName).TrimEnd('.').Split('.')[0] }
        }
    } catch { }
    $tsIp = ((& $ts ip -4 2>$null) | Select-Object -First 1)
    if ($tsIp) { $tsIp = $tsIp.Trim() }

    if ($state -eq "Running" -and $tsIp) {
        Write-Ok "Tailscale is online. Hostname: $tsName    Tailscale IPv4: $tsIp"
        $summary["Tailscale"] = "Online ($tsIp)"
    } else {
        Write-Warn2 "Tailscale is not online yet (state: $state). Sign in and run this script again."
        $summary["Tailscale"] = "Not signed in"
    }
}

# ---------------------------------------------------------------------------
# Step 2. OpenSSH Server
# ---------------------------------------------------------------------------
Write-Step "Step 2/5  Windows OpenSSH Server"
try {
    $cap = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
    if ($cap.State -ne "Installed") {
        Write-Info "OpenSSH Server is not installed, installing ..."
        Add-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0" | Out-Null
    }
    Write-Ok "OpenSSH Server is installed."

    Set-Service -Name sshd -StartupType Automatic
    if ((Get-Service sshd).Status -ne "Running") { Start-Service sshd }
    $sshd = Get-Service sshd
    Write-Ok "sshd service status: $($sshd.Status), startup type: $($sshd.StartType)"

    $rule = Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue
    if (-not $rule) {
        New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
        Write-Ok "Created firewall rule OpenSSH-Server-In-TCP (TCP 22)."
    } else {
        if (@($rule | Where-Object { $_.Enabled -ne "True" }).Count -gt 0) {
            Enable-NetFirewallRule -Name "OpenSSH-Server-In-TCP"
        }
        Write-Ok "Firewall rule OpenSSH-Server-In-TCP is enabled (TCP 22)."
    }

    $listen = Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction SilentlyContinue
    if ($listen) { Write-Ok "Port 22 is listening." } else { Write-Warn2 "Port 22 is not listening. Try: Restart-Service sshd" }

    $cfg = Join-Path $env:ProgramData "ssh\sshd_config"
    if (Test-Path $cfg) {
        $m = Select-String -Path $cfg -Pattern '^\s*Match\s+Group\s+administrators' -ErrorAction SilentlyContinue
        if ($m) { Write-Info "sshd_config contains the default 'Match Group administrators' rule: public keys for administrator accounts must live in administrators_authorized_keys." }
    }
    $summary["OpenSSH"] = "sshd $($sshd.Status)"
} catch {
    Write-Fail "Failed to configure OpenSSH Server: $($_.Exception.Message)"
    $summary["OpenSSH"] = "Failed"
}

# ---------------------------------------------------------------------------
# Step 3. Power settings (AC: never sleep / never hibernate)
# ---------------------------------------------------------------------------
Write-Step "Step 3/5  Power settings (never sleep / never hibernate on AC power)"
if ($SkipPowerConfig) {
    Write-Info "-SkipPowerConfig specified, skipping."
    $summary["Power"] = "Skipped"
} else {
    & powercfg.exe /change standby-timeout-ac 0
    & powercfg.exe /change hibernate-timeout-ac 0
    Write-Ok "Configured: sleep on AC = Never, hibernate on AC = Never."
    Write-Info "Keep laptops plugged in. Set the lid-close action under 'Power Options > Choose what closing the lid does' to 'Do nothing'."
    $summary["Power"] = "Never sleep/hibernate on AC"
}

# ---------------------------------------------------------------------------
# Step 4. Sunshine (optional)
# ---------------------------------------------------------------------------
Write-Step "Step 4/5  Sunshine remote desktop streaming (optional)"
$sunshineInstalled = (Test-Path (Join-Path $env:ProgramFiles "Sunshine")) -or
                     [bool](Get-Service -Name "SunshineService" -ErrorAction SilentlyContinue)
if ($SkipSunshine) {
    Write-Info "-SkipSunshine specified, skipping."
    $summary["Sunshine"] = $(if ($sunshineInstalled) { "Installed (check skipped)" } else { "Skipped" })
} elseif ($sunshineInstalled) {
    Write-Ok "Sunshine is installed."
    $svc = Get-Service -Name "SunshineService" -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.StartType -ne "Automatic") { Set-Service -Name "SunshineService" -StartupType Automatic }
        if ($svc.Status -ne "Running") { Start-Service -Name "SunshineService" }
        Write-Ok "SunshineService status: $((Get-Service SunshineService).Status)"
    }
    $summary["Sunshine"] = "Installed"
} else {
    $ans = Read-Host "  Install Sunshine (remote desktop streaming, used with Moonlight on the Mac)? [Y/N]"
    if ($ans -match '^[Yy]') {
        if (Install-WithWinget "LizardByte.Sunshine" "Sunshine") {
            Write-Ok "Sunshine installed. On first use, open https://localhost:47990 in a browser on this PC to create the web admin account."
            $summary["Sunshine"] = "Installed"
        } else {
            $summary["Sunshine"] = "Install failed"
        }
    } else {
        Write-Info "Skipping Sunshine."
        $summary["Sunshine"] = "Skipped"
    }
}

# ---------------------------------------------------------------------------
# Step 5. Deploy macOS public key
# ---------------------------------------------------------------------------
Write-Step "Step 5/5  Deploy the macOS SSH public key"
if (-not $PublicKey) {
    Write-Host "  Paste the full single line from ~/.ssh/id_ed25519.pub on your Mac (starts with ssh-ed25519)." -ForegroundColor Yellow
    Write-Host "  If you have not generated it yet, just press Enter to skip; you can run this script again later." -ForegroundColor Yellow
    $PublicKey = Read-Host "  Public key"
}
$PublicKey = ($PublicKey | Out-String).Trim()

if (-not $PublicKey) {
    Write-Info "No public key provided, skipping this step."
    $summary["Public key"] = "Skipped"
} elseif ($PublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-\S+|sk-\S+)\s+[A-Za-z0-9+/=]+(\s+.*)?$') {
    Write-Fail "Invalid public key format. It must be a single line starting with ssh-ed25519. Nothing was written."
    $summary["Public key"] = "Invalid format"
} else {
    # Is the SSH login account an administrator? (Administrators group membership)
    $isAdminAccount = $false
    try {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $members = Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction Stop
        foreach ($m in $members) { if ($m.SID.Value -eq $sid) { $isAdminAccount = $true } }
    } catch {
        # Fallback for systems where Get-LocalGroupMember fails (e.g. some domain setups)
        $isAdminAccount = Test-IsElevated
    }

    # 5a. User-level file (used when the account is NOT an administrator)
    $userSsh = Join-Path $env:USERPROFILE ".ssh"
    if (-not (Test-Path $userSsh)) { New-Item -ItemType Directory -Path $userSsh | Out-Null }
    Add-PublicKeyToFile (Join-Path $userSsh "authorized_keys") $PublicKey

    # 5b. Admin-level file (used when the account IS an administrator, per default sshd_config)
    if ($isAdminAccount) {
        Write-Info "This account is a member of Administrators, so OpenSSH reads administrators_authorized_keys."
        $adminKeys = Join-Path $env:ProgramData "ssh\administrators_authorized_keys"
        $sshDir = Split-Path $adminKeys
        if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir | Out-Null }
        Add-PublicKeyToFile $adminKeys $PublicKey
        # Strict ACL: disable inheritance, only Administrators (S-1-5-32-544) and SYSTEM (S-1-5-18).
        # SIDs are used so the command works on localized (e.g. Chinese) Windows.
        & icacls.exe $adminKeys /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F" | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "Permissions set on $adminKeys (only Administrators and SYSTEM have access)."
        } else {
            Write-Warn2 "Failed to set permissions on $adminKeys. Fix them manually with icacls (see the Troubleshooting section of the README)."
        }
        $summary["Public key"] = "Deployed (admin file + user file)"
    } else {
        Write-Info "This account is not an administrator, so OpenSSH reads %USERPROFILE%\.ssh\authorized_keys."
        $summary["Public key"] = "Deployed (user file)"
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Step "Setup complete / Summary"
foreach ($k in $summary.Keys) { Write-Host ("  {0,-10} : {1}" -f $k, $summary[$k]) }
Write-Host ""
Write-Host "  This PC's Tailscale IPv4 : $(if ($tsIp) { $tsIp } else { '(not available, run: tailscale ip -4)' })" -ForegroundColor White
Write-Host "  This PC's Tailscale name : $(if ($tsName) { $tsName } else { '(not available)' })"
Write-Host "  Windows username         : $env:USERNAME" -ForegroundColor White
Write-Host ""
Write-Host "  Next, on your Mac, run:" -ForegroundColor White
Write-Host "    ./scripts/setup-macos.sh" -ForegroundColor Green
Write-Host "  When prompted, enter an alias (e.g. win-desktop), the Tailscale IP above, and the Windows username."
Write-Host ""
Read-Host "Press Enter to close this window" | Out-Null
