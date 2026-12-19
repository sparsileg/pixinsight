"""server.py — the pyx server: a local web page that runs the scripts in bin/.

  python3 -I server.py start [--no-browser] [--foreground]
  python3 -I server.py quit [--yes]

start: if a server is already running, opens a tab on it; otherwise starts one in the
background (or in the terminal, with --foreground) and opens a tab. A running server whose
code (lib/gui/) has changed since it started is quit first and a new one started, unless jobs
are running: then it is kept, and replaced by the next start once they've finished. quit: stops the server,
asking first (unless --yes) if jobs are running. See docs/gui-design.md.

The server listens on 127.0.0.1 only. Every request to the API must carry the key made when
it started (the page gets it from a cookie set by the address pyx opens), and the Host
header must be 127.0.0.1 or localhost; so other web pages can't start jobs. Jobs are only the
scripts in bin/, run without a shell.
"""

import codecs
import http.server
import json
import os
import re
import secrets
import shlex
import signal
import socketserver
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scripts as scriptlib  # noqa: E402
import importlib  # noqa: E402

_scripts_mtime = os.path.getmtime(scriptlib.__file__)


def discover():
    """bin/'s scripts, read with the current scripts.py: it can change while the server runs,
    and a script's new hints may need the new one."""
    global scriptlib, _scripts_mtime
    mtime = os.path.getmtime(scriptlib.__file__)
    if mtime != _scripts_mtime:
        scriptlib = importlib.reload(scriptlib)
        _scripts_mtime = mtime
    return scriptlib.discover(BIN)

ROOT = os.path.dirname(os.path.dirname(HERE))
BIN = os.path.join(ROOT, "bin")
STATIC = os.path.join(HERE, "static")
def app_dir(base):
    """base/pyx, or base/pixinsight-scripts (the folder's old name) while there's no pyx."""
    new, old = os.path.join(base, "pyx"), os.path.join(base, "pixinsight-scripts")
    return old if not os.path.isdir(new) and os.path.isdir(old) else new


