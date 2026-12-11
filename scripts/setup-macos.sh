#!/usr/bin/env bash
# mac-win-remote-kit : macOS controller one-stop setup
#
# What it does (interactive, idempotent):
#   1. Check Homebrew; offer to install missing Tailscale / Moonlight / Visual Studio Code
#   2. Check Tailscale login status; pause if you need to sign in
#   3. Install VS Code extension "Remote - SSH" if missing
#   4. Check / generate ~/.ssh/id_ed25519 (never overwrites an existing key without asking)
#   5. Print the public key so you can give it to setup-windows.ps1
#   6. Add / update a host entry in ~/.ssh/config (other hosts are left untouched)
#   7. Live connectivity check: tailscale ping, TCP 22, passwordless SSH
#
# Usage: ./scripts/setup-macos.sh
set -euo pipefail

SSH_DIR="$HOME/.ssh"
KEY="$SSH_DIR/id_ed25519"
CONFIG="$SSH_DIR/config"

if [[ -t 1 ]]; then
  C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_FAIL=$'\033[31m'; C_HEAD=$'\033[36m'; C_OFF=$'\033[0m'
else
  C_OK=""; C_WARN=""; C_FAIL=""; C_HEAD=""; C_OFF=""
fi
step() { printf '\n%s=== %s ===%s\n' "$C_HEAD" "$*" "$C_OFF"; }
ok()   { printf '  %s[OK]%s   %s\n' "$C_OK" "$C_OFF" "$*"; }
info() { printf '  [INFO] %s\n' "$*"; }
warn() { printf '  %s[WARN]%s %s\n' "$C_WARN" "$C_OFF" "$*"; }
fail() { printf '  %s[FAIL]%s %s\n' "$C_FAIL" "$C_OFF" "$*"; }

