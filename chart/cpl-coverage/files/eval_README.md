# eval/ — continuous evaluation notebooks

Workshop 4.3 equivalents, geospatial edition. Run order: judge eval first
(no extra setup beyond the MaaS key), then RAGAS.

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
