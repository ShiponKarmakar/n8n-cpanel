#!/usr/bin/env bash
# Full lifecycle test on a plain Linux box (no cPanel): install → operate →
# backup/restore → watchdog → uninstall. Downloads n8n, takes 5–15 minutes.
#   bash tests/e2e.sh            (CI runs it in an almalinux:9 container)
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export N8NCTL_HOME="${N8NCTL_HOME:-/tmp/n8nctl-e2e}"
export NO_COLOR=1
CTL="$N8NCTL_HOME/bin/n8nctl"
ROOT_FLAG=()
[[ $(id -u) -eq 0 ]] && ROOT_FLAG=(--allow-root)

say() { printf '\n\033[36m### %s\033[0m\n' "$*"; }
state() { "$CTL" status --json | sed -n 's/.*"state":"\([^"]*\)".*/\1/p'; }
expect_state() {
  local want=$1 got
  got=$(state)
  [[ $got == "$want" ]] || { echo "expected state $want, got $got"; "$CTL" logs -n 80 || true; exit 1; }
  echo "state: $got"
}

rm -rf "$N8NCTL_HOME"

say "doctor"
bash "$ROOT/n8nctl" doctor || true

say "install (method: ${E2E_METHOD:-auto})"
# E2E_FROM=<older n8n version> installs that first, then tests update and rollback with real database migrations
FROM=()
[[ -n ${E2E_FROM:-} ]] && FROM=(--version "$E2E_FROM")
bash "$ROOT/n8nctl" install "${FROM[@]}" --domain n8n.example.test --proxy none --no-cron --memory 768 --method "${E2E_METHOD:-auto}" -y "${ROOT_FLAG[@]}"
expect_state running
[[ ${E2E_METHOD:-auto} == auto || $(cat "$N8NCTL_HOME"/releases/*/.method) == "$E2E_METHOD" ]]

if [[ -n ${E2E_FROM:-} ]]; then
  ver() { "$CTL" status --json | sed -n 's/.*"version":"\([^"]*\)".*/\1/p'; }
  say "update $E2E_FROM → stable"
  [[ $(ver) == "$E2E_FROM" ]]
  "$CTL" update -y
  new=$(ver)
  [[ $new != "$E2E_FROM" ]] || { echo "still on $E2E_FROM"; exit 1; }
  expect_state running
  say "rollback $new → $E2E_FROM (restores the pre-update backup)"
  "$CTL" rollback --restore-data
  [[ $(ver) == "$E2E_FROM" ]]
  expect_state running
  say "update again"
  "$CTL" update -y
  [[ $(ver) == "$new" ]]
  expect_state running
fi

say "config"
"$CTL" config set N8N_LOG_LEVEL=debug memory=1024
[[ $("$CTL" config get memory) == 1024 ]]
grep -q 'max-old-space-size=1024' "$N8NCTL_HOME/instances/default/n8n.env"
expect_state running
"$CTL" config list

say "backup and restore"
bk=$("$CTL" backup -q)
[[ -s $bk ]]
"$CTL" backup list
"$CTL" restore "$bk" -y
expect_state running

say "export"
"$CTL" export /tmp/n8nctl-e2e-export

say "stop pauses the watchdog"
"$CTL" stop
"$CTL" cron
expect_state stopped
"$CTL" start
expect_state running

say "watchdog restarts a killed n8n"
pid=$("$CTL" status --json | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')
kill -9 "-$pid" 2>/dev/null || kill -9 "$pid"
sleep 2
"$CTL" cron
for _ in $(seq 1 60); do [[ $(state) == running ]] && break; sleep 3; done
expect_state running

say "second instance"
"$CTL" -i second install --domain flows.example.test --proxy none --no-cron -y "${ROOT_FLAG[@]}"
"$CTL" list
"$CTL" -i second uninstall --purge -y

say "status / doctor"
"$CTL" status
"$CTL" doctor || true

say "uninstall"
"$CTL" uninstall --purge -y
[[ ! -d $N8NCTL_HOME/instances/default ]]

say "ALL GOOD"
