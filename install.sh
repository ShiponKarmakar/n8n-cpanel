#!/usr/bin/env bash
# -----------------------------------------------------------------------------
#  n8nctl bootstrap — downloads n8nctl, verifies it, then runs `n8nctl install`.
#
#  cPanel → Terminal (as your cPanel user):
#    curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/install.sh | bash
#    curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/install.sh | bash -s -- --domain n8n.example.com
#
#  Environment:
#    N8NCTL_REF=v0.1.0   install a specific n8nctl release (default: latest)
#    N8NCTL_REF=main     use the development branch (no checksum — testing only)
#    N8NCTL_HOME=...     install location (default: ~/n8n-stack)
# -----------------------------------------------------------------------------
set -euo pipefail

REPO="${N8NCTL_REPO:-ShiponKarmakar/n8n-cpanel}"
REF="${N8NCTL_REF:-latest}"
HOME_DIR="${N8NCTL_HOME:-$HOME/n8n-stack}"

say() { printf '\033[34m•\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31m✖\033[0m %s\n' "$*" >&2; exit 1; }

[[ $(uname -s) == Linux ]] || fail "this installer is for Linux hosting accounts"
command -v curl >/dev/null || fail "curl is required"
if [[ $(id -u) -eq 0 ]] && [[ " $* " != *" --allow-root "* ]]; then
  fail "run this as your cPanel user (cPanel → Terminal), not as root"
fi

case $REF in
  latest) base="https://github.com/$REPO/releases/latest/download" ;;
  main | master | dev*) base="https://raw.githubusercontent.com/$REPO/$REF" ;;
  *) base="https://github.com/$REPO/releases/download/$REF" ;;
esac

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

say "Downloading n8nctl ($REF)"
curl -fsSL --retry 3 "$base/n8nctl" -o "$tmp/n8nctl" || fail "download failed: $base/n8nctl"

if [[ $base == *raw.githubusercontent.com* ]]; then
  say "Development build — checksum not verified"
else
  curl -fsSL --retry 3 "$base/n8nctl.sha256" -o "$tmp/n8nctl.sha256" || fail "checksum download failed"
  want=$(awk '{print $1}' "$tmp/n8nctl.sha256")
  if command -v sha256sum >/dev/null; then got=$(sha256sum "$tmp/n8nctl" | awk '{print $1}')
  else got=$(shasum -a 256 "$tmp/n8nctl" | awk '{print $1}'); fi
  [[ $want == "$got" ]] || fail "checksum mismatch — refusing to run"
fi
bash -n "$tmp/n8nctl" || fail "downloaded n8nctl is damaged"

mkdir -p "$HOME_DIR/bin"
chmod 700 "$HOME_DIR"
install -m 755 "$tmp/n8nctl" "$HOME_DIR/bin/n8nctl"
say "n8nctl saved to $HOME_DIR/bin/n8nctl"

export N8NCTL_HOME="$HOME_DIR" N8NCTL_REPO="$REPO"
exec "$HOME_DIR/bin/n8nctl" install "$@"
