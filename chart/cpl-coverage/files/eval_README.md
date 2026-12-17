# eval/ — model + agent evaluation kit

Self-standing evaluation kit, geospatial edition. Two paths: notebooks in the
workbench (this folder), and the dashboard Evaluations tab (EvalHub) driven
end-to-end from the UI. Run order doesn't matter; the UI path needs the
one-time setup in "Cluster state" below.

## Notebooks (workbench `eval/`)

| notebook | what it does | results land in |
|---|---|---|
| `04_agent_llm_judge_eval.ipynb` | scores `cpl_agent` answers with deterministic scorers + gemma-as-judge (relevance, safety, guidelines); registers the system prompt in the MLflow Prompt Registry | MLflow experiment `cpl-agent-eval` → Evaluation runs / Traces (Columns → All Assessments) |
| `04_ragas_eval.ipynb` | real retrieval (nomic → pgvector) + grounded gemma answers, scored with RAGAS faithfulness / answer relevancy / context precision | this notebook (pandas table); log to MLflow later if wanted |

Prerequisites:

- `MAAS_API_KEY` in the environment (from the `cpl-agent-maas` secret) — both notebooks call gemma as generator/judge
- deps preinstalled in `/opt/app-root/src/.deps` (PYTHONPATH is preset): mlflow, ragas, psycopg2, datasets, langchain-openai
- pgvector corpus env vars are preset in the workbench (`PGVECTOR_*`, `OGX_*`); the RAGAS notebook queries the same corpus the AutoRAG pipeline ingested

Quota note: the dev key allows 10k tokens/min. A full judge or RAGAS run
makes ~20–30 small LLM calls — if you see 429s, wait a minute and re-run
the cell.

## Dashboard Evaluations tab (EvalHub)

The tab is gated by the `eval-hub-ui` BFF in the platform namespace, which
resolves the EvalHub service URL **per request as the logged-in user**. Its
first choice is a tenant ConfigMap `evalhub-discovery` (charted, see
`evalhub-discovery.yaml`); without it the BFF falls back to EvalHub CR
lookups that APF-throttle and starve its client rate limiter, and the tab
spins forever. If the tab ever spins again:

```sh
oc -n cpl-coverage get cm evalhub-discovery -o jsonpath='{.data.evalhub\.url}'
oc auth can-i get cm/evalhub-discovery -n cpl-coverage --as=dev   # must be yes
oc -n redhat-ods-applications logs deploy/eval-hub-ui --since=5m | grep -iE 'evalhub|rate limiter' | tail
```

One-shot IFEval-style benchmark of the served gemma model through the MaaS
gateway, created entirely in the UI:

1. **Provider**: `LM Evaluation Harness (NLTK-ready)` — NOT the stock
   `LM Evaluation Harness`. The NLTK-ready clone's entrypoint unpacks the
   `punkt_tab` tokenizer data that Red Hat's `odh-ta-lmes-job-rhel9` image is
   missing; with the stock provider every run finishes all inference and then
   crashes in scoring.
