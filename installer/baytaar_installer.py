"""Baytaar Router Installer (Windows).

Steps: 1 website account (address + API key, checked on the website), 2 router model, 3 OpenWrt (the recommended
version for that model, downloaded from openwrt.org and checked against OpenWrt's own checksum), 4 put OpenWrt on the
router (guided), 5 the essential settings, 6 install the Baytaar software (MultiWAN) and join the website, 7 done.

Talks to the router through OpenWrt's own web interface (/ubus JSON-RPC on port 80, the same one LuCI uses): log in,
write files, run commands. Needs nothing installed on the PC. Python standard library only.
"""
import base64, hashlib, json, os, queue, re, secrets, shlex, socket, subprocess, sys, threading, time, urllib.parse, urllib.request, webbrowser
import tkinter as tk
from tkinter import ttk, messagebox

APP = "Baytaar Router Installer"
VERSION = "1.0.0"
DEFAULT_SITE = "baytaar.com"                 # the account website (its pages may sit at /router/ or at the root)
SOFTWARE_SITE = "mikaelbhai.com"             # where the tested router software bundle is published
WIFI_COUNTRY = "US"
OPENWRT_IP = "192.168.1.1"                   # every freshly installed OpenWrt answers here
FALLBACK_OPENWRT = "25.12.6"                 # used when the website does not say which version to use
UA = {"User-Agent": "BaytaarInstaller/" + VERSION}

def res(rel):
    """A file shipped inside the .exe (PyInstaller) or next to this script."""
    base = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
    return os.path.join(base, rel)

MODELS = [
    {"id": "linksys_ea8100-v1", "title": "Linksys EA8100 (version 1)", "board": "linksys,ea8100-v1", "target": "ramips/mt7621",
     "stock": "linksys", "usb": True, "status": "Tested: Router 1 and Router 2 are this model.",
     "label": "The sticker under the router says EA8100 and does not say v2."},
    {"id": "linksys_ea8100-v2", "title": "Linksys EA8100 (version 2)", "board": "linksys,ea8100-v2", "target": "ramips/mt7621",
     "stock": "linksys", "usb": True, "status": "Should work; not tested on this hardware version yet.",
     "label": "The sticker under the router says EA8100 v2."},
    {"id": "tplink_archer-c6-v3", "title": "TP-Link Archer C6 (version 3)", "board": "tplink,archer-c6-v3", "target": "ramips/mt7621",
     "stock": "tplink", "usb": False, "status": "The project's first router. Small storage (16 MB); this OpenWrt version is not tested on it yet.",
     "label": "The sticker says Archer C6 and Ver: 3.x (not V2, not V4)."},
]

FLASH_STEPS = {
    "linksys": [
        "Connect this PC to one of the router's LAN ports (not the internet port) with a network cable. Turn off this PC's Wi-Fi.",
        "Open the Linksys page: http://192.168.1.1 . Sign in (the default password is admin, or the one you set).",
        "Go to Connectivity, then Router Firmware Update, then Manual. Choose the file shown below and press Start.",
        "Accept the warnings. Do not unplug the router. After about 5 minutes the light stops blinking and the router restarts with OpenWrt.",
    ],
    "tplink": [
        "Connect this PC to one of the router's LAN ports (not the internet port) with a network cable. Turn off this PC's Wi-Fi.",
        "Open the TP-Link page: http://tplinkwifi.net (or http://192.168.0.1) and sign in.",
        "Go to Advanced, then System Tools, then Firmware Upgrade. Browse to the file shown below and press Upgrade.",
        "Do not unplug the router. After about 3 minutes it restarts with OpenWrt.",
    ],
    "openwrt": [
        "Connect this PC to one of the router's LAN ports with a network cable. Turn off this PC's Wi-Fi.",
        "Open http://192.168.1.1 (LuCI) and sign in.",
        "Go to System, then Backup / Flash Firmware, then Flash image. Choose the file shown below. UNTICK 'Keep settings' and press Continue.",
        "Do not unplug the router. After about 3 minutes it restarts with a clean OpenWrt.",
    ],
    # any other router OpenWrt supports: the maker's own update page usually takes OpenWrt's "factory" file
    "generic": [
        "Connect this PC to one of the router's LAN ports with a network cable. Turn off this PC's Wi-Fi.",
        "Open the router's own settings page (the address is on its sticker) and sign in.",
        "Find its firmware update page (often under System, Administration or Advanced) and upload the file shown below.",
        "If it refuses the file, open OpenWrt's page for this model (button below): some routers need a special first step. "
        "Do not unplug the router while it updates; it then restarts with OpenWrt at 192.168.1.1.",
    ],
}

# ---------------------------------------------------------------------------------------------------------------------
def http_json(url, body=None, timeout=25):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=dict(UA, **({"Content-Type": "application/json"} if data else {})))
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try: return e.code, json.loads(e.read() or b"{}")
        except Exception: return e.code, {}

def download(url, dest, sha256, progress=None, timeout=60):
    """Download to dest and refuse it unless its sha256 matches. Returns dest."""
    tmp = dest + ".part"
    h = hashlib.sha256(); got = 0
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        while True:
            b = r.read(65536)
            if not b: break
            f.write(b); h.update(b); got += len(b)
            if progress and total: progress(got / total)
    if h.hexdigest().lower() != sha256.lower():
        os.remove(tmp)
        raise RuntimeError("The download did not match its published checksum, so it was thrown away. Try again.")
    os.replace(tmp, dest)
    return dest

def sh_q(v):
    """A value for a shell file that is sourced: single-quoted, so nothing in it is ever run."""
    return "'" + str(v).replace("'", "'\\''") + "'"

class Ubus:
    """OpenWrt's web JSON-RPC (/ubus): the same interface LuCI uses."""
    def __init__(self, host):
        self.host, self.sid, self.n = host, "00000000000000000000000000000000", 0
    def _rpc(self, method, params, timeout=30):
        self.n += 1
        body = {"jsonrpc": "2.0", "id": self.n, "method": method, "params": params}
        st, j = http_json("http://%s/ubus" % self.host, body, timeout)
        if st != 200: raise RuntimeError("the router answered HTTP %s" % st)
        if "error" in j: raise RuntimeError(j["error"].get("message", "error"))
        r = j.get("result") or [None]
        if r[0] != 0: raise PermissionError("ubus status %s" % r[0])
        return r[1] if len(r) > 1 else {}
    def login(self, password):
        r = self._rpc("call", [self.sid, "session", "login", {"username": "root", "password": password}])
        self.sid = r["ubus_rpc_session"]
    def call(self, obj, method, args=None, timeout=60):
        return self._rpc("call", [self.sid, obj, method, args or {}], timeout)
    def run(self, cmd, timeout=120):
        r = self.call("file", "exec", {"command": "/bin/sh", "params": ["-c", cmd]}, timeout)
        return r.get("code", 0), r.get("stdout", ""), r.get("stderr", "")
    def write(self, path, data):
        chunk = 24000
        for i in range(0, max(1, len(data)), chunk):
            self.call("file", "write", {"path": path, "data": base64.b64encode(data[i:i + chunk]).decode(), "base64": True,
                                        "append": i > 0, "mode": 0o600})
    def read(self, path):
        try: return self.call("file", "read", {"path": path}).get("data", "")
        except Exception: return ""

