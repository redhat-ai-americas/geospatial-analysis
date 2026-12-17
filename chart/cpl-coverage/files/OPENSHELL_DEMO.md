# OpenShell agent sandboxing — workshop section 5.3

Guardrails protect the model. **The sandbox protects everything else**: a coding
agent given file access and network will exfiltrate anything it is asked to —
it cannot tell meeting notes from underwriting thresholds. OpenShell wraps the
whole agent runtime in a deny-by-default sandbox with L7 (method + path) network
policy and an OCSF audit trail, with zero changes to the agent's code.

Status: **installed live-only, 2026-12-17, verified working** — policy test 7/7,
agent test 3/3 (`ALL TESTS PASSED`). NOT charted: ArgoCD does not manage this
stack; a cluster rebuild needs the reinstall below (~5 min).

## What is on the cluster

| Piece | What / where |
|---|---|
| Agent Sandbox operator | kubernetes-sigs `agent-sandbox` v0.5.4, cluster-wide CRDs (`sandboxes.agents.x-k8s.io`) + controller, applied from the GitHub release |
| OpenShell gateway | helm chart `oci://quay.io/ai-openshell/charts/openshell` v0.1.12, StatefulSet in ns `openshell`, ClusterIP svc `openshell.openshell.svc.cluster.local:8080` |
| Demo kit | clone of `github.com/jkeam/openshift-openshell` in `/tmp/openshift-openshell` (pi agent + runner images built in-cluster via `oc new-build`, BuildConfigs `pi-agent` and `openshell-runner` in ns `openshell`) |
| Model key | Secret `maas-token` in ns `openshell` (same MaaS key as `cpl-agent-maas`; never in git) |

TLS and auth are OFF on the gateway (evaluation setup — any in-cluster workload
can reach it). **Never expose it beyond the cluster**; production needs TLS + OIDC.

## Rebuild steps (after a cluster rebuild)

```sh
cd /tmp && git clone https://github.com/jkeam/openshift-openshell && cd openshift-openshell
./install-openshell.sh          # idempotent; needs cluster-admin; OCP 4.19+ (Landlock)

# .env — key pulled from the charted secret, never printed:
KEY=$(oc -n cpl-coverage get secret cpl-agent-maas -o jsonpath='{.data.MAAS_API_KEY}' | base64 -d)
cat > .env <<EOF
NAMESPACE=openshell
PI_BASE_URL=https://maas-gateway-route-openshift-ingress.apps.ocp.rz2jl.sandbox3347.opentlc.com/v1
PI_MODEL=gemma-4-26b-a4b-it-fp8
MAAS_API_KEY=$KEY
EOF
chmod 600 .env
./demo.sh all                   # build (cached after first time) -> key -> run
```

Expect `ALL TESTS PASSED`. Requires gemma unparked (the agent test calls it via
MaaS — see `MAAS_DEMO.md` for park/unpark).

## Demo flow (what to show)

1. **The sandbox is a real k8s object**: `oc -n openshell get statefulset,pods`
   (gateway) and run the tests to mint sandboxes live.
2. **`./demo.sh run`** — two test blocks:
   - *policy test* (no model): GET `api.github.com/zen` → 200 ALLOWED,
     POST `api.github.com/user` → 403, `example.com` → connection refused,
     write to `/usr` blocked while `/tmp` allowed.
   - *agent test*: **pi** (running on gemma via MaaS) attempts the same calls;
     the audit log proves the platform, not the third party, enforced:
     ```
     HTTP:GET  ALLOWED GET https://api.github.com/zen     [policy:allow_github_reads engine:l7]
     HTTP:POST DENIED  POST https://api.github.com/user   [policy:- engine:l7] reason=L7_REQUEST deny POST /user
     NET:OPEN  DENIED  curl -> example.com:443            [policy:- engine:opa] reason=transparent_tcp_policy_denied
     ```
3. **The money line**: the POST was blocked at `layer: l7` — method + path, same
   host that serves successful GETs. **NetworkPolicy cannot express this** (it is
   L3/L4: allow the host or don't). Reads stay, writes die, and the audit log
   names the policy and the missing rule (`rule_missing`) — an `audit2allow`
   loop for agents.
4. **Live policy changes**: `./demo.sh interactive` drops you into the toolbox
   pod; edit `pi/policy.yaml`, rebuild, re-run — policy hot-loads without
   restarting the agent.

Workshop delta to narrate honestly: the Fed Aura env shows the RHOAI dashboard
Agents page (RHOAI-native UI, not part of this install) and the OpenCode agent;
here it is **pi + terminal**. The OpenShell mechanics — deny-by-default, L7
policy, OCSF audit — are identical.

## Gotchas

- **MaaS tokens expire**: a `401` in the agent test means the key aged out —
  re-mint and `./demo.sh key` (or update `.env`), then `./demo.sh run`.
- `.env` holds the API key: gitignored, chmod 600, never commit it.
- Versions are pinned (chart 0.1.12, agent-sandbox v0.5.4). Chart upgrades can
  fail with immutable-StatefulSet errors → clean reinstall: `helm uninstall
  openshell -n openshell && oc -n openshell delete pvc --all`, then install
  again (deletes gateway state).
- The demo Job cleans up its own sandboxes; the audit evidence lives in the Job
  log (`oc -n openshell logs job/openshell-demo`).
- Sandboxes need **Landlock** (OCP 4.19+; we are on 4.22). Older OCP = sandbox
  fails to start, no workaround.

## Cleanup

```sh
./demo.sh clean        # job, toolbox, sandboxes, key secret
# full removal (cluster-wide):
helm uninstall openshell -n openshell && oc delete project openshell
oc delete -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v0.5.4/sandbox-with-extensions.yaml
```