CACHE = app_dir(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"))
CONFIG = os.path.dirname(os.environ.get("PIS_CONFIG") or os.path.join(
    app_dir(os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")), "config"))
STATE = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or CACHE, "pyx.json")
# The form's remembered values. Kept here, not in the browser: the server takes a new port each
# time it starts, and a browser keeps a page's storage per port.
PREFS = os.path.join(CONFIG, "gui-prefs.json")
PREFS_LOCK = threading.Lock()
# The PixInsight project chosen at the top of the page, for the scripts marked #gui pxproject:
# its path, on one line. lib/pi-common.sh reads it too (PI_PROJECT), so a command typed in a
# terminal works on the same project.
PROJECT_FILE = os.path.join(CONFIG, "project")
JOBLOGS = os.path.join(CACHE, "jobs")
MAX_LINES = 20000
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07")
MAX_RESULTS = 10
# A line that reports a failure, for the card of a job that failed without a result line.
ERROR_LINE = re.compile(r"(error|ERROR|FAILED|NOT restored)\b")
SESSION = re.compile(r"-sess-\d{8}$")


# --- jobs -------------------------------------------------------------------------------------
class Job:
    def __init__(self, jid, script, argv, cwd, project, env=None):
        self.id, self.script, self.argv, self.cwd, self.project = jid, script, argv, cwd, project
        self.cmd = shlex.join([script["name"]] + argv[1:])
        self.started, self.ended = time.time(), None
        self.status, self.exit = "running", None
        self.progress = None
        self.results, self.last_error = [], None
        self.lines, self.base, self.partial = [], 0, ""
        self.stops = 0
        self.lock = threading.Lock()
        os.makedirs(JOBLOGS, exist_ok=True)
        stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime(self.started))
        self.log_path = os.path.join(JOBLOGS, f"{stamp}-{jid}-{script['name']}.log")
        self.log = open(self.log_path, "w", encoding="utf-8")
        self.log.write(f"$ {self.cmd}\n# in {cwd}\n")
        if env and env.get("PI_PROJECT"):
            self.log.write(f"# PixInsight project {env['PI_PROJECT']}\n")
        env = dict(os.environ, PI_PROGRESS="lines", TERM="dumb", PYTHONUNBUFFERED="1", **(env or {}))
        self.proc = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     start_new_session=True)
        threading.Thread(target=self._read, daemon=True).start()

    def _add(self, line):
        line = ANSI.sub("", line)
        if line.startswith("@progress "):
            parts = line.split(" ", 2)
            if len(parts) >= 2 and parts[1].isdigit():
                self.progress = {"pct": min(100, int(parts[1])),
                                 "label": parts[2] if len(parts) > 2 else ""}
                return
        if line.startswith("@result "):
            # "@result LEVEL TEXT": the outcome for the card (pis_result in lib/pi-common.sh)
            parts = line.split(" ", 2)
            if len(parts) == 3 and parts[1] in ("ok", "warn", "bad"):
                self.results = (self.results + [{"level": parts[1], "text": parts[2]}])[-MAX_RESULTS:]
                self.log.write(f"# result: {parts[1]}: {parts[2]}\n")
                return
        if ERROR_LINE.match(line):
            self.last_error = line
        self.lines.append(line)
        self.log.write(line + "\n")
        if len(self.lines) > MAX_LINES:
            drop = len(self.lines) - MAX_LINES
            del self.lines[:drop]
            self.base += drop

    def _read(self):
        dec = codecs.getincrementaldecoder("utf-8")("replace")
        fd = self.proc.stdout.fileno()
        while True:
            chunk = os.read(fd, 65536)
            text = dec.decode(chunk, final=not chunk)
            with self.lock:
                text = (self.partial + text).replace("\r\n", "\n")
                *done, self.partial = text.split("\n")
                for line in done:
                    self._add(line.rstrip("\r").rsplit("\r", 1)[-1])   # "\r" redraws a line
            if not chunk:
                break
        code = self.proc.wait()
        with self.lock:
            if self.partial:
                self._add(self.partial.rstrip("\r").rsplit("\r", 1)[-1])
                self.partial = ""
            self.ended, self.exit = time.time(), code
            if self.stops:
                self.status = "stopped"
            else:
                self.status = "ok" if code == 0 else "failed"
            if self.status == "ok" and self.progress:
                # A finished job is all done, whatever the script's estimate had reached.
                self.progress = {"pct": 100, "label": "finished"}
            self.log.write(f"# exit {code}\n")
            self.log.close()

    def stop(self):
        if self.status != "running":
            return
        sig = [signal.SIGINT, signal.SIGTERM, signal.SIGKILL][min(self.stops, 2)]
        self.stops += 1
        try:
            os.killpg(self.proc.pid, sig)
        except ProcessLookupError:
            pass

    def summary(self):
        meaning = self.script["exit_codes"].get(str(self.exit), "") if self.exit is not None else ""
        if self.exit is not None and self.exit < 0:
            meaning = f"killed by signal {-self.exit}"
        return {"id": self.id, "script": self.script["name"], "cmd": self.cmd, "cwd": self.cwd,
                "project": self.project, "started": self.started, "ended": self.ended,
                "status": self.status, "exit": self.exit, "meaning": meaning,
                "progress": self.progress, "lines": self.base + len(self.lines),
                "tail": self.tail(),
                "results": self.outcome(),
                "stops": self.stops, "log": self.log_path}

    def tail(self):
        """The line the script is writing, or else its last line: the card's one line of output."""
        with self.lock:
            part = ANSI.sub("", self.partial.rstrip("\r").rsplit("\r", 1)[-1]).strip()
            if part:
                return part
            for line in reversed(self.lines[-20:]):
                if line.strip():
                    return line.strip()
        return ""

    def outcome(self):
        """The lines for the card: the script's own, else the last error once it has failed."""
        if self.results:
            return self.results
        if self.status in ("failed", "stopped") and self.last_error:
            return [{"level": "bad", "text": self.last_error}]
        return []

    def output(self, start):
        with self.lock:
            i = max(0, start - self.base)
            return {"start": self.base + i, "lines": self.lines[i:],
                    "partial": ANSI.sub("", self.partial.rstrip("\r").rsplit("\r", 1)[-1]),
                    "next": self.base + len(self.lines)}


def project_of(script, argv, cwd):
    """The project a job works on, by folder name, or None: see docs/gui-design.md."""
    parsed = scriptlib.split_command(script, argv[1:])
    values = dict(zip([a["name"] for a in script["args"]], parsed["positional"]))
    if script["project"]:
        v = values.get(script["project"])
        if v:
            return os.path.basename(os.path.normpath(v))
    for v in [values.get(a["name"]) for a in script["args"]] + [cwd]:
        if not v:
            continue
        d = os.path.normpath(os.path.join(cwd, v))
        if not os.path.isdir(d):
            continue
        p = d
        while p != os.path.dirname(p):
            if SESSION.search(os.path.basename(p)):
                return os.path.basename(os.path.dirname(p))
            p = os.path.dirname(p)
        try:
            if any(SESSION.search(e.name) and e.is_dir() for e in os.scandir(d)):
                return os.path.basename(d)
        except OSError:
            pass
    return None


def expand(word):
    """~ and ~/x, alone or after --option=, as a shell would (jobs run without one)."""
    m = re.fullmatch(r"(--[\w-]+=)?(~(?:/.*)?)", word)
    return (m.group(1) or "") + os.path.expanduser(m.group(2)) if m else word


class Jobs:
    def __init__(self):
        self.jobs, self.next_id, self.lock = {}, 1, threading.Lock()

    def start(self, cmd, cwd):
        try:
            words = shlex.split(cmd)
        except ValueError as e:
            raise ValueError(f"can't read the command: {e}")
        if not words:
            raise ValueError("the command is empty")
        scripts, errors = discover()
        by_name = {s["name"]: s for s in scripts}
        name = os.path.basename(words[0])
        if name not in by_name:
            why = [e for e in errors if e.startswith(name + ":")]
            if why:
                raise ValueError(f"{name}'s help or #gui lines can't be read: {why[0]}")
            raise ValueError(f"not one of the scripts in bin/: {words[0]}")
        cwd = os.path.expanduser(cwd or "~")
        if not os.path.isdir(cwd):
            raise ValueError(f"no such folder: {cwd}")
        script = by_name[name]
        argv = [os.path.join(BIN, name)] + [expand(w) for w in words[1:]]
        project, env = project_of(script, argv, cwd), {}
        if script.get("pxproject"):
            # The project is given to the job as it is now: choosing another while it runs
            # doesn't change it. One job at a time per PixInsight project.
            path = read_project()
            if not path:
                raise ValueError("choose a PixInsight project at the top of the page first")
            env["PI_PROJECT"] = path
            project = "PixInsight project " + os.path.basename(path)
        with self.lock:
            if project:
                for j in self.jobs.values():
                    if j.status == "running" and j.project == project:
                        raise BusyError(f"project {project} already has a job running: "
                                        f"#{j.id} {j.cmd}")
            job = Job(self.next_id, script, argv, os.path.realpath(cwd), project, env)
            self.jobs[job.id] = job
            self.next_id += 1
        return job

    def running(self):
        return [j for j in self.jobs.values() if j.status == "running"]

    def stop_all(self, wait=15):
        for j in self.running():
            j.stop()
        end = time.time() + wait
        while self.running() and time.time() < end:
            time.sleep(0.2)
        for _ in range(2):
            for j in self.running():
                j.stop()
            time.sleep(1)


class BusyError(Exception):
    pass


def load_prefs():
    try:
        with open(PREFS, encoding="utf-8") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def set_prefs(changes):
    """Set each key to its value (a string), or remove it (None)."""
    with PREFS_LOCK:
        d = load_prefs()
        for k, v in changes.items():
            if v is None:
                d.pop(str(k), None)
            else:
                d[str(k)] = str(v)
        os.makedirs(CONFIG, exist_ok=True)
        tmp = PREFS + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=1, sort_keys=True)
        os.replace(tmp, PREFS)