class Ssh:
    """SSH to the router as root. A freshly installed OpenWrt takes root with no password over SSH, while its web
    interface (ubus) may NOT run commands or write files there (rpcd only allows a few fixed paths: the first real
    install stopped with "ubus status 6"). Same methods as the old ubus class: run, write, read, call."""
    def __init__(self, host): self.host, self.t = host, None
    def login(self, password):
        import paramiko
        sock = socket.create_connection((self.host, 22), 10)
        t = paramiko.Transport(sock)
        t.start_client(timeout=20)
        t.get_remote_server_key()                    # first contact with a freshly installed router: nothing to compare with
        ok = False
        try:
            t.auth_none("root"); ok = t.is_authenticated()
        except paramiko.BadAuthenticationType: pass
        except paramiko.SSHException: pass
        if not ok and password:
            try: t.auth_password("root", password); ok = t.is_authenticated()
            except paramiko.AuthenticationException: pass
        if not ok:
            t.close(); raise PermissionError("the router did not accept the password")
        t.set_keepalive(10); self.t = t
    def run(self, cmd, timeout=120, data=None):
        ch = self.t.open_session(); ch.settimeout(timeout); ch.exec_command(cmd)
        if data is not None:
            ch.sendall(data); ch.shutdown_write()
        out, err, end = b"", b"", time.time() + timeout
        while True:
            if ch.recv_ready(): out += ch.recv(65536); continue
            if ch.recv_stderr_ready(): err += ch.recv_stderr(65536); continue
            if ch.exit_status_ready(): break
            if time.time() > end: ch.close(); raise RuntimeError("the router did not finish: " + cmd[:60])
            time.sleep(0.05)
        code = ch.recv_exit_status(); ch.close()
        return code, out.decode(errors="replace"), err.decode(errors="replace")
    def call(self, obj, method, args=None, timeout=60):
        code, out, err = self.run("ubus call %s %s %s" % (obj, method, shlex.quote(json.dumps(args or {}))), timeout)
        if code: raise RuntimeError("ubus %s %s: %s" % (obj, method, (err or out).strip()[:200]))
        return json.loads(out or "{}")
    def write(self, path, data):
        q = shlex.quote(path)
        code, out, err = self.run("cat > %s && chmod 600 %s" % (q, q), 300, data=data)
        if code: raise RuntimeError("could not write %s on the router: %s" % (path, (err or out).strip()[:200]))
    def read(self, path):
        try:
            code, out, _ = self.run("cat %s 2>/dev/null" % shlex.quote(path), 10)
            return out
        except Exception: return ""
    def close(self):
        try: self.t.close()
        except Exception: pass

def make_password():
    # 3 groups of 4, no look-alike characters: easy to read out and type, about 70 bits
    a = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return "-".join("".join(secrets.choice(a) for _ in range(4)) for _ in range(3))

# The website's pages sit at https://<site>/router/... (mikaelbhai.com) or at the root (baytaar.com): the first that answers.
def site_post(site, page, body, timeout=25):
    st, j = http_json("https://%s/router/%s" % (site, page), body, timeout)
    if st == 404 or (st == 200 and not isinstance(j, dict)) or (st != 200 and not j):
        st, j = http_json("https://%s/%s" % (site, page), body, timeout)
    return st, j

def port_open(host, port, t=2.0):
    try:
        with socket.create_connection((host, port), t): return True
    except OSError: return False

