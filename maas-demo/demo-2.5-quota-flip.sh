#!/usr/bin/env bash
# Module 2.5 — token quota as live policy:
#   10 000 tokens/min → 50 tokens/min → burst → count 429s → auto-restore
# Usage: export MAAS_TOKEN=sk-oai-... && ./demo-2.5-quota-flip.sh
set -euo pipefail

: "${MAAS_TOKEN:?export MAAS_TOKEN=<sk-oai-… key from GenAI Studio → API keys> first}"

SUB=demo
NS=models-as-a-service
MODEL=gemma-4-26b-a4b-it-fp8

MAAS_ROUTE="https://$(oc get route maas-gateway-route -n openshift-ingress -o jsonpath='{.spec.host}')"
URL="$MAAS_ROUTE/v1/chat/completions"

restore() {
  oc -n "$NS" patch maassubscription "$SUB" --type=merge \
    -p "{\"spec\":{\"modelRefs\":${ORIG_MODELREFS}}}" >/dev/null \
    && echo "— subscription restored to original limits"
}
ORIG_MODELREFS="$(oc -n "$NS" get maassubscription "$SUB" -o jsonpath='{.spec.modelRefs}')"
trap restore EXIT

echo "— current limits: $(oc -n "$NS" get maassubscription "$SUB" \
  -o jsonpath='{.spec.modelRefs[0].tokenRateLimits[0].limit}')/min"
echo

echo "— patching quota to 50 tokens/min (policy is data — no redeploy)"
oc -n "$NS" patch maassubscription "$SUB" --type=merge \
  -p '{"spec":{"modelRefs":[{"name":"'"$MODEL"'","namespace":"cpl-coverage","tokenRateLimits":[{"limit":50,"window":"1m"}]}]}}' >/dev/null
sleep 8   # let maas-controller + Limitador pick it up
echo

echo "— bursting 20 small requests:"
ok=0; limited=0
for i in $(seq 1 20); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 30 -X POST "$URL" \
    -H 'Content-Type: application/json' -H "Authorization: Bearer ${MAAS_TOKEN}" \
    -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":5}")
  case "$code" in 200) ok=$((ok+1));; 429) limited=$((limited+1));; esac
  printf '  req %02d -> %s\n' "$i" "$code"
done
echo
echo "— result: $ok ok, $limited rate-limited (429 = the quota beat working)"
