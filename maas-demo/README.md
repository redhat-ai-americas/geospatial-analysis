# MaaS demo kit — gemma through the MaaS gateway

Consume the in-cluster gemma model through the MaaS gateway and govern it
live with subscriptions, quotas, and priority tiers.

## Prerequisites

- **gemma warm**: `deploy/redhataigemma-4-26b-a4b-it-fp8-predictor` and
  `deploy/gemma-tls-proxy` at 1, GPU machineset `ocp-jx6rn-g6e-us-east-2a` at 1
  (~40 min for weights). Spin-up playbook: "RAG demo layer" section in the repo README.
- **MaaS API key**: Dashboard → **GenAI Studio → API keys** → create and copy
  the `sk-oai-…` value. Each demo user mints their own at demo time — never
  share or commit keys.
- `oc` admin login.

## The object chain (what the scripts are really showing)

```
consumer ──> maas-default-gateway  (Route maas-gateway-route, openshift-ingress)
               │  POST /v1/chat/completions   (model selected in request body)
               ▼
             Kuadrant AuthPolicy  ← MaaSAuthPolicy models-as-a-service/demo-policy
               │  subjects: system:authenticated
               ▼
             MaaSSubscription demo  →  10 000 tokens/min, priority 0
               ▼
             HTTPRoute cpl-coverage/gemma-4-26b-a4b-it-fp8
               ▼  gemma-vllm:443 (DR insecureSkipVerify)
             nginx tls-proxy  →  gemma predictor
```

`MaaSModelRef cpl-coverage/gemma-4-26b-a4b-it-fp8` (Ready) links the ExternalModel
to `ExternalProvider gemma-vllm`. The whole chain is etcd-durable — it survived
the Dec 9→15 sandbox restart untouched. Only the scripts in this dir are new.

## Run of show

### Access through the MaaS gateway

```bash
export MAAS_TOKEN=sk-oai-...
./demo-maas-access.sh
```

- beat 1 (no key) → **401**: the gateway enforces.
- beat 2 (with key) → **200** + model answer.

Optional UI beat: add a connection in the GenAI Playground — base URL = the
gateway URL, API key = your `sk-oai-…` — and chat through MaaS in the UI.

### Governance as live policy

```bash
./show-maas-chain.sh      # walk the object model (the "slide walk")
./demo-quota-flip.sh      # both subscriptions →50 tokens/min, burst, 429s, auto-restore
```

Tier priority: show both subscriptions side by side:

```bash
oc -n models-as-a-service get maassubscriptions
```

`demo-premium` grants the same model at **priority 50** (20 000 tokens/min) to
the RHOAI admin group `rhods-admins`, paired with `demo-premium-policy`. The
group currently has no members, so the tier is inert until you add yourself:

    oc adm groups add-users rhods-admins $(oc whoami)

With membership, requests are expected to ride the highest-priority matching
subscription — that's the tier story. The quota flip patches both tiers, so
the 429 beat works either way.

## Status cheatsheet

| HTTP | meaning |
|---|---|
| 401 | no/bad key — enforcement layer working |
| 503 | key + subscription OK, gemma down → spin up the GPU |
| 429 | over quota — the governance beat working |
| 200 | full chain healthy |

## Notes

- Model name in the request body is the ExternalModel spelling
  `gemma-4-26b-a4b-it-fp8`. If the first warm run rejects it with a
  model-not-found error, try `redhataigemma-4-26b-a4b-it-fp8` (the vLLM-served
  spelling) — one warm run settles it; scripts default to the ExternalModel name.
- The quota flip restores the original subscription via `trap`, even on Ctrl-C.
- Run the quota flip with gemma warm for the clean 200→429 story; with the
  backend down, 503s dominate before the quota trips.
- Keys are minted at demo time from the dashboard — nothing in this directory
  contains one.
