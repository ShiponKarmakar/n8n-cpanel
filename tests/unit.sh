#!/usr/bin/env bash
# Fast tests for n8nctl's pure functions. No network, no n8n.
#   bash tests/unit.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT
export N8NCTL_HOME="$SANDBOX/stack" NO_COLOR=1

# shellcheck source=../n8nctl
source "$ROOT/n8nctl"
set +e
trap - ERR
trap 'rm -rf "$SANDBOX"' EXIT

pass=0 fail=0
eq() { # eq NAME EXPECTED ACTUAL
  if [[ $2 == "$3" ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: %q\n  actual:   %q\n' "$1" "$2" "$3"; fi
}
truthy() { if "${@:2}"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1"; fi; }
falsy() { if "${@:2}"; then fail=$((fail + 1)); echo "FAIL $1"; else pass=$((pass + 1)); fi; }

# --- engine_bounds ---------------------------------------------------------------
eq "engines >=20.19 <= 24.x" "20 24" "$(engine_bounds '>=20.19 <= 24.x')"
eq "engines >=22.16 <25"    "22 24" "$(engine_bounds '>=22.16 <25')"
eq "engines empty"          "20 24" "$(engine_bounds '')"
eq "engines >=18.17"        "18 24" "$(engine_bounds '>=18.17')"

# --- json_get --------------------------------------------------------------------
m='{"version":"1.2.3","node_major":"22","size":12345,"sha256":"abc"}'
eq "json string" "1.2.3" "$(json_get version <<<"$m")"
eq "json number" "12345" "$(json_get size <<<"$m")"
eq "json missing" "" "$(json_get nope <<<"$m")"
eq "uapi status" "1" "$(json_get status <<<'{"result":{"status":1,"data":{}}}')"

# --- versions ----------------------------------------------------------------------
truthy "1.10.0 >= 1.9.2" ver_ge 1.10.0 1.9.2
truthy "2.0.0 >= 2.0.0" ver_ge 2.0.0 2.0.0
falsy "1.9.2 >= 1.10.0" ver_ge 1.9.2 1.10.0
truthy "glibc 2.34 >= 2.28" ver_ge 2.34 2.28
falsy "glibc 2.17 >= 2.28" ver_ge 2.17 2.28

# --- human_age -----------------------------------------------------------------------
eq "age 45s" "45s" "$(human_age 45)"
eq "age 10m" "10m" "$(human_age 600)"
eq "age 3h" "3h 5m" "$(human_age 11100)"
eq "age 2d" "2d 1h" "$(human_age 176400)"

# --- settings map ----------------------------------------------------------------------
eq "setting memory" "MEMORY_MB" "$(setting_var memory)"
eq "setting tz alias" "TIMEZONE" "$(setting_var tz)"
falsy "unknown setting" setting_var bogus
for n in "${SETTING_NAMES[@]}"; do truthy "setting $n maps" setting_var "$n" >/dev/null; done

# --- instance conf round-trip -------------------------------------------------------------
set_instance unit
mkdir -p "$I_DIR"
conf_defaults
DOMAIN="n8n.example.com" DB_PASS="p@ss w'rd \$x" MEMORY_MB=768 PORT=21000 BROKER_PORT=21001
save_conf
conf_defaults
load_conf
eq "conf domain" "n8n.example.com" "$DOMAIN"
eq "conf tricky password" "p@ss w'rd \$x" "$DB_PASS"
eq "conf memory" "768" "$MEMORY_MB"
eq "conf mode" "600" "$(stat -c %a "$I_CONF" 2>/dev/null || stat -f %Lp "$I_CONF")"

# --- rendered env is valid shell and carries the settings ------------------------------------
ENCRYPTION_KEY=abc123 TIMEZONE=Europe/Berlin PROFILE=open
render_env
out=$(set -a; . "$I_DIR/n8n.env"; echo "$N8N_PORT|$WEBHOOK_URL|$NODE_OPTIONS|$NODES_EXCLUDE|$NODE_FUNCTION_ALLOW_BUILTIN|$DB_TYPE")
eq "env values" "21000|https://n8n.example.com/|--max-old-space-size=768|[]|*|sqlite" "$out"
PROFILE=strict DB=postgres DB_HOST=localhost DB_NAME=u_n8n DB_USER=u_n8n
render_env
out=$(set -a; . "$I_DIR/n8n.env"; echo "$DB_TYPE|$DB_POSTGRESDB_PASSWORD|$NODE_FUNCTION_ALLOW_BUILTIN|${NODES_EXCLUDE-unset}")
eq "env postgres + strict" "postgresdb|p@ss w'rd \$x|crypto|unset" "$out"

# --- env follows n8n's renamed variables -------------------------------------------------------
VERSION=1.99.0 DB=sqlite; render_env
truthy "old n8n gets WEBHOOK_URL" grep -q '^WEBHOOK_URL=' "$I_DIR/n8n.env"
truthy "n8n 1.x gets N8N_RUNNERS_ENABLED" grep -q '^N8N_RUNNERS_ENABLED=' "$I_DIR/n8n.env"
VERSION=2.40.1; render_env
truthy "new n8n gets N8N_WEBHOOK_URL" grep -q '^N8N_WEBHOOK_URL=' "$I_DIR/n8n.env"
falsy "new n8n has no deprecated WEBHOOK_URL" grep -q '^WEBHOOK_URL=' "$I_DIR/n8n.env"
falsy "n8n 2.x has no deprecated N8N_RUNNERS_ENABLED" grep -q '^N8N_RUNNERS_ENABLED=' "$I_DIR/n8n.env"
VERSION=""

# --- backups listing is safe when there are none (must not list the current folder) -------------
mkdir -p "$I_DIR/backups"
eq "no backups lists nothing" "" "$(cd "$ROOT" && list_backups)"
touch "$I_DIR/backups/unit_1_manual.tar.gz"; sleep 1; touch "$I_DIR/backups/unit_2_pre-update-1.0.0.tar.gz"
eq "newest first" "unit_2_pre-update-1.0.0.tar.gz" "$(list_backups | head -n1 | xargs basename)"
eq "suffix filter" "1" "$(list_backups _pre-update-1.0.0 | wc -l | tr -d ' ')"
eq "suffix without match" "" "$(list_backups _pre-update-9.9.9)"
BACKUP_KEEP=1; prune_backups >/dev/null 2>&1
eq "prune keeps the newest" "unit_2_pre-update-1.0.0.tar.gz" "$(ls "$I_DIR/backups")"

# --- remote bundle metadata is validated -----------------------------------------------------------
srv="$SANDBOX/srv"; mkdir -p "$srv/n8n-1.0.0"
GH_DL="file://$srv"
echo '22' >"$srv/n8n-1.0.0/variants.txt"
echo '{"file":"../../evil.tar.gz","sha256":"'"$(printf 'a%.0s' {1..64})"'","size":1}' >"$srv/n8n-1.0.0/manifest-node22.json"
falsy "bundle with path traversal rejected" pick_bundle 1.0.0
echo '{"file":"n8n.tar.gz","sha256":"short","size":1}' >"$srv/n8n-1.0.0/manifest-node22.json"
falsy "bundle with bad checksum field rejected" pick_bundle 1.0.0
echo 'a[$(touch '"$SANDBOX"'/pwned)]' >"$srv/n8n-1.0.0/variants.txt"
falsy "hostile variants list rejected" pick_bundle 1.0.0
falsy "hostile variants list not executed" test -e "$SANDBOX/pwned"
echo '22' >"$srv/n8n-1.0.0/variants.txt"
echo '{"file":"n8n-1.0.0-node22-linux-x64.tar.gz","sha256":"'"$(printf 'b%.0s' {1..64})"'","size":123}' >"$srv/n8n-1.0.0/manifest-node22.json"
truthy "valid bundle accepted" pick_bundle 1.0.0
eq "bundle url" "file://$srv/n8n-1.0.0/n8n-1.0.0-node22-linux-x64.tar.gz" "$T_URL"

# --- custom.env editing ---------------------------------------------------------------------
write_custom_env_template
env_file_set "$I_DIR/custom.env" N8N_SMTP_HOST mail.example.com
env_file_set "$I_DIR/custom.env" N8N_SMTP_SENDER 'n8n <n8n@example.com>'
env_file_set "$I_DIR/custom.env" N8N_SMTP_HOST smtp.example.com
out=$(set -a; . "$I_DIR/custom.env"; echo "$N8N_SMTP_HOST|$N8N_SMTP_SENDER")
eq "custom env set/replace" "smtp.example.com|n8n <n8n@example.com>" "$out"
eq "custom env single entry" "1" "$(grep -c '^N8N_SMTP_HOST=' "$I_DIR/custom.env")"
env_file_unset "$I_DIR/custom.env" N8N_SMTP_HOST
eq "custom env unset" "0" "$(grep -c '^N8N_SMTP_HOST=' "$I_DIR/custom.env")"

# --- .htaccess block keeps the user's own rules ------------------------------------------------
DOCROOT="$SANDBOX/www" INSTANCE=unit PROXY=htaccess
mkdir -p "$DOCROOT"
printf '# my rules\nHeader set X-Test 1\n' >"$DOCROOT/.htaccess"
htaccess_apply
htaccess_apply
eq "htaccess single block" "1" "$(grep -c '^# BEGIN n8nctl:unit$' "$DOCROOT/.htaccess")"
truthy "htaccess keeps user rules" grep -q '^Header set X-Test 1$' "$DOCROOT/.htaccess"
truthy "htaccess proxies port" grep -q 'http://127.0.0.1:21000/$1 \[P,L\]' "$DOCROOT/.htaccess"
truthy "htaccess original saved" test -f "$DOCROOT/.htaccess.n8nctl-orig"
htaccess_remove
eq "htaccess removed block" "0" "$(grep -c 'n8nctl' "$DOCROOT/.htaccess")"
truthy "htaccess user rules survive removal" grep -q '^Header set X-Test 1$' "$DOCROOT/.htaccess"
rm -f "$DOCROOT/.htaccess"
htaccess_apply
htaccess_remove
falsy "htaccess deleted when only our block" test -f "$DOCROOT/.htaccess"

# --- masking --------------------------------------------------------------------------------
eq "mask password" "••••••••" "$(mask N8N_SMTP_PASS secret)"
eq "mask plain" "mail.example.com" "$(mask N8N_SMTP_HOST mail.example.com)"

echo
echo "unit tests: $pass passed, $fail failed"
((fail == 0))