def read_project():
    """The chosen PixInsight project's path, or ""."""
    try:
        with open(PROJECT_FILE, encoding="utf-8") as f:
            return f.readline().rstrip("\n")
    except OSError:
        return ""


def project_views(path):
    """The identifiers of the images in a PixInsight project, from its project.xosm."""
    with open(os.path.join(path, "project.xosm"), encoding="utf-8", errors="replace") as f:
        return re.findall(r'<MainView id="([^"]+)"', f.read())


def project_info():
    path = read_project()
    info = {"path": path, "views": []}
    if path:
        try:
            info["views"] = project_views(path)
        except OSError as e:
            info["error"] = f"can't read the project: {e.strerror or e}"
    return info


def set_project(path):
    """Choose the project (a .pxiproject folder, or its project.xosm), or none ("")."""
    path = os.path.expanduser(path.strip()).rstrip("/")
    if path:
        if os.path.basename(path) == "project.xosm":
            path = os.path.dirname(path)
        path = os.path.realpath(path)
        if not os.path.isfile(os.path.join(path, "project.xosm")):
            raise ValueError(f"not a PixInsight project (no project.xosm in it): {path}")
        if "\n" in path:
            raise ValueError("a project's path can't have a line break in it")
    os.makedirs(CONFIG, exist_ok=True)
    if not path:
        try:
            os.remove(PROJECT_FILE)
        except FileNotFoundError:
            pass
        return
    tmp = PROJECT_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(path + "\n")
    os.replace(tmp, PROJECT_FILE)


