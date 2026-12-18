#!/usr/bin/env bash
# =============================================================================
# rebuild-openshell.sh — restore the workshop 5.3 pieces that CANNOT be charted
#
# ArgoCD (app geospatial-analysis-cpl, source 2 = upstream OCI chart) now
# manages: the gateway release, openshell-gw route, openshell-provision CM
# (3 policies), privileged SCC grants. ArgoCD app geospatial-analysis-dashboard
# manages the OdhDashboardConfig agent flags. THIS script covers the rest:
#
#   1. agent-sandbox operator (cluster-wide, upstream release YAML)
#   2. secrets holding the real MaaS key (NEVER committed to git)
#   3. gateway-side provider registration (lives in the gateway's own PVC)
#   4. openshell CLI into the workbench (.deps/bin, PVC)
#   5. sandbox fedaura-opencode + policy + in-sandbox config uploads
#
# Prereqs (on the demo Mac): oc logged in as admin; openshell CLI in PATH
# (~/bin); this repo checked out at the branch the Argo apps track;
# export MAAS_API_KEY=<the MaaS key>   # never printed, never committed
# =============================================================================
set -euo pipefail

NS="${NS:-cpl-coverage}"
APPS_DOMAIN="${APPS_DOMAIN:-apps.ocp.rz2jl.sandbox3347.opentlc.com}"
MAAS_HOST="${MAAS_HOST:-maas-gateway-route-openshift-ingress.apps.ocp.rz2jl.sandbox3347.opentlc.com}"
MAAS_URL="https://${MAAS_HOST}/v1"
MODEL="${MODEL:-gemma-4-26b-a4b-it-fp8}"
SANDBOX="${SANDBOX:-fedaura-opencode}"
SANDBOX_IMAGE="${SANDBOX_IMAGE:-quay.io/rcarrata/agentic-harness-openshell:opencode-v1}"
CLI_VERSION="${CLI_VERSION:-0.1.12}"
CLI_ASSET="openshell-x86_64-unknown-linux-musl.tar.gz"
RELEASE_BASE="https://github.com/ai-openshell/openshell/releases/download/v${CLI_VERSION}"
HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE="${HERE}/openshell-policies/provider-maas.yaml"

