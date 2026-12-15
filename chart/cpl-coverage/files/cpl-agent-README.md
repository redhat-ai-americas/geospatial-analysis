# cpl-agent — pocket geospatial agent

A small agent that lives entirely in this workbench. It answers questions
about Chicago Public Library coverage by calling the `cpl-coverage` MCP
tools with **gemma** (via the MaaS gateway) and traces every step to
**MLflow**.

```
question -> gemma (MaaS gateway) -> MCP tool call -> observation -> ... -> answer
                |                        |
                +----- MLflow spans -----+
```

## Quick start

1. Run cell 1 of `cpl_agent_demo.ipynb` (`pip install -r requirements.txt`).
2. ```python
   from cpl_agent import ask, list_tools
   list_tools()
   ask("Which Chicago census tracts are worst served by libraries?")
   ```
3. Open the trace: **Dashboard -> Experiments -> cpl-agent -> Traces**.
   Each `ask()` is one trace: root span, one span per LLM step, one per
   tool call — inputs, outputs, and timings included.

## Configuration (env, with defaults)

| var | default | purpose |
|---|---|---|
| `MAAS_API_KEY` | *(secret `cpl-agent-maas`, optional ref)* | gateway key — mint at GenAI Studio -> API keys |
| `MAAS_BASE_URL` | cluster MaaS route + `/v1` | gateway endpoint |
| `MAAS_MODEL` | `gemma-4-26b-a4b-it-fp8` | gateway model name (ExternalModel spelling) |
| `MCP_URL` | in-cluster `cpl-coverage:8000/mcp` | tool server |
| `MLFLOW_TRACKING_URI` | *(injected by the notebook controller)* | trace backend |
| `AGENT_MAX_STEPS` | `6` | tool-call loop ceiling |

If the API key secret does not exist yet (it is never committed to git):

```bash
oc -n cpl-coverage create secret generic cpl-agent-maas \
  --from-literal=MAAS_API_KEY=sk-oai-...   # from GenAI Studio -> API keys
```

## Status codes you may see

- `200` healthy - `401` bad/expired key - `429` token quota (10k/min, wait 60s)
- `503` gemma backend down (scale the predictor up)

## Files

- `cpl_agent.py` — the whole agent (stdlib + mlflow; no framework)
- `requirements.txt` — one dependency: `mlflow>=3.11` (RHOAI MLflow auth needs a 3.11+ client)
- `cpl_agent_demo.ipynb` — the 2-minute demo flow

## Dependency durability

`PYTHONPATH` points at `/opt/app-root/src/.deps` on the workspace PVC —
pip deps installed there survive pod restarts (the image's own venv does
not). After a fresh cluster build, run once:

```bash
pip install --target /opt/app-root/src/.deps -r requirements.txt
```
