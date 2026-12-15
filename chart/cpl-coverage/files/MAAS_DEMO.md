# MaaS gateway demo — 60 seconds

Call gemma through the MaaS gateway with an API key. The gateway is the
only thing a client ever sees: no cluster RBAC involved in the call —
just the key.

## 1. Log in (laptop terminal)

    # as the regular user (rides the "demo" tier: 10k tokens/min):
    oc login https://api.ocp.rz2jl.sandbox3347.opentlc.com:6443 -u dev

    # back to admin afterwards — password-free context switch:
    oc config use-context "default/api-ocp-rz2jl-sandbox3347-opentlc-com:6443/admin"

Note: `oc login -u dev` replaces the user in the *current* context.
The two contexts coexist; the use-context line flips back.

## 2. Mint an API key

OpenShift console → **GenAI Studio → API keys** → create.
Keys are bound to a subscription at mint time based on who minted them
(dev's key rides the "demo" tier). This is a demo-time step — no key is
ever stored in git or in this file.

## 3. Call the gateway

    MAAS_TOKEN="sk-oai-paste-your-key-here"
    MAAS_ROUTE="https://maas-gateway-route-openshift-ingress.apps.ocp.rz2jl.sandbox3347.opentlc.com"

    curl -X POST "${MAAS_ROUTE}/v1/chat/completions" \
      --header 'Content-Type: application/json' \
      --header "Authorization: Bearer ${MAAS_TOKEN}" \
      --data '{
        "model": "gemma-4-26b-a4b-it-fp8",
        "messages": [{"role": "user", "content": "Who founded Red Hat?"}],
        "temperature": 0.7,
        "max_tokens": 100
      }'

Works from anywhere — laptop, workbench, anywhere with internet. The
model name is the ExternalModel spelling (the gateway rewrites it to the
underlying `redhataigemma-…` target automatically).

## Status codes

    200  healthy
    401  missing/expired/wrong key
    429  token quota exhausted (demo tier: 10k/min — wait 60s)
    503  gemma backend down (admin: scale the predictor up)

## Notes

- The route host is **stable across cluster restarts** (it survived the
  Dec 9 → 15 sandbox restart): the domain is fixed per provisioned
  sandbox. It changes only if the sandbox is re-provisioned with a new
  ID — then update this file and the MAAS_BASE_URL env in the workbench
  CR.
- Inside this workbench the same call needs zero setup: `MAAS_BASE_URL`
  and `MAAS_API_KEY` are already in the environment (used by cpl_agent.py).
- `oc get route …` to *discover* the host needs admin rights; the call
  itself never does. The host is public information — the key is the secret.
