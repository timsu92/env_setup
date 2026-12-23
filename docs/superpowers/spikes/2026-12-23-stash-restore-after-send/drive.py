#!/usr/bin/env python3
"""drive.py <case> <reps> — runs inside the container; prints one record per rep."""
import json, os, subprocess, sys, time, shutil

HOME = os.path.expanduser("~"); E = HOME + "/e2e"; CL = HOME + "/.claude"
KEY = "sk-ant-api03-e2efakee2efakee2efakee2efakee2efakee2efakee2efake-E2EKEY0000AA"
CLAUDE = os.environ.get("CLAUDE_BIN", "claude")

def sh(*a): return subprocess.run(a, capture_output=True, text=True).stdout
def key(*k): sh("tmux", "send-keys", "-t", "s", *k)
def lit(t): sh("tmux", "send-keys", "-t", "s", "-l", t)
def cap(): return sh("tmux", "capture-pane", "-p", "-t", "s").split("\n")
def ctl(d): json.dump(d, open(E + "/ctl.json", "w"))

def state():
    L = cap()
    rules = [i for i, l in enumerate(L) if l.startswith("──")]
    box = None; note = ""
    for b in reversed(range(1, len(rules))):
        rows = L[rules[b-1]+1:rules[b]]
        if rows and rows[0].startswith("❯"):
            box = "|".join(r[2:].rstrip() for r in rows)
            above = L[rules[b-1]-1] if rules[b-1] else ""
            if above.startswith("    "): note = above.strip()
            break
    flags = []
    s = "\n".join(L)
    if "Compacting" in s: flags.append("compacting")
    if "esc to interrupt" in s: flags.append("busy")
    if "Queued ·" in s: flags.append("queued")
    if box is None:
        tail = [l.strip() for l in L if l.strip()]
        return ("<dialog: %s>" % (tail[-1][:60] if tail else ""), note, tuple(flags))
    return (box, note, tuple(flags))

class Log:
    def __init__(self): self.t0 = time.monotonic(); self.w0 = time.time(); self.last = None; self.lines = []
    def mark(self, m, zero=False):
        if zero: self.t0 = time.monotonic(); self.w0 = time.time()
        self.lines.append("  %+7.2f MARK %s" % (time.monotonic() - self.t0, m))
    def poll(self):
        st = state()
        if st != self.last:
            self.last = st
            self.lines.append("  %+7.2f box=[%s] note=[%s]%s" % (time.monotonic() - self.t0, st[0], st[1], " " + ",".join(st[2]) if st[2] else ""))
        return st
    def watch(self, sec, until=None):
        end = time.monotonic() + sec
        while time.monotonic() < end:
            st = self.poll()
            if until and until(st): return True
            time.sleep(0.01)
        return False

def configure(autocompact=False, extra={}):
    json.dump({"hasCompletedOnboarding": True, "lastOnboardingVersion": os.environ["CC_VERSION"], "theme": "dark", "numStartups": 5,
        "autoUpdates": False, "hasSeenTasksHint": True, "autoCompactEnabled": autocompact,
        "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
        "projects": {HOME + "/work": {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True,
                     "projectOnboardingSeenCount": 5, "allowedTools": []}}}, open(HOME + "/.claude.json", "w"))
    c = E + "/spy.sh"
    json.dump({**extra, "permissions": {"defaultMode": "default", "allow": ["Bash"]},
        "hooks": {e: [{"hooks": [{"type": "command", "command": c, "timeout": 60}]}]
                  for e in ["UserPromptSubmit", "Stop", "PreCompact", "PostCompact", "SessionStart"]}}, open(CL + "/settings.json", "w"))

