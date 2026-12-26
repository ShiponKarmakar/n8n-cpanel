#!/usr/bin/env bash
# Offline lifecycle test: runs the real n8nctl against a fake n8n bundle, a fake
# cPanel (`uapi`) and a fake crontab. No network, no root, about a minute.
# Works on Linux (CI) and macOS (with bash 4+ and node on PATH).
#   bash tests/integration.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ -x /opt/homebrew/bin/bash ]] && PATH="/opt/homebrew/bin:$PATH"
command -v node >/dev/null || { echo "node is required for this test"; exit 1; }

SANDBOX=$(mktemp -d)
SANDBOX=$(cd "$SANDBOX" && pwd -P)
export HOME="$SANDBOX/home"
export FAKE_CPANEL_DIR="$SANDBOX/cpanel"
export FAKE_CRONTAB="$SANDBOX/crontab.txt"
export NO_COLOR=1 N8NCTL_STOP_TIMEOUT=10
STUBS="$SANDBOX/stubs"
SERVER="$SANDBOX/releases-server"
mkdir -p "$HOME" "$STUBS" "$SERVER/channels"
export N8NCTL_DOWNLOAD_BASE="file://$SERVER"
unset N8NCTL_HOME N8NCTL_INSTANCE
STACK="$HOME/n8n-stack"
CTL=(bash "$ROOT/n8nctl")

cleanup() {
  pkill -f "$SANDBOX" 2>/dev/null
  sleep 0.5
  pkill -9 -f "$SANDBOX" 2>/dev/null
  rm -rf "$SANDBOX"
}
trap cleanup EXIT

# --- stubs: pretend to be a glibc 2.34 x86_64 cPanel server -----------------------
cat >"$STUBS/uname" <<'EOF'
#!/bin/sh
case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; -sr) echo "Linux 5.14.0-test" ;; *) echo Linux ;; esac
EOF
cat >"$STUBS/getconf" <<'EOF'
#!/bin/sh
[ "$1" = GNU_LIBC_VERSION ] && { echo "glibc 2.34"; exit 0; }
exit 1
EOF
cat >"$STUBS/crontab" <<'EOF'
#!/bin/sh
case "$1" in
  -l) [ -f "$FAKE_CRONTAB" ] && cat "$FAKE_CRONTAB" || { echo "no crontab" >&2; exit 1; } ;;
  -r) rm -f "$FAKE_CRONTAB" ;;
  -) cat >"$FAKE_CRONTAB" ;;
  *) exit 2 ;;
esac
EOF
cp "$ROOT/tests/fixtures/fake-uapi" "$STUBS/uapi"
chmod +x "$STUBS"/*
export PATH="$STUBS:$PATH"

# --- fake release server -------------------------------------------------------------
NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]')
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
make_bundle() { # make_bundle VERSION MODE
  local v=$1 mode=$2 w="$SANDBOX/build-$1" file
  file="n8n-$v-node$NODE_MAJOR-linux-x64.tar.gz"
  mkdir -p "$w/node_modules/n8n/bin" "$SERVER/n8n-$v"
  sed -e "s/@VERSION@/$v/" -e "s/@MODE@/$mode/" "$ROOT/tests/fixtures/fake-n8n.js" >"$w/node_modules/n8n/bin/n8n"
  chmod +x "$w/node_modules/n8n/bin/n8n"
  echo '{"name":"n8n-bundle","private":true}' >"$w/package.json"
  tar -czf "$SERVER/n8n-$v/$file" -C "$w" node_modules package.json
  printf '{"version":"%s","node_major":"%s","file":"%s","sha256":"%s","size":%s}\n' \
    "$v" "$NODE_MAJOR" "$file" "$(sha "$SERVER/n8n-$v/$file")" "$(wc -c <"$SERVER/n8n-$v/$file" | tr -d ' ')" \
    >"$SERVER/n8n-$v/manifest-node$NODE_MAJOR.json"
  echo "$NODE_MAJOR" >"$SERVER/n8n-$v/variants.txt"
}
channel() { printf '{"channel":"stable","version":"%s"}\n' "$1" >"$SERVER/channels/stable.json"; }
make_bundle 1.0.0 ok
make_bundle 1.1.0 ok
make_bundle 1.2.0 crash
make_bundle 1.3.0 hang
channel 1.0.0

# --- helpers ----------------------------------------------------------------------------
pass=0 fail=0
section() { printf '\n\033[36m### %s\033[0m\n' "$*"; }
check() { # check "name" command...
  local name=$1
  shift
  if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); echo "  ok   $name"
  else fail=$((fail + 1)); echo "  FAIL $name"; fi
}
is() { [[ $1 == "$2" ]]; }
field() { "${CTL[@]}" "${@:2}" status --json 2>/dev/null | sed -n 's/.*"'"$1"'":"\{0,1\}\([^",}]*\).*/\1/p'; }
limited() { perl -e 'alarm shift; exec @ARGV' "$@"; } # limited SECONDS cmd…
conf() { sed -n "s/^$1=//p" "$STACK/instances/${2:-default}/instance.conf"; }
I="$STACK/instances/default"

