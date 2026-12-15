"""cpl-agent — pocket geospatial agent.

Answers questions about Chicago Public Library coverage by driving the
cpl-coverage MCP tools with gemma through the MaaS gateway, tracing every
step to MLflow.

    from cpl_agent import ask, list_tools
    list_tools()
    ask("Which census tracts are worst served by libraries?")

Design: stdlib only (no framework). Tools come live from the MCP server,
so tool changes require zero agent changes. Traces are explicit spans
(root span per question, one span per LLM step, one per tool call).
"""
import json
import os
import re
import urllib.error
import urllib.request

MCP_URL = os.environ.get("MCP_URL", "http://cpl-coverage.cpl-coverage.svc.cluster.local:8000/mcp")
MAAS_BASE_URL = os.environ.get("MAAS_BASE_URL", "https://maas-gateway-route-openshift-ingress.apps.ocp.rz2jl.sandbox3347.opentlc.com/v1")
MAAS_MODEL = os.environ.get("MAAS_MODEL", "gemma-4-26b-a4b-it-fp8")
EXPERIMENT = os.environ.get("MLFLOW_EXPERIMENT", "cpl-agent")
MAX_STEPS = int(os.environ.get("AGENT_MAX_STEPS", "6"))
MAX_OBS_CHARS = int(os.environ.get("AGENT_MAX_OBS_CHARS", "1500"))  # keep replies small: token quota is 10k/min

SYSTEM = """You are a geospatial coverage assistant for Chicago Public Library planning.
Answer questions using the tools when they help; do not invent data.

Tools available:
{tools}

Every reply must use EXACTLY one of these two formats:

Thought: <one sentence of reasoning>
Action: <tool name from the list above>
Action Input: <JSON object with the tool's arguments>

Thought: <one sentence of reasoning>
Final Answer: <your answer to the user>

Rules: Action Input must be valid JSON. Never call a tool that is not listed."""


class MCPClient:
    """Minimal MCP streamable-HTTP client — initialize, list tools, call tools."""

    def __init__(self, url=MCP_URL):
        self.url = url
        self.session_id = None
        self._next_id = 0

    def _rpc(self, method, params=None, notify=False):
        body = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            body["params"] = params
        if not notify:
            self._next_id += 1
            body["id"] = self._next_id
        headers = {"Content-Type": "application/json",
                   "Accept": "application/json, text/event-stream"}
        if self.session_id:
            headers["mcp-session-id"] = self.session_id
        req = urllib.request.Request(self.url, data=json.dumps(body).encode(),
                                     method="POST", headers=headers)
        resp = urllib.request.urlopen(req, timeout=120)
        self.session_id = resp.headers.get("mcp-session-id") or self.session_id
        raw = resp.read().decode()
        if raw.lstrip().startswith("event:") or raw.lstrip().startswith("data:"):
            for line in raw.splitlines():  # SSE framing: take the first data: line
                if line.startswith("data:"):
                    raw = line[5:].strip()
                    break
        return json.loads(raw) if raw.strip() else None

    def connect(self):
        self._rpc("initialize", {
            "protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": "cpl-agent", "version": "1.0"}})
        self._rpc("notifications/initialized", {}, notify=True)

    def tools(self):
        result = self._rpc("tools/list", {}).get("result", {})
        return result.get("tools", [])

    def call(self, name, arguments):
        result = self._rpc("tools/call", {"name": name, "arguments": arguments}).get("result", {})
        parts = result.get("content", [])
        text = "\n".join(p.get("text", "") for p in parts if isinstance(p, dict))
        return text or json.dumps(result)


def _chat(messages, api_key):
    """One gemma call through the MaaS gateway (OpenAI-compatible, stdlib)."""
    body = json.dumps({"model": MAAS_MODEL, "messages": messages,
                       "max_tokens": 2048, "temperature": 0.1}).encode()
    req = urllib.request.Request(MAAS_BASE_URL.rstrip("/") + "/chat/completions",
                                 data=body, method="POST",
                                 headers={"Content-Type": "application/json",
                                          "Authorization": "Bearer " + api_key})
    try:
        resp = urllib.request.urlopen(req, timeout=300)
        return json.loads(resp.read().decode())["choices"][0]["message"]["content"]
    except urllib.error.HTTPError as e:
        try:
            detail = json.loads(e.read().decode()).get("error", {}).get("message", "")
        except Exception:
            detail = ""
        hint = {401: " (bad/expired MaaS API key)", 429: " (token quota — wait a minute)",
                503: " (gemma backend down — scale the predictor up)"}.get(e.code, "")
        raise RuntimeError("gemma call failed: HTTP %s%s %s" % (e.code, hint, detail)) from None