2. **Benchmark**: `Instruction Following Evaluation (IFEval)` — NOT
   `Precise instruction adherence` (that's the `leaderboard_ifeval` variant).
   Each provider lists both, so read carefully.
3. Everything else: project `cpl-coverage`, secret `evalhub-secret`, MaaS
   endpoint `https://maas-gateway-route-openshift-ingress.apps.ocp.rz2jl.sandbox3347.opentlc.com/v1`,
   model `gemma-4-26b-a4b-it-fp8`, MLflow experiment `cpl-agent-eval`,
   parameters `{"tokenizer": "google/gemma-4-26B-A4B-it", "backend": "chat", "num_examples": 50}`.

~10 minutes for 50 examples (~11 s/request, no gateway throttling). The UI
card goes Pending → running (live progress) → **Completed with score**
(overall 0.18 for this model; prompt-level strict/loose 0.18, inst-level
0.30/0.33). The full metric set lands as an MLflow run in experiment
`cpl-agent-eval`, workspace `cpl-coverage`.

## What the chart manages vs. what stays live-only

Charted (templates/): the tenant RBAC mirror (`evalhub-tenant-rbac.yaml` —
server, job-runner, the dashboard-tab identity `odh-dashboard-eval-hub` and
the `dev`/`admin` personas, whose missing tenant grant 403s the tab's CR
lookups), the tenant discovery ConfigMap (`evalhub-discovery.yaml` — keeps
the tab's BFF off the CR-lookup path that melts its client rate limiter
down), the NLTK-ready provider catalog clone (`evalhub-provider-punkt.yaml`), the
event-delivery NetworkPolicy (`evalhub-networkpolicy.yaml`), the
`eval-enable` sync hook (TrustyAI component + `disableLMEval: false`), and the
OpenShell agent-sandbox stack (workshop 5.3: Agent Sandbox operator + gateway in
ns `openshell` — installed by hand, see `OPENSHELL_DEMO.md`).

Live-only, apply after a cluster rebuild — no secrets ever go to git:

```sh
# 0. MaaS key for the notebooks (same key as cpl-agent-maas; re-mint in the
#    MaaS gateway first if the subscription did not survive the rebuild):
oc -n cpl-coverage create secret generic cpl-agent-maas \
  --from-literal=MAAS_API_KEY="$MAAS_API_KEY"

# 1. EvalHub CR wiring (created by the TrustyAI operator / UI). The /mlflow
#    prefix is mandatory - the app is mounted there; bare host 404s.
oc -n redhat-ods-applications patch evalhub evalhub --type merge -p \
  '{"spec":{"env":[{"name":"MLFLOW_TRACKING_URI","value":"https://mlflow.redhat-ods-applications.svc.cluster.local:8443/mlflow"},{"name":"MLFLOW_WORKSPACE","value":"cpl-coverage"}]}}'

# 1b. Check evalhub's boot log caught the MLflow workspace probe — it is
#     one-shot at startup (server-info, 5s timeout, cached for the pod's
#     lifetime). If MLflow was still coming up when evalhub booted, it caches
#     workspaces_enabled=false and every job submission 400s with "Workspace
#     context is required for this request". Remedy: bounce evalhub once
#     MLflow is healthy (wipes the UI form cards — re-enter them after):
oc -n redhat-ods-applications logs deploy/evalhub -c evalhub | grep -E 'workspace support probed|Could not probe'
#    want: "MLflow workspace support probed" workspaces_enabled:true
oc -n redhat-ods-applications rollout restart deploy/evalhub   # only if "Could not probe" shows

# 2. MaaS key for the UI (never committed; connection is validated in the UI).
oc -n cpl-coverage create secret generic evalhub-secret \
  --from-literal=api-key="$MAAS_API_KEY"
oc -n cpl-coverage label secret evalhub-secret opendatahub.io/dashboard=true

# 3. Registry pull credential for the job ServiceAccount (chart creates the SA
#    but not the secret). Copy the operator-namespace original:
oc -n redhat-ods-applications get secret \
  evalhub-redhat-ods-applications-job-dockercfg -o yaml \
  | sed 's/namespace: redhat-ods-applications/namespace: cpl-coverage/' \
  | oc apply -f -

# 4. Project the NLTK-ready provider into the evalhub server. The operator
#    enforces its own projection, so it must be paused first. If it ever runs
#    again, redo this whole step.
oc -n redhat-ods-applications scale deploy trustyai-service-operator-controller-manager --replicas=0
oc -n redhat-ods-applications patch deploy evalhub --type=json -p "$(
  oc -n redhat-ods-applications get deploy evalhub -o json | python3 -c "
import json,sys
d=json.load(sys.stdin)
i=[n for n,v in enumerate(d['spec']['template']['spec']['volumes']) if v['name']=='evalhub-providers'][0]
print(json.dumps([{'op':'add','path':f'/spec/template/spec/volumes/{i}/projected/sources/-',
  'value':{'configMap':{'name':'evalhub-provider-lm-evaluation-harness-punkt'}}}]))")"
oc -n redhat-ods-applications rollout restart deploy/evalhub

# 5. Workbench pip tree — the "no pip on demo day" .deps/ is on a PVC, so it
#    dies with the environment. Run inside the workbench:
#      cd /opt/app-root/src && pip install -q -r requirements.txt --target .deps
#      pip install -q nbclient nbformat --target .deps   # for headless runs

# 6. The ArgoCD Application itself is live-only (it cannot manage its own
#    manifest); it is exported to git for exactly this case:
#      oc apply -f chart/cpl-coverage/files/argocd-app-geospatial-analysis-cpl.yaml
```

### Stopping vs. rebuilding the cluster

**Stop/hibernate (VMs off, disks kept): nothing to do.** Everything lives in
git (ArgoCD re-applies on boot), etcd (secrets, CRs, the MaaS subscription) or
on PVCs (`.deps/`, pgvector corpus, MLflow runs, executed notebooks). Expected
on the first boot after a stop:

- the OGX playground re-downloads the embedding models at boot (charted
  pre-warm: nomic for the corpus + granite for the UI's create-store
  default; needs egress, ~1–3 min) — wait for `ogx: pre-warm done` in its
  log before running the RAGAS notebook, and check `/v1/models` lists BOTH
  before creating stores in the playground UI,
- the playground UI's create-vector-store dialog defaults to the rh
  distribution's granite embedding model; the chart registers BOTH granite
  and nomic (llama-stack-config `registered_resources.models`), so UI-created
  stores work. Never mix embed models within one store: the demo corpus is
  nomic-ingested (queries via `OGX_EMBED_MODEL`), granite stores are
  self-consistent but separate,
- evalhub restarts, so the UI forgets its run cards (MLflow keeps the
  results) and the IFEval form must be re-entered from the section above,
- the workbench reboots: browser session and kernel die, notebook files
  re-seed from the configmap, PVC data (outputs, `.bak` backups) survives,
- boot-time crashloops are settling noise, not damage: cov-1 restarted ~7x
  while metrics-server warmed up (self-heals), and a stale `Failed` mlflow
  pod from the *previous* boot can linger in `redhat-ods-applications`
  (its current ReplicaSet is Running — just delete the corpse),
- **check the GPU node actually rejoined** (`oc get nodes`): after the
  2026-12-16 restart the g6e instance reported `Running` in AWS and
  `InstanceExists=True` in the Machine API, but its kubelet never came back
  (8 h silent, node NotReady, a stale
  `node.cloudprovider.kubernetes.io/shutdown` taint rejecting every pod).
  The Machine API lies here — trust the node status. Remedy: delete the
  Machine; the machineset provisions a fresh g6e (~15–25 min incl. driver
  install) and the gemma predictor schedules by itself,
- **the MaaS gateway's WASM auth filter can boot half-initialized**: the
  first calls through `maas-gateway-route` may 503 even with a valid key
  (authorino receives the authz request with an empty header set, so the
  key is never seen — verdict `UNAUTHENTICATED`). The plugin fetches its
  code remotely at gateway start; `rollout restart
  deploy/maas-default-gateway-data-science-gateway-class` once everything
  else is up clears it (verified 6/6 HTTP 200 after),
- **evalhub's MLflow workspace probe is one-shot at boot**: it calls
  `/api/3.0/mlflow/server-info` with a 5 s timeout and caches the verdict for
  the pod's lifetime. If MLflow is not ready when evalhub starts (the
  2026-12-16 restart race), it caches `workspaces_enabled=false`, silently
  stops sending the workspace header, and every job submission fails with
  MLflow's `Workspace context is required for this request`. Bounce
  `deploy/evalhub` once MLflow is healthy; the startup log must show
  `MLflow workspace support probed ... workspaces_enabled:true`.