def browse(path, files):
    path = os.path.realpath(os.path.expanduser(path or "~"))
    while not os.path.isdir(path):
        path = os.path.dirname(path)
    dirs, plain = [], []
    try:
        for e in sorted(os.scandir(path), key=lambda e: e.name.lower()):
            if e.name.startswith("."):
                continue
            try:
                if e.is_dir():
                    dirs.append(e.name)
                elif files:
                    plain.append(e.name)
            except OSError:
                pass
    except OSError as e:
        return {"path": path, "parent": os.path.dirname(path), "dirs": [], "files": [],
                "error": str(e)}
    return {"path": path, "parent": os.path.dirname(path), "dirs": dirs, "files": plain}


# --- HTTP -------------------------------------------------------------------------------------
class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "pyx"

    def log_message(self, fmt, *args):
        pass

    def send(self, code, body, ctype="application/json", headers=()):
        data = body if isinstance(body, bytes) else (
            json.dumps(body).encode() if ctype == "application/json" else body.encode())
        self.send_response(code)
        self.send_header("Content-Type", ctype + ("; charset=utf-8" if "text" in ctype or "json" in ctype else ""))
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def allowed_host(self):
        port = self.server.server_address[1]
        return self.headers.get("Host") in (f"127.0.0.1:{port}", f"localhost:{port}")

    def cookie_ok(self):
        for part in (self.headers.get("Cookie") or "").split(";"):
            k, _, v = part.strip().partition("=")
            if k == "pi_gui" and secrets.compare_digest(v, self.server.key):
                return True
        return False

    def api_ok(self):
        return secrets.compare_digest(self.headers.get("X-PI-Key") or "", self.server.key)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return {}

    def do_GET(self):
        if not self.allowed_host():
            return self.send(403, {"error": "bad host"})
        url = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(url.query))
        if url.path == "/":
            if "k" in q:
                if not secrets.compare_digest(q["k"], self.server.key):
                    return self.send(403, "Wrong key: open the page with pyx.", "text/plain")
                return self.send(303, b"", "text/plain", [
                    ("Set-Cookie", f"pi_gui={self.server.key}; Path=/; HttpOnly; SameSite=Strict"),
                    ("Location", "/")])
            if not self.cookie_ok():
                return self.send(403, "Open this page with pyx.", "text/plain")
            with open(os.path.join(STATIC, "index.html"), encoding="utf-8") as f:
                page = f.read()
            # The look, set before the page's first paint (the browser's own storage is per
            # port, and the port changes each time pyx starts).
            prefs = load_prefs()
            theme = prefs.get("pi-gui.theme")
            font = prefs.get("pi-gui.font", "")
            page = (page.replace("{{KEY}}", self.server.key)
                    .replace("{{THEME}}", theme if theme in ("dark", "light", "matrix") else "dark")
                    .replace("{{FONT}}", font if font.isdigit() and 8 <= int(font) <= 26 else "14"))
            return self.send(200, page, "text/html")
        if url.path.startswith("/static/"):
            name = url.path[len("/static/"):]
            types = {".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml"}
            ext = os.path.splitext(name)[1]
            if "/" in name or ext not in types or not os.path.isfile(os.path.join(STATIC, name)):
                return self.send(404, "not found", "text/plain")
            with open(os.path.join(STATIC, name), "rb") as f:
                return self.send(200, f.read(), types[ext])
        if not url.path.startswith("/api/"):
            return self.send(404, "not found", "text/plain")
        if not self.api_ok():
            return self.send(403, {"error": "no key"})
        jobs = self.server.jobs
        if url.path == "/api/ping":
            return self.send(200, {"ok": True, "pid": os.getpid()})
        if url.path == "/api/scripts":
            scripts, errors = discover()
            config = scriptlib.read_config(ROOT)
            for s in scripts:
                s.pop("path", None)
                scriptlib.shown_defaults(s, config)
            return self.send(200, {"scripts": scripts, "errors": errors,
                                   "home": os.path.expanduser("~")})
        if url.path == "/api/jobs":
            return self.send(200, {"jobs": [j.summary() for j in jobs.jobs.values()]})
        m = re.fullmatch(r"/api/jobs/(\d+)/output", url.path)
        if m:
            j = jobs.jobs.get(int(m.group(1)))
            if not j:
                return self.send(404, {"error": "no such job"})
            return self.send(200, j.output(int(q.get("from", 0) or 0)))
        if url.path == "/api/prefs":
            return self.send(200, {"prefs": load_prefs()})
        if url.path == "/api/project":
            return self.send(200, project_info())
        if url.path == "/api/browse":
            return self.send(200, browse(q.get("path"), q.get("files") == "1"))
        return self.send(404, {"error": "not found"})

    def do_POST(self):
        if not self.allowed_host() or not self.api_ok():
            return self.send(403, {"error": "no key"})
        url = urllib.parse.urlsplit(self.path)
        jobs, b = self.server.jobs, self.body()
        if url.path == "/api/run":
            try:
                job = jobs.start(str(b.get("cmd", "")), str(b.get("cwd", "")))
            except BusyError as e:
                return self.send(409, {"error": str(e)})
            except (ValueError, OSError) as e:
                return self.send(400, {"error": str(e)})
            return self.send(200, job.summary())
        m = re.fullmatch(r"/api/jobs/(\d+)/stop", url.path)
        if m:
            j = jobs.jobs.get(int(m.group(1)))
            if not j:
                return self.send(404, {"error": "no such job"})
            j.stop()
            return self.send(200, j.summary())
        if url.path == "/api/prefs":
            changes = b.get("set")
            if not isinstance(changes, dict):
                return self.send(400, {"error": "give set: {key: value or null}"})
            try:
                set_prefs(changes)
            except OSError as e:
                return self.send(500, {"error": str(e)})
            return self.send(200, {"ok": True})
        if url.path == "/api/project":
            try:
                set_project(str(b.get("path") or ""))
            except (ValueError, OSError) as e:
                return self.send(400, {"error": str(e)})
            return self.send(200, project_info())
        if url.path == "/api/clear":
            with jobs.lock:
                for jid in [i for i, j in jobs.jobs.items() if j.status != "running"]:
                    del jobs.jobs[jid]
            return self.send(200, {"ok": True})
        if url.path == "/api/quit":
            running = jobs.running()
            if running and not b.get("force"):
                return self.send(409, {"error": "jobs are running",
                                       "jobs": [j.summary() for j in running]})
            self.send(200, {"ok": True})
            threading.Thread(target=self.server.stop, daemon=True).start()
            return None
        return self.send(404, {"error": "not found"})


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.key = secrets.token_urlsafe(24)
        self.jobs = Jobs()
        self.stopping = False

    def stop(self):
        if self.stopping:
            return
        self.stopping = True
        self.jobs.stop_all()
        remove_state()
        self.shutdown()