# =========================================================================================
section "doctor before install"
"${CTL[@]}" doctor >"$SANDBOX/doctor.txt" 2>&1
check "doctor prints a report" grep -q "glibc" "$SANDBOX/doctor.txt"
check "doctor sees the cPanel quota" grep -q "10119 MB free" "$SANDBOX/doctor.txt"

section "install (must not hang, even with a terminal-less stdin)"
limited 120 "${CTL[@]}" install --domain N8N.Example.test --memory 512 -y </dev/null
check "install exit code" is "$?" 0
check "state is running" is "$(field state)" running
check "version 1.0.0" is "$(field version)" 1.0.0
check "subdomain created through uapi" grep -q '^n8n.example.test|' "$FAKE_CPANEL_DIR/subs"
DOCROOT=$(conf DOCROOT)
check "docroot recorded" test -d "$DOCROOT"
check ".htaccess has the proxy block" grep -q "^# BEGIN n8nctl:default$" "$DOCROOT/.htaccess"
check ".htaccess points at the port" grep -q "http://127.0.0.1:$(conf PORT)/" "$DOCROOT/.htaccess"
check "watchdog cron lines" is "$(grep -c 'n8nctl watchdog' "$FAKE_CRONTAB")" 2
check "n8nctl linked into ~/bin" test -x "$HOME/bin/n8nctl"
check "instance.conf is private" is "$(stat -c %a "$I/instance.conf" 2>/dev/null || stat -f %Lp "$I/instance.conf")" 600
check "n8n.env is private" is "$(stat -c %a "$I/n8n.env" 2>/dev/null || stat -f %Lp "$I/n8n.env")" 600
check "n8n got its settings" grep -q '"host":"n8n.example.test"' "$I/data/.n8n/last-start.json"
check "n8n did NOT inherit the n8nctl lock" grep -q '"lockFdInherited":false' "$I/data/.n8n/last-start.json"
check "second install is refused" bash -c '! "$@" install --domain n8n.example.test -y </dev/null' _ "${CTL[@]}"

section "commands do not block each other"
limited 30 "${CTL[@]}" config set log-keep=4 --no-restart
check "a mutating command finishes while n8n runs" is "$?" 0

section "config"
limited 60 "${CTL[@]}" config set memory=1024 N8N_FOO='hello world' </dev/null
check "config set exit code" is "$?" 0
check "memory stored" is "$("${CTL[@]}" config get memory)" 1024
check "custom variable readable" is "$("${CTL[@]}" config get N8N_FOO)" "hello world"
check "n8n restarted with new memory" grep -q 'max-old-space-size=1024' "$I/data/.n8n/last-start.json"
check "n8n restarted with custom variable" grep -q '"foo":"hello world"' "$I/data/.n8n/last-start.json"
check "invalid value rejected" bash -c '! "$@" config set memory=abc' _ "${CTL[@]}"
check "managed variable rejected" bash -c '! "$@" config set N8N_PORT=1' _ "${CTL[@]}"
check "config list --json" bash -c '"$@" config list --json | grep -q "\"memory\":\"1024\""' _ "${CTL[@]}"
check "still running" is "$(field state)" running

section "backup and restore"
echo one >"$I/data/.n8n/marker.txt"
BK=$("${CTL[@]}" backup -q)
check "backup file written" test -s "$BK"
check "backup is private" is "$(stat -c %a "$BK" 2>/dev/null || stat -f %Lp "$BK")" 600
check "backup holds the database" bash -c 'tar -tzf "$1" | grep -q "n8n/database.sqlite$"' _ "$BK"
check "backup list shows it" bash -c '"$@" backup list | grep -q "_manual.tar.gz"' _ "${CTL[@]}"
echo two >"$I/data/.n8n/marker.txt"
limited 60 "${CTL[@]}" restore "$BK" -y
check "restore exit code" is "$?" 0
check "data restored" is "$(cat "$I/data/.n8n/marker.txt")" one
check "replaced data kept" is "$(cat "$I/data/.n8n.before-restore/marker.txt")" two
check "running after restore" is "$(field state)" running
check "restore refuses a non-backup" bash -c '! "$@" restore "$1" -y' _ "${CTL[@]}" "$ROOT/README.md"
check "data untouched after refused restore" is "$(cat "$I/data/.n8n/marker.txt")" one