If the app stays `Progressing` long after boot with
`operationState.phase=Running` ("waiting for healthy state of …") while the
resource it names has been Ready for hours, the sync operation was orphaned
by the unclean shutdown. It blocks every future sync, and patching
`status.operationState` while the controller runs just gets reverted from
its in-memory state. Fix: scale `sts/openshift-gitops-application-controller`
to 0, patch the phase to `Failed`, scale it back, then annotate the app
`argocd.argoproj.io/refresh=normal`.

**Wipe (sandbox expired, environment rebuilt):** run the block above, then
re-ingest the pgvector corpus (sources are in git under `data/`; the vectors
lived on `genai-pgvector-storage`), and — if the new environment has a
different `*.apps` domain — update the three occurrences in
`templates/gemma-maas.yaml` (the namespace is templated, the domain is a
literal) plus the endpoints in this doc.

### Demo-day gotchas

- **Never restart the evalhub server casually.** Its sqlite database lives on
  the container filesystem: a pod restart wipes every job record (the UI
  forgets runs entirely; MLflow keeps the results). The provider projection
  from step 4 also reverts if the TrustyAI operator is ever scaled back up.
- **Stale UI cards are cosmetic.** The run list keeps a frozen "Pending"
  card from before the NetworkPolicy fix, and completed k8s jobs self-delete
  after 1 h (TTL) — the UI card and the MLflow run are the durable records.
