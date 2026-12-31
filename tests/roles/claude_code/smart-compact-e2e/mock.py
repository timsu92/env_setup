#!/usr/bin/env python3
"""Fake Anthropic Messages API for smart-compact-e2e.sh (stdlib only, no real key needed).

Usage: mock.py <port> <dir>. Every request is appended to <dir>/requests.log, one JSON
object per line ({"ts", "path", "body"}). <dir>/ctl.json is re-read on every request:
  text         the answer to a main-loop turn (default "ok")
  tool_when    a main-loop turn whose last user text contains this string answers a
               tool_use instead (empty string: every plain-text turn)
  tool_name    the tool (default Bash), tool_input its input (default a Bash `sleep`)
  tool_cmd     the Bash command when tool_input is not given (default "sleep 3")
  tool_gate    hold tool_use until this file appears in <dir>
  result_gate  hold the tool_result reply until this file appears in <dir>
  delay        seconds before a main-loop answer (used by the launcher tests)
  answers      the answers to the main-loop requests from now on, in order, the last one again and again:
               {"text": ...}, {"tool_cmd": ...} or {"tool_name": ..., "tool_input": ...}, each with its own "delay"
               and "gate" (hold it until that file appears in <dir>; tool_gate and result_gate then do not apply to it).
               Another list starts at its first. Not for a peer that is told to SENDREPORT, which reads the same file
  sub_answers  the same for a subagent whose prompt contains SUBJOB
  job_answers  {"<word>": [...]}: the same for a subagent whose prompt contains <word>, each list on its own; it
               goes before sub_answers, so that subagents running at once do not take each other's answers
  compact_delay seconds before the summary
  compact_gate hold the summary until this file appears in <dir>
  compact_error a compact request answers 429 with this message (the usage limit), not retried
  ptl_times    the first N compact requests answer 400 prompt is too long (Claude Code retries with less)
  input_tokens the usage's input_tokens (default 50): what the hooks read as context size
A compact request (Claude Code's summary prompt) always gets a short <summary>.
"""
import json
import os
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = sys.argv[2] if len(sys.argv) > 2 else "."
LOG = os.path.join(DIR, "requests.log")
CTL = os.path.join(DIR, "ctl.json")


