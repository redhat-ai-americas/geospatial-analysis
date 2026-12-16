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

## Parking gemma (releases the GPU)

The predictor holds the sandbox's only GPU even when idle. Parking is two
parts (tested 2026-12-16):

1. the charted InferenceService runs `minReplicas: 0, maxReplicas: 1`
   (`chart/cpl-coverage/templates/gemma-maas.yaml`) — with min < max KServe
   leaves replica control to an HPA instead of enforcing replicas itself,
   so a manually scaled 0 sticks across ArgoCD syncs, controller resyncs
   and cluster restarts;
2. the auto-created HPA is deleted and the deployment scaled to 0:

       oc -n cpl-coverage delete hpa redhataigemma-4-26b-a4b-it-fp8-predictor
       oc -n cpl-coverage scale deploy/redhataigemma-4-26b-a4b-it-fp8-predictor --replicas=0

   The HPA's min=1 is what keeps a pod alive whenever it has metrics to
   read. KServe may recreate the HPA on a reconcile, but it idles while no
   pod runs.

(`serving.kserve.io/stop` is a no-op on this KServe build, and charting
`maxReplicas: 0` gets the field defaulted away — permanent ArgoCD drift.
Both tested; don't use them.)

While parked: no `redhataigemma-*` pods, the GPU node shows 0 allocated, and
the gateway answers **503** for gemma. Everything else keeps working — cov-1
(the coverage model, CPU), the MCP tools, OGX embeddings.

To bring gemma back: set `minReplicas: 1, maxReplicas: 1` in the same spot,
**commit and push** (ArgoCD syncs in ~1 min) — with min == max the KServe
reconciler enforces replicas itself, so the pod comes back on its own; wait
~3-5 min for the model to load and pre-warm with the section-3 curl before
demoing. A live `oc scale` or `oc patch` alone does NOT work: ArgoCD
selfHeal reverts the ISVC and the next reconcile re-parks it. If the sync
doesn't land after a cluster restart, either the sync op was orphaned or the
GPU node never rejoined — see `eval_README.md` → "Stopping vs. rebuilding
the cluster".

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
