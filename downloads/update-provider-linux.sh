#!/usr/bin/env bash
# svitlo-provider -- Linux updater for an EXISTING, approved provider node.
#
# Run as your normal user (not root):
#   curl -fsSL https://www.svitlochain.com/downloads/update-provider-linux.sh | bash
#
# What it does:
#   1. Asks for your gated-download login (email + password) and downloads the
#      current svitlo-provider, gpu_kernel_worker and svitlo_train_worker.py;
#      their sizes are checked against what the orchestrator publishes, so a
#      stale cached copy is refused.
#   2. Finds your existing provider wallet (the key the orchestrator knows).
#      It never creates or changes a wallet.
#   3. Stops the old provider, installs everything into ~/.svitlo/bin (old files
#      kept in bin/backup-<time>), renames every other copy of svitlo-provider
#      so an old build cannot be started by mistake.
#   4. Runs it as the systemd --user service "svitlo-provider" (start at boot,
#      restart on exit -- this is what lets the provider update itself).
#   5. Starts it and waits for "Registered as provider".
set -euo pipefail

NODE_URL="https://rpc.svitlochain.com"
GATE_URL="https://api.svitlochain.com/gated"
SERVICE="svitlo-provider"
INSTALL_DIR="$HOME/.svitlo"
BIN_DIR="$INSTALL_DIR/bin"
LOG_DIR="$INSTALL_DIR/logs"
UNIT_DIR="$HOME/.config/systemd/user"
STAMP="$(date +%Y%m%d-%H%M%S)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

step() { printf '\n\033[36m== %s\033[0m\n' "$1"; }
ok()   { printf '   \033[32m[OK]\033[0m %s\n' "$1"; }
warn() { printf '   \033[33m[!]\033[0m  %s\n' "$1"; }
die()  { printf '\n   \033[31m[X] %s\033[0m\n   Send a screenshot of this terminal to the Svitlo team.\n' "$1" >&2; exit 1; }

[[ "$(uname -s)" == Linux ]] || die "This updater is for Linux."
[[ "$(id -u)" != 0 ]] || die "Run it as your normal user, not root/sudo."
for c in curl python3 systemctl; do command -v "$c" >/dev/null || die "'$c' not found."; done
[[ -r /dev/tty ]] || die "No terminal to ask for the login -- run it from an interactive terminal."

