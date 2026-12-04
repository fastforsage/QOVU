#!/usr/bin/env bash
set -euo pipefail
RED='\033[0;31m'; GRN='\033[0;32m'; NC='\033[0m'
log() { echo -e "${GRN}[+]${NC} $*"; }
err() { echo -e "${RED}[-]${NC} $*" >&2; }
die() { err "$*"; exit 1; }
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"
log "project root: $ROOT"
missing=()
[ -f go.mod ] || missing+=("go.mod")
[ -f proto/cdn.proto ] || missing+=("proto/cdn.proto")
[ -f cmd/server/main.go ] || missing+=("cmd/server/main.go")
[ -f Dockerfile ] || missing+=("Dockerfile")
if [ ${#missing[@]} -gt 0 ]; then
    err "missing: ${missing[*]}"
    die "run from project root"
fi
command -v go >/dev/null 2>&1 || die "go not installed"
command -v protoc >/dev/null 2>&1 || die "protoc not installed"
command -v docker >/dev/null 2>&1 || die "docker not installed"
export PATH="$PATH:$(go env GOPATH)/bin"
log "generating pb/ and building server binary"
rm -rf pb/
mkdir -p pb bin
protoc --go_out=. --go_opt=module=cdn-tunnel \
       --go-grpc_out=. --go-grpc_opt=module=cdn-tunnel \
       proto/cdn.proto
go mod tidy
CGO_ENABLED=0 go build -ldflags="-s -w" -o bin/server ./cmd/server
log "building docker image cdn-server:latest"
docker build -t cdn-server:latest .
log "image ready:"
docker images | awk 'NR==1 || /cdn-server/'
echo
log "next: sudo bash scripts/setup-vps.sh && docker compose up -d"
