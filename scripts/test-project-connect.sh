#!/usr/bin/env bash
# Заготовки скилла project-connect (workspace-up / workspace-down) на учебном
# проекте: своё рабочее место поднимается и убирается начисто, а чужой
# docker-проект и чужой блок портов с тем же именем не задеваются никогда;
# две копии с общим началом имени не делят арендатора; основная папка — отказ.
# Настоящие docker и ports не вызываются: поддельные отвечают из каталога
# состояния и записывают, что снесено.
# Условия check — строки для eval: переменные в них раскрываются при проверке.
# shellcheck disable=SC2016,SC2034
set -euo pipefail

skill="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/session/skills/project-connect"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
st="$tmp/state"; mkdir -p "$tmp/bin" "$st/ports" "$st/docker"

# Поддельный ports: блок — файл $st/ports/<имя>.
cat > "$tmp/bin/ports" <<'EOF'
#!/usr/bin/env bash
set -eu
r="$FAKE_STATE/ports"
case "$1" in
  which) [ -f "$r/$2" ] && echo 8040-8049 || { echo "нет блока" >&2; exit 1; } ;;
  claim) name="${*: -1}"; [ -f "$r/$name" ] || echo 8040 > "$r/$name" ;;
  env)   [ -f "$r/$2" ] || exit 1; echo BASE_PORT=8040; echo WEB_PORT=8040; echo "COMPOSE_PROJECT_NAME=$2" ;;
  run)   name="$2"; shift 3; while IFS= read -r l; do export "${l?}"; done < <("$0" env "$name"); exec "$@" ;;
  free)  rm "$r/$2" ;;
esac
EOF
# Поддельный docker: контейнер — файл $st/docker/<проект>, внутри working_dir.
cat > "$tmp/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
d="$FAKE_STATE/docker"
if [ "$1" = ps ]; then
  for a in "$@"; do case "$a" in label=com.docker.compose.project=*) p="${a#*=}"; p="${p#*=}" ;; esac; done
  [ ! -f "$d/$p" ] || cat "$d/$p"
  exit 0