json_field() { python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
pubkey_of() { python3 -c 'import json,sys
try: print(str(json.load(open(sys.argv[1])).get("publicKey","")).lower())
except Exception: print("")' "$1"; }

# --- 1. What the orchestrator says is current + which keys it knows ---
step "1/7 Asking the orchestrator for the current versions"
PROV_SIZE="$(curl -fsS --max-time 20 "$NODE_URL/orchestrator/provider/version?platform=linux" | json_field size_bytes)" || die "Cannot reach the orchestrator."
WORK_SIZE="$(curl -fsS --max-time 20 "$NODE_URL/orchestrator/provider/version?platform=train-worker" | json_field size_bytes)" || die "Cannot reach the orchestrator."
KNOWN_KEYS="$(curl -fsS --max-time 20 "$NODE_URL/orchestrator/nodes/list" | python3 -c 'import json,sys
d=json.load(sys.stdin); d=d.get("nodes",d) if isinstance(d,dict) else d
print("\n".join(str(n.get("pubkey_hex","")).lower() for n in d))')" || die "Cannot read the node list."
ok "provider $PROV_SIZE bytes, train worker $WORK_SIZE bytes, $(grep -c . <<<"$KNOWN_KEYS") node key(s) known"

# --- 2. Find the wallet (before stopping anything) ---
step "2/7 Finding your provider wallet"
CANDS=()
for pid in $(pgrep -x svitlo-provider || true); do
  exe="$(readlink -f "/proc/$pid/exe" 2>/dev/null || true)"; echo "   running now: ${exe:-pid $pid}"
  mapfile -d '' args < "/proc/$pid/cmdline" 2>/dev/null || continue
  for ((i = 0; i < ${#args[@]} - 1; i++)); do
    if [[ "${args[$i]}" == --wallet ]]; then
      w="${args[$((i + 1))]}"
      [[ "$w" = /* ]] || w="$(readlink -f "/proc/$pid/cwd")/$w"
      CANDS+=("$w")
    fi
  done
done
while IFS= read -r -d '' f; do CANDS+=("$f"); done < <(find "$HOME" -xdev -name 'provider-wallet*.json' -type f -not -path '*/backup-*' -not -path '*/.cache/*' -print0 2>/dev/null)

WALLET=""; WALLET_KEY=""; ALL_KEYS=""
declare -A SEEN=()
for w in "${CANDS[@]}"; do
  w="$(readlink -f "$w" 2>/dev/null || echo "$w")"
  [[ -f "$w" && -z "${SEEN[$w]:-}" ]] || continue; SEEN[$w]=1
  pk="$(pubkey_of "$w")"; [[ -n "$pk" ]] || continue
  if grep -qx "$pk" <<<"$KNOWN_KEYS"; then
    echo "   wallet: $w  key ${pk:0:8}...  (known to the orchestrator)"
    if [[ -z "$WALLET" ]]; then WALLET="$w"; WALLET_KEY="$pk"; elif [[ "$pk" != "$WALLET_KEY" ]]; then
      die "Two different approved keys on this PC -- send this screen to the Svitlo team."; fi
  else
    echo "   wallet: $w  key ${pk:0:8}..."
  fi
  ALL_KEYS+="$pk"$'\n'
done
if [[ -z "$WALLET" ]]; then
  if [[ "$(sort -u <<<"$ALL_KEYS" | grep -c .)" == 1 ]]; then
    WALLET="$(readlink -f "${CANDS[0]}")"; WALLET_KEY="$(pubkey_of "$WALLET")"
    warn "key not in the current node list -- using the only key found on this PC"
  else
    die "Could not tell which provider wallet is the approved one. Do NOT create a new wallet."
  fi
fi
ok "using wallet $WALLET (key ${WALLET_KEY:0:8}...)"

# --- 3. Log in to the gated downloads and fetch the files ---
step "3/7 Downloading the new files (gated login)"
read -r -p "   Email for api.svitlochain.com/gated: " EMAIL < /dev/tty
read -r -s -p "   Password: " PW < /dev/tty; echo
JAR="$TMP/cookies"; PWF="$TMP/pw"
( umask 077; printf '%s' "$PW" > "$PWF" ); PW=""
code="$(curl -sS -o /dev/null -w '%{http_code}' -c "$JAR" \
  --data-urlencode "email=$EMAIL" --data-urlencode "password@$PWF" "$GATE_URL/login")"
rm -f "$PWF"
[[ "$code" == 302 || "$code" == 303 ]] || die "Login failed: wrong email/password (or too many attempts -- wait 15 min)."

fetch() { # slug name expected_size(0 = unknown) kind(elf|py)
  local out="$TMP/$2"
  curl -fsS -b "$JAR" -o "$out" "$GATE_URL/file/$1" || die "$2: download failed."
  local len; len="$(stat -c %s "$out")"
  if [[ "$4" == elf ]]; then
    [[ "$(head -c 4 "$out" | od -An -c | tr -d ' ')" == '177ELF' ]] || die "$2: not a Linux program (login expired or error page). Run again."
  else
    ! head -c 200 "$out" | grep -qiE '<html|<!doctype' || die "$2: got a web page instead of the file. Run again."
  fi
  [[ "$3" == 0 || "$len" == "$3" ]] || die "$2: $len bytes, orchestrator publishes $3 -- stale copy. Wait a few minutes and run again."
  ok "$2 ($len bytes)"
}
fetch provider-linux   svitlo-provider        "$PROV_SIZE" elf
fetch gpu-worker-linux gpu_kernel_worker      0            elf
fetch train-worker     svitlo_train_worker.py "$WORK_SIZE" py

# --- 4. Stop the old provider ---
step "4/7 Stopping the old provider"
systemctl --user stop "$SERVICE" 2>/dev/null || true
pkill -x svitlo-provider 2>/dev/null || true
for _ in 1 2 3 4 5; do pgrep -x svitlo-provider >/dev/null || break; sleep 1; done
pkill -9 -x svitlo-provider 2>/dev/null || true; sleep 1
! pgrep -x svitlo-provider >/dev/null || die "svitlo-provider is still running -- stop it and run again."
ok "stopped"

# --- 5. Install into ~/.svitlo/bin, retire other copies ---
step "5/7 Installing into $BIN_DIR"
mkdir -p "$BIN_DIR" "$LOG_DIR" "$UNIT_DIR"
BACKUP="$BIN_DIR/backup-$STAMP"; mkdir -p "$BACKUP"
for n in svitlo-provider gpu_kernel_worker svitlo_train_worker.py provider-wallet.json; do
  [[ -e "$BIN_DIR/$n" ]] && cp -p "$BIN_DIR/$n" "$BACKUP/"
done
[[ -f "$UNIT_DIR/$SERVICE.service" ]] && cp -p "$UNIT_DIR/$SERVICE.service" "$BACKUP/"
rm -f "$BIN_DIR/svitlo-provider.new"
install -m 755 "$TMP/svitlo-provider" "$BIN_DIR/svitlo-provider"
install -m 755 "$TMP/gpu_kernel_worker" "$BIN_DIR/gpu_kernel_worker"
install -m 644 "$TMP/svitlo_train_worker.py" "$BIN_DIR/svitlo_train_worker.py"
BIN_WALLET="$BIN_DIR/provider-wallet.json"
[[ "$WALLET" == "$(readlink -f "$BIN_WALLET" 2>/dev/null)" ]] || install -m 600 "$WALLET" "$BIN_WALLET"
[[ "$(pubkey_of "$BIN_WALLET")" == "$WALLET_KEY" ]] || die "Wallet copy check failed."
ok "installed (previous files in $BACKUP)"
while IFS= read -r -d '' f; do
  mv "$f" "$f.old-$STAMP"; ok "old copy retired: $f"
done < <(find "$HOME" -xdev -name svitlo-provider -type f -not -path "$BIN_DIR/*" -print0 2>/dev/null)

# --- 6. systemd --user service ---
# Restart=always: a Unix self-update relaunches the new build and exits 0;
# with Restart=on-failure systemd would then stop the service (and its
# relaunched child) instead of starting it again.
step "6/7 Setting up the service"
cat > "$UNIT_DIR/$SERVICE.service" <<UNIT
[Unit]
Description=Svitlo compute provider daemon (GPU marketplace)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
WorkingDirectory=$BIN_DIR
ExecStart=$BIN_DIR/svitlo-provider start --node $NODE_URL --wallet $BIN_WALLET
Restart=always
RestartSec=15
StandardOutput=append:$LOG_DIR/provider.log
StandardError=append:$LOG_DIR/provider.log

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable "$SERVICE" >/dev/null 2>&1 || die "systemctl --user enable failed."
ok "service '$SERVICE' enabled"
if loginctl enable-linger "$(whoami)" 2>/dev/null; then ok "starts after a reboot even with nobody logged in"
else warn "for start-after-reboot without login run once:  sudo loginctl enable-linger $(whoami)"; fi

# --- 7. Start and confirm ---
step "7/7 Starting"
LOG="$LOG_DIR/provider.log"; BEFORE=0; [[ -f "$LOG" ]] && BEFORE="$(stat -c %s "$LOG")"
systemctl --user restart "$SERVICE"
REG=0
for _ in $(seq 1 12); do
  sleep 5
  if [[ -f "$LOG" ]] && tail -c +"$((BEFORE + 1))" "$LOG" | grep -q 'Registered as provider'; then REG=1; break; fi
done
echo "   ---- provider.log ----"
[[ -f "$LOG" ]] && tail -c +"$((BEFORE + 1))" "$LOG" | tail -n 12 | sed 's/^/   /'
[[ "$REG" == 1 ]] || die "The provider did not register within 60 s (log above)."
echo
ok "DONE. The provider runs as a background service and updates itself from now on."
echo "   Log:    tail -f $LOG"
echo "   Status: systemctl --user status $SERVICE"
