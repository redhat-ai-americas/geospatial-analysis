# Chicago Public Library (CPL)

**Organization**:

Chicago Public Library (CPL) serves all the residents of the City of Chicago. They have 81 locations, 4.5M annual visitors, 1M card holders, and 6M items in the collection. CPL is the largest provider of free internet access in the City, with over 900K PC sessions and 3M free wifi sessions annually. In addition, CPL connects patrons with a wide variety of programming, educational and social service supports, including public health (vaccines, Narcan overdose prevention), education, and economic and financial inclusion resources.

**Goals**:

The Chicago Public Library aims to gain a deeper understanding of the communities they serve in order to equitably and effectively allocate resources that cater to the communities' specific needs.

- Exploratory data analysis/visualizations to understand the populations assigned to branches
- Explore cardholder level data to understand usage patterns to help facilitate the refining of resources and programs offered
- Link in transit information to understand which library branches may be underserved by public transit

## The coverage question

*How well do CPL branches cover the city's residents — and where would a new branch help most?*

Coverage here means **geographic reach**: the share of each census tract that lies within a short walk, bike ride or drive of an open branch. The project trains a model on that relationship so any hypothetical branch location can be scored instantly, without re-running the geometry.

## What's in this repo

| Path | What it is |
|---|---|
| `chart/cpl-coverage/` | The Helm chart that deploys the whole project to OpenShift AI: namespace, NooBaa object bucket, S3 data connection, pipeline server, workbenches, Feast feature store, MLflow wiring and the MCP server |
| `argocd/` | The Argo CD Application plus the one-time, per-cluster files (GitOps RBAC, console plugin) |
| `chart/cpl-coverage/files/cpl_coverage_pipeline.ipynb` | The end-to-end pipeline: pull branch locations, city boundaries, census demographics and Mapbox travel-time isochrones; compute per-branch coverage; train and register the XGBoost model; publish results to S3 and Feast |
| `chart/cpl-coverage/files/eda_*.ipynb` | Workbench notebooks: coverage heatmap exploration and the model-endpoint test |
| `feast/` | The Feast feature store definition (branch/tract entities, isochrone feature views) |
| `mcp-server/` | The MCP server that answers coverage questions from the deployed model |
| `model-image/` | Packaging for the model artifact as a container image |
| `data/raw/` | Source data seeded into the project's S3 bucket on first deploy |

## Deploying

The project deploys through GitOps. Once the cluster has OpenShift GitOps, OpenShift AI (with the workbenches, pipelines, Feast and MCP components enabled) and OpenShift Data Foundation's NooBaa object storage:

```sh
oc apply -f argocd/rbac.yaml -f argocd/console-plugins.yaml -f argocd/application.yaml
```

The Argo CD Application then syncs the chart: sync waves bootstrap the namespace and bucket first, provision the data connection, start the pipeline server and workbenches, and finally bring up the MCP server. A one-time seed job uploads `data/raw/` into the bucket.

Two steps stay manual by design:

1. **Run the pipeline** from the *pipelines* workbench (`cpl_coverage_pipeline.ipynb` compiles and submits it). This produces the trained model, coverage results and Feast features.
2. **Deploy the model** from the dashboard (*Models → Deploy model*) as `cov-1`, using the existing **CPL Data** connection with the path `models/coverage-model/`.

The MCP server and the endpoint-test notebook expect that deployment to be named `cov-1` with token authentication on.

## RAG demo layer (AutoRAG + OGX + gemma)

The chart optionally brings up everything the AutoRAG demo needs on top of the core project, gated by `ragDemo.enabled` (on by default; set `ragDemo.gemma.enabled=false` on clusters without the MaaS components):

| Piece | What it is |
|---|---|
| `genai-pgvector` | PostgreSQL 16 + pgvector backing the playground's vector store |
| `llama-stack-config` | The OGX llama-stack config (vLLM → gemma predictor, vector_io → pgvector) |
| `lsd-genai-playground` | The OGX GenAI playground server, tuned: offline HuggingFace env, 8-CPU limit (the AutoRAG optimizer needs the headroom for whole-corpus embedding batches) |
| `cpl-s3-http` connection | Dashboard connection **CPL DATA RAG DEMO** — plain HTTP against the 5-label internal S3 host (both details required: the AutoRAG BFF breaks on the NooBaa TLS chain and rejects 3-label hosts) |
| `ogx-connection` | Dashboard connection pointing the wizard's chat model at the playground |
| RAG corpus | `data/rag/` — two context documents (`context/branches.html`, `context/census_demos.html`) and `cpl-eval-questions.json`; seeded into the bucket root by the seed job |
| `redhataigemma-4-26b-a4b-it-fp8` | vLLM ServingRuntime + InferenceService for the gemma model (needs a GPU node; the runtime downloads weights on first schedule, ~30 min) |
| `gemma-tls-proxy` | nginx TLS front for the predictor; its cert is generated by the service-ca operator |
| `gemma-vllm` ExternalProvider | Registers gemma with MaaS; the reconciler derives the `gemma-vllm` Service + DestinationRule |

Additional one-time, per-cluster steps after the first sync:

1. **Patch the AutoRAG UI's network policy** so it can reach NooBaa (results pages otherwise fail with *Unable to fetch RAG patterns*):

   ```sh
   ./argocd/autorag-netpol-patch.sh
   ```

2. **Patch the `gemma-vllm` DestinationRule** — the ExternalProvider reconciler generates it without skipping TLS verification, which fails against the proxy's service-ca cert:

   ```sh
   oc -n cpl-coverage patch destinationrule gemma-vllm --type=merge \
     -p '{"spec":{"trafficPolicy":{"tls":{"insecureSkipVerify":true}}}}'
   ```

   The MaaS controller may reconcile this away over time; re-run if gemma calls start failing with TLS errors.

3. **Warm the OGX model cache** — the playground image runs air-gapped (`HF_HUB_OFFLINE=1`) and does not ship the `nomic-embed-text-v1.5` embedding model. Exec into the playground pod once:

   ```sh
   oc -n cpl-coverage exec deploy/lsd-genai-playground -- env HF_HUB_OFFLINE=0 \
     HF_HUB_CACHE=/opt/app-root/.cache/huggingface/hub python3 -c \
     "from huggingface_hub import snapshot_download; snapshot_download('nomic-ai/nomic-embed-text-v1.5', ignore_patterns=['*.onnx','*.onnx_data','onnx/*','*.gguf'])"
   ```

   (Requires brief egress to huggingface.co. If the pod restarts later, the cache and any stash die with it — re-run. The granite embedding model and gemma are reachable as-is.)

Running the demo: point the AutoRAG wizard at the **CPL DATA RAG DEMO** connection, select the `context/` documents and `cpl-eval-questions.json`, and use the playground connection (`ogx-connection`) for the chat model. Keep context corpora small (~100 chunks) — the optimizer sends whole-corpus embedding requests with a 60-second client timeout.
