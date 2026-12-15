#!/usr/bin/env bash
# Module 2.4 — consume gemma through the MaaS gateway
# Usage: export MAAS_TOKEN=sk-oai-... && ./demo-2.4-maas-access.sh
set -euo pipefail

: "${MAAS_TOKEN:?export MAAS_TOKEN=<sk-oai-… key from GenAI Studio → API keys> first}"

MODEL=gemma-4-26b-a4b-it-fp8
MAAS_ROUTE="https://$(oc get route maas-gateway-route -n openshift-ingress -o jsonpath='{.spec.host}')"
URL="$MAAS_ROUTE/v1/chat/completions"
echo "gateway: $MAAS_ROUTE"
echo

echo "— beat 1: no key (expect 401 — the gateway enforces)"
curl -s -o /dev/null -w '  HTTP %{http_code}\n' -X POST "$URL" \
  -H 'Content-Type: application/json' \
  -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":5}"
echo

echo "— beat 2: with key (expect 200 — auth → subscription → route → model)"
curl -s -X POST "$URL" \
  --header 'Content-Type: application/json' \
  --header "Authorization: Bearer ${MAAS_TOKEN}" \
  --data '{
    "model": "'"${MODEL}"'",
    "messages": [
        {"role": "user", "content": "Who founded Red Hat?"}
    ],
    "temperature": 0.7,
    "max_tokens": 100
  }'
echo
