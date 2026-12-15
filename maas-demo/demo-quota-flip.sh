#!/usr/bin/env bash
# Token quota as live policy:
#   flip BOTH subscriptions to 50 tokens/min → burst → count 429s → auto-restore
# (both, so the beat works regardless of which tier governs the caller)
# Usage: export MAAS_TOKEN=sk-oai-... && ./demo-quota-flip.sh
set -euo pipefail

: "${MAAS_TOKEN:?export MAAS_TOKEN=<sk-oai-… key from GenAI Studio → API keys> first}"

NS=models-as-a-service
MODEL=gemma-4-26b-a4b-it-fp8
SUBS="demo demo-premium"

MAAS_ROUTE="https://$(oc get route maas-gateway-route -n openshift-ingress -o jsonpath='{.spec.host}')"
URL="$MAAS_ROUTE/v1/chat/completions"

declare -A ORIG
for sub in $SUBS; do
  ORIG[$sub]="$(oc -n "$NS" get maassubscription "$sub" -o jsonpath='{.spec.modelRefs}')"
done
restore() {
  local sub
  for sub in $SUBS; do
    oc -n "$NS" patch maassubscription "$sub" --type=merge \
      -p "{\"spec\":{\"modelRefs\":${ORIG[$sub]}}}" >/dev/null \
      && echo "— restored $sub to original limits" \
      || echo "  WARN: restore of $sub failed — run: oc -n $NS get maassubscription $sub -o yaml"
  done
}
trap restore EXIT

for sub in $SUBS; do
  echo "— $sub: $(oc -n "$NS" get maassubscription "$sub" \
    -o jsonpath='{.spec.modelRefs[0].tokenRateLimits[0].limit}')/min → patching to 50/min (policy is data — no redeploy)"
  oc -n "$NS" patch maassubscription "$sub" --type=merge \
    -p '{"spec":{"modelRefs":[{"name":"'"$MODEL"'","namespace":"cpl-coverage","tokenRateLimits":[{"limit":50,"window":"1m"}]}]}}' >/dev/null
done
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
