#!/usr/bin/env bash
# mac-win-remote-kit : read-only verification & diagnostics
#
# Usage:
#   ./scripts/verify.sh                 # list host aliases in ~/.ssh/config
#   ./scripts/verify.sh <host_alias>    # run all checks against that host
#
# This script never modifies any file or setting. It does not write known_hosts:
# unknown host keys are reported as WARN instead of being accepted automatically.
set -uo pipefail

ALIAS="${1:-}"
SSH_DIR="$HOME/.ssh"
KEY="$SSH_DIR/id_ed25519"
CONFIG="$SSH_DIR/config"

if [[ -t 1 ]]; then
  C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_FAIL=$'\033[31m'; C_HEAD=$'\033[36m'; C_OFF=$'\033[0m'
else
  C_OK=""; C_WARN=""; C_FAIL=""; C_HEAD=""; C_OFF=""
fi

PASS_N=0; WARN_N=0; FAIL_N=0
RESULTS=()
pass() { PASS_N=$((PASS_N+1)); RESULTS+=("PASS|$1"); printf '  %s[PASS]%s %s\n' "$C_OK" "$C_OFF" "$1"; }
warn() { WARN_N=$((WARN_N+1)); RESULTS+=("WARN|$1"); printf '  %s[WARN]%s %s\n' "$C_WARN" "$C_OFF" "$1"; [[ -n "${2:-}" ]] && printf '         -> %s\n' "$2"; return 0; }
bad()  { FAIL_N=$((FAIL_N+1)); RESULTS+=("FAIL|$1"); printf '  %s[FAIL]%s %s\n' "$C_FAIL" "$C_OFF" "$1"; [[ -n "${2:-}" ]] && printf '         -> %s\n' "$2"; return 0; }
step() { printf '\n%s=== %s ===%s\n' "$C_HEAD" "$*" "$C_OFF"; }
note() { printf '         %s\n' "$*"; }