section "backup prune never touches other folders"
mkdir -p "$SANDBOX/precious" && (cd "$SANDBOX/precious" && touch a b c d e f g h i j)
mv "$I"/backups/*.tar.gz "$SANDBOX/" 2>/dev/null
(cd "$SANDBOX/precious" && "${CTL[@]}" backup prune 1 >/dev/null 2>&1)
check "files in the current folder survive" is "$(find "$SANDBOX/precious" -type f | wc -l | tr -d ' ')" 10
check "status works with zero backups" bash -c '"$@" status | grep -q "none yet"' _ "${CTL[@]}"

section "watchdog"
"${CTL[@]}" stop
"${CTL[@]}" cron
check "manual stop is respected" is "$(field state)" stopped
"${CTL[@]}" start
check "start works" is "$(field state)" running
PID=$(field pid)
kill -9 "$PID" 2>/dev/null
sleep 1
check "killed n8n is reported down" is "$(field state)" down
"${CTL[@]}" cron
sleep 1
check "watchdog restarted it" is "$(field state)" running
check "new pid" bash -c '[[ $1 != "$2" ]]' _ "$PID" "$(field pid)"
sed -i.bak 's/^LAST_BACKUP=.*/LAST_BACKUP=0/' "$I/instance.conf"
"${CTL[@]}" cron
check "scheduled backup created" bash -c 'ls "$1"/backups/*_scheduled.tar.gz' _ "$I"

section "update"
channel 1.1.0
limited 120 "${CTL[@]}" update </dev/null
check "update exit code" is "$?" 0
check "now 1.1.0" is "$(field version)" 1.1.0
check "running 1.1.0" grep -q '"version":"1.1.0"' "$I/data/.n8n/last-start.json"
check "previous version recorded" is "$(conf PREV_VERSION)" 1.0.0
check "pre-update backup exists" bash -c 'ls "$1"/backups/*_pre-update-1.0.0.tar.gz' _ "$I"

section "update to a broken release rolls back by itself"
echo before-bad-update >"$I/data/.n8n/marker.txt"
limited 180 "${CTL[@]}" update 1.2.0 </dev/null
check "update reports failure" bash -c '[[ $1 -ne 0 ]]' _ "$?"
check "still on 1.1.0" is "$(field version)" 1.1.0
check "running again" is "$(field state)" running
check "data from before the update" is "$(cat "$I/data/.n8n/marker.txt")" before-bad-update
check "previous version still 1.0.0" is "$(conf PREV_VERSION)" 1.0.0

section "update to a release that never becomes healthy also rolls back"
N8NCTL_START_TIMEOUT=9 limited 240 "${CTL[@]}" update 1.3.0 </dev/null
check "update reports failure" bash -c '[[ $1 -ne 0 ]]' _ "$?"
check "still on 1.1.0" is "$(field version)" 1.1.0
check "running again" is "$(field state)" running

section "rollback"
limited 120 "${CTL[@]}" rollback --keep-data </dev/null
check "rollback exit code" is "$?" 0
check "back on 1.0.0" is "$(field version)" 1.0.0
check "running" is "$(field state)" running

section "move to another domain"
OLD_DOCROOT=$DOCROOT
echo "# my own rule" >>"$OLD_DOCROOT/.htaccess"
limited 60 "${CTL[@]}" config set domain=flows.example.test </dev/null
check "domain change exit code" is "$?" 0
NEW_DOCROOT=$(conf DOCROOT)
check "new docroot differs" bash -c '[[ $1 != "$2" ]]' _ "$OLD_DOCROOT" "$NEW_DOCROOT"
check "new .htaccess has the block" grep -q "^# BEGIN n8nctl:default$" "$NEW_DOCROOT/.htaccess"
check "old .htaccess lost the block" bash -c '! grep -q n8nctl "$1"' _ "$OLD_DOCROOT/.htaccess"
check "old .htaccess kept the user's rule" grep -q "my own rule" "$OLD_DOCROOT/.htaccess"
check "n8n uses the new host" grep -q '"host":"flows.example.test"' "$I/data/.n8n/last-start.json"
check "foreign domain rejected" bash -c '! "$@" config set domain=n8n.not-mine.test </dev/null' _ "${CTL[@]}"
check "alias domain rejected" bash -c '! "$@" config set domain=alias.test </dev/null' _ "${CTL[@]}"
check "still on flows.example.test" is "$(conf DOMAIN)" flows.example.test
check "repeated proxy apply adds no blank lines" bash -c '
  "$@" proxy apply >/dev/null 2>&1; a=$(wc -l <"$0"); "$@" proxy apply >/dev/null 2>&1; "$@" proxy apply >/dev/null 2>&1
  [[ $a == "$(wc -l <"$0")" ]]' "$NEW_DOCROOT/.htaccess" "${CTL[@]}"

