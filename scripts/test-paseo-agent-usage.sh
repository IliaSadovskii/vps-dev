#!/usr/bin/env bash
# Вход paseo-agent-usage, когда у демона Paseo стоит пароль: по сокету
# владельца список агентов читается без пароля, по host:port — отказ с
# «Password required» и код 1. Пакет @getpaseo/cli подменён: его клиент
# пускает только через unix-сокет, как настоящий демон с паролем.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/paseo-agent-usage"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

client="$tmp/cli/node_modules/@getpaseo/client"
mkdir -p "$tmp/bin" "$client"
echo '#!/bin/sh' > "$tmp/cli/paseo"
chmod +x "$tmp/cli/paseo"
ln -s "$tmp/cli/paseo" "$tmp/bin/paseo"
echo '{"name": "@getpaseo/client", "type": "module", "exports": {"./node": {"default": "./node.js"}}}' \
    > "$client/package.json"
cat > "$client/node.js" <<'EOF'
export const createHostClient = (connection, config) => ({
  async connect() {
    if (connection !== "unix:///run/owner.sock" || "password" in config) throw new Error("Password required");
  },
  async fetchAgents() {
    return { entries: [{ agent: { id: "a1", provider: "claude", status: "running",
      lastUsage: { contextWindowUsedTokens: 7 } } }], pageInfo: { hasMore: false } };
  },
  async close() {},
});
EOF

usage() { PATH="$tmp/bin:$PATH" node "$script" "$1" 2>&1; }

out=$(usage /run/owner.sock) || { echo "  ✖ сокет владельца: $out"; exit 1; }
jq -e 'length == 1 and .[0].id == "a1" and .[0].lastUsage.contextWindowUsedTokens == 7' <<<"$out" >/dev/null \
    || { echo "  ✖ сокет владельца — не тот список: $out"; exit 1; }
if out=$(usage 127.0.0.1:9); then echo "  ✖ host:port при пароле прошёл: $out"; exit 1; fi
[[ "$out" == *"Password required"* ]] || { echo "  ✖ host:port — не та ошибка: $out"; exit 1; }
echo "  ✔ при пароле агенты читаются через сокет владельца"
