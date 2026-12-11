# mac-win-remote-kit

Securely control one or more **Windows** PCs from a **macOS** computer over **Tailscale**:

- Command-line remote access: passwordless SSH login to Windows (PowerShell), or straight into Linux inside WSL2;
- Graphical remote development: VS Code `Remote - SSH`;
- Remote desktop streaming: Sunshine on Windows + Moonlight on the Mac (low-latency video and keyboard/mouse control);
- File transfer: `scp` / `sftp` / VS Code.

The project ships two **interactive one-stop setup scripts** and one **read-only diagnostics script**, plus a complete manual guide so you can see what each step does and how to troubleshoot problems.

> All hostnames, usernames, and IP addresses in this document are examples (such as `win-desktop`, `100.x.y.z`, and `winuser`). Replace them with your own values.

---

## Table of Contents

1. [Architecture Overview](#1-architecture-overview)
2. [Configuration Inventory](#2-configuration-inventory)
3. [Setup Order and Dependencies](#3-setup-order-and-dependencies)
4. [Quick Start (Recommended)](#4-quick-start-recommended)
5. [Manual Step-by-Step Setup](#5-manual-step-by-step-setup)
6. [Verification and Diagnostics](#6-verification-and-diagnostics)
7. [Daily Usage](#7-daily-usage)
8. [Key Rotation and 2-Minute Disaster Recovery](#8-key-rotation-and-2-minute-disaster-recovery)
9. [Adding a Second or Third Windows Host](#9-adding-a-second-or-third-windows-host)
10. [Recommended Tailscale Admin Console Settings](#10-recommended-tailscale-admin-console-settings)
11. [Troubleshooting FAQ](#11-troubleshooting-faq)
12. [Security Recommendations](#12-security-recommendations)
13. [License](#13-license)

---

## 1. Architecture Overview

```text
 +--------------------------+                                   +----------------------------------+
 |   macOS controller       |                                   |   Windows host                   |
 |                          |                                   |                                  |
 |  Terminal (ssh / scp)    |      Tailscale virtual LAN        |  Tailscale (service + Unattended)|
 |  VS Code + Remote - SSH  | --------------------------------> |  OpenSSH Server (sshd, TCP 22)   |
 |  Moonlight (desktop      |   Prefer peer-to-peer direct      |  WSL2 (optional, Linux dev env)  |
 |             streaming)   |   (P2P, UDP)                      |  Sunshine (optional, streaming   |
 |                          |   Fall back to DERP relay         |            server)               |
 |  ~/.ssh/id_ed25519       |   when direct fails               |  Power: never sleep/hibernate    |
 |                          |                                   |         on AC power              |
 +--------------------------+                                   +----------------------------------+
```

```mermaid
flowchart LR
    subgraph MAC["macOS controller"]
        T["Terminal<br/>ssh / scp"]
        V["VS Code<br/>Remote - SSH"]
        M["Moonlight"]
        K["~/.ssh/id_ed25519<br/>~/.ssh/config"]
    end

    subgraph TS["Tailscale virtual LAN (end-to-end encrypted)"]
        P2P["Preferred: P2P direct"]
        DERP["Fallback: DERP relay"]
    end

    subgraph WIN["Windows host"]
        S["OpenSSH Server<br/>sshd :22"]
        W["WSL2 Ubuntu<br/>(optional)"]
        U["Sunshine<br/>(optional)"]
    end

    T --> P2P
    V --> P2P
    M --> P2P
    K -.-> T
    P2P -. when direct is not possible .-> DERP
    P2P --> S
    DERP --> S
    P2P --> U
    S --> W
```

Key points:

- Tailscale puts both computers on the same encrypted virtual LAN. No matter which physical networks they are on, they can reach each other through a stable `100.x.y.z` address or a MagicDNS name. You do **not** need port forwarding on your router, and the SSH port is **never** exposed to the public internet.
- SSH handles the command line and development work; Sunshine/Moonlight handle viewing the desktop and using graphical apps. They complement each other: if SSH breaks, you can still get into the desktop through Moonlight to fix it.

---

## 2. Configuration Inventory

### 2.1 macOS controller

| Item | Configuration | Location / Command | Purpose |
|---|---|---|---|
| Tailscale | Installed and signed in (same account as Windows) | `/Applications/Tailscale.app` | Creates the virtual LAN |
| Tailscale CLI | Used directly or via its full path | `tailscale` or `/Applications/Tailscale.app/Contents/MacOS/Tailscale` | Check status, test connectivity with `tailscale ping` |
| SSH private key | `ed25519`, permissions `600` | `~/.ssh/id_ed25519` | The "key" for passwordless login; stays on this Mac and is never shared |
| SSH public key | Permissions `644` | `~/.ssh/id_ed25519.pub` | The "lock" deployed to Windows |
| SSH client config | One `Host` alias per Windows PC, with `HostName`, `User`, `IdentityFile ~/.ssh/id_ed25519`, `ServerAliveInterval 60` | `~/.ssh/config` | Type `ssh win-desktop` instead of a long command; keep-alives prevent idle disconnects |
| Host keys | Recorded on first connection | `~/.ssh/known_hosts` | Prevents man-in-the-middle impersonation of the host |
| VS Code | `Remote - SSH` extension installed (`ms-vscode-remote.remote-ssh`) | VS Code Extensions view | Edit and run projects on Windows / WSL directly from the Mac |
| Moonlight | Installed and paired with Sunshine | `/Applications/Moonlight.app` | Remote desktop streaming |

Example `~/.ssh/config`:

```sshconfig
Host win-desktop
  HostName 100.x.y.z
  User winuser
  IdentityFile ~/.ssh/id_ed25519
  ServerAliveInterval 60
```

### 2.2 Windows host

| Item | Configuration | Location / Command | Purpose |
|---|---|---|---|
| Tailscale | Installed and signed in; `Tailscale` service **Automatic + Running** | `C:\Program Files\Tailscale\tailscale.exe` | Creates the virtual LAN, starts at boot |
| Tailscale Unattended | `tailscale set --unattended=true` (same as tray menu Preferences -> Run unattended; corresponds to the `ForceDaemon: true` preference) | Tailscale settings | Keeps Tailscale online after sign-out or a reboot that stops at the login screen |
| OpenSSH Server | Optional feature `OpenSSH.Server~~~~0.0.1.0`; `sshd` service **Automatic + Running** | `Get-Service sshd` | Provides the SSH service |
| Firewall | Inbound rule `OpenSSH-Server-In-TCP` enabled, TCP 22 | Windows Firewall | Allows SSH traffic |
| sshd configuration | Defaults kept: `PubkeyAuthentication yes`; the end of the file contains the default `Match Group administrators` / `AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys` | `C:\ProgramData\ssh\sshd_config` | Determines which file public keys are read from |
| Public keys for administrator accounts | Public key + strict ACL (inheritance disabled, Full control only for Administrators and SYSTEM) | `C:\ProgramData\ssh\administrators_authorized_keys` | The key file actually read when an **administrator account** logs in |
| Public keys for standard accounts | Public key | `%USERPROFILE%\.ssh\authorized_keys` | The key file read when a **non-administrator account** logs in |
| Power | Sleep on AC = Never, hibernate on AC = Never | `powercfg /change standby-timeout-ac 0`, `powercfg /change hibernate-timeout-ac 0` | Prevents the host from becoming unreachable after falling asleep |
| Sunshine (optional) | Installed, `SunshineService` Automatic + Running; create the web admin account at `https://localhost:47990` on first use | `C:\Program Files\Sunshine` | Desktop streaming server |
| WSL2 (optional) | Ubuntu or another distribution installed | `wsl --install` | Runs a Linux development environment (e.g. ROS 2) on Windows |

> **Key rule for administrator accounts**: if the Windows account used for login belongs to the Administrators group, Windows OpenSSH by default reads **only** `C:\ProgramData\ssh\administrators_authorized_keys` and ignores `authorized_keys` in the user profile. The script writes to both locations and fixes the permissions on the administrators file.

---

## 3. Setup Order and Dependencies

Follow the phases below in order. Each step depends on the result of the previous one:

| Phase | What to do | Machine | Why it depends on the previous phase |
|---|---|---|---|
| **Phase 1** | Install Tailscale, sign in, enable Unattended | Windows | All later remote access goes through Tailscale. You first need the Windows `100.x.y.z` address and hostname so the Mac can fill in the connection target. |
| **Phase 2** | Install and start OpenSSH Server, allow TCP 22 in the firewall | Windows | Only meaningful once the network is reachable (Phase 1); key deployment and connection tests both rely on sshd listening. |
| **Phase 3** | Power settings (never sleep/hibernate on AC), optionally install Sunshine | Windows | A remote host must stay awake, otherwise the services configured in Phase 2 become unreachable when it sleeps. Doing it together with the other Windows steps saves a second trip to that PC. |
| **Phase 4** | Install Tailscale and sign in with the same account; install Moonlight, VS Code, and Remote - SSH | macOS | The Mac must join the same tailnet before it can reach the Windows Tailscale address from Phase 1. |
| **Phase 5** | Generate the `ed25519` key, add the host alias to `~/.ssh/config` | macOS | The public key must exist before it can be deployed to Windows; the config entry needs the Windows address and username from Phase 1. |
| **Phase 6** | Deploy the Mac public key to Windows, verify passwordless login | Windows -> macOS | Depends on the public key from Phase 5 and sshd from Phase 2. Finish with `verify.sh` for an end-to-end check. |

```text
Phase 1        Phase 2         Phase 3          Phase 4         Phase 5          Phase 6
Windows        Windows         Windows          macOS           macOS            Windows + macOS
Tailscale ---> OpenSSH  -----> Power/Sunshine -> Tailscale ---> SSH key -------> Deploy key
+ Unattended   + firewall 22   (stay awake)      + client apps   + ssh config     + verify
```

---

## 4. Quick Start (Recommended)

### 4.1 Get the project

```bash
git clone https://github.com/<your-name>/mac-win-remote-kit.git
cd mac-win-remote-kit
chmod +x scripts/*.sh
```

You can also download and extract the ZIP archive.

### 4.2 Run on Windows (Phases 1-3; the public key can be deployed later)

Open PowerShell in the project folder (normal privileges are fine) and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\setup-windows.ps1
```

Optional parameters:

| Parameter | Description |
|---|---|
| `-PublicKey "ssh-ed25519 AAAA... comment"` | Pass the Mac public key directly; if omitted, the script asks you to paste it |
| `-SkipSunshine` | Do not ask about or install Sunshine |
| `-SkipPowerConfig` | Do not change power settings |

The script will, in order: request Administrator privileges -> check/install Tailscale and enable Unattended -> check/install OpenSSH Server and allow TCP 22 -> configure power -> ask whether to install Sunshine -> deploy the public key -> print a summary.

At the end it shows **this PC's Tailscale IPv4** and the **Windows username**. Note them down for the Mac side.

### 4.3 Run on macOS (Phases 4-5)

```bash
./scripts/setup-macos.sh
```

The script will, in order: check/install Tailscale, Moonlight, and VS Code -> check Tailscale sign-in -> install the Remote - SSH extension -> check/generate the SSH key -> **print your public key** -> ask for a host alias, the Windows Tailscale IP, and the Windows username, and write them to `~/.ssh/config` -> run connectivity checks.

### 4.4 Deploy the public key (Phase 6)

If the Mac had not generated its key yet when you ran step 4.2, copy the whole public key line printed in step 4.3 and run the Windows script once more:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\setup-windows.ps1 -PublicKey "ssh-ed25519 AAAA... (paste your full public key line)" -SkipSunshine
```

The script is idempotent: running it again does not duplicate the key or break existing settings.

### 4.5 Verify

```bash
./scripts/verify.sh win-desktop
```

### 4.6 Steps that require a human

The scripts handle downloading, installing, configuring, and saving automatically. Only the following need to be confirmed by you:

| Confirmation | Where it appears | Why |
|---|---|---|
| Click **Yes** in the UAC prompt | Windows, when running `setup-windows.ps1` | Installing system components and changing services and firewall rules requires Administrator privileges, and Windows does not let a program approve this by itself |
| Sign in to Tailscale in the browser | Both machines, first time using Tailscale | Account sign-in must be done by the account owner |
| Allow the system extension / VPN configuration on macOS | Mac, first time opening Tailscale | macOS security requirement |
| Paste the Mac public key | Windows, step 5 of `setup-windows.ps1` | The public key comes from the other computer |
| Enter the host alias, IP, and username | Mac, `setup-macos.sh` | Different for each host |
| Install Sunshine? (Y/N) | Windows, step 4 | Optional feature |
| Moonlight / Sunshine pairing PIN | When using desktop streaming | Pairing must be confirmed on both ends |

---

## 5. Manual Step-by-Step Setup

If you prefer not to use the scripts, or want to understand exactly what they do, follow these steps by hand.

### Phase 1: Install and configure Tailscale on Windows

1. Download and install Tailscale for Windows from <https://tailscale.com/download>, or run:

   ```powershell
   winget install --id Tailscale.Tailscale -e
   ```

2. Open Tailscale and sign in.
3. Open PowerShell as Administrator, check the service, and enable Unattended mode:

   ```powershell
   Get-Service Tailscale
   Set-Service -Name Tailscale -StartupType Automatic
   tailscale set --unattended=true
   ```

   Alternatively, right-click the Tailscale tray icon -> Preferences -> check **Run unattended**.

4. Show this PC's address and note it down:

   ```powershell
   tailscale ip -4
   tailscale status
   ```

### Phase 2: Install OpenSSH Server on Windows

In an **Administrator** PowerShell:

```powershell
# 1. Install (reports if already installed)
Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

# 2. Start and set to start automatically at boot
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic

# 3. Make sure the firewall allows TCP 22
Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP"
Enable-NetFirewallRule -Name "OpenSSH-Server-In-TCP"
# If the rule does not exist:
# New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22

# 4. Make sure port 22 is listening
Get-NetTCPConnection -LocalPort 22 -State Listen
```

Open `C:\ProgramData\ssh\sshd_config` and make sure these two default lines at the end are still present (do not delete them):

```text
Match Group administrators
       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
```

Optional: make PowerShell the default shell after SSH login:

```powershell
New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force
```

### Phase 3: Windows power settings and Sunshine (optional)

```powershell
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
powercfg /query SCHEME_CURRENT SUB_SLEEP
```

- Keep laptops plugged in. Under "Control Panel -> Power Options -> Choose what closing the lid does", set the lid-close action on AC power to "Do nothing".
- For remote desktop streaming, install Sunshine:

  ```powershell
  winget install --id LizardByte.Sunshine -e
  ```

  After installation, open <https://localhost:47990> in a browser on Windows (choose "proceed" on the self-signed certificate warning) and create the web admin account. Keep UPnP disabled and keep the web UI access origin at `lan` or `pc`.

### Phase 4: Install the client apps on macOS

1. Install Tailscale (<https://tailscale.com/download/mac> or the Mac App Store), open it, allow the system extension / VPN configuration, and sign in with the **same account as on Windows**.
2. If the `tailscale` command is not available in Terminal, add an alias:

   ```bash
   echo 'alias tailscale="/Applications/Tailscale.app/Contents/MacOS/Tailscale"' >> ~/.zshrc
   source ~/.zshrc
   tailscale status
   ```

3. Install Moonlight: <https://moonlight-stream.org/>.
4. Install VS Code: <https://code.visualstudio.com/>, then install the Remote - SSH extension:

   ```bash
   code --install-extension ms-vscode-remote.remote-ssh
   ```

   If the `code` command is not available, press `Cmd+Shift+P` in VS Code and run "Shell Command: Install 'code' command in PATH".

### Phase 5: Generate the key and configure SSH on macOS

1. Generate a key (if `~/.ssh/id_ed25519` already exists, skip this step and do not overwrite it):

   ```bash
   ls -l ~/.ssh/id_ed25519
   ssh-keygen -t ed25519 -C "mac-controller" -f ~/.ssh/id_ed25519
   chmod 600 ~/.ssh/id_ed25519
   ```

2. Show the public key and copy the whole line:

   ```bash
   cat ~/.ssh/id_ed25519.pub
   ```

3. Edit `~/.ssh/config` and append:

   ```sshconfig
   Host win-desktop
     HostName 100.x.y.z
     User winuser
     IdentityFile ~/.ssh/id_ed25519
     ServerAliveInterval 60
   ```

   `HostName` can also be the Tailscale MagicDNS name (e.g. `win-desktop`). After saving, set the permissions:

   ```bash
   chmod 600 ~/.ssh/config
   ```

### Phase 6: Deploy the public key on Windows

First check whether the login account is an administrator:

```powershell
(New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
```

**Administrator account** (output `True`) - run in an **Administrator** PowerShell, replacing `<full public key line>` with the line copied in Phase 5:

```powershell
$key = '<full public key line>'
$file = "$env:ProgramData\ssh\administrators_authorized_keys"
if (-not (Test-Path $file) -or -not (Select-String -Path $file -SimpleMatch $key -Quiet)) {
    [System.IO.File]::AppendAllText($file, $key + "`n", (New-Object System.Text.UTF8Encoding($false)))
}
icacls.exe $file /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F"
icacls.exe $file
```

> Why SIDs: `S-1-5-32-544` is the Administrators group and `S-1-5-18` is SYSTEM. On localized Windows the group names are translated, so using SIDs works on any language version.

**Standard account** (output `False`):

```powershell
New-Item -Force -ItemType Directory -Path "$env:USERPROFILE\.ssh" | Out-Null
Add-Content -Path "$env:USERPROFILE\.ssh\authorized_keys" -Value '<full public key line>'
```

**Moonlight pairing (optional)**: open Moonlight -> click "+" in the top-right corner and add the Windows Tailscale address -> click the host and note the 4-digit PIN -> on Windows open <https://localhost:47990> -> enter the PIN on the PIN page. If you are not next to the Windows PC, forward the Sunshine web UI to the Mac over SSH:

```bash
ssh -L 47990:localhost:47990 win-desktop
```

Then open <https://localhost:47990> in a browser on the Mac.

---

## 6. Verification and Diagnostics

```bash
./scripts/verify.sh                # list host aliases in ~/.ssh/config
./scripts/verify.sh win-desktop    # run all read-only checks against a host
```

What it checks:

1. Whether the Tailscale CLI exists and is signed in, and whether `netcheck` reports UDP support for direct connections;
2. Whether the local private and public keys exist, and whether the private key permissions are `600`;
3. Whether the alias exists in `~/.ssh/config`, plus its `ServerAliveInterval` and `IdentityFile` settings;
4. Whether `tailscale ping` reaches the host, and whether the path is direct or a DERP relay;
5. Whether TCP port 22 is reachable;
6. Passwordless SSH login (`BatchMode=yes`, so no password prompt appears and `known_hosts` is not modified);
7. Whether the VS Code `Remote - SSH` extension and Moonlight are installed.

Each check prints `PASS` / `WARN` / `FAIL`, and `WARN` and `FAIL` results include a fix hint. The script exits with a non-zero status if any check is `FAIL`.

---

## 7. Daily Usage

```bash
ssh win-desktop                         # log in to Windows (PowerShell or cmd)
ssh win-desktop "hostname && whoami"    # run a single command
ssh -t win-desktop wsl                  # open the default WSL2 distribution
ssh -t win-desktop wsl -d Ubuntu-24.04  # open a specific WSL2 distribution
scp ./file.txt win-desktop:Desktop/     # upload a file
scp win-desktop:Desktop/result.txt ./   # download a file
```

- VS Code: remote icon in the bottom-left corner -> **Connect to Host...** -> choose `win-desktop`. To work in WSL, choose "Connect to WSL" from the remote window.
- Moonlight: open it, click the host, and start the Desktop stream.

---

## 8. Key Rotation and 2-Minute Disaster Recovery

If the private key is lost, you switch to a new Mac, or you suspect the private key was exposed, you do **not** need to recover the old private key. Generate a new key pair and replace the public key on Windows; the old key stops working.

1. **Generate a new key on the Mac** (if the old key still exists, back it up or rename it first):

   ```bash
   mv ~/.ssh/id_ed25519 ~/.ssh/id_ed25519.old 2>/dev/null
   mv ~/.ssh/id_ed25519.pub ~/.ssh/id_ed25519.pub.old 2>/dev/null
   ssh-keygen -t ed25519 -C "mac-controller" -f ~/.ssh/id_ed25519
   cat ~/.ssh/id_ed25519.pub
   ```

2. **Replace the public key on Windows.** For an administrator account, run in an Administrator PowerShell:

   ```powershell
   $file = "$env:ProgramData\ssh\administrators_authorized_keys"
   [System.IO.File]::WriteAllText($file, '<new full public key line>' + "`n", (New-Object System.Text.UTF8Encoding($false)))
   icacls.exe $file /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F"
   ```

   Alternatively, run `setup-windows.ps1 -PublicKey "<new full public key line>"` to append the new key, then delete the old key line from the file manually.

3. **Verify on the Mac**:

   ```bash
   ./scripts/verify.sh win-desktop
   ```

**Fallback access**: keep Windows password login or the Moonlight remote desktop as a backup way in. If something goes wrong with the key, you can still get into Windows and fix it using the steps above.

---

## 9. Adding a Second or Third Windows Host

1. Run `setup-windows.ps1` on the new Windows PC, sign in to the **same** Tailscale account, and note its Tailscale IP and username.
2. Deploy the **same Mac public key** (`~/.ssh/id_ed25519.pub`) to the new PC (step 5 of the script handles this).
3. Run `setup-macos.sh` on the Mac again and enter a new alias (e.g. `win-laptop`), the IP, and the username. The script only adds or updates that alias and leaves existing hosts untouched.
4. Verify:

   ```bash
   ./scripts/verify.sh win-laptop
   ```

---

## 10. Recommended Tailscale Admin Console Settings

In <https://login.tailscale.com/admin/machines>:

- **Disable key expiry for the Windows hosts** (menu on the right of the machine -> Disable key expiry). By default the login expires after 180 days, after which a remote host suddenly becomes unreachable.
- Give devices short, lowercase names to make MagicDNS easy to use.
- Make sure all devices are in the same tailnet (same account, or invited to it).

---

## 11. Troubleshooting FAQ

### Q1: `Permission denied (publickey...)` even though the public key was copied over

The most common cause is that the Windows account is an administrator but the key was placed in `%USERPROFILE%\.ssh\authorized_keys`. Administrator accounts only read `C:\ProgramData\ssh\administrators_authorized_keys`.

The second common cause is wrong **permissions (ACL)** on that file: if other users are allowed to write to it, sshd refuses to use it for security reasons. Fix (Administrator PowerShell):

```powershell
icacls.exe "$env:ProgramData\ssh\administrators_authorized_keys" /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F"
icacls.exe "$env:ProgramData\ssh\administrators_authorized_keys"
```

Correct permissions list only `BUILTIN\Administrators:(F)` (or its localized name) and `NT AUTHORITY\SYSTEM:(F)`.

To see the detailed reason, check `Get-WinEvent -LogName OpenSSH/Operational -MaxEvents 20` on Windows, or run `ssh -v win-desktop` on the Mac.

### Q2: `Host key verification failed` or `REMOTE HOST IDENTIFICATION HAS CHANGED`

- On the first connection, type `yes` to confirm the fingerprint.
- If OpenSSH or Windows was reinstalled, the host key changes. After confirming it really is your own host, remove the old entry:

  ```bash
  ssh-keygen -R 100.x.y.z
  ssh-keygen -R win-desktop
  ```

### Q3: TCP port 22 is not reachable (`nc` times out or `Connection refused`)

Check in an Administrator PowerShell on Windows:

```powershell
Get-Service sshd
Start-Service sshd
Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" | Format-List Name, Enabled, Direction, Action
Get-NetTCPConnection -LocalPort 22 -State Listen
```

`Connection refused` usually means sshd is not running; a timeout suggests checking whether Tailscale is online or whether other security software is blocking the connection.

### Q4: `tailscale ping` shows `via DERP(...)` and things feel slower than usual

Tailscale prefers a peer-to-peer direct connection. When NAT or firewalls on either side block direct UDP, it falls back to a DERP relay server. Relayed connections are still encrypted and usable, but latency and bandwidth depend on the relay.

- Inspect the network: `tailscale netcheck`
- See the current connection type: `tailscale status` or `tailscale ping <host>`
- Two devices on the same LAN usually connect directly; if not, check whether the router has AP isolation enabled or the firewall restricts UDP.

### Q5: Cannot connect after Windows reboots

- Make sure Tailscale Unattended mode is enabled: check the relevant preference with `tailscale debug prefs`, or run `tailscale set --unattended=true` again.
- Make sure the `sshd` and `Tailscale` services have startup type Automatic.
- Make sure Windows did not go to sleep: `powercfg /query SCHEME_CURRENT SUB_SLEEP`.
- If Windows is waiting for updates to install or for BitLocker to be unlocked, you may need to handle it in person once.

### Q6: Tailscale shows the host as offline, but the PC is clearly on

The login key may have expired. Check the device status in the Tailscale admin console, sign in again if needed, and disable key expiry for hosts that run unattended for long periods (see Section 10).

### Q7: VS Code Remote - SSH fails to connect

First confirm in Terminal that `ssh win-desktop` logs in without a password. VS Code relies on `~/.ssh/config`, so once the command line works, VS Code usually works too. Then check that the Remote - SSH extension is installed.

### Q8: Running the PowerShell script says running scripts is disabled

Run it with `powershell -ExecutionPolicy Bypass -File .\scripts\setup-windows.ps1`, which relaxes the policy for this one execution only.

---

## 12. Security Recommendations

- **Never upload, share, or commit your private key.** The `.gitignore` in this repository already ignores common key files.
- The public key can be shared freely and deployed to any machine you need to log in to.
- After confirming that key login works, consider disabling SSH password login: set `PasswordAuthentication no` in `C:\ProgramData\ssh\sshd_config`, then run `Restart-Service sshd`. Before changing it, keep an open session or Moonlight as a way back in.
- Do not forward port 22 to the public internet on your router; all access goes through Tailscale.
- Use strong passwords for the Windows account and the Sunshine web UI.

---

## 13. License

[MIT License](LICENSE)
