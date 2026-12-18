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
        name = "-".join(url.rstrip("/").split("/")[-2:])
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

direct_upstream_inputs=()
while IFS=$'\t' read -r group name url; do
  [ "$group" = "direct" ] && direct_upstream_inputs+=(-c "$TMP/json/$name.json")
done < "$TMP/urls.tsv"
sing-box rule-set merge "$TMP/direct-upstream.json" "${direct_upstream_inputs[@]}"

# 剔除公共直连上游中与 proxy-all 重叠的域名，避免排在前面的 direct-all 抢走代理域名；
# personal-direct.json 与 inputs/apt-direct.json 在之后合并，保留最高直连优先级。
python3 - "$TMP/proxy-all.json" "$TMP/direct-upstream.json" <<'PY'
import json, sys

def to_list(v):
    return [v] if isinstance(v, str) else list(v)

with open(sys.argv[1], encoding="utf-8") as f:
    proxy_doc = json.load(f)
proxy_domains = set()
for r in proxy_doc.get("rules", []):
    for k in ("domain", "domain_suffix"):
        if k in r:
            proxy_domains.update(to_list(r[k]))

with open(sys.argv[2], encoding="utf-8") as f:
    direct_doc = json.load(f)
cleaned = []
for r in direct_doc.get("rules", []):
    for k in ("domain", "domain_suffix"):
        if k in r:
            kept = [x for x in to_list(r[k]) if x not in proxy_domains]
            if kept:
                r[k] = kept
            else:
                r.pop(k, None)
    if r:
        cleaned.append(r)
direct_doc["rules"] = cleaned
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump(direct_doc, f)
PY

sing-box rule-set merge "$TMP/direct-all.json" \
  -c "$TMP/direct-upstream.json" \
  -c personal-direct.json \
  -c inputs/apt-direct.json

for domain in chatgpt.com pornhub.com 91porn.com; do
  [ -n "$(sing-box rule-set match "$TMP/proxy-all.json" "$domain" 2>&1)" ] || {
    echo "ERROR: proxy-all missing $domain"
    exit 1
  }
done
[ -n "$(sing-box rule-set match "$TMP/direct-all.json" baidu.com 2>&1)" ] || {
  echo "ERROR: direct-all missing baidu.com"
  exit 1
}

sing-box rule-set compile "$TMP/proxy-all.json" -o rules/proxy-all.srs
sing-box rule-set compile "$TMP/direct-all.json" -o rules/direct-all.srs