ask_yn() { # ask_yn "question" -> returns 0 for yes
  local ans=""
  read -r -p "  $1 [y/N] " ans || ans=""
  [[ "$ans" =~ ^[Yy]([Ee][Ss])?$ ]]
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  warn "This script targets macOS, but the current system is $(uname -s). Some checks may not apply."
fi

# ---------------------------------------------------------------------------
# Locate tools
# ---------------------------------------------------------------------------
find_brew() {
  if command -v brew >/dev/null 2>&1; then command -v brew; return; fi
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [[ -x "$b" ]] && { echo "$b"; return; }
  done
  return 1
}

find_tailscale() {
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale; return; fi
  for t in /Applications/Tailscale.app/Contents/MacOS/Tailscale \
           /usr/local/bin/tailscale /opt/homebrew/bin/tailscale; do
    [[ -x "$t" ]] && { echo "$t"; return; }
  done
  return 1
}

find_code() {
  if command -v code >/dev/null 2>&1; then command -v code; return; fi
  local c="/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
  [[ -x "$c" ]] && { echo "$c"; return; }
  return 1
}

# ---------------------------------------------------------------------------
# 1. Apps
# ---------------------------------------------------------------------------
step "1/7  Checking controller apps (Tailscale / Moonlight / VS Code)"
BREW="$(find_brew || true)"
if [[ -n "$BREW" ]]; then ok "Homebrew: $BREW"; else info "Homebrew not detected (already installed apps are unaffected; missing apps can be installed manually)."; fi

check_app() { # check_app "App name" "/Applications/X.app" "cask-name" "download-url"
  local name="$1" path="$2" cask="$3" url="$4"
  if [[ -d "$path" ]]; then ok "$name is installed"; return; fi
  warn "$name is not installed"
  if [[ -n "$BREW" ]] && ask_yn "Install ${name} with Homebrew?"; then
    "$BREW" install --cask "$cask" || warn "Failed to install $name. Please download it manually: $url"
    [[ -d "$path" ]] && ok "$name installed"
  else
    info "Please download and install ${name} manually: $url"
  fi
}
check_app "Tailscale" "/Applications/Tailscale.app" "tailscale-app" "https://tailscale.com/download/mac"
check_app "Moonlight" "/Applications/Moonlight.app" "moonlight" "https://moonlight-stream.org/"
check_app "Visual Studio Code" "/Applications/Visual Studio Code.app" "visual-studio-code" "https://code.visualstudio.com/"

# ---------------------------------------------------------------------------
# 2. Tailscale login
# ---------------------------------------------------------------------------
step "2/7  Checking Tailscale sign-in status"
TS="$(find_tailscale || true)"
if [[ -z "$TS" ]]; then
  warn "Could not find the tailscale command. Install and open Tailscale, then run this script again."
else
  if ! "$TS" status >/dev/null 2>&1; then
    warn "Tailscale is not signed in or not running."
    info "Open the Tailscale icon in the menu bar and sign in (use the same account as on the Windows host)."
    "$TS" up >/dev/null 2>&1 || true
    read -r -p "  Press Enter once you have signed in ... " _ || true
  fi
  if "$TS" status >/dev/null 2>&1; then
    ok "Tailscale is signed in. Current devices:"
    "$TS" status 2>/dev/null | sed 's/^/    /' || true
  else
    warn "Tailscale is still not ready; the connectivity checks below may fail."
  fi
fi

# ---------------------------------------------------------------------------
# 3. VS Code Remote - SSH
# ---------------------------------------------------------------------------
step "3/7  VS Code Remote - SSH extension"
CODE="$(find_code || true)"
if [[ -z "$CODE" ]]; then
  info "VS Code not found, skipping extension install."
elif "$CODE" --list-extensions 2>/dev/null | grep -qi '^ms-vscode-remote\.remote-ssh$'; then
  ok "Remote - SSH extension is installed"
else
  info "Installing the Remote - SSH extension ..."
  if "$CODE" --install-extension ms-vscode-remote.remote-ssh >/dev/null 2>&1; then
    ok "Remote - SSH extension installed"
  else
    warn "Extension install failed. You can install it manually by searching for \"Remote - SSH\" in the VS Code Extensions view."
  fi
fi

# ---------------------------------------------------------------------------
# 4. SSH key
# ---------------------------------------------------------------------------
step "4/7  SSH key (ed25519)"
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
if [[ -f "$KEY" ]]; then
  ok "Key ${KEY} already exists, leaving it unchanged."
  if [[ ! -f "$KEY.pub" ]]; then
    info "Public key file missing, deriving it from the private key ..."
    ssh-keygen -y -f "$KEY" > "$KEY.pub"
  fi
else
  info "No ${KEY} found. Generating a new ed25519 key pair (no passphrase, for passwordless login and VS Code remote connections)..."
  ssh-keygen -t ed25519 -N "" -C "mac-win-remote-kit@$(hostname -s)" -f "$KEY" -q
  ok "Key generated."
fi
chmod 600 "$KEY"
chmod 644 "$KEY.pub"

# ---------------------------------------------------------------------------
# 5. Show public key
# ---------------------------------------------------------------------------
step "5/7  Your public key (copy the whole line and paste it into the setup-windows.ps1 prompt on Windows)"
echo
sed 's/^/    /' "$KEY.pub"
echo
info "You can view it again at any time with: cat ~/.ssh/id_ed25519.pub"
info "If this public key is already deployed on the Windows host, just continue."

# ---------------------------------------------------------------------------
# 6. ~/.ssh/config
# ---------------------------------------------------------------------------
step "6/7  Configuring a host alias in ~/.ssh/config"
ALIAS=""; HOSTIP=""; WINUSER=""
read -r -p "  Host alias (e.g. win-desktop): " ALIAS || true
read -r -p "  Tailscale IPv4 or MagicDNS name of the Windows host (e.g. 100.x.y.z): " HOSTIP || true
read -r -p "  Windows username: " WINUSER || true

ALIAS="$(echo "$ALIAS" | tr -d '[:space:]')"
HOSTIP="$(echo "$HOSTIP" | tr -d '[:space:]')"
WINUSER="$(echo "$WINUSER" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"

if [[ -z "$ALIAS" || -z "$HOSTIP" || -z "$WINUSER" ]]; then
  warn "Alias, address, or username is empty. Skipping the ~/.ssh/config update."
  ALIAS=""
else
  if [[ ! "$ALIAS" =~ ^[A-Za-z0-9._-]+$ ]]; then
    fail "The alias may only contain letters, digits, dots, underscores, and hyphens. Skipping the update."
    ALIAS=""
  fi
fi

if [[ -n "$ALIAS" ]]; then
  touch "$CONFIG"
  cp "$CONFIG" "$CONFIG.bak.$(date +%Y%m%d%H%M%S)"
  TMP="$(mktemp)"
  # Rewrite only the block whose Host line names exactly this alias; keep everything else.
  awk -v alias="$ALIAS" -v host="$HOSTIP" -v user="$WINUSER" '
    function flush(   i, seen_h, seen_u, seen_i, seen_s) {
      if (!inblk) return
      na = 0
      if (target) {
        print blk[1]
        last = n
        while (last > 1 && blk[last] ~ /^[ \t]*$/) last--
        for (i = 2; i <= last; i++) {
          line = blk[i]
          low = tolower(line)
          if (low ~ /^[ \t]*hostname[ \t=]/)            { print "  HostName " host; seen_h = 1 }
          else if (low ~ /^[ \t]*user[ \t=]/)           { print "  User " user; seen_u = 1 }
          else if (low ~ /^[ \t]*identityfile[ \t=]/)   { print line; seen_i = 1 }
          else if (low ~ /^[ \t]*serveraliveinterval[ \t=]/) { print line; seen_s = 1 }
          else print line
        }
        # Insert missing keys; keep trailing blank lines at the end of the block
        if (!seen_h) add[++na] = "  HostName " host
        if (!seen_u) add[++na] = "  User " user
        if (!seen_i) add[++na] = "  IdentityFile ~/.ssh/id_ed25519"
        if (!seen_s) add[++na] = "  ServerAliveInterval 60"
        found = 1
        # (missing keys are inserted just before trailing blank lines, see below)
        for (i = 1; i <= na; i++) print add[i]
        for (i = last + 1; i <= n; i++) print blk[i]
      } else {
        for (i = 1; i <= n; i++) print blk[i]
      }
      inblk = 0; target = 0; n = 0
    }
    {
      if (tolower($1) == "host" || tolower($1) == "match") {
        flush()
        inblk = 1; n = 1; blk[1] = $0; target = 0
        if (tolower($1) == "host") {
          for (i = 2; i <= NF; i++) if (tolower($i) == tolower(alias)) target = 1
        }
        next
      }
      if (inblk) { blk[++n] = $0; next }
      print
    }
    END {
      flush()
      if (!found) {
        print ""
        print "Host " alias
        print "  HostName " host
        print "  User " user
        print "  IdentityFile ~/.ssh/id_ed25519"
        print "  ServerAliveInterval 60"
      }
    }
  ' "$CONFIG" > "$TMP"
  mv "$TMP" "$CONFIG"
  chmod 600 "$CONFIG"
  ok "Wrote Host ${ALIAS} to ~/.ssh/config (a backup of the previous file is saved as ~/.ssh/config.bak.*)"
  ssh -G "$ALIAS" 2>/dev/null | awk '/^(hostname|user|identityfile|serveraliveinterval) / { print "    " $0 }' || true
fi

# ---------------------------------------------------------------------------
# 7. Connectivity check
# ---------------------------------------------------------------------------
step "7/7  Connectivity check"
if [[ -z "$ALIAS" ]]; then
  info "No host alias available, skipping the connectivity check."
  exit 0
fi

if [[ -n "$TS" ]]; then
  if "$TS" ping -c 2 --timeout 5s "$HOSTIP" 2>&1 | sed 's/^/    /'; then
    ok "tailscale ping finished (\"via <LAN IP>\" means a direct connection, \"via DERP\" means relayed)"
  else
    warn "tailscale ping failed. Make sure the Windows host is powered on and signed in to Tailscale."
  fi
fi

TARGET_IP="$(ssh -G "$ALIAS" 2>/dev/null | awk '/^hostname / { print $2 }')"
TARGET_IP="${TARGET_IP:-$HOSTIP}"
if nc -z -w 3 "$TARGET_IP" 22 >/dev/null 2>&1; then
  ok "TCP port 22 is reachable ($TARGET_IP)"
else
  fail "TCP port 22 is not reachable. On Windows, check that the sshd service is running and the firewall allows port 22."
fi

if ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "$ALIAS" "hostname && whoami" 2>/tmp/mac-win-remote-kit-ssh.err | sed 's/^/    /'; then
  ok "Passwordless SSH login succeeded! From now on you can simply run: ssh $ALIAS"
  info "Open WSL on the Windows host: ssh -t $ALIAS wsl"
  info "VS Code: remote icon in the bottom-left corner > Connect to Host... > $ALIAS"
else
  fail "Passwordless SSH login failed:"
  sed 's/^/    /' /tmp/mac-win-remote-kit-ssh.err || true
  if grep -q "Permission denied" /tmp/mac-win-remote-kit-ssh.err 2>/dev/null; then
    info "Common causes: the public key has not been deployed to Windows yet, or the permissions on the administrators key file are wrong. Run setup-windows.ps1 on Windows and paste the public key shown above."
  fi
fi
rm -f /tmp/mac-win-remote-kit-ssh.err
echo
info "Full diagnostics: ./scripts/verify.sh $ALIAS"
