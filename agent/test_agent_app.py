"""The id4me-agent App: its manifest asks for contents, pull requests and workflows write and metadata read, nothing
that posts a status or a check or administers an organisation or a repository; its token is minted per repository from
the key in Infisical, which reaches openssl and infisical only on stdin, never an argument, a file or the output; git's
credential helper answers only for the id4me organisations; setup keeps those organisations on https through the
helper under a rewrite to ssh; and the check refuses an App that holds more, is owned elsewhere, or that a branch's
required status is pinned to. GitHub and infisical are local fakes; none reaches the network."""
import base64
import calendar
import contextlib
import http.server
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse
import urllib.request
from unittest import mock

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "agent_app.py")
TOKEN = "ghs_" + "t" * 36
APP_ID = 424242
INSTALLATION = 777


def load():
    sys.path.insert(0, os.path.dirname(SCRIPT))
    spec = importlib.util.spec_from_file_location("agent_app", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


app = load()


def put(path, text):
    with open(path, "w") as f:
        f.write(text)


def put_bytes(path, data):
    with open(path, "wb") as f:
        f.write(data)


def fetch_text(url):
    with urllib.request.urlopen(url) as r:
        return r.read().decode()


def get(path):
    with open(path) as f:
        return f.read()

FAKE_INFISICAL = r'''#!PY
import json, os, sys
def put(path, text):
    with open(path, "w") as f:
        f.write(text)
def get(path):
    with open(path) as f:
        return f.read()
d = os.environ["FAKE_STATE"]
with open(os.path.join(d, "infisical.argv"), "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\n")
a = [x for x in sys.argv[1:] if x != "--silent"]
store = os.path.join(d, "secrets")
os.makedirs(store, exist_ok=True)
if a[:3] == ["sm", "projects", "get"]:
    print(json.dumps([{"id": "p-1", "name": n} for n in os.listdir(os.path.join(d, "projects"))] if os.path.isdir(os.path.join(d, "projects")) else []))
elif a[:3] == ["sm", "projects", "create"]:
    os.makedirs(os.path.join(d, "projects", a[a.index("--name") + 1]), exist_ok=True)
    print(json.dumps({"id": "p-1"}))
elif a[:2] == ["secrets", "get"]:
    p = os.path.join(store, a[2])
    if not os.path.exists(p):
        sys.exit(1)
    sys.stdout.write(get(p))
elif a[:2] == ["secrets", "set"]:
    name, _, src = a[2].partition("=")
    if src != "@/dev/stdin":
        sys.exit(9)
    put(os.path.join(store, name), sys.stdin.read())
    print("secret set: ***")
else:
    sys.exit(2)
'''


class GitHub(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, pub, pem):
        super().__init__(("127.0.0.1", 0), Handler)
        self.pub, self.pem, self.calls, self.permissions_out, self.repos_out = pub, pem, [], None, None
        threading.Thread(target=self.serve_forever, args=(0.01,), daemon=True).start()

    @property
    def base(self):
        return f"http://127.0.0.1:{self.server_address[1]}"

    def verify(self, auth):
        token = auth.split(" ", 1)[1]
        head, body, sig = token.split(".")
        pad = lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
        with tempfile.TemporaryDirectory() as d:
            put(os.path.join(d, "in"), f"{head}.{body}")
            put_bytes(os.path.join(d, "sig"), pad(sig))
            put(os.path.join(d, "pub"), self.pub)
            ok = subprocess.run(["openssl", "dgst", "-sha256", "-verify", os.path.join(d, "pub"), "-signature",
                                 os.path.join(d, "sig"), os.path.join(d, "in")], capture_output=True).returncode == 0
        claims = json.loads(pad(body))
        return ok and claims["iss"] == str(APP_ID) and 0 < claims["exp"] - claims["iat"] <= 660


class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.server.calls.append(("GET", self.path, None))
        if self.path == "/repos/id4me-operations/id4me-dashboard/installation":
            if not self.server.verify(self.headers.get("Authorization", "")):
                return self.answer(401, {})
            return self.answer(200, {"id": INSTALLATION})
        if self.path == "/users/" + urllib.parse.quote("id4me-agent[bot]"):
            return self.answer(200, {"id": 99})
        self.answer(404, {})

    def do_POST(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size)) if size else None
        self.server.calls.append(("POST", self.path, body))
        if self.path == f"/app/installations/{INSTALLATION}/access_tokens":
            if not self.server.verify(self.headers.get("Authorization", "")):
                return self.answer(401, {})
            perms = self.server.permissions_out or body["permissions"]
            repos = self.server.repos_out or body["repositories"]
            return self.answer(201, {"token": TOKEN, "expires_at": "2026-12-11T04:00:00Z", "permissions": perms,
                                     "repositories": [{"name": r} for r in repos]})
        if self.path == "/app-manifests/good-code/conversions":
            return self.answer(201, {"id": APP_ID, "slug": "id4me-agent", "pem": self.server.pem,
                                     "client_secret": "cs", "webhook_secret": None})
        self.answer(404, {})

    def log_message(self, *a):
        pass


class AgentAppTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.keys = tempfile.mkdtemp()
        key = os.path.join(cls.keys, "key.pem")
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", key], check=True, capture_output=True)
        cls.pem = get(key)
        cls.pub = subprocess.run(["openssl", "pkey", "-in", key, "-pubout"], check=True, capture_output=True, text=True).stdout

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.keys)

    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        self.bin = os.path.join(self.d, "bin")
        os.mkdir(self.bin)
        self.state = os.path.join(self.d, "state")
        os.mkdir(self.state)
        stub = os.path.join(self.bin, "infisical")
        put(stub, FAKE_INFISICAL.replace("PY", sys.executable, 1))
        os.chmod(stub, 0o755)
        real = shutil.which("openssl")
        wrap = os.path.join(self.bin, "openssl")
        put(wrap, f'#!/bin/sh\nprintf "%s\\n" "$*" >> "$FAKE_STATE/openssl.argv"\nexec {real} "$@"\n')
        os.chmod(wrap, 0o755)
        self.gh = GitHub(self.pub, self.pem)
        self.addCleanup(self.gh.server_close)
        self.addCleanup(self.gh.shutdown)
        env = {"PATH": self.bin + os.pathsep + os.environ.get("PATH", ""), "FAKE_STATE": self.state,
               "ID4ME_AGENT_GITHUB_API": self.gh.base, "ID4ME_AGENT_GITHUB_WEB": self.gh.base,
               "XDG_CONFIG_HOME": os.path.join(self.d, "config")}
        patcher = mock.patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop("ID4ME_AGENT_TOKEN_COMMAND", None)
        os.environ.pop("ID4ME_AGENT_INFISICAL_PROJECT_ID", None)

    def created(self):
        os.makedirs(os.path.join(self.state, "projects", "id4me-agent"))
        os.makedirs(os.path.join(self.state, "secrets"))
        put(os.path.join(self.state, "secrets", "AGENT_APP_ID"), str(APP_ID))
        put(os.path.join(self.state, "secrets", "AGENT_APP_KEY"), self.pem)

    def traces(self):
        out = ""
        for name in ("infisical.argv", "openssl.argv"):
            p = os.path.join(self.state, name)
            if os.path.exists(p):
                out += get(p)
        return out

    def assert_no_secret(self, *texts):
        body = "".join(self.pem.splitlines()[1:-1])
        for t in texts:
            self.assertNotIn(body[:40], t)
            self.assertNotIn("PRIVATE KEY", t)

    def test_manifest_asks_for_contents_pull_requests_and_workflows_write_and_metadata_read_only(self):
        m = app.manifest()
        self.assertEqual({"contents": "write", "metadata": "read", "pull_requests": "write", "workflows": "write"}, m["default_permissions"])
        for forbidden in ("statuses", "checks", "administration"):
            self.assertNotIn(forbidden, m["default_permissions"])
        self.assertFalse([k for k in m["default_permissions"] if k.startswith("organization_")])
        self.assertTrue(m["public"])
        self.assertFalse(m["hook_attributes"]["active"])
        self.assertEqual([], m["default_events"])
        self.assertTrue(m["redirect_url"].startswith("http://127.0.0.1:"))
        self.assertEqual("id4me-agent", m["name"])
        self.assertEqual("https://github.com/id4me-services", app.manifest()["url"].replace(self.gh.base, "https://github.com"))

    def test_check_refuses_a_status_check_admin_or_extra_permission_another_owner_and_a_status_pinned_to_the_agent(self):
        ok = {"id": APP_ID, "owner": {"login": "id4me-services"}, "permissions": dict(app.PERMISSIONS)}
        self.assertEqual([], app.separation_problems(ok))
        for key, level in (("statuses", "write"), ("checks", "write"), ("administration", "write"),
                           ("organization_administration", "write"), ("members", "read"), ("issues", "write")):
            bad = {"id": APP_ID, "permissions": dict(app.PERMISSIONS, **{key: level})}
            self.assertEqual(1, len(app.separation_problems(bad)), key)
        self.assertEqual(1, len(app.separation_problems({"id": APP_ID, "permissions": dict(app.PERMISSIONS, metadata="write")})))
        rules = lambda pin: {"rules": [{"type": "required_status_checks", "parameters": {"required_status_checks": [
            {"context": "check", "integration_id": 15368}, {"context": "id4me-reviewer/approved", "integration_id": pin}]}}]}
        self.assertEqual([], app.separation_problems(ok, rules(5485746)))
        self.assertIn("id4me-reviewer/approved", app.separation_problems(ok, rules(APP_ID))[0])
        self.assertIn("not id4me-services", app.separation_problems(dict(ok, owner={"login": "id4me-operations"}))[0])

    def test_mint_signs_with_the_key_on_stdin_and_asks_for_one_repository_with_the_manifest_permissions(self):
        self.created()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(0, app.main(["mint", "id4me-operations/id4me-dashboard.git"]))
        shown = json.loads(out.getvalue())
        self.assertEqual("id4me-operations/id4me-dashboard", shown["repository"])
        self.assertEqual("2026-12-11T04:00:00Z", shown["expires_at"])
        self.assertNotIn(TOKEN, out.getvalue())
        post = [c for c in self.gh.calls if c[0] == "POST"][0]
        self.assertEqual({"repositories": ["id4me-dashboard"], "permissions": app.PERMISSIONS}, post[2])
        self.assertIn("-sign /dev/stdin", self.traces())
        self.assert_no_secret(self.traces(), out.getvalue())

    def test_mint_refuses_a_token_wider_than_asked(self):
        self.created()
        self.gh.permissions_out = dict(app.PERMISSIONS, statuses="write")
        with self.assertRaises(app.Refused):
            app.mint("id4me-operations/id4me-dashboard")
        self.gh.permissions_out = None
        self.gh.repos_out = ["id4me-dashboard", "id4me-delivery"]
        with self.assertRaises(app.Refused):
            app.mint("id4me-operations/id4me-dashboard")

    def test_repository_names_outside_the_organisation_are_refused(self):
        for bad in ("id4me-dashboard", "other-org/dashboard", "id4me-operations/..", "a/b/c", "..", "id4me-operations/dash board"):
            with self.assertRaises(app.Refused, msg=bad):
                app.repo_ref(bad)
        self.assertEqual(("id4me-operations", "id4me-dashboard"), app.repo_ref("ID4ME-Operations/id4me-dashboard.git"))
        self.assertEqual(("id4me-platform", "user.service"), app.repo_ref("id4me-platform/user.service"))
        with mock.patch.dict(os.environ, {"ID4ME_AGENT_ORGS": "id4me-operations"}):
            with self.assertRaises(app.Refused):
                app.repo_ref("id4me-platform/user.service")

    def credential(self, text):
        out = io.StringIO()
        self.assertEqual(0, app.credential(["get"], stdin=io.StringIO(text), stdout=out))
        return out.getvalue()

    def test_credential_helper_answers_only_for_the_organisation(self):
        self.created()
        got = self.credential("protocol=https\nhost=github.com\npath=id4me-operations/id4me-dashboard.git\n\n")
        self.assertIn("username=x-access-token\n", got)
        self.assertIn(f"password={TOKEN}\n", got)
        self.assertIn("password_expiry_utc=", got)
        self.assertEqual("", self.credential("protocol=https\nhost=github.com\npath=orbelle/satelle.git\n\n"))
        self.assertEqual("", self.credential("protocol=https\nhost=github.com\n\n"))
        self.assertEqual("", self.credential("protocol=https\nhost=gitlab.com\npath=id4me-operations/x\n\n"))

    def test_credential_expiry_is_the_tokens_utc_expiry_in_every_time_zone(self):
        self.created()
        want = calendar.timegm((2026, 12, 11, 4, 0, 0, 0, 0, 0))
        for zone in ("Australia/Sydney", "America/New_York", "UTC"):
            with mock.patch.dict(os.environ, {"TZ": zone}):
                time.tzset()
                got = self.credential("protocol=https\nhost=github.com\npath=id4me-operations/id4me-dashboard.git\n\n")
            time.tzset()
            self.assertIn(f"password_expiry_utc={want}\n", got, zone)

    def test_credential_helper_fails_closed_when_no_token_can_be_minted(self):
        self.assertEqual("quit=1\n", self.credential("protocol=https\nhost=github.com\npath=id4me-operations/id4me-dashboard\n\n"))

    def test_the_token_command_is_the_seam_for_vended_tokens(self):
        vend = os.path.join(self.bin, "vend")
        put(vend, '#!/bin/sh\nprintf \'{"token": "vended-%s", "expires_at": "2026-12-11T04:00:00Z"}\' "$1"\n')
        os.chmod(vend, 0o755)
        os.environ["ID4ME_AGENT_TOKEN_COMMAND"] = vend
        self.assertEqual("vended-id4me-operations/id4me-dashboard", app.mint("id4me-operations/id4me-dashboard")["token"])
        self.assertEqual([], self.gh.calls)

    def test_creation_stores_the_id_and_key_in_infisical_on_stdin_and_never_prints_them(self):
        out = io.StringIO()
        result = {}

        def drive(port):
            opener = urllib.request.build_opener(NoRedirect)
            page = fetch_text(f"http://127.0.0.1:{port}/")
            state = urllib.parse.parse_qs(urllib.parse.urlsplit(page.split('action="')[1].split('"')[0].replace("&amp;", "&")).query)["state"][0]
            self.assertIn("/organizations/id4me-services/settings/apps/new", page)
            with self.assertRaises(urllib.error.HTTPError) as refused:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/callback?code=good-code&state=wrong")
            refused.exception.close()
            try:
                opener.open(f"http://127.0.0.1:{port}/callback?code=good-code&state={state}")
            except urllib.error.HTTPError as e:
                result["location"] = e.headers.get("Location")
                e.close()
            fetch_text(f"http://127.0.0.1:{port}/installed?installation_id={INSTALLATION}&setup_action=install")

        import socket
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        t = threading.Thread(target=lambda: result.update(code=app.serve(port, 30, convert=app.convert_and_store, out=out)))
        t.start()
        for _ in range(100):
            try:
                drive(port)
                break
            except urllib.error.URLError as e:
                if isinstance(e, urllib.error.HTTPError):
                    raise
                import time
                time.sleep(0.05)
        t.join(30)
        self.assertEqual(0, result["code"])
        self.assertEqual(f"{self.gh.base}/apps/id4me-agent/installations/new", result["location"])
        secrets_dir = os.path.join(self.state, "secrets")
        self.assertEqual(str(APP_ID), get(os.path.join(secrets_dir, "AGENT_APP_ID")))
        self.assertEqual(self.pem, get(os.path.join(secrets_dir, "AGENT_APP_KEY")))
        self.assertEqual({"AGENT_APP_ID", "AGENT_APP_KEY"}, set(os.listdir(secrets_dir)))
        self.assertIn(f"installation {INSTALLATION}", out.getvalue())
        self.assert_no_secret(self.traces(), out.getvalue())

    def test_setup_includes_the_helper_and_bot_identity_only_for_remotes_in_the_organisation(self):
        home = os.path.join(self.d, "home")
        os.mkdir(home)
        with mock.patch.dict(os.environ, {"HOME": home, "GIT_CONFIG_NOSYSTEM": "1"}):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(0, app.main(["setup"]))
            inc = get(app.include_path())
            self.assertIn("\thelper =\n", inc)
            self.assertIn("agent_app.py credential", inc)
            self.assertIn("useHttpPath = true", inc)
            self.assertIn("email = 99+id4me-agent[bot]@users.noreply.github.com", inc)
            got = subprocess.run(["git", "config", "--global", "--get-regexp", "includeif"], capture_output=True, text=True).stdout
            self.assertIn("hasconfig:remote.*.url:https://github.com/id4me-operations/**.path", got)
            for remote, bot in (("https://github.com/id4me-operations/id4me-dashboard.git", True), ("https://github.com/orbelle/satelle.git", False)):
                repo = os.path.join(self.d, "r" + str(bot))
                subprocess.run(["git", "init", "-q", repo], check=True)
                subprocess.run(["git", "-C", repo, "remote", "add", "origin", remote], check=True)
                name = subprocess.run(["git", "-C", repo, "config", "user.name"], capture_output=True, text=True).stdout.strip()
                self.assertEqual(bot, name == "id4me-agent[bot]", remote)

    def home(self, *config):
        home = os.path.join(self.d, "home")
        os.makedirs(home, exist_ok=True)
        patcher = mock.patch.dict(os.environ, {"HOME": home, "GIT_CONFIG_NOSYSTEM": "1"})
        patcher.start()
        self.addCleanup(patcher.stop)
        for key, value in config:
            subprocess.run(["git", "config", "--global", "--add", key, value], check=True)
        return home

    def test_setup_keeps_the_organisation_on_https_through_the_helper_under_a_rewrite_to_ssh(self):
        self.home(("url.ssh://github.com/.insteadOf", "https://github.com/"),
                  ("url.ssh://push.github.com/.pushInsteadOf", "https://github.com/"))
        before = app.route_problems("id4me-operations")
        self.assertTrue(any("push" in p for p in before), before)
        self.assertTrue(any("fetch" in p for p in before), before)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(0, app.main(["setup"]))
        self.assertEqual([], app.route_problems("id4me-operations"))
        route = app.push_route("id4me-operations")
        self.assertEqual(route["url"], route["push"])
        self.assertIn("agent_app.py", route["helper"][0])
        repo = os.path.join(self.d, "other")
        subprocess.run(["git", "init", "-q", repo], check=True)
        subprocess.run(["git", "-C", repo, "remote", "add", "origin", "https://github.com/orbelle/satelle.git"], check=True)
        other = subprocess.run(["git", "-C", repo, "remote", "get-url", "--push", "origin"], capture_output=True, text=True).stdout.strip()
        self.assertEqual("ssh://push.github.com/orbelle/satelle.git", other)

    def test_setup_refuses_when_a_push_would_still_not_go_over_https(self):
        self.home()
        ssh = {"url": "https://github.com/id4me-operations/id4me-agent-probe.git", "push": "ssh://github.com/id4me-operations/id4me-agent-probe.git",
               "fetch": "https://github.com/id4me-operations/id4me-agent-probe.git", "helper": ["!python3 /x/agent_app.py credential"]}
        err = io.StringIO()
        with mock.patch.object(app, "push_route", return_value=ssh), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            self.assertEqual(1, app.main(["setup"]))
        self.assertIn("not over https", err.getvalue())

    def test_check_reads_the_live_rules_of_each_default_branch_and_refuses_a_status_pinned_to_the_agent(self):
        self.home()
        live = {"apps/id4me-agent": {"id": APP_ID, "owner": {"login": "id4me-services"}, "permissions": dict(app.PERMISSIONS)},
                "orgs/id4me-operations/repos?per_page=100&page=1": [{"name": "id4me-dashboard", "default_branch": "main"},
                                                                    {"name": "old", "default_branch": "main", "archived": True}]}
        pinned = lambda pin: [{"type": "required_status_checks", "parameters": {"required_status_checks": [
            {"context": "id4me-reviewer/approved", "integration_id": pin}]}}]
        asked = []

        def read(path):
            asked.append(path)
            return live.get(path)

        with mock.patch.dict(os.environ, {"ID4ME_AGENT_ORGS": "id4me-operations"}), mock.patch.object(app, "gh_read", read):
            live["repos/id4me-operations/id4me-dashboard/rules/branches/main"] = pinned(5485746)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(0, app.main(["check"]))
            self.assertNotIn("repos/id4me-operations/old/rules/branches/main", asked)
            live["repos/id4me-operations/id4me-dashboard/rules/branches/main"] = pinned(APP_ID)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(1, app.main(["check"]))
            self.assertIn("id4me-operations/id4me-dashboard main is pinned to id4me-agent", out.getvalue())
            del live["repos/id4me-operations/id4me-dashboard/rules/branches/main"]
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(0, app.main(["check"]))
            self.assertIn("note: gh could not read the rules of id4me-operations/id4me-dashboard main", out.getvalue())

    def test_check_reads_every_page_of_an_organisations_repositories(self):
        pages = {f"orgs/id4me-operations/repos?per_page=2&page={n}": rows for n, rows in
                 ((1, [{"name": "a"}, {"name": "b"}]), (2, [{"name": "c"}, {"name": "d"}]), (3, [{"name": "e"}]))}
        with mock.patch.object(app, "gh_read", pages.get):
            self.assertEqual(["a", "b", "c", "d", "e"], [r["name"] for r in app.org_repos("id4me-operations", 2)])
        with mock.patch.object(app, "gh_read", lambda path: None):
            self.assertIsNone(app.org_repos("id4me-operations"))

    def test_check_refuses_a_machine_set_up_whose_push_is_rewritten(self):
        self.home()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(0, app.main(["setup"]))
        subprocess.run(["git", "config", "--global", "url.ssh://github.com/id4me-operations/id4me-dashboard.pushInsteadOf",
                        "https://github.com/id4me-operations/id4me-agent-probe.git"], check=True)
        live = {"apps/id4me-agent": {"id": APP_ID, "owner": {"login": "id4me-services"}, "permissions": dict(app.PERMISSIONS)}}
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"ID4ME_AGENT_ORGS": "id4me-operations"}), mock.patch.object(app, "gh_read", live.get), contextlib.redirect_stdout(out):
            self.assertEqual(1, app.main(["check"]))
        self.assertIn("not over https", out.getvalue())


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


if __name__ == "__main__":
    unittest.main()