def ctl():
    try:
        with open(CTL, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def last_user_blocks(body):
    for m in reversed(body.get("messages") or []):
        if m.get("role") == "user":
            c = m.get("content")
            return [{"type": "text", "text": c}] if isinstance(c, str) else (c or [])
    return []


ANSWERS = {}
ANSWERS_LOCK = threading.Lock()


def next_answer(kind, answers):
    with ANSWERS_LOCK:
        if ANSWERS.get(kind, (None, 0))[0] != answers:
            ANSWERS[kind] = (answers, 0)
        i = ANSWERS[kind][1]
        ANSWERS[kind] = (answers, min(i + 1, len(answers) - 1))
        return answers[i]


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _json(self, obj, code=200, headers=()):
        data = json.dumps(obj).encode()
        self.send_response(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self._json({})

    def do_HEAD(self):
        self.send_response(200)
        self.send_header("content-length", "0")
        self.end_headers()

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            body = json.loads(raw) if raw else None
        except Exception:
            body = None
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps({"ts": time.time(), "path": self.path, "body": body}, ensure_ascii=False) + "\n")
        p = self.path.split("?")[0]
        if p.endswith("/count_tokens"):
            return self._json({"input_tokens": 1234})
        if not p.endswith("/v1/messages") or not isinstance(body, dict):
            return self._json({})
        c = ctl()
        blocks = last_user_blocks(body)
        texts = [b.get("text", "") for b in blocks if isinstance(b, dict) and b.get("type") == "text"]
        last_text = " ".join(texts)
        is_compact = "<summary>" in last_text and "TEXT ONLY" in last_text
        main_loop = bool(body.get("tools"))
        plain = any(not t.lstrip().startswith("<") for t in texts)
        want_tool = "tool_when" in c and (c["tool_when"] == "" or c["tool_when"] in last_text)
        if is_compact and c.get("ptl_times"):
            count = os.path.join(DIR, "ptl.count")
            n = int(open(count).read()) if os.path.exists(count) else 0
            if n < int(c["ptl_times"]):
                with open(count, "w") as f:
                    f.write(str(n + 1))
                return self._json({"type": "error", "error": {"type": "invalid_request_error",
                                   "message": "prompt is too long: 250000 tokens > 200000 maximum"}}, 400)
        if is_compact and c.get("compact_error"):
            time.sleep(float(c.get("compact_delay", 0)))
            return self._json({"type": "error", "error": {"type": "rate_limit_error", "message": c["compact_error"]}},
                              429, [("x-should-retry", "false")])
        answer = None
        first = json.dumps((body.get("messages") or [None])[0])
        kind = "sub_answers" if "SUBJOB" in first else "answers"
        answers = c.get(kind)
        for word, own in (c.get("job_answers") or {}).items():
            if word in first:
                kind, answers = "job:" + word, own
                break
        if main_loop and not is_compact and answers and b"SENDREPORT" not in raw:
            answer = next_answer(kind, answers)
        if is_compact:
            content = [{"type": "text", "text": "<analysis>e2e</analysis>\n<summary>e2e summary.</summary>"}]
            stop = "end_turn"
        elif answer is not None and ("tool_cmd" in answer or "tool_name" in answer):
            inp = answer.get("tool_input") or {"command": answer["tool_cmd"], "description": "e2e answer"}
            content = [{"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": answer.get("tool_name", "Bash"), "input": inp}]
            stop = "tool_use"
        elif answer is not None:
            content = [{"type": "text", "text": answer.get("text", "ok")}]
            stop = "end_turn"
        elif main_loop and plain and want_tool:
            name = c.get("tool_name", "Bash")
            inp = c.get("tool_input") or {"command": c.get("tool_cmd", "sleep 3"), "description": "e2e sleep"}
            content = [{"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": name, "input": inp}]
            stop = "tool_use"
        else:
            content = [{"type": "text", "text": c.get("text", "ok")}]
            stop = "end_turn"
        gate = None
        if is_compact and c.get("compact_gate"):
            gate = c["compact_gate"]
        elif answer is not None and answer.get("gate"):
            gate = answer["gate"]
        elif stop == "tool_use":
            gate = c.get("tool_gate")
        elif main_loop and any(b.get("type") == "tool_result" for b in blocks if isinstance(b, dict)):
            gate = c.get("result_gate")
        if gate:
            with open(os.path.join(DIR, gate + ".waiting"), "w", encoding="utf-8"):
                pass
            deadline = time.monotonic() + 60
            while not os.path.exists(os.path.join(DIR, gate)):
                if time.monotonic() >= deadline:
                    return self._json({"error": {"message": "test gate timed out"}}, 500)
                time.sleep(0.05)
        delay = float(c.get("compact_delay", 0)) if is_compact else float((answer or c).get("delay", 0)) if main_loop else 0
        if delay:
            time.sleep(delay)
        usage = {"input_tokens": int(c.get("input_tokens", 50)), "output_tokens": 5,
                 "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}
        mid = "msg_" + uuid.uuid4().hex[:20]
        model = body.get("model", "claude-e2e")
        if not body.get("stream"):
            return self._json({"id": mid, "type": "message", "role": "assistant", "model": model, "content": content,
                               "stop_reason": stop, "stop_sequence": None, "usage": usage})
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.send_header("connection", "close")
        self.end_headers()

        def ev(name, obj):
            self.wfile.write(f"event: {name}\ndata: {json.dumps(obj)}\n\n".encode())
            self.wfile.flush()

        ev("message_start", {"type": "message_start", "message": {
            "id": mid, "type": "message", "role": "assistant", "model": model, "content": [],
            "stop_reason": None, "stop_sequence": None, "usage": dict(usage, output_tokens=1)}})
        for i, b in enumerate(content):
            if b["type"] == "text":
                ev("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "text", "text": ""}})
                ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": b["text"]}})
            else:
                ev("content_block_start", {"type": "content_block_start", "index": i, "content_block": {
                    "type": "tool_use", "id": b["id"], "name": b["name"], "input": {}}})
                ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {
                    "type": "input_json_delta", "partial_json": json.dumps(b["input"])}})
            ev("content_block_stop", {"type": "content_block_stop", "index": i})
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                             "usage": {"output_tokens": 5, "input_tokens": usage["input_tokens"]}})
        ev("message_stop", {"type": "message_stop"})
        self.close_connection = True


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