section "a domain that already has a website is protected"
mkdir -p "$HOME/public_html" && echo '<?php // my shop' >"$HOME/public_html/index.php"
limited 60 "${CTL[@]}" -i site install --domain example.test -y </dev/null >"$SANDBOX/site.txt" 2>&1
check "install on a live site is refused" bash -c '[[ $1 -ne 0 ]]' _ "$?"
check "the reason is explained" grep -q "already has a website" "$SANDBOX/site.txt"
check "the site got no proxy rules" bash -c '[[ ! -e $1/public_html/.htaccess ]]' _ "$HOME"
check "no instance was created" bash -c '[[ ! -e $1/instances/site ]]' _ "$STACK"
check "moving n8n onto a live site is refused" bash -c '! "$@" config set domain=example.test </dev/null' _ "${CTL[@]}"
check "n8n stayed on its own domain" is "$(conf DOMAIN)" flows.example.test
check "its proxy rules are still in place" grep -q "^# BEGIN n8nctl:default$" "$NEW_DOCROOT/.htaccess"
check "still running" is "$(field state)" running
limited 120 "${CTL[@]}" -i site install --domain example.test --replace-site -y </dev/null >/dev/null 2>&1
check "--replace-site allows it" grep -q "^# BEGIN n8nctl:site$" "$HOME/public_html/.htaccess"
check "repair does not ask again" bash -c '"$@" -i site repair </dev/null' _ "${CTL[@]}"
limited 60 "${CTL[@]}" -i site uninstall --purge -y </dev/null >/dev/null 2>&1
check "the site's files are untouched" grep -q "my shop" "$HOME/public_html/index.php"
check "the proxy rules are gone after uninstall" bash -c '! grep -qs n8nctl "$1/public_html/.htaccess"' _ "$HOME"

section "second instance"
limited 120 "${CTL[@]}" -i staging install --domain staging.shop.test -y </dev/null
check "second install exit code" is "$?" 0
check "second instance running" is "$(field state -i staging)" running
check "different ports" bash -c '[[ $1 != "$2" ]]' _ "$(conf PORT)" "$(conf PORT staging)"
check "list shows both" is "$("${CTL[@]}" list | grep -c running)" 2
check "release shared with the first instance" is "$(readlink "$STACK/instances/staging/current")" "$STACK/releases/1.1.0"
limited 60 "${CTL[@]}" -i staging uninstall --purge -y </dev/null
check "purge removed the instance" bash -c '[[ ! -e $1 ]]' _ "$STACK/instances/staging"
check "first instance untouched" is "$(field state)" running
check "watchdog kept for the remaining instance" grep -q 'n8nctl watchdog' "$FAKE_CRONTAB"

section "npm fallback (no prebuilt bundle)"
NB="$SANDBOX/nodebin"
mkdir -p "$NB" "$SANDBOX/registry/n8n"
ln -s "$(command -v node)" "$NB/node"
for v in 1.4.0 1.5.0 1.6.0; do echo '{"name":"n8n","engines":{"node":">=18 <=99"}}' >"$SANDBOX/registry/n8n/$v"; done
cat >"$NB/npm" <<EOF
#!/bin/bash
# fake npm: 1.5.0 is killed by the "server", everything else installs the fake n8n
echo "\$* NODE_OPTIONS=\$NODE_OPTIONS" >>"$SANDBOX/npm-calls"
case "\$*" in
  *n8n@1.5.0*) kill -9 \$\$ ;;
  install*)
    mkdir -p node_modules/n8n/bin node_modules/sqlite3 node_modules/typescript/lib
    sed -e "s/@VERSION@/1.4.0/" -e "s/@MODE@/ok/" "$ROOT/tests/fixtures/fake-n8n.js" >node_modules/n8n/bin/n8n
    touch node_modules/n8n/a.js node_modules/n8n/a.js.map node_modules/n8n/a.d.ts node_modules/typescript/lib/lib.d.ts
    case "\$*" in *n8n@1.6.0*) mkdir node_modules/isolated-vm; echo 'throw new Error("GLIBCXX not found")' >node_modules/isolated-vm/index.js ;; esac ;;
  "run install") touch built ;;