step()  { printf '\n=== %s ===\n' "$*"; }
die()   { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
wb()    { oc -n "$NS" exec -i cpl-agent-0 -c cpl-agent -- /bin/sh -c "$1"; }

[ -n "${MAAS_API_KEY:-}" ] || die "export MAAS_API_KEY=<key> first (re-mint if forgotten; never in git)"
command -v openshell >/dev/null || die "openshell CLI not in PATH (~/bin on the demo Mac)"

# -----------------------------------------------------------------------------
step "1/6 agent-sandbox operator (cluster-wide)"
oc apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v0.5.4/sandbox-with-extensions.yaml
oc -n agent-sandbox-system rollout status deploy/agent-sandbox-controller --timeout=300s

# -----------------------------------------------------------------------------
step "2/6 secrets with the real MaaS key (values never displayed)"
oc -n "$NS" create secret generic cpl-agent-maas \
    --from-literal=MAAS_API_KEY="$MAAS_API_KEY" --dry-run=client -o yaml | oc apply -f - >/dev/null
echo "  cpl-agent-maas (key MAAS_API_KEY) written"
oc -n "$NS" create secret generic evalhub-secret \
    --from-literal=api-key="$MAAS_API_KEY" --dry-run=client -o yaml | oc apply -f - >/dev/null
echo "  evalhub-secret (key api-key) written"

# -----------------------------------------------------------------------------
step "3/6 gateway-side provider (state lives in the gateway PVC, not k8s)"
[ -f "$PROFILE" ] || die "provider profile not found at $PROFILE"
PF_PID=""
cleanup() { [ -n "$PF_PID" ] && kill "$PF_PID" 2>/dev/null || true; }
trap cleanup EXIT
oc -n "$NS" port-forward svc/openshell 18099:8080 >/dev/null 2>&1 & PF_PID=$!
sleep 3
openshell gateway remove cpl >/dev/null 2>&1 || true
openshell gateway add http://localhost:18099 --name cpl --local >/dev/null
openshell profile import -f "$PROFILE"
openshell provider delete maas >/dev/null 2>&1 || true
openshell provider create --name maas --type maas --credential "MAAS_API_KEY=$MAAS_API_KEY"
openshell provider list | sed 's/^/  /'

# -----------------------------------------------------------------------------
step "4/6 openshell CLI into the workbench (.deps/bin, PVC-backed)"
TMP="$(mktemp -d)"
curl -fsSL -o "$TMP/$CLI_ASSET" "$RELEASE_BASE/$CLI_ASSET"
curl -fsSL -o "$TMP/sums" "$RELEASE_BASE/openshell-checksums-sha256.txt"
grep " $CLI_ASSET\$" "$TMP/sums" | (cd "$TMP" && sha256sum -c -)
tar -xzf "$TMP/$CLI_ASSET" -C "$TMP" openshell
cat "$TMP/openshell" | wb 'mkdir -p /opt/app-root/src/.deps/bin && cat > /opt/app-root/src/.deps/bin/openshell && chmod +x /opt/app-root/src/.deps/bin/openshell'
wb 'grep -q ".deps/bin" ~/.bashrc 2>/dev/null || echo "export PATH=/opt/app-root/src/.deps/bin:\$PATH" >> ~/.bashrc'
wb 'export PATH=/opt/app-root/src/.deps/bin:$PATH; echo "  workbench CLI: $(openshell --version 2>&1 | head -1)"'
rm -rf "$TMP"

# -----------------------------------------------------------------------------
step "5/6 sandbox fedaura-opencode + policy + in-sandbox config"
wb 'export PATH=/opt/app-root/src/.deps/bin:$PATH; openshell gateway remove openshift 2>/dev/null; openshell gateway add http://openshell:8080 --name openshift --local' >/dev/null
oc -n "$NS" get sandboxes.agents.x-k8s.io "default--$SANDBOX" >/dev/null 2>&1 && \
    openshell sandbox delete "$SANDBOX" || true
openshell sandbox create --name "$SANDBOX" --from "$SANDBOX_IMAGE" \
    --policy "$HERE/openshell-policies/policy.yaml"
for i in $(seq 1 36); do
    S=$(openshell sandbox list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | awk -v s="$SANDBOX" '$1==s{print $NF}')
    [ "$S" = "Ready" ] && { echo "  sandbox Ready after ~$((i*5))s"; break; }
    [ "$i" = 36 ] && die "sandbox not Ready (status=$S)"
    sleep 5
done
oc -n "$NS" get configmap openshell-provision -o jsonpath='{.data.policy\.yaml}' > "$TMP/policy.yaml"
openshell policy set --policy "$TMP/policy.yaml" --wait "$SANDBOX"

# opencode config (provider litellm -> MaaS/gemma)
CAT_CONFIG=$(printf '{\n  "$schema": "https://opencode.ai/config.json",\n  "model": "litellm/%s",\n  "small_model": "litellm/%s",\n  "enabled_providers": ["litellm"],\n  "provider": { "litellm": { "api": "openai", "name": "LiteLLM (MaaS)", "env": ["OPENAI_API_KEY"], "options": { "baseURL": "%s" }, "models": { "%s": { "name": "%s (MaaS)", "tool_call": true, "reasoning": false, "attachment": false, "temperature": true, "limit": { "context": 131072, "output": 8192 }, "cost": { "input": 0, "output": 0 } } } } }\n}' "$MODEL" "$MODEL" "$MAAS_URL" "$MODEL" "$MODEL")
openshell sandbox exec --name "$SANDBOX" -- mkdir -p /sandbox/.config/opencode >/dev/null 2>&1
printf '%s' "$CAT_CONFIG" | openshell sandbox upload - "$SANDBOX" /sandbox/.config/opencode/opencode.jsonc >/dev/null

# env init (holds the key; generated at runtime, never printed)
cat > "$TMP/sandbox-init.sh" <<INIT
#!/bin/sh
export OPENAI_API_KEY="$MAAS_API_KEY"
export OPENAI_BASE_URL="$MAAS_URL"
export OPENAI_MODEL="$MODEL"
if [ -f /sandbox/.config/opencode/opencode.jsonc ]; then
    export OPENCODE_CONFIG_CONTENT=\$(cat /sandbox/.config/opencode/opencode.jsonc)
fi
export npm_config_prefix=/sandbox/.npm-global
export PATH="/sandbox/.npm-global/bin:\$PATH"
INIT
openshell sandbox upload "$SANDBOX" "$TMP/sandbox-init.sh" /sandbox/.sandbox-init.sh >/dev/null
openshell sandbox exec --name "$SANDBOX" -- bash -c \
  'grep -q sandbox-init.sh /sandbox/.bashrc 2>/dev/null || printf "\nif [ -f /sandbox/.sandbox-init.sh ] && [ -z \"\$SANDBOX_ENV_LOADED\" ]; then\n    . /sandbox/.sandbox-init.sh\n    export SANDBOX_ENV_LOADED=1\nfi\n" >> /sandbox/.bashrc'

# -----------------------------------------------------------------------------
step "6/6 verify"
openshell sandbox exec --name "$SANDBOX" -- bash -c \
  'source /sandbox/.sandbox-init.sh >/dev/null 2>&1; curl -s --max-time 60 -X POST "$OPENAI_BASE_URL/chat/completions" -H "Authorization: Bearer $OPENAI_API_KEY" -H "Content-Type: application/json" -d "{\"model\":\"$OPENAI_MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Say ok\"}],\"max_tokens\":10}"' \
  | python3 -c 'import json,sys; print("  model call from sandbox:", json.load(sys.stdin)["choices"][0]["message"]["content"])'
openshell sandbox exec --name "$SANDBOX" -- opencode --version 2>&1 | grep -v 'Using sandbox' | sed 's/^/  opencode: /'
oc -n "$NS" get sandboxes.agents.x-k8s.io --no-headers | sed 's/^/  /'
echo
echo "Done. Dashboard Agents tab: gitops/dashboard-config (app geospatial-analysis-dashboard)."
echo "Workbench TTY: openshell sandbox exec --name $SANDBOX --tty -- bash -l"