- **First embedding call after any playground boot may stall** while the
  nomic model downloads (the boot pre-warm usually wins the race; if the
  RAGAS notebook times out, check for `ogx: pre-warm done` in the ogx pod
  log, then re-run the cell).
- **MLflow RBAC decisions are cached 300 s** (`MLFLOW_K8S_AUTH_CACHE_TTL_SECONDS`)
  after an evalhub server restart. If RBAC was just fixed, wait out the cache
  (or restart `deploy/mlflow` to flush — safe, sqlite on a PVC).
- Cross-namespace pods must use the in-cluster MLflow URL
  (`https://mlflow.redhat-ods-applications.svc.cluster.local:8443/mlflow`),
  not the browser route.

## MaaS key cheatsheet

| status | meaning | fix |
|---|---|---|
| 200 | working | — |
| 401 | key expired/revoked | re-mint in the MaaS gateway, update `cpl-agent-maas` + `evalhub-secret` |
| 429 | quota (dev key: 10k tokens/min) | wait ~60 s, retry |
| 503 | model route cold/down — or gemma is parked (`minReplicas: 0`, GPU released) | unpark per `MAAS_DEMO.md` → "Parking gemma"; otherwise check the InferenceService / gateway route, retry |
| 500 `cluster_not_found` | gateway lost the model upstream (usually the gemma wiring) | see `gemma-maas.yaml` header — 443 port on `svc/gemma-tls-proxy` + charted DestinationRule; ArgoCD selfHeal re-asserts in minutes |

## War stories (good demo material)

- Red Hat's LMES job image ships without the NLTK `punkt_tab` data IFEval
  needs for scoring: 50/50 requests succeed, then scoring dies. Fixed by the
  cloned provider's wrapped entrypoint (~0.1 s, idempotent).
- The TrustyAI operator's namespace-wide NetworkPolicy silently blackholed
  every job→server event delivery: runs completed and scored in MLflow while
  the UI showed Pending forever. Fixed with the additive tenant-allow policy
  in the chart.
- An ArgoCD sync operation orphaned by a hard cluster restart is a silent
  pipeline-blocker: the app waits "for healthy state" forever on a resource
  that has been Ready for hours, and status patches get overwritten by the
  controller's in-memory copy. Only a controller bounce (scale the
  application-controller statefulset to 0 and back) makes the cleanup stick.
- A stopped GPU node can look alive everywhere that matters to automation:
  instance Running in AWS, Machine API happy, GPU allocatable frozen at the
  last heartbeat — with zero kubelet. Every scheduler attempt fails on the
  stale cloud `shutdown` taint ("1 node(s) had untolerated taint(s)"), which
  reads like a pod-side toleration bug. Deleting the Machine and letting the
  machineset reprovision was the only cure.
