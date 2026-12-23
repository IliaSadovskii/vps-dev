#!/usr/bin/env bash
# Куда ports-web направляет адреса: Paseo (8075) — всегда напрямую; Docker не
# ответил — прежние адреса на месте, база наружу не выходит. Настоящие Docker,
# Tailscale и порты не трогаются: команды поддельные.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/ports/files/ports-web"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/ports" "$tmp/projects" "$tmp/state" "$tmp/proxy"
export SERVE="$tmp/serve.json"

cat > "$tmp/bin/docker" <<'EOF'
#!/bin/sh
case "$FAKE_DOCKER" in
    fail) exit 1 ;;
    hang) exec /bin/sleep 60 ;;
esac
[ "$1" = ps ] || exit 0
printf 'app\t127.0.0.1:8090->80/tcp\t/projects/app\tweb\tapp-1\n'
printf 'postgres:18\t127.0.0.1:8095->5432/tcp\t/projects/app\tdb\tapp-db-1\n'
printf 'caddy:2-alpine\t\t/x\tcaddy\tvps-proxy\n'
EOF
cat > "$tmp/bin/ss" <<'EOF'
#!/bin/sh
for p in 8075 8090 8095; do echo "LISTEN 0 4096 127.0.0.1:$p 0.0.0.0:*"; done
EOF
# Прокси отвечает на любом теневом порту — и на 9075, оставшемся от прежней настройки.
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
case "$*" in *_vps-proxy/health*) printf ok ;; esac
EOF
cat > "$tmp/bin/tailscale" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
path, a = os.environ["SERVE"], sys.argv[1:]
if a[0] == "status":
    print('{\n"DNSName": "host.example.ts.net."\n}')
    sys.exit()
web = json.load(open(path))
if a[1] == "status":
    print(json.dumps({"Web": web}))
    sys.exit()
port = next(x for x in a if x.startswith("--http")).split("=")[1]
if a[-1] == "off":
    web.pop("host:" + port, None)
else:
    web["host:" + port] = {"Handlers": {"/": {"Proxy": a[-1]} if a[-1].startswith("http") else {"Path": a[-1]}}}
json.dump(web, open(path, "w"))
EOF
# shellcheck disable=SC2016  # раскрывает поддельная команда, не этот скрипт
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$tmp/bin/sudo"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
chmod +x "$tmp/bin/"*

bad=0
# routes <случай> <режим docker> <ждём: порт→цель через пробел>
routes() {
    local got
    echo '{"host:8075": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:9075"}}},
           "host:8100": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:9100"}}}}' > "$SERVE"
    FAKE_DOCKER="$2" DOCKER_TIMEOUT=1 PATH="$tmp/bin:$PATH" PORTS_DIR="$tmp/ports" PROJECTS_DIR="$tmp/projects" \
        STATE_DIR="$tmp/state" PROXY_DIR="$tmp/proxy" timeout 30 bash "$script" > /dev/null 2>&1 || true
    got="$(jq -r 'to_entries | sort_by(.key[5:] | tonumber) | map("\(.key[5:])→\(.value.Handlers["/"].Proxy // "страница" | sub("http://127.0.0.1:"; ""))") | join(" ")' "$SERVE")"
    [ "$got" = "$3" ] || { echo "  ✖ $1: ждали «$3», вышло «$got»"; bad=1; }
}

routes "Docker отвечает" ok "80→страница 443→страница 8062→страница 8075→8075 8090→9090"
if grep -q ':9075' "$tmp/proxy/Caddyfile" || ! grep -q ':9090' "$tmp/proxy/Caddyfile"; then
    echo "  ✖ в настройках прокси лишний блок Paseo или нет блока проекта"
    bad=1
fi
routes "docker ps с ошибкой" fail "8075→8075 8100→9100"
routes "docker ps завис" hang "8075→8075 8100→9100"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ Paseo всегда напрямую; без ответа Docker прежние адреса на месте, база не опубликована"