esac
EOF
chmod +x "$NB/npm"
export N8NCTL_NPM_REGISTRY="file://$SANDBOX/registry"
limited 120 "${CTL[@]}" -i npm install --domain npm.example.test --version 1.4.0 --node "$NB/node" -y </dev/null
check "npm install exit code" is "$?" 0
check "npm-installed n8n runs" is "$(field state -i npm)" running
check "npm is told to skip scripts" grep -q -- '--ignore-scripts' "$SANDBOX/npm-calls"
check "npm heap is limited" grep -q 'max-old-space-size=448' "$SANDBOX/npm-calls"
NM="$STACK/releases/1.4.0/node_modules"
check "SQLite module was set up" test -f "$NM/sqlite3/built"
check "source maps and typings trimmed" bash -c '[[ -f $1/n8n/a.js && ! -e $1/n8n/a.js.map && ! -e $1/n8n/a.d.ts ]]' _ "$NM"
check "TypeScript's own library files kept" test -f "$NM/typescript/lib/lib.d.ts"
limited 60 "${CTL[@]}" -i killed install --domain killed.example.test --version 1.5.0 --node "$NB/node" -y </dev/null >"$SANDBOX/killed.txt" 2>&1
check "killed npm: install fails" bash -c '[[ $1 -ne 0 ]]' _ "$?"
check "killed npm: explains the memory limit" grep -q "does not have enough memory" "$SANDBOX/killed.txt"
check "killed npm: no raw bash noise or crash message" bash -c '! grep -qE "Killed|stopped unexpectedly" "$1"' _ "$SANDBOX/killed.txt"
check "killed npm: shows the account limit" grep -q "limit: 768 MB" "$SANDBOX/killed.txt"
check "killed npm: no half-installed release" bash -c '[[ ! -e $1/1.5.0 && ! -e $1/1.5.0.partial ]]' _ "$STACK/releases"
limited 60 "${CTL[@]}" -i badvm install --domain badvm.example.test --version 1.6.0 --node "$NB/node" -y </dev/null >"$SANDBOX/badvm.txt" 2>&1
check "unloadable required module: install fails" bash -c '[[ $1 -ne 0 ]]' _ "$?"
check "unloadable required module: explained" grep -q "isolated-vm module needs newer" "$SANDBOX/badvm.txt"
check "unloadable required module: nothing left behind" bash -c '[[ ! -e $1/1.6.0 && ! -e $1/1.6.0.partial ]]' _ "$STACK/releases"
limited 60 "${CTL[@]}" -i npm uninstall --purge -y </dev/null >/dev/null 2>&1
unset N8NCTL_NPM_REGISTRY

section "tools"
"${CTL[@]}" export "$SANDBOX/export" >/dev/null 2>&1
check "export wrote workflows" test -f "$SANDBOX/export/workflows/one.json"
check "export wrote credentials" test -f "$SANDBOX/export/credentials/one.json"
check "export works without any credentials" env FAKE_EXPORT=no-credentials "${CTL[@]}" export "$SANDBOX/export2"
check "a real export error is still reported" bash -c '! FAKE_EXPORT=fail "$@" export "$0"' "$SANDBOX/export3" "${CTL[@]}"
check "n8n passthrough returns its exit code" "${CTL[@]}" n8n some:command
check "proxy show prints the block" bash -c '"$@" proxy show | grep -q "RewriteRule"' _ "${CTL[@]}"
check "releases prune drops unused 1.1.0+" bash -c '"$@" releases prune >/dev/null 2>&1; [[ ! -d $0/releases/1.2.0 ]]' "$STACK" "${CTL[@]}"
check "release in use is kept" test -d "$STACK/releases/1.0.0"

section "uninstall keeps the data"
limited 60 "${CTL[@]}" uninstall -y </dev/null
check "uninstall exit code" is "$?" 0
check "instance gone" bash -c '[[ ! -e $1 ]]' _ "$I"
check "data kept under removed/" bash -c 'ls "$1"/removed/default-*/data/.n8n/marker.txt' _ "$STACK"
check "final backup kept" bash -c 'ls "$1"/removed/default-*/backups/*_final.tar.gz' _ "$STACK"
check "proxy block removed" bash -c '! grep -qs n8nctl "$1"' _ "$NEW_DOCROOT/.htaccess"
check "watchdog removed" bash -c '! grep -qs "n8nctl watchdog" "$1"' _ "$FAKE_CRONTAB"
check "no n8n process left" bash -c '! pgrep -f "$1/n8n-stack/releases" >/dev/null' _ "$HOME"

echo
echo "integration tests: $pass passed, $fail failed"
((fail == 0))