# ---------------------------------------------------------------------------------------------------------------------
class App(tk.Tk):
    STEPS = ["Your website account", "Router model", "OpenWrt", "Put OpenWrt on the router", "Settings", "Install", "Done"]

    def __init__(self):
        super().__init__()
        self.title(APP); self.geometry("900x640"); self.minsize(820, 600)
        self.configure(bg="#eef1f6")
        self.q = queue.Queue()
        self.state_ = {"site": DEFAULT_SITE, "key": "", "account": "", "model": None, "ow_ver": "", "image": "", "image_kind": "",
                       "router_pw_old": "", "ubus": None, "fw": None}
        self.dl_dir = os.path.join(os.path.expanduser("~"), "Downloads", "Baytaar Installer")
        os.makedirs(self.dl_dir, exist_ok=True)
        self._style()
        side = tk.Frame(self, bg="#0f172a", width=230); side.pack(side="left", fill="y"); side.pack_propagate(False)
        tk.Label(side, text="Baytaar", fg="white", bg="#0f172a", font=("Segoe UI Semibold", 18)).pack(anchor="w", padx=20, pady=(22, 0))
        tk.Label(side, text="Router installer " + VERSION, fg="#94a3b8", bg="#0f172a", font=("Segoe UI", 9)).pack(anchor="w", padx=20, pady=(0, 20))
        self.step_lbls = []
        for i, s in enumerate(self.STEPS):
            l = tk.Label(side, text="%d  %s" % (i + 1, s), fg="#94a3b8", bg="#0f172a", font=("Segoe UI", 10), anchor="w")
            l.pack(fill="x", padx=20, pady=5); self.step_lbls.append(l)
        main = tk.Frame(self, bg="#eef1f6"); main.pack(side="left", fill="both", expand=True)
        # the Back / Next bar is packed FIRST, at the bottom: it keeps its place however tall a page grows
        # (with More options open, the Settings page used to push it off the window for good)
        nav = tk.Frame(main, bg="#eef1f6"); nav.pack(side="bottom", fill="x", padx=22, pady=(0, 18))
        self.body = tk.Frame(main, bg="white", highlightthickness=1, highlightbackground="#d7dce5")
        self.body.pack(fill="both", expand=True, padx=22, pady=(22, 10))
        # the page itself scrolls when it is taller than the window (scroll bar, mouse wheel)
        self.canvas = tk.Canvas(self.body, bg="white", highlightthickness=0, bd=0)
        self.vsb = ttk.Scrollbar(self.body, orient="vertical", command=self.canvas.yview)
        self.canvas.configure(yscrollcommand=self.vsb.set)
        self.canvas.pack(side="left", fill="both", expand=True)
        self.inner = tk.Frame(self.canvas, bg="white")
        self._win = self.canvas.create_window((0, 0), window=self.inner, anchor="nw")
        self._fit_h = None
        self.inner.bind("<Configure>", lambda e: self._fit())
        self.canvas.bind("<Configure>", lambda e: (self.canvas.itemconfigure(self._win, width=e.width), self._fit()))
        self.bind_all("<MouseWheel>", self._wheel)
        self.back_b = ttk.Button(nav, text="Back", command=self.back); self.back_b.pack(side="left")
        self.next_b = ttk.Button(nav, text="Next", style="Primary.TButton", command=self.next); self.next_b.pack(side="right")
        self.page = 0
        self.after(100, self._pump)
        self.show(0)

    def _style(self):
        s = ttk.Style(self)
        try: s.theme_use("vista")
        except tk.TclError: pass
        s.configure("TLabel", font=("Segoe UI", 10), background="white")
        s.configure("H.TLabel", font=("Segoe UI Semibold", 16), background="white")
        s.configure("Sub.TLabel", font=("Segoe UI", 10), foreground="#475569", background="white")
        s.configure("Bad.TLabel", font=("Segoe UI", 10), foreground="#b91c1c", background="white")
        s.configure("Ok.TLabel", font=("Segoe UI", 10), foreground="#047857", background="white")
        s.configure("TRadiobutton", background="white", font=("Segoe UI", 10))
        s.configure("TCheckbutton", background="white", font=("Segoe UI", 10))
        s.configure("Primary.TButton", font=("Segoe UI Semibold", 10))

    # ---- plumbing -----------------------------------------------------------------------------------------------
    def _pump(self):
        while True:
            try: fn = self.q.get_nowait()
            except queue.Empty: break
            try: fn()
            except tk.TclError: pass          # an update for a page that is no longer shown: drop it, keep the queue going
        try: self._fit()                      # a page that grew or shrank (More options, a mode, an error line) is re-measured
        except Exception: pass
        self.after(100, self._pump)
    def ui(self, fn): self.q.put(fn)
    def bg(self, fn): threading.Thread(target=fn, daemon=True).start()

    def _fit(self):
        # the page is at least as tall as the visible area (pages lay out with expand / bottom), taller when needed
        req, vis = self.inner.winfo_reqheight(), max(1, self.canvas.winfo_height())
        h = max(req, vis)
        if h != self._fit_h:
            self._fit_h = h; self.canvas.itemconfigure(self._win, height=h)
        self.canvas.configure(scrollregion=(0, 0, self.canvas.winfo_width(), h))
        if req > vis + 2:
            if not self.vsb.winfo_ismapped(): self.vsb.pack(side="right", fill="y", before=self.canvas)
        elif self.vsb.winfo_ismapped():
            self.vsb.pack_forget(); self.canvas.yview_moveto(0)

    def _wheel(self, e):
        if self.vsb.winfo_ismapped(): self.canvas.yview_scroll(int(-e.delta / 120), "units")

    def clear(self):
        for w in self.inner.winfo_children(): w.destroy()
        self._fit_h = None; self.canvas.yview_moveto(0)
        f = tk.Frame(self.inner, bg="white"); f.pack(fill="both", expand=True, padx=26, pady=22)
        return f

    def head(self, f, title, sub=None):
        ttk.Label(f, text=title, style="H.TLabel").pack(anchor="w")
        if sub: ttk.Label(f, text=sub, style="Sub.TLabel", wraplength=470, justify="left").pack(anchor="w", pady=(4, 14))

    def field(self, f, label, var, show=None, width=44):
        r = tk.Frame(f, bg="white"); r.pack(anchor="w", fill="x", pady=4)
        ttk.Label(r, text=label, width=24).pack(side="left")
        e = ttk.Entry(r, textvariable=var, width=width, show=show or ""); e.pack(side="left")
        return e

    def show(self, i):
        self.page = i
        for n, l in enumerate(self.step_lbls):
            l.configure(fg="white" if n == i else ("#64748b" if n > i else "#94a3b8"),
                        font=("Segoe UI Semibold", 10) if n == i else ("Segoe UI", 10))
        self.back_b.configure(state="normal" if 0 < i < 5 else "disabled")
        self.next_b.configure(text="Next", state="normal")
        [self.p_account, self.p_model, self.p_openwrt, self.p_flash, self.p_settings, self.p_install, self.p_done][i]()

    def back(self): self.show(self.page - 1)
    def next(self): getattr(self, "n%d" % self.page)()

    # ---- 1 account -----------------------------------------------------------------------------------------------
    def p_account(self):
        f = self.clear()
        self.head(f, "Your website account", "The router joins your account on the website when it is installed. "
                  "The easiest way: sign in with your browser. You can also paste an API key, or skip and connect the router later.")
        self.v_site = tk.StringVar(value=self.state_["site"]); self.v_key = tk.StringVar(value=self.state_["key"])
        self.field(f, "Website address", self.v_site)
        r = tk.Frame(f, bg="white"); r.pack(anchor="w", pady=(10, 4))
        self.signin_b = ttk.Button(r, text="Sign in with your browser", style="Primary.TButton", command=self.browser_signin)
        self.signin_b.pack(side="left")
        self.code_lbl = tk.Label(r, text="", bg="white", fg="#0f172a", font=("Consolas", 16, "bold")); self.code_lbl.pack(side="left", padx=14)
        ttk.Label(f, text="Or paste an API key (website, Add a router):", style="Sub.TLabel").pack(anchor="w", pady=(12, 0))
        self.field(f, "API key", self.v_key, width=50)
        self.v_skip = tk.BooleanVar(value=False)
        ttk.Checkbutton(f, text="Skip: install without joining a website", variable=self.v_skip).pack(anchor="w", pady=(10, 0))
        self.acc_msg = ttk.Label(f, text="", style="Sub.TLabel", wraplength=470); self.acc_msg.pack(anchor="w", pady=12)

    # Sign in with the browser: the website gives a short code, the browser opens the website where the person (signed
    # in) presses Connect after checking the code matches; this then receives a key valid 24 hours, once (link.php).
    def browser_signin(self):
        site = self.v_site.get().strip().replace("https://", "").replace("http://", "").strip("/") or DEFAULT_SITE
        self.signin_b.configure(state="disabled"); self.acc_msg.configure(text="Asking %s for a sign-in code..." % site, style="Sub.TLabel")
        self._link_gen = getattr(self, "_link_gen", 0) + 1; gen = self._link_gen
        def work():
            try:
                st, j = site_post(site, "link.php", {"action": "start"})
                if st != 200 or not j.get("ok"): raise RuntimeError(j.get("error") or "the website answered HTTP %s" % st)
                code, secret, url = j["code"], j["secret"], j["url"]
                self.ui(lambda: (self.code_lbl.configure(text=code),
                                 self.acc_msg.configure(text="Your browser opens %s. Sign in there, check it shows the code %s, and press Connect. Waiting..." % (site, code), style="Sub.TLabel")))
                webbrowser.open(url)
                t0 = time.time()
                while time.time() - t0 < 600 and gen == self._link_gen:
                    time.sleep(2)
                    st, p = site_post(site, "link.php", {"action": "poll", "secret": secret})
                    state = p.get("state")
                    if state == "approved" and p.get("key"):
                        self.state_.update(site=site, key=p["key"], account=p.get("account", ""))
                        self.ui(lambda: (self.v_key.set("(signed in with the browser)"), self.code_lbl.configure(text="✓", fg="#047857"),
                                         self.acc_msg.configure(text="Connected to account %s." % p.get("account", ""), style="Ok.TLabel"),
                                         self.after(900, lambda: self.page == 0 and self.show(1))))
                        return
                    if state == "expired": break
                if gen != self._link_gen: return       # pressed again, or left this page: a newer attempt owns the screen
                self.ui(lambda: (self.code_lbl.configure(text=""), self.signin_b.configure(state="normal"),
                                 self.acc_msg.configure(text="The sign-in code expired. Press the button again.", style="Bad.TLabel")))
            except Exception as e:
                err = str(e)
                self.ui(lambda: (self.signin_b.configure(state="normal"), self.acc_msg.configure(text="Could not sign in with %s: %s" % (site, err), style="Bad.TLabel")))
        self.bg(work)

    def n0(self):
        if self.v_skip.get():
            self.state_.update(site="", key="", account=""); return self.show(1)
        if self.v_key.get().startswith("(signed in") and self.state_.get("key"): return self.show(1)   # already linked by the browser
        site = self.v_site.get().strip().replace("https://", "").replace("http://", "").strip("/")
        key = self.v_key.get().strip()
        if not site or not key: return self.acc_msg.configure(text="Enter both, or tick Skip.", style="Bad.TLabel")
        self.next_b.configure(state="disabled"); self.acc_msg.configure(text="Checking the key on the website...", style="Sub.TLabel")
        def work():
            try:
                st, j = site_post(site, "enroll.php", {"key": key, "check": True})
                if st == 200 and j.get("valid"):
                    self.state_.update(site=site, key=key, account=j.get("account", ""))
                    self.ui(lambda: (self.acc_msg.configure(text="Key accepted: account %s." % j.get("account", ""), style="Ok.TLabel"), self.after(700, lambda: self.show(1))))
                else:
                    msg = j.get("error") or "The website did not accept the key (HTTP %s)." % st
                    self.ui(lambda: (self.acc_msg.configure(text=msg, style="Bad.TLabel"), self.next_b.configure(state="normal")))
            except Exception as e:
                err = str(e)
                self.ui(lambda: (self.acc_msg.configure(text="Could not reach %s: %s" % (site, err), style="Bad.TLabel"), self.next_b.configure(state="normal")))
        self.bg(work)

    # ---- 2 model -------------------------------------------------------------------------------------------------
    # One search over every router OpenWrt supports (its own list, the release the website recommends); the models
    # tested with Baytaar are listed under it, and come first in the results. The OpenWrt Firmware Selector link is
    # optional: it shows the chosen model on openwrt.org.
    def p_model(self):
        f = self.clear()
        self.head(f, "Which router is it, exactly?", "Search for the model on the sticker under the router: the model and its "
                  "hardware version both matter. A wrong choice can make the router unusable.")
        self.v_model = tk.StringVar(value=(self.state_["model"] or {}).get("id", ""))
        r = tk.Frame(f, bg="white"); r.pack(anchor="w", fill="x")
        ttk.Label(r, text="Search:").pack(side="left")
        self.v_search = tk.StringVar(value=(self.state_["model"] or {}).get("title", "") if (self.state_["model"] or {}).get("generic") else "")
        e = ttk.Entry(r, textvariable=self.v_search, width=52); e.pack(side="left", padx=6); e.focus_set()
        self.v_search.trace_add("write", lambda *a: self._other_filter())
        self.other_hint = ttk.Label(f, text="Loading OpenWrt's list of routers...", style="Sub.TLabel", wraplength=560)
        self.other_hint.pack(anchor="w", pady=(4, 0))
        self.other_list = tk.Listbox(f, height=5, width=80, font=("Segoe UI", 10), activestyle="none", exportselection=False)
        self.other_list.pack(anchor="w", pady=(4, 0))
        self.other_list.bind("<<ListboxSelect>>", lambda ev: self._other_pick())
        self.owrt_link = tk.Label(f, text="", bg="white", fg="#1d4ed8", cursor="hand2", font=("Segoe UI", 10, "underline"))
        self.owrt_link.pack(anchor="w", pady=(6, 0))
        self.owrt_link.bind("<Button-1>", lambda ev: self._owrt_open())
        ttk.Label(f, text="Tested with Baytaar:", style="Sub.TLabel").pack(anchor="w", pady=(10, 2))
        for m in MODELS:
            box = tk.Frame(f, bg="white", highlightthickness=1, highlightbackground="#d7dce5"); box.pack(fill="x", pady=3)
            ttk.Radiobutton(box, text=m["title"], value=m["id"], variable=self.v_model, command=self._tested_pick).pack(anchor="w", padx=10, pady=(5, 0))
            ttk.Label(box, text=m["label"] + "  " + m["status"], style="Sub.TLabel", wraplength=470).pack(anchor="w", padx=34, pady=(0, 5))
        self.model_msg = ttk.Label(f, text="", style="Bad.TLabel", wraplength=560); self.model_msg.pack(anchor="w", pady=6, side="bottom")
        self._other_rows = []
        self._owrt_paint()
        self._load_overview()

    def _load_overview(self):
        if getattr(self, "_overview", None) is not None:
            self.other_hint.configure(text="%d routers OpenWrt supports. Type the brand and model, e.g. Archer C7 or Xiaomi AX3000T, then pick the exact version." % len(self._overview[1]))
            return self._other_filter()
        def work():
            try:
                ver = FALLBACK_OPENWRT
                if self.state_["site"]:
                    try:
                        st, j = http_json("https://%s/router/fw/openwrt.json" % self.state_["site"])
                        if st == 200: ver = j.get("default") or ver
                    except Exception: pass
                st, ov = http_json("https://downloads.openwrt.org/releases/%s/.overview.json" % ver, timeout=60)
                rows = []
                for p in ov.get("profiles", []):
                    for t in p.get("titles", []):
                        title = " ".join(x for x in (t.get("vendor", ""), t.get("model", ""), t.get("variant", "")) if x) or t.get("title", "")
                        rows.append((title, p["id"], p["target"]))
                tested = {m["id"] for m in MODELS}
                rows.sort(key=lambda x: (x[1] not in tested, x[0].lower()))
                self._overview = (ver, rows)
                self.ui(self._load_overview)
            except Exception as ex:
                err = str(ex)
                self.ui(lambda: self.other_hint.configure(text="Could not load OpenWrt's list (%s). Pick a tested model below, or use the link." % err))
        self.bg(work)

    def _other_filter(self):
        if getattr(self, "_overview", None) is None: return
        q = [w for w in self.v_search.get().lower().replace("-", " ").replace("(", " ").replace(")", " ").split() if w]
        rows = [r for r in self._overview[1] if all(w in (r[0] + " " + r[1]).lower().replace("-", " ") for w in q)] if q else []
        self._other_rows = rows[:200]
        tested = {m["id"] for m in MODELS}
        self.other_list.delete(0, "end")
        for r in self._other_rows:
            self.other_list.insert("end", "%s     (%s)%s" % (r[0], r[1], "   tested with Baytaar" if r[1] in tested else ""))
        if q and not rows: self.other_hint.configure(text="No router matches. Try fewer words, e.g. only the model number.")
        elif q: self.other_hint.configure(text="%d match%s. Click the exact model and version." % (len(rows), "" if len(rows) == 1 else "es"))
        self._owrt_paint()

    def _other_pick(self):
        sel = self.other_list.curselection()
        if not sel: return
        pid = self._other_rows[sel[0]][1]
        self.v_model.set(pid if any(m["id"] == pid for m in MODELS) else "other")
        self.model_msg.configure(text=""); self._owrt_paint()

    def _tested_pick(self):
        self.other_list.selection_clear(0, "end"); self.model_msg.configure(text=""); self._owrt_paint()

    def _owrt_choice(self):
        # (title, profile id, target) of what is chosen now, or None
        sel = self.other_list.curselection() if hasattr(self, "other_list") else ()
        if sel: return self._other_rows[sel[0]]
        m = next((x for x in MODELS if x["id"] == self.v_model.get()), None)
        return (m["title"], m["id"], m["target"]) if m else None

    def _owrt_paint(self):
        c = self._owrt_choice()
        self.owrt_link.configure(text=("See the %s on OpenWrt's Firmware Selector (optional)" % c[0]) if c
                                 else "Open OpenWrt's Firmware Selector to look a router up (optional)")

    def _owrt_open(self):
        c = self._owrt_choice()
        ver = self._overview[0] if getattr(self, "_overview", None) else FALLBACK_OPENWRT
        url = "https://firmware-selector.openwrt.org/"
        if c: url += "?" + urllib.parse.urlencode({"version": ver, "target": c[2], "id": c[1]})
        webbrowser.open(url)

    def n1(self):
        sel = self.other_list.curselection() if hasattr(self, "other_list") else ()
        v = self.v_model.get()
        if sel and v == "other":
            title, pid, target = self._other_rows[sel[0]]
            self.state_["model"] = {"id": pid, "title": title, "board": "", "target": target, "stock": "generic", "usb": False, "generic": True,
                                    "status": "Supported by OpenWrt; not tested with the Baytaar software yet."}
            return self.show(2)
        m = next((x for x in MODELS if x["id"] == v), None)
        if not m: return self.model_msg.configure(text="Search for the router and click its exact model and version, or pick a tested one.")
        self.state_["model"] = m; self.show(2)

    # ---- 3 OpenWrt ---------------------------------------------------------------------------------------------------
    def p_openwrt(self):
        f = self.clear(); m = self.state_["model"]
        self.head(f, "OpenWrt for the %s" % m["title"], "OpenWrt is the open router system the Baytaar software runs on. "
                  "The installer gets the version recommended for this model, from openwrt.org, and checks it against OpenWrt's own checksum.")
        self.v_now = tk.StringVar(value="stock")
        ttk.Label(f, text="What is on the router now?").pack(anchor="w", pady=(4, 2))
        ttk.Radiobutton(f, text="Its original %s software" % {"linksys": "Linksys", "tplink": "TP-Link"}.get(m["stock"], "maker's"), value="stock", variable=self.v_now).pack(anchor="w")
        if m.get("generic"):
            ttk.Label(f, text="Some routers need a special first step to get OpenWrt on. The installer opens OpenWrt's page for this model after the download: follow it if the maker's update page refuses the file.",
                      style="Sub.TLabel", wraplength=470).pack(anchor="w", pady=(2, 6))
        ttk.Radiobutton(f, text="OpenWrt already (it will be replaced with a clean copy)", value="openwrt", variable=self.v_now).pack(anchor="w")
        ttk.Radiobutton(f, text="OpenWrt %s already, freshly installed: skip this step" % FALLBACK_OPENWRT, value="skip", variable=self.v_now).pack(anchor="w")
        self.pb = ttk.Progressbar(f, length=520, mode="determinate"); self.pb.pack(anchor="w", pady=(18, 4))
        self.ow_msg = ttk.Label(f, text="", style="Sub.TLabel", wraplength=470); self.ow_msg.pack(anchor="w")
        self.next_b.configure(text="Download")

    def n2(self):
        m = self.state_["model"]; now = self.v_now.get()
        if now == "skip": self.state_.update(image="", image_kind="skip"); return self.show(4)
        kind = "factory" if now == "stock" else "sysupgrade"
        self.next_b.configure(state="disabled")
        def work():
            try:
                ver = ""
                if self.state_["site"]:
                    st, j = http_json("https://%s/router/fw/openwrt.json" % self.state_["site"])
                    if st == 200: ver = (j.get("models") or {}).get(m["id"]) or j.get("default", "")
                if not ver:
                    st, j = http_json("https://downloads.openwrt.org/.versions.json"); ver = FALLBACK_OPENWRT
                base = "https://downloads.openwrt.org/releases/%s/targets/%s/" % (ver, m["target"])
                self.ui(lambda: self.ow_msg.configure(text="Looking up OpenWrt %s for this model..." % ver))
                st, prof = http_json(base + "profiles.json")
                p = (prof.get("profiles") or {}).get(m["id"])
                if st != 200 or not p: raise RuntimeError("OpenWrt %s has no image for this model." % ver)
                boards = p.get("supported_devices") or ([m["board"]] if m["board"] else [])
                if m["board"] and m["board"] not in boards: raise RuntimeError("OpenWrt's image does not list this board.")
                m["boards"] = boards                                  # the router must report one of these
                img = next((i for i in p["images"] if i["type"] == kind), None)
                if not img and kind == "factory":
                    raise RuntimeError("OpenWrt has no ready-to-upload file for this model's original software: it needs a special first step. "
                                       "See https://openwrt.org/toh/start for this model; once it runs OpenWrt, choose 'OpenWrt already'.")
                if not img: raise RuntimeError("No %s image for this model." % kind)
                dest = os.path.join(self.dl_dir, img["name"])
                if os.path.exists(dest) and hashlib.sha256(open(dest, "rb").read()).hexdigest() == img["sha256"]:
                    pass
                else:
                    self.ui(lambda: self.ow_msg.configure(text="Downloading %s ..." % img["name"]))
                    download(base + img["name"], dest, img["sha256"], lambda x: self.ui(lambda: self.pb.configure(value=x * 100)))
                self.state_.update(ow_ver=ver, image=dest, image_kind=now)
                self.ui(lambda: (self.pb.configure(value=100), self.ow_msg.configure(text="OpenWrt %s downloaded and checked: %s" % (ver, dest), style="Ok.TLabel"),
                                 self.after(900, lambda: self.show(3))))
            except Exception as e:
                err = str(e)
                self.ui(lambda: (self.ow_msg.configure(text=err, style="Bad.TLabel"), self.next_b.configure(state="normal")))
        self.bg(work)

    # ---- 4 flash -------------------------------------------------------------------------------------------------------
    def p_flash(self):
        f = self.clear(); m = self.state_["model"]
        steps = FLASH_STEPS["openwrt" if self.state_["image_kind"] == "openwrt" else m["stock"]]
        if m.get("generic") and self.state_["image_kind"] != "openwrt": steps = FLASH_STEPS["generic"]
        self.head(f, "Put OpenWrt on the router", "Follow these steps, then press Next. The installer waits for the router to come back with OpenWrt.")
        for i, s in enumerate(steps):
            ttk.Label(f, text="%d.  %s" % (i + 1, s), wraplength=470, justify="left").pack(anchor="w", pady=3)
        r = tk.Frame(f, bg="white"); r.pack(anchor="w", pady=10)
        ttk.Label(r, text="File:").pack(side="left")
        e = ttk.Entry(r, width=62); e.insert(0, self.state_["image"]); e.configure(state="readonly"); e.pack(side="left", padx=6)
        b = tk.Frame(f, bg="white"); b.pack(anchor="w")
        url = "http://192.168.1.1" if m["stock"] in ("linksys", "generic") or self.state_["image_kind"] == "openwrt" else "http://tplinkwifi.net"
        ttk.Button(b, text="Open the router page", command=lambda: webbrowser.open(url)).pack(side="left")
        if m.get("generic"):
            q = urllib.parse.quote(m["title"])
            ttk.Button(b, text="OpenWrt's page for this model", command=lambda: webbrowser.open("https://openwrt.org/start?do=search&q=" + q)).pack(side="left", padx=(8, 0))
        ttk.Button(b, text="Show the file", command=lambda: subprocess.Popen(["explorer", "/select,", self.state_["image"]])).pack(side="left", padx=8)
        ttk.Label(f, text="If something goes wrong: unplug the router's power, plug it back in and hold the Reset button while it starts; "
                  "OpenWrt then starts in safe mode at 192.168.1.1.", style="Sub.TLabel", wraplength=470).pack(anchor="w", pady=(14, 0))
        self.next_b.configure(text="It is updating: wait for it")

    def n3(self): self.show(4)
    def n5(self): self.show(6)          # install finished: on to Done (was missing, so Next did nothing)

    # ---- 5 settings ------------------------------------------------------------------------------------------------------
    # Only the Wi-Fi is asked. Everything else has a working default: the internet port gets its address by itself
    # (DHCP, from the modem or the router above), the router gets a name and a strong password of its own (shown at the
    # end, to keep), Wi-Fi country US, one internet line. "More options" opens the rest for whoever needs it.
    def p_settings(self):
        f = self.clear()
        self.head(f, "Your Wi-Fi", "Choose the name and password people will use to connect. Everything else is set up for you.")
        old = getattr(self, "v", None)
        keep = lambda k, d: old[k].get() if old and k in old else d
        self.v = {k: tk.StringVar(value=keep(k, d)) for k, d in [
            ("name", "Baytaar-%04X" % secrets.randbelow(0x10000)), ("pw", getattr(self, "made_pw", None) or self._made_pw()),
            ("ssid", "Baytaar"), ("wkey", ""), ("wan", "dhcp"), ("ip", ""), ("mask", "255.255.255.0"), ("gw", ""),
            ("dns", "1.1.1.1 8.8.8.8"), ("puser", ""), ("ppass", ""), ("lan", "192.168.20.1"), ("old", "")]}
        self.v_l2 = tk.BooleanVar(value=bool(getattr(self, "v_l2", None) and self.v_l2.get()))
        self.v_l3 = tk.BooleanVar(value=bool(getattr(self, "v_l3", None) and self.v_l3.get()))
        self.field(f, "Wi-Fi name", self.v["ssid"])
        self.field(f, "Wi-Fi password", self.v["wkey"])
        ttk.Label(f, text="At least 8 characters.", style="Sub.TLabel").pack(anchor="w", padx=(0, 0))
        self.v_mode = tk.StringVar(value=(getattr(self, "v_mode", None) and self.v_mode.get()) or "router2")
        ttk.Label(f, text="How will it be used?").pack(anchor="w", pady=(14, 2))
        ttk.Radiobutton(f, text="Mode 2: behind another router", value="router2", variable=self.v_mode, command=self._draw_lines).pack(anchor="w")
        ttk.Label(f, text="Its internet port goes into a LAN port of your main router (or a modem). It gives its own Wi-Fi and "
                          "follows the main router's rules.", style="Sub.TLabel", wraplength=450).pack(anchor="w", padx=(22, 0))
        ttk.Radiobutton(f, text="Mode 1: main router", value="router", variable=self.v_mode, command=self._draw_lines).pack(anchor="w", pady=(6, 0))
        ttk.Label(f, text="It takes the internet lines itself and switches between them when one fails.",
                  style="Sub.TLabel", wraplength=450).pack(anchor="w", padx=(22, 0))
        self.linebox = tk.Frame(f, bg="white"); self.linebox.pack(anchor="w", fill="x", padx=(22, 0))
        self._draw_lines()
        ttk.Label(f, text="The internet port gets its connection by itself (automatic, DHCP).", style="Sub.TLabel",
                  wraplength=470).pack(anchor="w", pady=(10, 0))
        self.more_open = getattr(self, "more_open", False) or self.state_["image_kind"] in ("openwrt",)
        self.more_b = ttk.Button(f, text="", command=self._toggle_more); self.more_b.pack(anchor="w", pady=(12, 0))
        self.morebox = tk.Frame(f, bg="white"); self.morebox.pack(anchor="w", fill="x")
        self.set_msg = ttk.Label(f, text="", style="Bad.TLabel", wraplength=470); self.set_msg.pack(anchor="w", pady=6)
        self._draw_more()
        self.next_b.configure(text="Install")

    def _draw_lines(self):
        for w in self.linebox.winfo_children(): w.destroy()
        if self.v_mode.get() != "router": return
        ttk.Checkbutton(self.linebox, text="A second internet line, on LAN port 1", variable=self.v_l2).pack(anchor="w", pady=(4, 0))
        ttk.Checkbutton(self.linebox, text="A third internet line, on LAN port 2", variable=self.v_l3).pack(anchor="w")

    def _made_pw(self):
        self.made_pw = make_password(); return self.made_pw

    def _toggle_more(self):
        self.more_open = not self.more_open; self._draw_more()

    def _draw_more(self):
        for w in self.morebox.winfo_children(): w.destroy()
        self.more_b.configure(text=("Fewer options" if self.more_open else "More options (router name and password, internet type, address)"))
        if not self.more_open: return
        f = self.morebox
        self.field(f, "Router name", self.v["name"])
        self.field(f, "Router password", self.v["pw"])
        ttk.Label(f, text="Made for you; it is shown again at the end so you can keep it. At least 10 characters if you change it.",
                  style="Sub.TLabel", wraplength=470).pack(anchor="w")
        ttk.Label(f, text="Internet port:").pack(anchor="w", pady=(10, 2))
        r = tk.Frame(f, bg="white"); r.pack(anchor="w")
        for t, v in [("Automatic (most connections)", "dhcp"), ("Fixed address", "static"), ("PPPoE (username and password)", "pppoe")]:
            ttk.Radiobutton(r, text=t, value=v, variable=self.v["wan"], command=self._wan_fields).pack(anchor="w")
        self.wanbox = tk.Frame(f, bg="white"); self.wanbox.pack(anchor="w", fill="x")
        self._wan_fields()
        self.field(f, "Router address", self.v["lan"], width=18)
        if self.state_["image_kind"] in ("openwrt", "skip"):
            self.field(f, "Current OpenWrt password", self.v["old"], show="*")
            ttk.Label(f, text="(empty for a freshly installed OpenWrt)", style="Sub.TLabel").pack(anchor="w")

    def _wan_fields(self):
        for w in self.wanbox.winfo_children(): w.destroy()
        if self.v["wan"].get() == "static":
            self.field(self.wanbox, "Address", self.v["ip"], width=18); self.field(self.wanbox, "Netmask", self.v["mask"], width=18)
            self.field(self.wanbox, "Gateway", self.v["gw"], width=18); self.field(self.wanbox, "DNS servers", self.v["dns"], width=30)
        elif self.v["wan"].get() == "pppoe":
            self.field(self.wanbox, "PPPoE username", self.v["puser"]); self.field(self.wanbox, "PPPoE password", self.v["ppass"], show="*")

    def _ipv4(self, s): return re.fullmatch(r"(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}", s or "") is not None

    def n4(self):
        g = {k: v.get().strip() for k, v in self.v.items()}
        err, more = None, False
        if not g["ssid"] or len(g["ssid"]) > 32: err = "Give the Wi-Fi a name (up to 32 characters)."
        elif not 8 <= len(g["wkey"]) <= 63: err = "The Wi-Fi password needs 8 to 63 characters."
        elif not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,30}", g["name"]): err, more = "Router name: letters, digits and - only.", True
        elif len(g["pw"]) < 10: err, more = "The router password needs at least 10 characters.", True
        elif g["wan"] == "static" and not (self._ipv4(g["ip"]) and self._ipv4(g["mask"]) and self._ipv4(g["gw"])): err, more = "Fill in the fixed address, netmask and gateway.", True
        elif g["wan"] == "pppoe" and not (g["puser"] and g["ppass"]): err, more = "Fill in the PPPoE username and password.", True
        elif not self._ipv4(g["lan"]) or not g["lan"].endswith(".1"): err, more = "Router address: something like 192.168.20.1.", True
        if err:
            if more and not self.more_open: self.more_open = True; self._draw_more()
            return self.set_msg.configure(text=err)
        g["mode"] = self.v_mode.get()
        g["l2"] = g["mode"] == "router" and self.v_l2.get(); g["l3"] = g["mode"] == "router" and self.v_l3.get()
        g["country"] = WIFI_COUNTRY
        g["pw_made"] = g["pw"] == getattr(self, "made_pw", None)        # kept the made-up one: the panel asks for their own
        self.state_["settings"] = g
        self.show(5)

    # ---- 6 install ---------------------------------------------------------------------------------------------------
    def p_install(self):
        f = self.clear()
        self.head(f, "Installing", "Leave the cable in and the router on. This takes about 10 minutes; the router restarts at the end.")
        self.steps_v = ttk.Label(f, text="", font=("Segoe UI Semibold", 11)); self.steps_v.pack(anchor="w", pady=(0, 6))
        self.pb2 = ttk.Progressbar(f, length=560, mode="determinate", maximum=14); self.pb2.pack(anchor="w")
        self.logbox = tk.Text(f, height=18, width=86, font=("Consolas", 9), bg="#0f172a", fg="#e2e8f0", relief="flat"); self.logbox.pack(anchor="w", pady=10, fill="both", expand=True)
        self.next_b.configure(state="disabled", text="Installing...")
        self.bg(self.install)

    def log(self, s): self.ui(lambda: (self.logbox.insert("end", s + "\n"), self.logbox.see("end")))
    def phase(self, n, s): self.ui(lambda: (self.pb2.configure(value=n), self.steps_v.configure(text=s)))

    def install(self):
        try: self._install()
        except Exception as e:
            err = str(e)
            self.log("STOPPED: %s" % err)
            self.ui(lambda: (self.steps_v.configure(text="Stopped: %s" % err), self.next_b.configure(state="normal", text="Back to settings", command=lambda: (self.next_b.configure(command=self.next), self.show(4)))))

    def _find_openwrt(self, password):
        self.phase(1, "Waiting for the router with OpenWrt at %s" % OPENWRT_IP)
        t0 = time.time()
        while time.time() - t0 < 900:
            if port_open(OPENWRT_IP, 22):
                u = Ssh(OPENWRT_IP)
                try:
                    u.login(password); return u
                except PermissionError:
                    raise RuntimeError("The router at %s did not accept the password. Enter its current OpenWrt password in Settings (More options)." % OPENWRT_IP)
                except Exception as e:
                    self.log("Not ready yet (%s), trying again..." % str(e)[:80])
            time.sleep(4)
        raise RuntimeError("No OpenWrt router appeared at %s in 15 minutes. Is the cable in a LAN port, and did the update finish?" % OPENWRT_IP)

    def _install(self):
        m, g = self.state_["model"], self.state_["settings"]
        # 1. the router
        u = self._find_openwrt(g.get("old", ""))
        board = (u.call("system", "board") or {})
        bn, rel = board.get("board_name", "?"), (board.get("release") or {}).get("version", "?")
        self.log("Found OpenWrt %s on %s." % (rel, bn))
        boards = m.get("boards") or ([m["board"]] if m["board"] else [])
        if boards and bn not in boards: raise RuntimeError("This router reports '%s', not the %s you chose. Nothing was changed." % (bn, m["title"]))
        if not rel.startswith(("25.", "26.")): raise RuntimeError("OpenWrt %s is too old for the Baytaar software; put OpenWrt %s on it first." % (rel, self.state_["ow_ver"] or FALLBACK_OPENWRT))
        code, out, _ = u.run("df -k /overlay | awk 'NR==2{print $4}'")
        self.log("Free storage: %s KB." % out.strip())
        # 2. the Baytaar software, from the website (or the default website when skipped)
        self.phase(2, "Getting the Baytaar software")
        # always the tested bundle the routers upgrade from (an account's own website may carry an older copy)
        site = SOFTWARE_SITE
        st, vj = http_json("https://%s/router/fw/version.json" % site)
        if st != 200 or not vj.get("sha256"): raise RuntimeError("Could not read the software version from %s." % site)
        fwp = os.path.join(self.dl_dir, "baytaar-fw-%s.tar.gz" % vj["version"])
        download("https://%s/router/fw/baytaar-fw.tar.gz" % site, fwp, vj["sha256"])
        self.log("Baytaar software %s downloaded and checked." % vj["version"])
        # 3. settings file for the stage scripts
        self.phase(3, "Writing the settings")
        env = self._mwan_env(m, g)
        ienv = "\n".join("%s=%s" % (k, sh_q(v)) for k, v in [("WEB_SITE", self.state_["site"]), ("WEB_KEY", self.state_["key"]),
                       ("ROUTER_PASSWORD", g["pw"]), ("ROUTER_NAME", g["name"]), ("FW_VERSION", vj["version"]),
                       ("MODE", g.get("mode", "router")), ("LAN_IP", g["lan"]), ("PW_CHOOSE", "1" if g.get("pw_made") else "0"),
                       ("LINES", 1 + int(bool(g["l2"])) + int(bool(g["l3"] and g["l2"])))]) + "\n"
        u.run("rm -rf /tmp/baytaar-install; mkdir -p /tmp/baytaar-install/config")
        for fn in sorted(os.listdir(res("config"))):
            if fn.endswith(".sh"):
                u.write("/tmp/baytaar-install/config/" + fn, open(os.path.join(res("config"), fn), "rb").read().replace(b"\r\n", b"\n"))
        u.write("/tmp/baytaar-install/config/mwan.env", env.encode())
        u.write("/tmp/baytaar-install/install.env", ienv.encode())
        u.write("/tmp/baytaar-install/run.sh", open(res("router_runner.sh"), "rb").read().replace(b"\r\n", b"\n"))
        self.phase(4, "Sending the software to the router")
        u.write("/tmp/baytaar-install/fw.tar.gz", open(fwp, "rb").read())
        code, out, err = u.run("cd /tmp/baytaar-install && md5sum fw.tar.gz | cut -d' ' -f1")
        if out.strip() != hashlib.md5(open(fwp, "rb").read()).hexdigest(): raise RuntimeError("The software did not arrive intact on the router.")
        # 4. start the router-side run, detached
        # OpenWrt 25.12 has no nohup: start-stop-daemon -b (or setsid) runs it in its own session, so it lives on when
        # this connection closes (and when the network step cuts it)
        u.run("cd /tmp/baytaar-install && rm -f status log; "
              "if command -v start-stop-daemon >/dev/null; then start-stop-daemon -S -b -m -p /tmp/baytaar-install/run.pid -x /bin/sh -- /tmp/baytaar-install/run.sh; "
              "elif command -v setsid >/dev/null; then setsid sh run.sh </dev/null >/dev/null 2>&1 & "
              "else (nohup sh run.sh </dev/null >/dev/null 2>&1 &); fi; sleep 2; echo started")
        t_start = time.time()
        while not u.read("/tmp/baytaar-install/status").strip():
            if time.time() - t_start > 20:
                raise RuntimeError("The install did not start on the router (no progress after 20 s). Nothing was changed; press Install again.")
            time.sleep(2)
        self.log("Installing on the router...")
        names = ["internet", "packages", "software", "network", "firewall", "dhcp", "wifi", "lines", "mode", "website", "password", "done"]
        words = {"internet": "Checking the router's internet", "packages": "Installing packages (a few minutes)", "software": "Installing the Baytaar software",
                 "website": "Joining your website account", "network": "Network settings (the connection drops here, that is expected)",
                 "firewall": "Firewall", "dhcp": "Addresses and names", "wifi": "Wi-Fi", "lines": "Internet lines and failover",
                 "mode": "Mode 2: behind the main router (checking its internet)",
                 "password": "Router password", "done": "Finished: the router restarts"}
        last, lost_at, t0 = "", None, time.time()
        new_ip = g["lan"]
        while time.time() - t0 < 1800:
            s = ""
            # while LuCI's interface is up, read the router's status file; the Baytaar panel replaces LuCI when the
            # software is installed, and from then on publishes the status itself (old address first, new one after
            # the network step)
            if u is not None:
                s = u.read("/tmp/baytaar-install/status").strip()
                if not s and last in ("software", "website", "network"): u = None
            if not s:
                for host in (OPENWRT_IP, new_ip):
                    try:
                        with urllib.request.urlopen("http://%s:8080/install-status.txt?t=%d" % (host, time.time()), timeout=4) as r:
                            s = r.read().decode(errors="replace").strip()
                        if s: lost_at = None; break
                    except Exception: pass
            if not s:
                if lost_at is None: lost_at = time.time(); self.log("Waiting for the router (it may be moving to %s)..." % new_ip)
                if time.time() - lost_at > 60 and not getattr(self, "_renewed", False):
                    self._renewed = True; subprocess.run(["ipconfig", "/renew"], capture_output=True, timeout=90, creationflags=0x08000000)
                    self.log("Asked Windows for a new address.")
            first = s.split("\n")[0] if s else ""
            if first and first != last:
                last = first
                if first.startswith("failed:"): raise RuntimeError("On the router: " + first[7:].strip())
                if first in names: self.phase(4 + names.index(first) if first != "done" else 14, words.get(first, first)); self.log(words.get(first, first))
                if "mode=" in s: self.state_["mode_result"] = [x[5:] for x in s.split("\n") if x.startswith("mode=")][-1]
                if "website=joined" in s: self.state_["joined"] = True
                wf = [x[len("website=failed:"):].strip() for x in s.split("\n") if x.startswith("website=failed")]
                if wf: self.state_["join_reason"] = wf[-1]
                if "website=retrying" in s: self.state_["join_retrying"] = True
                if first == "done": break
            time.sleep(3)
        else:
            raise RuntimeError("The install did not finish in 30 minutes. The log is on the router at /tmp/baytaar-install/log.")
        self.log("The router is restarting at http://%s:8080 ..." % new_ip)
        t1 = time.time()
        while time.time() - t1 < 300 and not port_open(new_ip, 8080): time.sleep(5)
        self.state_["new_ip"] = new_ip
        self.ui(lambda: (self.next_b.configure(state="normal", text="Next"), self.steps_v.configure(text="Installed."), self.after(1500, lambda: self.show(6))))

    def _mwan_env(self, m, g):
        txt = open(res(os.path.join("config", "mwan.env.example")), encoding="utf-8").read().replace("\r\n", "\n")
        ports = ["lan1", "lan2", "lan3", "lan4"]
        w2 = "lan1" if g["l2"] else ""; w3 = ("lan2" if g["l3"] else "")
        if g["l3"] and not g["l2"]: w2, w3 = "lan1", ""          # a third line only makes sense with a second one
        lan = [p for p in ports if p not in (w2, w3)]
        set_ = {"PORT_WAN1": "wan", "PORT_WAN2": w2, "PORT_WAN3": w3, "PORTS_LAN": " ".join(lan),
                "WAN1_PROTO": g["wan"], "WAN1_IPADDR": g["ip"], "WAN1_NETMASK": g["mask"], "WAN1_GATEWAY": g["gw"], "WAN1_DNS": g["dns"] or "1.1.1.1 8.8.8.8",
                "WAN1_PPPOE_USER": g["puser"], "WAN1_PPPOE_PASS": g["ppass"],
                "LAN_IPADDR": g["lan"], "LAN_NETMASK": "255.255.255.0",
                "WIFI_SSID_24": g["ssid"], "WIFI_SSID_5": g["ssid"], "WIFI_KEY": g["wkey"], "WIFI_COUNTRY": g["country"],
                "WIFI_GUEST_ENABLE": "0", "WAN2_ENABLED": "1" if w2 else "0", "WAN3_ENABLED": "1" if w3 else "0",
                "FEAT_SPEEDTEST": "1", "FEAT_DRIVES": "1" if m["usb"] else "0"}
        out, seen = [], set()
        for line in txt.split("\n"):
            mm = re.match(r"^([A-Z][A-Z0-9_]*)=", line)
            if mm and mm.group(1) in set_:
                out.append("%s=%s" % (mm.group(1), sh_q(set_[mm.group(1)]))); seen.add(mm.group(1))
            else: out.append(line)
        for k, v in set_.items():
            if k not in seen: out.append("%s=%s" % (k, sh_q(v)))
        return "\n".join(out) + "\n"

    # ---- 7 done --------------------------------------------------------------------------------------------------------
    def p_done(self):
        f = self.clear(); ip = self.state_.get("new_ip", "192.168.20.1")
        self.head(f, "Your router is ready", "It runs OpenWrt with the Baytaar software.")
        g = self.state_.get("settings") or {}
        mr = self.state_.get("mode_result", "")
        if g.get("mode") == "router2":
            ttk.Label(f, text=("Mode 2: it runs behind your main router." if mr.startswith("router2") else
                               "It could not switch to Mode 2 (%s), so it runs as a main router (Mode 1). You can switch it in the panel, Operating mode." % (mr or "no answer")),
                      style="Ok.TLabel" if mr.startswith("router2") else "Bad.TLabel", wraplength=470).pack(anchor="w", pady=4)
        ttk.Label(f, text="Panel: http://%s:8080" % ip).pack(anchor="w", pady=4)
        pw = g.get("pw", "")
        self.pw_kept = not pw
        if pw:
            box = tk.Frame(f, bg="#fef9c3", highlightthickness=2, highlightbackground="#eab308"); box.pack(anchor="w", fill="x", pady=8)
            tk.Label(box, text="Your router's admin password: copy it or save it now", bg="#fef9c3", fg="#713f12",
                     font=("Segoe UI Semibold", 11)).pack(anchor="w", padx=12, pady=(10, 0))
            tk.Label(box, text=("You sign in to the router's panel with it. At the first sign-in the panel asks you to choose your own."
                                if g.get("pw_made") else "You sign in to the router's panel with it."),
                     bg="#fef9c3", fg="#713f12", font=("Segoe UI", 9), wraplength=450, justify="left").pack(anchor="w", padx=12)
            row = tk.Frame(box, bg="#fef9c3"); row.pack(anchor="w", padx=12, pady=(6, 10))
            tk.Label(row, text=pw, bg="#fef9c3", fg="#0f172a", font=("Consolas", 18, "bold")).pack(side="left")
            self.kept_lbl = tk.Label(box, text="", bg="#fef9c3", fg="#047857", font=("Segoe UI", 9))
            def kept(how):
                self.pw_kept = True; self.kept_lbl.configure(text=how)
                self.next_b.configure(state="normal")
            def copy():
                self.clipboard_clear(); self.clipboard_append(pw); kept("Copied. Paste it somewhere safe (a note, your password manager).")
            def save():
                try:
                    from tkinter import filedialog
                    fn = filedialog.asksaveasfilename(title="Save the router password", defaultextension=".txt",
                                                      initialdir=os.path.join(os.path.expanduser("~"), "Documents"),
                                                      initialfile="Baytaar router %s.txt" % g.get("name", ""), filetypes=[("Text", "*.txt")])
                    if not fn: return
                    with open(fn, "w", encoding="utf-8") as fh:
                        fh.write("Baytaar router %s\nPanel: http://%s:8080\nAdmin password: %s\nWi-Fi: %s\n" % (g.get("name", ""), ip, pw, g.get("ssid", "")))
                    kept("Saved to %s" % fn)
                except Exception as e:
                    self.kept_lbl.configure(text="Could not save: %s" % e, fg="#b91c1c")
            ttk.Button(row, text="Copy", command=copy).pack(side="left", padx=(14, 6))
            ttk.Button(row, text="Save to a file", command=save).pack(side="left")
            self.kept_lbl.pack(anchor="w", padx=12, pady=(0, 8))
            ttk.Label(f, text="Wi-Fi: %s" % g.get("ssid", ""), style="Sub.TLabel").pack(anchor="w")
        if self.state_.get("site"):
            site = self.state_["site"]
            if self.state_.get("joined"):
                txt, sty = "It joined your account on %s; it shows up there within about a minute." % site, "Ok.TLabel"
            elif self.state_.get("join_retrying"):
                txt, sty = ("It could not join %s yet (%s). It keeps trying by itself every few minutes for 24 hours; "
                            "usually it shows up on the website within a few minutes." % (site, self.state_.get("join_reason", "no answer"))), "Sub.TLabel"
            else:
                txt, sty = ("It could not join %s (%s). Join it from the panel: Remote Access, Show QR code, and scan it with your phone."
                            % (site, self.state_.get("join_reason", "no answer"))), "Bad.TLabel"
            ttk.Label(f, text=txt, style=sty, wraplength=470).pack(anchor="w", pady=4)
        ttk.Label(f, text=("Its internet port goes into a LAN port of your main router." if g.get("mode") == "router2" else
                           "Plug each internet line into its port: the main line into the internet port" + (", the second into LAN port 1" if g.get("l2") else "") +
                           (", the third into LAN port 2" if g.get("l3") else "") + "."),
                  style="Sub.TLabel", wraplength=470).pack(anchor="w", pady=8)
        b = tk.Frame(f, bg="white"); b.pack(anchor="w", pady=10)
        ttk.Button(b, text="Open the panel", command=lambda: webbrowser.open("http://%s:8080" % ip)).pack(side="left")
        if self.state_.get("site"):
            ttk.Button(b, text="Open the website", command=lambda: webbrowser.open("https://%s/" % self.state_["site"])).pack(side="left", padx=8)
        self.next_b.configure(text="Close", command=self.destroy, state="normal" if self.pw_kept else "disabled")
        self.back_b.configure(state="disabled")

if __name__ == "__main__":
    App().mainloop()