def launch(var=""):
    sh("tmux", "kill-server"); time.sleep(0.3)
    for f in ("events.log", "requests.log", "pc-sleep"):
        try: os.remove(E + "/" + f)
        except FileNotFoundError: pass
    ctl({}); configure(extra={"tui": "fullscreen"} if "fullscreen" in var else {})
    sh("tmux", "new-session", "-d", "-s", "s", "-x", "100", "-y", "30", "-c", HOME + "/work",
       "source %s/env.sh; exec %s" % (E, CLAUDE))
    end = time.monotonic() + 40
    while time.monotonic() < end:
        s = "\n".join(cap())
        if "Make auto mode your default" in s or "Make auto mode" in s:
            key("Down"); time.sleep(0.3); key("Enter"); time.sleep(1); continue
        if state()[0] == "": break
        time.sleep(0.2)
    else: raise SystemExit("claude did not start:\n" + "\n".join(cap()))
    time.sleep(1.5)

def turn(text):
    lit(text); time.sleep(0.3); key("Enter"); time.sleep(2.0)

def stash(log, text="STASH saved draft"):
    lit(text); time.sleep(0.4); key("C-s"); log.watch(1.0)
    assert state()[0] == "", state()

def events():
    out = []
    try:
        for l in open(E + "/events.log"):
            d = json.loads(l)
            extra = d.get("prompt") or d.get("trigger") or d.get("source") or ""
            out.append((d["_ts"], d["hook_event_name"], extra[:80]))
    except FileNotFoundError: pass
    return out

def model_prompts():
    out = []
    try: lines = open(E + "/requests.log").read().splitlines()
    except FileNotFoundError: return out
    for l in lines:
        b = json.loads(l).get("body")
        if not isinstance(b, dict) or not b.get("tools"): continue
        m = [x for x in b.get("messages", []) if x.get("role") == "user"]
        if not m: continue
        c = m[-1]["content"]
        blocks = [{"type": "text", "text": c}] if isinstance(c, str) else c
        t = [x["text"] for x in blocks if x.get("type") == "text" and not x["text"].lstrip().startswith("<")]
        if t:
            v = t[-1]
            out.append("<compact request>" if "<summary>" in v and "TEXT ONLY" in v else v[:80])
    return out

def settled(log, quiet=2.5, maxs=40):
    end = time.monotonic() + maxs; since = time.monotonic(); last = state()
    while time.monotonic() < end:
        st = log.poll()
        if st != last: since = time.monotonic(); last = st
        if time.monotonic() - since > quiet and "busy" not in st[2] and "compacting" not in st[2]: break
        time.sleep(0.01)
    return last