fi
[ "$1" = compose ] || exit 1
shift; p="${COMPOSE_PROJECT_NAME:-}"
[ "$1" != -p ] || { p="$2"; shift 2; }
[ -n "$p" ] || p=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' .env)
case "$1" in
  up)   w=$(pwd -P); [[ "${COMPOSE_FILE:-}" != */* ]] || w="$w/${COMPOSE_FILE%/*}"; echo "$w" > "$d/$p" ;;
  down) rm -f "$d/$p"; echo "$p" >> "$FAKE_STATE/downed" ;;
esac
EOF
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" FAKE_STATE="$st"

fill() {
  sed -e 's/__PROJECT__/app/; s/__COMPOSE_WITH_PORTS__/docker-compose.yml/; s/__APP_PORT_VAR__/WEB_PORT/' \
      -e 's/(__SECRETS__)/(auth.json)/; s/(__PASSWORD_KEYS__)/(DB_PASSWORD)/; s/__UP__/docker compose up -d/' "$1"
}
main="$tmp/app"
mkdir -p "$main/scripts"
git -C "$main" init -q -b main
printf 'services: {}\n' > "$main/docker-compose.yml"
printf 'DB_PASSWORD=x\nWEB_PORT=\n' > "$main/.env.example"
printf '.env\nauth.json\n' > "$main/.gitignore"
fill "$skill/workspace-up" > "$main/scripts/workspace-up"
fill "$skill/workspace-down" > "$main/scripts/workspace-down"
chmod +x "$main/scripts/"*
git -C "$main" add -A
git -C "$main" -c user.email=t@t -c user.name=t commit -qm init
name_a="contour-report-for-the-whole-quarter-a"
name_b="contour-report-for-the-whole-quarter-b"
git -C "$main" worktree add -q "$tmp/$name_a" -b a
git -C "$main" worktree add -q "$tmp/$name_b" -b b
git -C "$main" worktree add -q "$tmp/contour" -b c
git -C "$main" worktree add -q "$tmp/nested" -b n

bad=0
check() { if eval "$2"; then echo "  ✔ $1"; else echo "  ✖ $1"; bad=1; fi; }
ws() { (cd "$1" && PASEO_SOURCE_CHECKOUT_PATH="$main" PASEO_WORKTREE_PATH="$1" "scripts/$2") > "$tmp/out" 2>&1; }
tenant_of() { sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$1/.env"; }

ws "$main" workspace-up && r=0 || r=$?
check "основная папка: workspace-up отказывается" '[ $r -ne 0 ] && [ -z "$(ls "$st/docker")" ]'

# Своё место: подъём, повтор, уборка, повтор.
ws "$tmp/$name_a" workspace-up && ws "$tmp/$name_a" workspace-up
ta=$(tenant_of "$tmp/$name_a")
check "своё место поднято из своей копии, блок взят" \
  '[ "$(cat "$st/docker/$ta")" = "$(cd "$tmp/$name_a" && pwd -P)" ] && [ -f "$st/ports/$ta" ]'
ws "$tmp/$name_b" workspace-up
tb=$(tenant_of "$tmp/$name_b")
check "две копии с общим началом имени — разные арендаторы ($ta, $tb)" '[ -n "$ta" ] && [ "$ta" != "$tb" ]'
check "имя арендатора укладывается в пределы ports и docker" \
  '[[ "$ta" =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ ${#ta} -le 50 ]'
ws "$tmp/$name_a" workspace-down && ws "$tmp/$name_a" workspace-down
check "своё место убрано: контейнеры и блок" '[ ! -f "$st/docker/$ta" ] && [ ! -f "$st/ports/$ta" ]'
ws "$tmp/$name_b" workspace-down

# compose в подпапке копии: метка working_dir — <копия>/sub, место всё равно своё.
COMPOSE_FILE=sub/compose.yaml ws "$tmp/nested" workspace-up
tn=$(tenant_of "$tmp/nested")
COMPOSE_FILE=sub/compose.yaml ws "$tmp/nested" workspace-up && r=0 || r=$?
check "compose в подпапке: повторный up — своё место" '[ $r -eq 0 ]'
COMPOSE_FILE=sub/compose.yaml ws "$tmp/nested" workspace-down && r=0 || r=$?
check "compose в подпапке: down убирает своё место" '[ $r -eq 0 ] && [ ! -f "$st/docker/$tn" ] && [ ! -f "$st/ports/$tn" ]'

# Чужой проект с именем «<проект>-<имя копии>» (как app-contour у соседа).
echo /projects/elsewhere > "$st/docker/app-contour"; echo 8070 > "$st/ports/app-contour"
ws "$tmp/contour" workspace-up || true
ws "$tmp/contour" workspace-down || true
check "чужой app-contour цел после up/down в копии contour" \
  '[ "$(cat "$st/docker/app-contour")" = /projects/elsewhere ] && [ -f "$st/ports/app-contour" ]'

# Чужой проект ровно с именем нашего арендатора: up отказывается, down не трогает.
rm -rf "$tmp/$name_a/.env"
echo /projects/elsewhere > "$st/docker/$ta"; echo 8070 > "$st/ports/$ta"
ws "$tmp/$name_a" workspace-up && r=0 || r=$?
check "up отказывается, если проект с таким именем чужой" \
  '[ $r -ne 0 ] && [ "$(cat "$st/docker/$ta")" = /projects/elsewhere ]'
ws "$tmp/$name_a" workspace-down || true
check "down не сносит чужой проект и чужой блок с именем арендатора" \
  '[ "$(cat "$st/docker/$ta")" = /projects/elsewhere ] && [ -f "$st/ports/$ta" ]'

exit $bad
