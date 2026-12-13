#!/usr/bin/env bash
# -----------------------------------------------------------------------------
#  Build prebuilt n8n bundles for n8nctl.
#
#  Runs inside AlmaLinux 8 (glibc 2.28) so the bundle works on every EL8+ /
#  CloudLinux 8+ server. Native modules are compiled from source and checked
#  so none of them needs a newer glibc than the target.
#
#    bundle/build.sh --version 1.2.3            # inside an AlmaLinux 8 container (CI)
#    bundle/build.sh --version latest --docker  # from any machine with docker/podman
#
#  Output (in --out, default ./dist):
#    n8n-<v>-node<major>-linux-x64.tar.gz
#    manifest-node<major>.json   {version,node_major,node_version,file,sha256,size,glibc_max,built_at}
#    variants.txt                Node.js majors, preferred first
# -----------------------------------------------------------------------------
set -euo pipefail

VERSION=""
NODES="auto"
OUT="dist"
USE_CONTAINER=0
GLIBC_MAX="${GLIBC_MAX:-2.28}"
GLIBCXX_MAX="${GLIBCXX_MAX:-3.4.25}" # libstdc++ of EL8
IMAGE="${BUILDER_IMAGE:-almalinux:8}"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

log() { printf '\033[36m==>\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

while (($#)); do
  case $1 in
    --version) VERSION=$2; shift 2 ;;
    --node) NODES=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --docker | --container) USE_CONTAINER=1; shift ;;
    --glibc-max) GLIBC_MAX=$2; shift 2 ;;
    *) fail "unknown option $1" ;;
  esac
done
[[ -n $VERSION ]] || fail "--version is required (a version, 'latest' or 'next')"
[[ $VERSION =~ ^(latest|stable|next|beta|[0-9]+\.[0-9]+\.[0-9]+([-.+][0-9A-Za-z.]+)?)$ ]] || fail "invalid version: $VERSION"
[[ $NODES =~ ^(auto|[0-9]+([, ][0-9]+)*)$ ]] || fail "invalid --node list: $NODES"

# --- re-run inside the builder container --------------------------------------
if ((USE_CONTAINER)) && [[ -z ${N8NCTL_IN_BUILDER:-} ]]; then
  engine=$(command -v podman || command -v docker || true)
  [[ -n $engine ]] || fail "docker or podman is required for --docker"
  mkdir -p "$OUT"
  out_abs=$(cd "$OUT" && pwd)
  exec "$engine" run --rm --platform linux/amd64 \
    -e N8NCTL_IN_BUILDER=1 -e GLIBC_MAX="$GLIBC_MAX" \
    -v "$ROOT:/src:ro" -v "$out_abs:/out" "$IMAGE" \
    bash /src/bundle/build.sh --version "$VERSION" --node "$NODES" --out /out
fi

[[ $(uname -m) == x86_64 ]] || fail "bundles are built for x86_64"

# --- toolchain -----------------------------------------------------------------
if command -v dnf >/dev/null && [[ $(id -u) -eq 0 ]]; then
  log "Installing build tools"
  dnf -y -q install tar gzip xz python3 make findutils binutils which \
    gcc-toolset-12-gcc gcc-toolset-12-gcc-c++ >/dev/null
fi
if [[ -f /opt/rh/gcc-toolset-12/enable ]]; then
  # shellcheck disable=SC1091
  set +u; source /opt/rh/gcc-toolset-12/enable; set -u
fi

WORK=$(mktemp -d /tmp/n8n-bundle.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

node_download() {
  local major=$1 base sums file dir
  base="https://nodejs.org/dist/latest-v${major}.x"
  sums=$(curl -fsSL "$base/SHASUMS256.txt")
  file=$(grep -oE "node-v[0-9.]+-linux-x64\.tar\.gz$" <<<"$sums" | head -n1)
  dir="$WORK/node-$major"
  mkdir -p "$dir"
  curl -fsSL "$base/$file" -o "$WORK/$file"
  [[ $(sha256sum "$WORK/$file" | awk '{print $1}') == $(awk -v f="$file" '$2==f{print $1}' <<<"$sums") ]] ||
    fail "Node.js checksum mismatch"
  tar -xzf "$WORK/$file" -C "$dir" --strip-components=1
  rm -f "$WORK/$file"
  echo "$dir/bin"
}

# A temporary Node to query npm before the real build
BASE_PATH=$PATH
BOOT_BIN=$(node_download 22)
export PATH="$BOOT_BIN:$PATH"

case $VERSION in
  latest | stable) VERSION=$(npm view n8n dist-tags.latest) ;;
  next | beta) VERSION=$(npm view n8n dist-tags.next) ;;
esac
log "n8n $VERSION"