def _parse_reply(text):
    """Extract either the final answer or the next tool call from a model reply.

    Tolerates both layouts models actually emit:
        Action: name
        Action Input: {"json": ...}
        Action: name {"json": ...}          <- compressed, same line
    Multi-line JSON is handled with a balanced-brace scan.
    """
    m = re.search(r"Final Answer:\s*(.+)", text, re.S)
    if m:
        return "final", m.group(1).strip()
    m = re.search(r"Action:\s*(?!Input)([A-Za-z0-9_]+)", text)
    if m:
        name = m.group(1)
        line_end = text.find("\n", m.end())
        if line_end == -1:
            line_end = len(text)
        same_line = text[m.end():line_end].strip()
        raw = same_line if (same_line.startswith("{") and same_line.endswith("}")) else None
        if raw is None:
            mi = re.search(r"Action Input:\s*(.+)", text[m.end():], re.S)
            if mi:
                raw = mi.group(1).strip()
        args = {}
        if raw:
            raw = re.sub(r"^```(json)?\s*|\s*```$", "", raw.strip())
            start = raw.find("{")
            if start != -1:  # trim to the outermost JSON object
                depth = 0
                for i, ch in enumerate(raw[start:], start):
                    if ch == "{":
                        depth += 1
                    elif ch == "}":
                        depth -= 1
                        if depth == 0:
                            raw = raw[start:i + 1]
                            break
                else:
                    raw = raw[start:]
            else:
                raw = ""  # bare string / nothing usable — model will retry on error
            try:
                parsed = json.loads(raw) if raw else {}
            except Exception:
                parsed = {}
            if isinstance(parsed, dict):
                args = parsed
        return "tool", (name, args)
    return None, text.strip()


def list_tools():
    """Print the tool catalog straight from the MCP server."""
    mcp = MCPClient()
    mcp.connect()
    for t in mcp.tools():
        desc = (t.get("description") or "").strip().splitlines()[0]
        print("* %s — %s" % (t["name"], desc))


def _run_agent(question, verbose=True):
    """Core agent loop; returns (answer, tools_called)."""
    api_key = os.environ.get("MAAS_API_KEY", "")
    if not api_key:
        raise RuntimeError(
            "MAAS_API_KEY not set. Create the secret once per cluster:\n"
            "  oc -n cpl-coverage create secret generic cpl-agent-maas \\\n"
            "    --from-literal=MAAS_API_KEY=sk-oai-...   # GenAI Studio -> API keys")

    import mlflow
    if os.environ.get("MLFLOW_TRACKING_URI"):
        mlflow.set_tracking_uri(os.environ["MLFLOW_TRACKING_URI"])
    mlflow.set_experiment(EXPERIMENT)

    mcp = MCPClient()
    mcp.connect()
    tools = mcp.tools()
    tools_called = []
    catalog = "\n".join("- %s: %s" % (t["name"], (t.get("description") or "").strip())
                        for t in tools)
    messages = [{"role": "system", "content": SYSTEM.format(tools=catalog)},
                {"role": "user", "content": question}]

    nudged = False
    with mlflow.start_span(name="ask: %s" % question[:60]) as root:
        root.set_inputs({"question": question, "tools": [t["name"] for t in tools]})
        for step in range(1, MAX_STEPS + 1):
            with mlflow.start_span(name="llm-step-%d" % step) as span:
                span.set_inputs({"prompt_tail": messages[-1]["content"][:400]})
                reply = _chat(messages, api_key)
                span.set_outputs({"reply": reply[:800]})
            messages.append({"role": "assistant", "content": reply})
            kind, payload = _parse_reply(reply)
            if verbose:
                print("  step %d -> %s" % (step, reply.strip().splitlines()[0][:120]))

            if kind is None and not nudged:
                # model broke format — one corrective nudge before giving up
                nudged = True
                messages.append({"role": "user", "content":
                                 "Reply using exactly the required format: "
                                 "'Thought: ...' then 'Action: <tool>' with 'Action Input: <JSON>', "
                                 "or 'Thought: ...' with 'Final Answer: <answer>'."})
                continue

            if kind == "final" or kind is None:
                answer = payload if isinstance(payload, str) else reply
                root.set_outputs({"answer": answer[:2000]})
                return (payload if isinstance(payload, str) else reply), tools_called

            name, args = payload
            tools_called.append(name)
            with mlflow.start_span(name="tool:%s" % name) as span:
                span.set_inputs(args)
                try:
                    observation = mcp.call(name, args)
                except Exception as e:
                    observation = "TOOL ERROR: %s: %s" % (type(e).__name__, e)
                span.set_outputs({"observation": str(observation)[:800]})
            messages.append({"role": "user",
                             "content": "Observation: %s" % str(observation)[:MAX_OBS_CHARS]})

        answer = "(agent hit the %d-step limit — check the MLflow trace)" % MAX_STEPS
        root.set_outputs({"answer": answer})
        return answer, tools_called


def ask(question, verbose=True):
    """Ask the agent one question; returns the final answer text."""
    return _run_agent(question, verbose)[0]


def ask_detailed(question, verbose=True):
    """Like ask(), but returns {"answer": ..., "tools_called": [...]} —
    used by the evaluation notebooks to score tool-call correctness."""
    answer, tools = _run_agent(question, verbose)
    return {"answer": answer, "tools_called": tools}