# --- start and quit ---------------------------------------------------------------------------
def read_state():
    try:
        with open(STATE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def remove_state():
    s = read_state()
    if s and s.get("pid") == os.getpid():
        try:
            os.remove(STATE)
        except OSError:
            pass


def call(state, path, body=None, timeout=5):
    req = urllib.request.Request(f"http://127.0.0.1:{state['port']}{path}",
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"X-PI-Key": state["key"],
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.load(e)
        except ValueError:
            return e.code, {}


def alive(state):
    try:
        return state and call(state, "/api/ping", timeout=2)[0] == 200
    except (OSError, ValueError):
        return False


def url_of(state):
    return f"http://127.0.0.1:{state['port']}/?k={state['key']}"


def show(state, browser):
    url = url_of(state)
    if browser and webbrowser.open(url):
        print("Opened pyx in your browser.")
    else:
        print(f"pyx is at {url}")


def code_stamp():
    """The GUI's code as it is now on disk: each file in lib/gui/ and when it last changed."""
    parts = []
    for top, dirs, files in os.walk(HERE):
        dirs[:] = sorted(d for d in dirs if d != "__pycache__")
        for n in sorted(files):
            p = os.path.join(top, n)
            try:
                parts.append(f"{os.path.relpath(p, HERE)}:{os.stat(p).st_mtime_ns}")
            except OSError:
                pass
    return "|".join(parts)


def serve():
    server = Server()
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump({"pid": os.getpid(), "port": server.server_address[1], "key": server.key,
                   "code": code_stamp()}, f)
    os.replace(tmp, STATE)

    def on_signal(sig, frame):
        threading.Thread(target=server.stop, daemon=True).start()
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    print(f"{time.strftime('%F %T')} pyx serving on 127.0.0.1:{server.server_address[1]} "
          f"(pid {os.getpid()})", flush=True)
    try:
        server.serve_forever()
    finally:
        remove_state()
        print(f"{time.strftime('%F %T')} pyx stopped", flush=True)


def start(browser, foreground):
    state = read_state()
    if alive(state) and state.get("code") != code_stamp():
        # Started before the GUI's code last changed: replace it, so the page is the new one.
        code, reply = call(state, "/api/quit", {"force": False})
        if code == 200:
            for _ in range(200):
                if not alive(state):
                    break
                time.sleep(0.1)
            print("pyx's code has changed: restarting it.")
        else:
            print("pyx's code has changed, but jobs are running, so this is still the old "
                  "one; pyx run again once they've finished starts the new one.")
    if alive(state):
        print("pyx is already running.")
        show(state, browser)
        return 0
    if foreground:
        state = None
        threading.Thread(target=lambda: (time.sleep(0.5), show(read_state(), browser)),
                         daemon=True).start()
        serve()
        return 0
    os.makedirs(CACHE, exist_ok=True)
    log = open(os.path.join(CACHE, "gui.log"), "a")
    proc = subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), "serve"],
                            stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                            start_new_session=True, cwd=os.path.expanduser("~"))
    for _ in range(100):
        time.sleep(0.1)
        state = read_state()
        if state and state.get("pid") == proc.pid and alive(state):
            show(state, browser)
            return 0
        if proc.poll() is not None:
            break
    print(f"error: pyx did not start; see {os.path.join(CACHE, 'gui.log')}", file=sys.stderr)
    return 1


def quit_(yes):
    state = read_state()
    if not alive(state):
        print("pyx is not running.")
        return 0
    code, reply = call(state, "/api/quit", {"force": yes})
    if code == 409:
        print("These jobs are running:", flush=True)
        for j in reply.get("jobs", []):
            print(f"  #{j['id']} {j['cmd']}", flush=True)
        if not sys.stdin.isatty():
            print("error: give --yes to stop them and quit", file=sys.stderr)
            return 1
        if input("Stop them and quit? [y/N] ").strip().lower() not in ("y", "yes"):
            return 1
        code, reply = call(state, "/api/quit", {"force": True})
    if code != 200:
        print(f"error: pyx did not quit: {reply.get('error', code)}", file=sys.stderr)
        return 1
    for _ in range(200):
        if not alive(state):
            break
        time.sleep(0.1)
    print("pyx stopped.")
    return 0


def main(argv):
    if not argv:
        print(__doc__, file=sys.stderr)
        return 1
    cmd, flags = argv[0], set(argv[1:])
    if cmd == "start":
        return start("--no-browser" not in flags, "--foreground" in flags)
    if cmd == "serve":
        serve()
        return 0
    if cmd == "quit":
        return quit_("--yes" in flags)
    print(__doc__, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