ENGINES=$(npm view "n8n@$VERSION" engines.node 2>/dev/null || true)
min=$(grep -oE '>=? *v?[0-9]+' <<<"$ENGINES" | grep -oE '[0-9]+' | head -n1 || true)
max=$(grep -oE '<=? *v?[0-9]+' <<<"$ENGINES" | head -n1 || true)
if [[ $max == "<="* ]]; then max=${max//[!0-9]/}; elif [[ -n $max ]]; then max=$((${max//[!0-9]/} - 1)); fi
min=${min:-20} max=${max:-24}
log "engines.node: ${ENGINES:-unknown} → Node.js $min–$max"

if [[ $NODES == auto ]]; then
  NODES=""
  for m in 24 22; do ((m >= min && m <= max)) && NODES+="$m "; done
  [[ -n $NODES ]] || NODES=$max
else
  NODES=${NODES//,/ }
fi
log "Building for Node.js: $NODES"

variants=""
for major in $NODES; do
  log "---- Node.js $major ----"
  NODE_BIN=$(node_download "$major")
  export PATH="$NODE_BIN:$BASE_PATH"
  node_version=$(node -p process.versions.node)
  app="$WORK/app-$major"
  mkdir -p "$app"
  cd "$app"
  printf '{"name":"n8n-bundle","private":true}\n' >package.json

  log "npm install n8n@$VERSION"
  npm install "n8n@$VERSION" --omit=dev --no-audit --no-fund --loglevel=error

  log "Compiling native modules from source (glibc $(ldd --version | head -n1 | grep -oE '[0-9.]+$'))"
  mapfile -t natives < <(find node_modules -name binding.gyp -not -path '*/test/*' -printf '%h\n' |
    while read -r d; do node -p "require('./$d/package.json').name" 2>/dev/null || true; done | sort -u)
  # A module that cannot be compiled keeps its prebuilt binary; the check below still guards it.
  for pkg in ${natives[@]+"${natives[@]}"}; do
    if npm rebuild "$pkg" --build-from-source --loglevel=error >"$WORK/rebuild.log" 2>&1; then
      log "  compiled $pkg"
    else
      log "  kept prebuilt $pkg (source build failed)"
    fi
  done

  log "Checking glibc / libstdc++ requirements (max $GLIBC_MAX / $GLIBCXX_MAX)"
  newest() { { grep -oE "$1_[0-9]+\.[0-9]+(\.[0-9]+)?" || true; } | sed "s/$1_//" | sort -V | tail -n1; }
  too_new() { [[ -n $1 && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1) != "$2" ]]; }
  bad=0
  while IFS= read -r f; do
    syms=$(objdump -T "$f" 2>/dev/null || true)
    need=$(newest GLIBC <<<"$syms")
    needxx=$(newest GLIBCXX <<<"$syms")
    if too_new "$need" "$GLIBC_MAX"; then echo "  $f needs glibc $need" >&2; bad=1; fi
    if too_new "$needxx" "$GLIBCXX_MAX"; then echo "  $f needs libstdc++ GLIBCXX_$needxx" >&2; bad=1; fi
  done < <(find node_modules -name '*.node' -type f)
  ((bad == 0)) || fail "some native modules need newer system libraries than EL8 provides"

  log "Pruning source maps"
  find node_modules -type f -name '*.map' -delete

  log "Smoke test"
  tmpdata=$(mktemp -d)
  N8N_USER_FOLDER=$tmpdata N8N_PORT=5799 N8N_RUNNERS_BROKER_PORT=5800 N8N_LISTEN_ADDRESS=127.0.0.1 \
    N8N_DIAGNOSTICS_ENABLED=false N8N_ENCRYPTION_KEY=smoke-test-key \
    node node_modules/n8n/bin/n8n start >"$WORK/smoke-$major.log" 2>&1 &
  pid=$!
  okay=0
  for _ in $(seq 1 90); do
    if curl -fsS -o /dev/null http://127.0.0.1:5799/healthz 2>/dev/null; then okay=1; break; fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 2
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -rf "$tmpdata"
  if ((!okay)); then tail -n 60 "$WORK/smoke-$major.log" >&2; fail "n8n did not start on Node.js $major"; fi
  log "  n8n answered /healthz"

  file="n8n-$VERSION-node$major-linux-x64.tar.gz"
  log "Packing $file"
  tar -czf "$OUT/$file" node_modules package.json package-lock.json
  sha=$(sha256sum "$OUT/$file" | awk '{print $1}')
  size=$(stat -c %s "$OUT/$file")
  cat >"$OUT/manifest-node$major.json" <<EOF
{"version":"$VERSION","node_major":"$major","node_version":"$node_version","arch":"x64","file":"$file","sha256":"$sha","size":$size,"glibc_max":"$GLIBC_MAX","built_at":"$(date -u +%FT%TZ)"}
EOF
  variants+="$major"$'\n'
  cd "$WORK"
  rm -rf "$app"
  log "Done: $file ($((size / 1048576)) MB)"
done

printf '%s' "$variants" >"$OUT/variants.txt"
echo "$VERSION" >"$OUT/VERSION"
log "Bundles for n8n $VERSION are in $OUT"
