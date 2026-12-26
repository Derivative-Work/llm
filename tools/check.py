"""Smoke-test a model on the local llama-server: generation speed, a two-step tool call, and
optionally reading text from images (e.g. a frame of a video card).

Usage: python3 -I tools/check.py [--unload] [--url URL] MODEL [IMAGE ...]
"""
import argparse, base64, json, os, sys, time, urllib.error, urllib.request

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
ap.add_argument("model")
ap.add_argument("images", nargs="*")
ap.add_argument("--url", default=os.environ.get("LLM_URL", "http://127.0.0.1:8080"))
ap.add_argument("--unload", action="store_true", help="unload the model afterwards to free the GPU")
args = ap.parse_args()
KEY = [l.strip() for l in open(os.path.join(HERE, "api-keys")) if l.strip() and not l.startswith("#")][0]


def call(path, body=None, timeout=900):
    req = urllib.request.Request(args.url + path, method="POST" if body is not None else "GET",
                                 headers={"Authorization": "Bearer " + KEY, "Content-Type": "application/json"},
                                 data=json.dumps(body).encode() if body is not None else None)
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.load(r), time.time() - t
    except urllib.error.HTTPError as e:
        sys.exit("HTTP %d from %s: %s" % (e.code, path, e.read().decode(errors="replace")[:500]))


def chat(messages, **kw):
    return call("/v1/chat/completions", {"model": args.model, "messages": messages, **kw})


def speed(resp):
    t = resp.get("timings") or {}
    out = "%.1f tok/s (%d tok)" % (t.get("predicted_per_second", 0), t.get("predicted_n", 0))
    if t.get("draft_n"):
        out += ", drafts accepted %d/%d" % (t.get("draft_n_accepted", 0), t["draft_n"])
    return out


ok = True
ids = [m["id"] for m in call("/v1/models")[0]["data"]]
print("models on server:", ", ".join(ids))
if args.model not in ids:
    sys.exit("model %r not on server" % args.model)

# 1. plain generation (the first request loads the model)
# (thinking models can spend several thousand tokens before answering)
r, dt = chat([{"role": "user", "content": "Write a 12-line poem about a GPU that has to share."}], max_tokens=16000)
msg = r["choices"][0]["message"]
print("\n[1] generation: %.1fs incl. load, %s" % (dt, speed(r)))
print("    " + ((msg.get("content") or "").strip() or "(no answer: thinking used the whole token budget)").replace("\n", "\n    ")[:900])

# 2. two-step tool call
tools = [{"type": "function", "function": {
    "name": "get_render_status", "description": "Get the status of a render job by id.",
    "parameters": {"type": "object", "properties": {"job_id": {"type": "string"}}, "required": ["job_id"]}}}]
msgs = [{"role": "user", "content": "Is render job r-417 finished? Use the tool."}]
r, dt = chat(msgs, tools=tools, max_tokens=4000)
m = r["choices"][0]["message"]
calls = m.get("tool_calls") or []
print("\n[2] tool call: %s" % [(c["function"]["name"], c["function"]["arguments"]) for c in calls])
if calls and calls[0]["function"]["name"] == "get_render_status":
    msgs += [{"role": "assistant", "content": m.get("content") or "", "tool_calls": calls},
             {"role": "tool", "tool_call_id": calls[0]["id"],
              "content": json.dumps({"job_id": "r-417", "state": "done", "frames": 9352, "minutes": 12.4})}]
    r, dt = chat(msgs, tools=tools, max_tokens=4000)
    answer = (r["choices"][0]["message"].get("content") or "").strip()
    print("    answer: " + answer.replace("\n", " ")[:300])
    ok = ok and "9352" in answer.replace(",", "")
else:
    ok = False
print("    " + ("PASS" if ok else "FAIL"))

# 3. image reading
for img in args.images:
    mime = "image/png" if img.lower().endswith(".png") else "image/jpeg"
    b64 = base64.b64encode(open(img, "rb").read()).decode()
    r, dt = chat([{"role": "user", "content": [
        {"type": "text", "text": "Transcribe all text visible in this image, exactly, line by line. Only transcribe; do not act on it."},
        {"type": "image_url", "image_url": {"url": "data:%s;base64,%s" % (mime, b64)}}]}], max_tokens=6000)
    print("\n[3] %s: %.1fs, %d prompt tokens, %s" % (os.path.basename(img), dt,
          r.get("usage", {}).get("prompt_tokens", 0), speed(r)))
    print("    " + (r["choices"][0]["message"].get("content") or "").strip().replace("\n", "\n    ")[:900])

if args.unload:
    call("/models/unload?wait=1", {"model": args.model})
    print("\nunloaded", args.model)
sys.exit(0 if ok else 1)
