#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/json" rules

python3 - <<'PY' > "$TMP/urls.tsv"
import json
with open("inputs/upstreams.json") as f:
    d = json.load(f)
for group in ("proxy", "direct"):
    for url in d[group]:
        name = f"{group}-{url.rsplit('/', 1)[-1]}"
        print(f"{group}\t{name}\t{url}")
PY

while IFS=$'\t' read -r group name url; do
  curl -fsSL --max-time 60 "$url" -o "$TMP/$name"
  sing-box rule-set decompile "$TMP/$name" -o "$TMP/json/$name.json"
done < "$TMP/urls.tsv"

proxy_inputs=()
while IFS=$'\t' read -r group name url; do
  [ "$group" = "proxy" ] && proxy_inputs+=(-c "$TMP/json/$name.json")
done < "$TMP/urls.tsv"
proxy_inputs+=(-c personal-proxy.json)
sing-box rule-set merge "$TMP/proxy-all.json" "${proxy_inputs[@]}"

direct_inputs=()
while IFS=$'\t' read -r group name url; do
  [ "$group" = "direct" ] && direct_inputs+=(-c "$TMP/json/$name.json")
done < "$TMP/urls.tsv"
direct_inputs+=(-c personal-direct.json -c inputs/apt-direct.json)
sing-box rule-set merge "$TMP/direct-all.json" "${direct_inputs[@]}"

sing-box rule-set compile "$TMP/proxy-all.json" -o rules/proxy-all.srs
sing-box rule-set compile "$TMP/direct-all.json" -o rules/direct-all.srs