find_tailscale() {
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale; return; fi
  for t in /Applications/Tailscale.app/Contents/MacOS/Tailscale \
           /usr/local/bin/tailscale /opt/homebrew/bin/tailscale \
           "/c/Program Files/Tailscale/tailscale.exe"; do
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

list_hosts() {
  [[ -f "$CONFIG" ]] || return 0
  awk 'tolower($1) == "host" { for (i = 2; i <= NF; i++) if ($i !~ /[*?!]/) print $i }' "$CONFIG"
}

if [[ "$ALIAS" == "-h" || "$ALIAS" == "--help" ]]; then
  sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

echo "mac-win-remote-kit read-only diagnostics  ($(date '+%Y-%m-%d %H:%M:%S %Z'))"

# ---------------------------------------------------------------------------
# No alias: list configured hosts
# ---------------------------------------------------------------------------
if [[ -z "$ALIAS" ]]; then
  step "Host aliases configured in ~/.ssh/config"
  HOSTS="$(list_hosts)"
  if [[ -n "$HOSTS" ]]; then
    echo "$HOSTS" | sed 's/^/    /'
    echo
    echo "Usage: ./scripts/verify.sh <host_alias>    e.g. ./scripts/verify.sh $(echo "$HOSTS" | head -n1)"
  else
    echo "    (no host aliases found)"
    echo
    echo "Run ./scripts/setup-macos.sh to add a host, or pass an alias: ./scripts/verify.sh <host_alias>"
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# 1. Tailscale
# ---------------------------------------------------------------------------
step "1. Tailscale"
TS="$(find_tailscale || true)"
TS_ONLINE=0
if [[ -z "$TS" ]]; then
  bad "Could not find the tailscale CLI" "Install Tailscale: https://tailscale.com/download"
else
  pass "Found Tailscale CLI: $TS"
  if TS_STATUS="$("$TS" status 2>&1)"; then
    TS_ONLINE=1
    pass "Tailscale is signed in and running"
    echo "$TS_STATUS" | sed 's/^/         /'
  else
    bad "Tailscale is not signed in or not running" "Open Tailscale and sign in. Details: $TS_STATUS"
  fi
fi

if [[ -n "$TS" && $TS_ONLINE -eq 1 ]]; then
  NETCHECK="$("$TS" netcheck 2>&1 || true)"
  if echo "$NETCHECK" | grep -q "UDP: true"; then
    pass "Network supports UDP, so peer-to-peer direct connections are possible"
  else
    warn "The network may not support UDP; connections may fall back to a DERP relay" "Check whether your router or firewall restricts UDP. Relayed connections work but have higher latency."
  fi
  NEAREST="$(echo "$NETCHECK" | awk -F': ' '/Nearest DERP/ { print $2 }')"
  [[ -n "$NEAREST" ]] && note "Nearest DERP relay region: $NEAREST"
fi

# ---------------------------------------------------------------------------
# 2. Local SSH key & config
# ---------------------------------------------------------------------------
step "2. Local SSH key and ~/.ssh/config"
if [[ -f "$KEY" ]]; then
  PERM="$(stat -f '%Lp' "$KEY" 2>/dev/null || stat -c '%a' "$KEY" 2>/dev/null)"
  if [[ "$PERM" == "600" ]]; then
    pass "Private key $KEY exists with permissions 600"
  else
    warn "Private key $KEY exists, but its permissions are $PERM" "Run: chmod 600 ~/.ssh/id_ed25519"
  fi
else
  bad "Private key $KEY is missing" "Run ./scripts/setup-macos.sh to generate a key"
fi
if [[ -f "$KEY.pub" ]]; then
  pass "Public key $KEY.pub exists ($(awk '{print $1}' "$KEY.pub"))"
else
  warn "Public key $KEY.pub is missing" "Run: ssh-keygen -y -f ~/.ssh/id_ed25519 > ~/.ssh/id_ed25519.pub"
fi

TARGET=""; WINUSER=""
if [[ -f "$CONFIG" ]] && list_hosts | grep -qix -- "$ALIAS"; then
  TARGET="$(ssh -G "$ALIAS" 2>/dev/null | awk '/^hostname / { print $2 }')"
  WINUSER="$(ssh -G "$ALIAS" 2>/dev/null | awk '/^user / { print $2 }')"
  pass "Host ${ALIAS} exists in ~/.ssh/config (HostName=$TARGET, User=${WINUSER})"
  KEEPALIVE="$(ssh -G "$ALIAS" 2>/dev/null | awk '/^serveraliveinterval / { print $2 }')"
  if [[ "${KEEPALIVE:-0}" != "0" ]]; then
    pass "ServerAliveInterval = ${KEEPALIVE} (prevents idle disconnects)"
  else
    note "Note: Host $ALIAS does not set ServerAliveInterval (optional improvement; consider adding: ServerAliveInterval 60)"
  fi
  # Inspect the matching Host block itself (ssh -G always lists default identity files).
  if awk -v alias="$ALIAS" '
       tolower($1) == "host" { inblk = 0; for (i = 2; i <= NF; i++) if (tolower($i) == tolower(alias)) inblk = 1; next }
       tolower($1) == "match" { inblk = 0; next }
       inblk && tolower($1) == "identityfile" && tolower($0) ~ /id_ed25519/ { found = 1 }
       END { exit !found }
     ' "$CONFIG"; then
    pass "Host $ALIAS specifies IdentityFile id_ed25519"
  else
    note "Note: Host $ALIAS does not explicitly set IdentityFile (SSH still tries ~/.ssh/id_ed25519 by default)"
  fi
else
  bad "No Host $ALIAS entry in ~/.ssh/config" "Run ./scripts/setup-macos.sh to add it, or check the spelling of the alias"
  TARGET="$ALIAS"
fi

# ---------------------------------------------------------------------------
# 3. Reachability
# ---------------------------------------------------------------------------
step "3. Network reachability of the target host ($ALIAS -> ${TARGET:-?})"
if [[ -n "$TS" && $TS_ONLINE -eq 1 && -n "$TARGET" ]]; then
  PING_OUT="$("$TS" ping -c 3 --timeout 5s "$TARGET" 2>&1 || true)"
  echo "$PING_OUT" | sed 's/^/         /'
  if echo "$PING_OUT" | grep -q "pong from"; then
    if echo "$PING_OUT" | grep -q "via DERP"; then
      warn "Reachable via Tailscale, but currently through a DERP relay" "Relayed connections work but have higher latency. On the same LAN, check for AP isolation or UDP restrictions in the firewall."
    else
      pass "tailscale ping succeeded over a peer-to-peer direct connection"
    fi
  else
    bad "No response to tailscale ping" "Make sure the target Windows PC is on, Tailscale is online, and Unattended mode is enabled"
  fi
fi

PORT_OK=0
if [[ -n "$TARGET" ]]; then
  if nc -z -w 3 "$TARGET" 22 >/dev/null 2>&1; then
    PORT_OK=1
    pass "TCP port 22 is reachable"
  else
    bad "TCP port 22 is not reachable" "In an Administrator PowerShell on Windows, check: Get-Service sshd; Get-NetFirewallRule -Name OpenSSH-Server-In-TCP"
  fi
fi

# ---------------------------------------------------------------------------
# 4. Passwordless SSH
# ---------------------------------------------------------------------------
step "4. Passwordless SSH login"
if [[ $PORT_OK -eq 1 ]]; then
  ERR="$(mktemp)"
  if OUT="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 "$ALIAS" "hostname && whoami" 2>"$ERR")"; then
    pass "Passwordless login succeeded: $(echo "$OUT" | tr '\n' ' ')"
  elif grep -q "REMOTE HOST IDENTIFICATION HAS CHANGED" "$ERR"; then
    bad "The host key does not match the one recorded in known_hosts" "Once you have confirmed the host was really reinstalled, run: ssh-keygen -R $TARGET"
  elif grep -q "Host key verification failed" "$ERR"; then
    # Retry without writing anything: accept-new would modify known_hosts, so only report.
    warn "Host key is not recorded yet or has changed (Host key verification failed)" \
         "For a first connection, run ssh $ALIAS manually and confirm the fingerprint. If the host was reinstalled, run: ssh-keygen -R $TARGET"
    if OUT="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "$ALIAS" "hostname && whoami" 2>/dev/null)"; then
      note "Passwordless login succeeded when host key checking was skipped: $(echo "$OUT" | tr '\n' ' ') (this test did not write to known_hosts)"
    fi
  elif grep -q "Permission denied" "$ERR"; then
    bad "Authentication rejected (Permission denied)" "The public key is not deployed, or the permissions on administrators_authorized_keys are wrong. Run setup-windows.ps1 on Windows again and paste your public key."
  else
    bad "SSH login failed" "$(head -n 2 "$ERR" | tr '\n' ' ')"
  fi
  rm -f "$ERR"
else
  bad "Skipping the SSH login test (port 22 is not reachable)"
fi

# ---------------------------------------------------------------------------
# 5. VS Code Remote - SSH
# ---------------------------------------------------------------------------
step "5. VS Code Remote - SSH"
CODE="$(find_code || true)"
if [[ -z "$CODE" ]]; then
  warn "VS Code not found" "Install it if you want graphical remote development: https://code.visualstudio.com/"
elif "$CODE" --list-extensions 2>/dev/null | grep -qi '^ms-vscode-remote\.remote-ssh$'; then
  pass "VS Code has the Remote - SSH extension installed"
else
  warn "VS Code does not have the Remote - SSH extension" "Run: code --install-extension ms-vscode-remote.remote-ssh"
fi

if [[ -d "/Applications/Moonlight.app" ]]; then
  pass "Moonlight client is installed (remote desktop streaming)"
else
  note "Note: Moonlight not detected (only needed for remote desktop streaming; command-line remote development does not depend on it)"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
step "Summary"
printf '  PASS: %d    WARN: %d    FAIL: %d\n' "$PASS_N" "$WARN_N" "$FAIL_N"
if [[ $FAIL_N -eq 0 && $WARN_N -eq 0 ]]; then
  printf '  %sAll checks passed. %s is ready to use.%s\n' "$C_OK" "$ALIAS" "$C_OFF"
elif [[ $FAIL_N -eq 0 ]]; then
  printf '  %sCore functionality works, but %d item(s) could be improved (see WARN above).%s\n' "$C_WARN" "$WARN_N" "$C_OFF"
else
  printf '  %s%d check(s) failed. Fix them using the hints above and run again.%s\n' "$C_FAIL" "$FAIL_N" "$C_OFF"
fi
echo
[[ $FAIL_N -eq 0 ]]
