#!/usr/bin/env python3
"""Fake api.anthropic.com over TLS for the pin scenarios of smart-compact-e2e.sh: Claude Code (through
cswap-pin's proxy) and the real cswap talk to it with the fake OAuth accounts of <dir>/accounts.json.

Usage: pin-api.py <cert.pem> <key.pem> <dir>. <dir>/win.json gives each account's window resets,
{"2": {"five_hour": epoch, "seven_day": epoch}}. <dir>/wall.json, {"2": "five_hour"|"seven_day"}, is
re-read on every request: that account's messages answer 429 and that window reads full. Every message
request is appended to <dir>/requests.log, one JSON object per line ({"ts","path","body","acct","code"}).
"""
import datetime
import json
import os
import ssl
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CERT, KEY, DIR = sys.argv[1:4]


def load(name):
    try:
        with open(os.path.join(DIR, name), encoding="utf-8") as f:
            return json.load(f)
    except OSError:
        return {}


ACCOUNTS = load("accounts.json")


def windows(n):
    """The wall on account n, and (utilization, reset) of its two windows."""
    win, wall = load("win.json")[n], load("wall.json").get(n)
    return wall, [(1.0 if wall == k else used, win[k]) for k, used in (("five_hour", 0.12), ("seven_day", 0.30))]


def rate_headers(n):
    wall, ((u5, r5), (u7, r7)) = windows(n)
    reset = r7 if wall == "seven_day" else r5
    head = {"status": "rejected" if wall else "allowed", "reset": reset,
            "representative-claim": wall or "five_hour",
            "5h-status": "rejected" if u5 >= 1 else "allowed", "5h-reset": r5, "5h-utilization": u5,
            "7d-status": "rejected" if u7 >= 1 else "allowed", "7d-reset": r7, "7d-utilization": u7}
    out = [("anthropic-ratelimit-unified-" + k, str(v)) for k, v in head.items()]
    if wall:
        out += [("retry-after", str(max(1, reset - int(time.time())))), ("x-should-retry", "false")]
    return out


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def who(self):
        token = (self.headers.get("authorization") or "").removeprefix("Bearer ")
        return next((n for n, a in ACCOUNTS.items() if token == a["accessToken"]), None)

    def send(self, data, code=200, headers=(), kind="application/json"):
        self.send_response(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("content-type", kind)
        self.send_header("request-id", "req_" + uuid.uuid4().hex[:20])
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def out(self, obj, code=200, headers=()):
        self.send(json.dumps(obj).encode(), code, headers)

    def denied(self):
        self.out({"type": "error", "error": {"type": "authentication_error", "message": "Invalid bearer token"}}, 401)

    def do_HEAD(self):
        self.send(b"")

    def do_GET(self):
        n, path = self.who(), self.path.split("?")[0]
        if path in ("/api/oauth/usage", "/api/oauth/profile") and n is None:
            return self.denied()
        if path == "/api/oauth/usage":
            _, win = windows(n)
            return self.out({k: {"utilization": u * 100,
                                 "resets_at": datetime.datetime.fromtimestamp(r, datetime.timezone.utc).isoformat()}
                             for k, (u, r) in zip(("five_hour", "seven_day"), win)})
        if path == "/api/oauth/profile":
            a = ACCOUNTS[n]
            return self.out({"account": {"uuid": a["accountUuid"], "email": a["email"], "has_claude_max": True,
                                         "has_claude_pro": False},
                             "organization": {"uuid": a["organizationUuid"], "name": "Org " + n,
                                              "organization_type": "claude_max",
                                              "rate_limit_tier": "default_claude_max_5x",
                                              "subscription_status": "active"}})
        if path.startswith("/api/claude_code/"):
            return self.out({"type": "error", "error": {"type": "not_found_error", "message": "none"}}, 404)
        return self.out({})

    def body(self):
        if "chunked" in (self.headers.get("transfer-encoding") or ""):
            raw = b""
            while size := int(self.rfile.readline().split(b";")[0], 16):
                raw += self.rfile.read(size)
                self.rfile.readline()
            self.rfile.readline()
        else:
            raw = self.rfile.read(int(self.headers.get("content-length") or 0))
        if self.headers.get("content-encoding") == "gzip":
            import gzip
            raw = gzip.decompress(raw)
        try:
            return json.loads(raw)
        except ValueError:
            return None

    def do_POST(self):
        body, n, path = self.body(), self.who(), self.path.split("?")[0]
        if path == "/v1/oauth/token":
            for a in ACCOUNTS.values():
                if isinstance(body, dict) and body.get("refresh_token") == a["refreshToken"]:
                    return self.out({"access_token": a["accessToken"], "refresh_token": a["refreshToken"],
                                     "expires_in": 31536000, "token_type": "Bearer", "scope": " ".join(a["scopes"]),
                                     "account": {"uuid": a["accountUuid"], "email_address": a["email"]},
                                     "organization": {"uuid": a["organizationUuid"]}})
            return self.out({"error": "invalid_grant"}, 400)
        if path.endswith("/count_tokens"):
            return self.out({"input_tokens": 1234})
        if path != "/v1/messages" or not isinstance(body, dict):
            return self.out({})
        if n is None:
            return self.denied()
        wall = load("wall.json").get(n)
        with open(os.path.join(DIR, "requests.log"), "a", encoding="utf-8") as f:
            f.write(json.dumps({"ts": time.time(), "path": self.path, "body": body, "acct": n,
                                "code": 429 if wall else 200}, ensure_ascii=False) + "\n")
        if wall:
            return self.out({"type": "error", "error": {"type": "rate_limit_error",
                             "message": "This request would exceed your account's rate limit."}}, 429, rate_headers(n))
        last = next((m.get("content") for m in reversed(body.get("messages") or []) if m.get("role") == "user"), "")
        last = last if isinstance(last, str) else " ".join(b.get("text", "") for b in last if isinstance(b, dict))
        text = "<summary>e2e summary.</summary>" if "<summary>" in last and "TEXT ONLY" in last else "ok"
        msg = {"id": "msg_" + uuid.uuid4().hex[:20], "type": "message", "role": "assistant",
               "model": body.get("model"), "content": [{"type": "text", "text": text}], "stop_reason": "end_turn",
               "stop_sequence": None, "usage": {"input_tokens": 50, "output_tokens": 5,
                                                "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}}
        if not body.get("stream"):
            return self.out(msg, 200, rate_headers(n))
        events = [("message_start", {"message": dict(msg, content=[], stop_reason=None)}),
                  ("content_block_start", {"index": 0, "content_block": {"type": "text", "text": ""}}),
                  ("content_block_delta", {"index": 0, "delta": {"type": "text_delta", "text": text}}),
                  ("content_block_stop", {"index": 0}),
                  ("message_delta", {"delta": {"stop_reason": "end_turn", "stop_sequence": None},
                                     "usage": {"output_tokens": 5}}),
                  ("message_stop", {})]
        data = "".join(f"event: {k}\ndata: {json.dumps(dict(v, type=k))}\n\n" for k, v in events).encode()
        self.send(data, 200, rate_headers(n), "text/event-stream")


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def get_request(self):  # each connection's TLS handshake runs in its own thread
        sock, addr = self.socket.accept()
        return context.wrap_socket(sock, server_side=True, do_handshake_on_connect=False), addr


context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(CERT, KEY)
Server(("127.0.0.1", 443), H).serve_forever()