def run(case, follow):
    kind, _, arg = case.partition(":")
    kind, _, var = kind.partition("@")
    launch(var)
    log = Log()
    compactish = kind.startswith("compact")
    busy = kind.startswith("busy")
    if compactish or kind in ("clear", "history"): turn("hello there")
    if busy:
        ctl({"delay": 8}); lit("long turn"); time.sleep(0.3); key("Enter"); time.sleep(1.0)
    if "history" in var: turn("hello there"); turn(arg)
    if "afterturn" in var: turn("hello there"); turn("and again")
    if "cjk" in var: stash(log, "STASH 這是一段中文草稿，還沒寫完")
    elif "long" in var: stash(log, "STASH " + "long draft words " * 15)
    elif "multi" in var:
        lit("STASH line one"); key("M-Enter"); lit("line two"); time.sleep(0.4); key("C-s"); log.watch(1.0)
    else: stash(log)
    if "twice" in var:
        lit(arg); time.sleep(0.7); key("Enter"); log.watch(2); log.mark("second round: C-s"); key("C-s"); log.watch(1)
    if kind in ("compact_slow", "compact_slowtype"): open(E + "/pc-sleep", "w").write("10")
    if kind.startswith(("compact_type", "compact_held")): ctl({"compact_delay": 6})
    if kind == "compact_slowtype": ctl({"compact_delay": 3})
    cmd = arg if arg else "/compact"
    if "history" in var: key("Up"); log.watch(0.7)
    elif "tab" in var:
        lit("/confi"); log.watch(0.5); key("Tab"); log.watch(0.5); lit("autoCompact=true"); log.watch(0.7)
    elif "paste" in var:
        open(E + "/paste.tmp", "w").write(cmd); sh("tmux", "load-buffer", "-b", "p", E + "/paste.tmp"); sh("tmux", "paste-buffer", "-p", "-d", "-b", "p", "-t", "s"); log.watch(0.7)
    elif "fast" in var: lit(cmd)
    else: lit(cmd); log.watch(0.7)
    log.mark("Enter " + cmd, zero=True); key("Enter")
    mode = os.environ.get("MODE", "")
    if kind in ("dialog_esc", "busy_dialog"):
        log.watch(3)
        for i in range(3):
            if not state()[0].startswith("<dialog"): break
            log.mark("Esc"); key("Escape"); log.watch(2)
    elif kind == "dialog_enter":
        log.watch(3); log.mark("Enter in dialog"); key("Enter"); log.watch(2)
    elif kind == "dialog_toggle":
        log.watch(3); log.mark("Down Space (toggle)"); key("Down"); time.sleep(0.3); key("Space"); log.watch(2)
        for i in range(3):
            if not state()[0].startswith("<dialog"): break
            log.mark("Esc"); key("Escape"); log.watch(2)
    elif kind == "compact_type":          # type while compacting (compact request held 6 s)
        log.watch(2.0); log.mark("type TYPED"); lit("TYPED"); log.watch(1)
    elif kind == "compact_type_early":    # type right after Enter
        log.watch(0.15); log.mark("type TYPED"); lit("TYPED"); log.watch(1)
    elif kind == "compact_type_restash":  # Ctrl+S during compact (re-stash), then type
        log.watch(2.0); log.mark("C-s"); key("C-s"); log.watch(0.7); log.mark("type TYPED"); lit("TYPED"); log.watch(1)
    elif kind == "compact_held":          # compact request held 6 s, nobody types
        log.watch(7.0)
    elif kind == "compact_type_send":     # type while compacting, send it after the compact
        log.watch(2.0); log.mark("type TYPED"); lit("TYPED"); log.watch(6); log.mark("Enter TYPED"); key("Enter")
    elif kind == "compact_slowtype":      # type while the PostCompact hook is sleeping
        log.watch(6.0); log.mark("type TYPED"); lit("TYPED"); log.watch(1)
    st = settled(log, maxs=45)
    final = st
    log.mark("settled: box=[%s] note=[%s]" % (st[0], st[1]))
    restored = "STASH" in st[0]
    if not restored and st[0] == "":
        if follow == "msg":
            log.mark("send plain message", zero=False); lit("plain msg"); time.sleep(0.4); key("Enter"); settled(log)
            st = state(); log.mark("after message: box=[%s] note=[%s]" % (st[0], st[1]))
            if st[0] == "": log.mark("C-s on empty box"); key("C-s"); log.watch(1.5)
        else:
            log.mark("C-s on empty box"); key("C-s"); log.watch(1.5)
    elif kind.startswith("compact_type") and kind != "compact_type_send":
        log.mark("clear box, C-s on empty box")
        for i in range(3): key("C-u"); time.sleep(0.2)
        log.watch(0.5); key("C-s"); log.watch(1.5)
    for ts, ev, x in events():
        if ts >= log.w0 - 0.05: log.lines.append("  event %+7.2f %s %s" % (ts - log.w0, ev, x))
    log.lines.append("  model prompts: %s" % json.dumps(model_prompts(), ensure_ascii=False))
    return restored, final, log.lines

case, reps = sys.argv[1], int(sys.argv[2])
i = 0; follows = ["msg"] * reps
while i < len(follows):
    r, st, lines = run(case, follows[i])
    print("== %s rep %d follow=%s restored=%s settled box=[%s] note=[%s]" % (case, i+1, follows[i], r, st[0], st[1]))
    print("\n".join(lines), flush=True)
    if i == 0 and not r and st[0] == "": follows += ["cs"] * reps
    i += 1
