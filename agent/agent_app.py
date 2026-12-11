#!/usr/bin/env python3
"""usage: agent_app.py manifest | create [--port N] [--timeout S] | mint <org>/<repo> | credential get|store|erase | gh <org>/<repo> <gh args...> | setup [<org>...] | check

The id4me-agent GitHub App: the one identity agents push branches and open pull requests under in every id4me GitHub
organisation that installs it. Its key is never printed, and no token is printed to a person.

manifest     the App's manifest, as JSON: contents, pull requests and workflows write, metadata read, nothing else;
             installable on any account.
create       the owner's one-time creation. Serves http://127.0.0.1:<port>/ (default 8737); opening it posts the
             manifest to the owning organisation's new-App page on GitHub, where the owner clicks Create. GitHub's
             one-hour code is converted into the App at once, and its id and private key go into Infisical (project
             id4me-agent, environment prod, AGENT_APP_ID and AGENT_APP_KEY) on stdin, never printed or written to a
             file. The browser is then sent to install the App, and create exits once GitHub reports the first
             installation. Prints the App's id and slug and the installation's id only. Exit 3 when --timeout seconds
             (default 14400) pass first.
mint         mints an installation token for one repository of an id4me organisation, with the App's permissions and
             GitHub's one-hour life, and prints only what it was minted for and when it expires.
credential   git's credential helper (git help credentials): get for https://github.com/<org>/<repo> of an id4me
             organisation answers a token minted for that repository; any other URL it leaves to the next helper.
gh           runs gh with the rest of its arguments as the App, GH_TOKEN a token minted for that repository.
setup        points this machine's git at the helper for every repository whose remote is in the organisations named
             (default id4me-operations), and makes the App's bot the author of their commits, through a file included
             from ~/.gitconfig. The file also keeps those organisations' https remotes on https when a url.insteadOf
             or url.pushInsteadOf rewrites https://github.com/ to ssh, and setup refuses when a push would still not
             go over https through the helper. Name only organisations that have installed the App. The helper runs
             this file where it is, so keep it at a stable path.
check        read-only: the live App holds no permission beyond its manifest and none that posts a status or a check or
             administers an organisation, is owned by OWNER, and no required status on the default branch of a
             repository of an id4me organisation is pinned to it; on a machine set up for an organisation, a push
             there goes over https through the helper. A note, exit 0, while the App does not exist; a note for each
             organisation or repository whose rules gh cannot read.

The id4me organisations are ID4ME_AGENT_ORGS, comma separated (default id4me-operations,id4me-platform,id4me-services).

ID4ME_AGENT_TOKEN_COMMAND, when set, is a command that prints {"token", "expires_at"} for the repository given as its
last argument (<org>/<repo>), and replaces the Infisical key: the seam for tokens a service vends. infisical runs
with this process's environment, so a machine identity's INFISICAL_TOKEN serves a box.
"""
import base64
import calendar
import html
import http.server
import json
import os
import re
import secrets
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import flow_http

OWNER = "id4me-services"
ORGS = ("id4me-operations", "id4me-platform", "id4me-services")
DEFAULT_ORG = "id4me-operations"
NAME = "id4me-agent"
PERMISSIONS = {"contents": "write", "metadata": "read", "pull_requests": "write", "workflows": "write"}
FORBIDDEN = ("statuses", "checks", "administration")
PROJECT = "id4me-agent"
ENV = "prod"
ID_SECRET = "AGENT_APP_ID"
KEY_SECRET = "AGENT_APP_KEY"
PORT = 8737
TIMEOUT = 14400
REPO = re.compile(r"^[A-Za-z0-9_.-]+$")


class Refused(Exception):
    pass


def api_base():
    return os.environ.get("ID4ME_AGENT_GITHUB_API", "https://api.github.com").rstrip("/")


def web_base():
    return os.environ.get("ID4ME_AGENT_GITHUB_WEB", "https://github.com").rstrip("/")


def run(argv, data=None, timeout=60, env=None):
    try:
        p = subprocess.run(argv, input=data, capture_output=True, timeout=timeout, env=env)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Refused(f"{argv[0]} did not run: {type(e).__name__}")
    return p.returncode, p.stdout, p.stderr.decode(errors="replace").strip()


def orgs():
    given = os.environ.get("ID4ME_AGENT_ORGS")
    if given:
        return tuple(o.strip().lower() for o in given.split(",") if o.strip())
    return ORGS


def repo_ref(value):
    v = value.strip().strip("/")
    if v.endswith(".git"):
        v = v[:-4]
    parts = v.split("/")
    if len(parts) != 2:
        raise Refused(f"{value} is not <org>/<repo>")
    org, repo = parts[0].lower(), parts[1]
    if org not in orgs():
        raise Refused(f"{value} is not in an id4me organisation ({', '.join(orgs())})")
    if not REPO.match(repo) or repo in (".", ".."):
        raise Refused(f"{value} is not a repository name")
    return org, repo


def manifest(port=PORT):
    local = f"http://127.0.0.1:{port}"
    home = f"{web_base()}/{OWNER}"
    return {
        "name": NAME,
        "url": home,
        "description": "The identity id4me's agents push branches and open pull requests under, in every id4me organisation that installs it. It cannot post a status or a check, or administer an organisation or a repository.",
        "hook_attributes": {"url": home, "active": False},
        "redirect_url": f"{local}/callback",
        "setup_url": f"{local}/installed",
        "public": True,
        "default_permissions": dict(PERMISSIONS),
        "default_events": [],
    }


def separation_problems(app, ruleset=None):
    perms = (app or {}).get("permissions") or {}
    out = []
    for key in sorted(perms):
        if key in FORBIDDEN or key.startswith("organization_"):
            out.append(f"{NAME} holds {key}: {perms[key]}, which an agent must not hold")
        elif key not in PERMISSIONS:
            out.append(f"{NAME} holds {key}: {perms[key]}, beyond its manifest")
        elif perms[key] == "write" and PERMISSIONS[key] == "read":
            out.append(f"{NAME} holds {key}: write, beyond its manifest's read")
    app_id = (app or {}).get("id")
    for rule in (ruleset or {}).get("rules") or []:
        for c in (rule.get("parameters") or {}).get("required_status_checks") or []:
            if app_id is not None and c.get("integration_id") == app_id:
                out.append(f"required status {c.get('context')} of {(ruleset or {}).get('name')} is pinned to {NAME} ({app_id}): an agent's own status must never satisfy a rule")
    owner = ((app or {}).get("owner") or {}).get("login")
    if owner is not None and owner.lower() != OWNER:
        out.append(f"{NAME} is owned by {owner}, not {OWNER}")
    return out


def infisical(args, data=None):
    code, out, err = run(["infisical", *args, "--silent"], data=data)
    if code != 0:
        raise Refused(f"infisical {args[0]} {args[1] if len(args) > 1 else ''} failed: {err[:300]}".rstrip())
    return out


def project_id(create=False):
    given = os.environ.get("ID4ME_AGENT_INFISICAL_PROJECT_ID")
    if given:
        return given
    try:
        projects = json.loads(infisical(["sm", "projects", "get", "-o", "json"]) or b"[]")
    except ValueError:
        raise Refused("infisical listed its projects in a form this script cannot read")
    for p in projects:
        if p.get("name") == PROJECT:
            return p["id"]
    if not create:
        raise Refused(f"Infisical has no project {PROJECT} this sign-in can read: the App is not created yet, or this machine is not signed in to it (agent_app.py create)")
    made = json.loads(infisical(["sm", "projects", "create", "--name", PROJECT, "--description",
                                 f"The {NAME} GitHub App's id and private key. Read by agent_app.py to mint per-repository installation tokens.", "-o", "json"]))
    return made["id"]


def read_secret(pid, name):
    value = infisical(["secrets", "get", name, "--plain", "--expand=false", "--env", ENV, "--projectId", pid]).decode()
    if not value.strip():
        raise Refused(f"Infisical {PROJECT} {ENV} has no {name}")
    return value


def store_secret(pid, name, value):
    infisical(["secrets", "set", f"{name}=@/dev/stdin", "--env", ENV, "--projectId", pid], data=value.encode())


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def app_jwt(app_id, pem, now=None):
    now = int(time.time() if now is None else now)
    head = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode())
    body = b64url(json.dumps({"iat": now - 60, "exp": now + 540, "iss": str(app_id)}, separators=(",", ":")).encode())
    signing = f"{head}.{body}"
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, "jwt")
        with open(path, "w") as f:
            f.write(signing)
        code, sig, err = run(["openssl", "dgst", "-sha256", "-binary", "-sign", "/dev/stdin", path], data=pem.encode())
    if code != 0 or not sig:
        raise Refused("openssl could not sign the App's JWT with its key")
    return f"{signing}.{b64url(sig)}"


def api(method, path, bearer=None, body=None):
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28", "User-Agent": NAME}
    if bearer:
        headers["Authorization"] = f"Bearer {bearer}"
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(api_base() + path, data=data, headers=headers, method=method)
    try:
        raw = flow_http.fetch(req, replay=False)
    except urllib.error.HTTPError as e:
        raise Refused(f"GitHub answered {method} {path.split('?')[0]} with HTTP {e.code}")
    except urllib.error.URLError as e:
        raise Refused(f"GitHub could not be reached for {method} {path.split('?')[0]}: {flow_http.describe(e)}")
    return json.loads(raw or b"null")


def mint(ref):
    org, repo = repo_ref(ref)
    full = f"{org}/{repo}"
    command = os.environ.get("ID4ME_AGENT_TOKEN_COMMAND")
    if command:
        code, out, err = run(shlex.split(command) + [full])
        if code != 0:
            raise Refused(f"ID4ME_AGENT_TOKEN_COMMAND failed for {full}: {err[:300]}")
        try:
            got = json.loads(out)
        except ValueError:
            raise Refused("ID4ME_AGENT_TOKEN_COMMAND printed no JSON")
        if not got.get("token"):
            raise Refused("ID4ME_AGENT_TOKEN_COMMAND printed no token")
        return {"token": got["token"], "expires_at": got.get("expires_at"), "repository": full, "permissions": got.get("permissions")}
    pid = project_id()
    app_id = read_secret(pid, ID_SECRET).strip()
    jwt = app_jwt(app_id, read_secret(pid, KEY_SECRET))
    inst = api("GET", f"/repos/{org}/{repo}/installation", bearer=jwt)
    got = api("POST", f"/app/installations/{inst['id']}/access_tokens", bearer=jwt,
              body={"repositories": [repo], "permissions": dict(PERMISSIONS)})
    perms = got.get("permissions") or {}
    beyond = sorted(k for k in perms if k not in PERMISSIONS)
    if beyond:
        raise Refused(f"GitHub minted a token holding {', '.join(beyond)}, beyond the App's manifest; not used")
    names = [r.get("name") for r in got.get("repositories") or []]
    if names != [repo]:
        raise Refused(f"GitHub minted a token for {names}, not for {full} alone; not used")
    return {"token": got["token"], "expires_at": got.get("expires_at"), "repository": full, "permissions": perms}


def cmd_mint(args):
    if len(args) != 1:
        raise Refused("mint takes one <org>/<repo>")
    got = mint(args[0])
    print(json.dumps({k: got[k] for k in ("repository", "expires_at", "permissions")}, sort_keys=True))
    return 0


def expiry_epoch(stamp):
    return calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ"))


def credential(args, stdin=sys.stdin, stdout=sys.stdout):
    op = args[0] if args else ""
    fields = {}
    for line in stdin:
        line = line.rstrip("\n")
        if not line:
            break
        k, _, v = line.partition("=")
        fields[k] = v
    if op != "get":
        return 0
    path = fields.get("path", "")
    if fields.get("protocol") != "https" or fields.get("host") != "github.com" or path.split("/")[0].lower() not in orgs():
        return 0
    try:
        got = mint("/".join(path.split("/")[:2]))
    except Refused as e:
        print(f"agent_app.py: {e}", file=sys.stderr)
        stdout.write("quit=1\n")
        return 0
    stdout.write("username=x-access-token\n")
    stdout.write(f"password={got['token']}\n")
    if got.get("expires_at"):
        try:
            when = expiry_epoch(got["expires_at"])
            stdout.write(f"password_expiry_utc={when}\n")
        except ValueError:
            pass
    return 0


def cmd_gh(args):
    if not args:
        raise Refused("gh takes <org>/<repo>, then gh's arguments")
    got = mint(args[0])
    rest = args[1:]
    if rest[:1] == ["--"]:
        rest = rest[1:]
    env = dict(os.environ, GH_TOKEN=got["token"])
    env.pop("GITHUB_TOKEN", None)
    try:
        return subprocess.run(["gh", *rest], env=env).returncode
    except OSError as e:
        raise Refused(f"gh did not run: {type(e).__name__}")


def include_path():
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return os.path.join(base, "id4me", f"{NAME}.gitconfig")


def git_include(bot_id, named=(DEFAULT_ORG,)):
    helper = f"!{shlex.quote(sys.executable)} {shlex.quote(os.path.abspath(__file__))} credential"
    keep = "".join(
        f'[url "https://github.com/{org}/"]\n'
        f"\tinsteadOf = https://github.com/{org}/\n"
        f"\tpushInsteadOf = https://github.com/{org}/\n"
        for org in named
    )
    return (
        '[credential "https://github.com"]\n'
        "\thelper =\n"
        f"\thelper = {helper}\n"
        "\tuseHttpPath = true\n"
        "[user]\n"
        f"\tname = {NAME}[bot]\n"
        f"\temail = {bot_id}+{NAME}[bot]@users.noreply.github.com\n"
        + keep
    )


def push_route(org):
    with tempfile.TemporaryDirectory() as d:
        code, _, err = run(["git", "init", "-q", d])
        if code != 0:
            raise Refused(f"git init failed: {err}")
        url = f"https://github.com/{org}/{NAME}-probe.git"
        code, _, err = run(["git", "-C", d, "remote", "add", "origin", url])
        if code != 0:
            raise Refused(f"git remote add failed in a probe repository: {err}")
        _, push, _ = run(["git", "-C", d, "remote", "get-url", "--push", "origin"])
        _, fetch, _ = run(["git", "-C", d, "ls-remote", "--get-url", "origin"])
        _, helpers, _ = run(["git", "-C", d, "config", "--get-all", "credential.https://github.com.helper"])
    return {"url": url, "push": push.decode().strip(), "fetch": fetch.decode().strip(),
            "helper": helpers.decode().strip().splitlines()[-1:] if helpers.strip() else []}


def route_problems(org):
    got = push_route(org)
    out = []
    for kind in ("push", "fetch"):
        if got[kind] != got["url"]:
            out.append(f"a {kind} to https://github.com/{org}/ goes to {got[kind]}, not over https: a url.insteadOf or url.pushInsteadOf rewrites it")
    if not got["helper"] or not got["helper"][0].endswith(" credential") or os.path.basename(__file__) not in got["helper"][0]:
        out.append(f"git's last credential helper for github.com in {org} is not {NAME}'s")
    return out


def cmd_setup(args):
    named = [a.lower() for a in args] or [DEFAULT_ORG]
    for org in named:
        if org not in orgs():
            raise Refused(f"{org} is not an id4me organisation ({', '.join(orgs())})")
    bot = api("GET", "/users/" + urllib.parse.quote(f"{NAME}[bot]"))
    path = include_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(git_include(bot["id"], named))
    for org in named:
        key = f"includeIf.hasconfig:remote.*.url:https://github.com/{org}/**.path"
        code, _, err = run(["git", "config", "--global", key, path])
        if code != 0:
            raise Refused(f"git config --global {key} failed: {err}")
        problems = route_problems(org)
        if problems:
            raise Refused("; ".join(problems))
        print(f"git: every repository with a remote in {org} pushes through {NAME} and commits as {NAME}[bot]; {path}")
    return 0


def org_repos(org, page_size=100):
    out = []
    page = 1
    while True:
        got = gh_read(f"orgs/{org}/repos?per_page={page_size}&page={page}")
        if not isinstance(got, list):
            return None
        out += got
        if len(got) < page_size:
            return out
        page += 1


def set_up_for(org):
    key = f"includeIf.hasconfig:remote.*.url:https://github.com/{org}/**.path"
    code, out, _ = run(["git", "config", "--global", "--get", key])
    return code == 0 and out.decode().strip() == include_path()


def gh_read(path):
    code, out, _ = run(["gh", "api", "-H", "Accept: application/vnd.github+json", path], timeout=20)
    if code != 0:
        return None
    try:
        return json.loads(out)
    except ValueError:
        return None


def cmd_check(args):
    app = gh_read(f"apps/{NAME}")
    if not isinstance(app, dict) or "permissions" not in app:
        print(f"{NAME}: the App does not exist yet, or gh cannot read it: its owner creates it (agent_app.py create)")
        return 0
    problems = separation_problems(app)
    unread = []
    for org in orgs():
        repos = org_repos(org)
        if repos is None:
            unread.append(f"the repositories of {org}")
        for repo in repos or []:
            if repo.get("archived") or not repo.get("default_branch"):
                continue
            rules = gh_read(f"repos/{org}/{repo['name']}/rules/branches/{urllib.parse.quote(repo['default_branch'])}")
            if not isinstance(rules, list):
                unread.append(f"the rules of {org}/{repo['name']} {repo['default_branch']}")
                continue
            problems += separation_problems({"id": app.get("id")}, {"name": f"{org}/{repo['name']} {repo['default_branch']}", "rules": rules})
        if set_up_for(org):
            problems += route_problems(org)
    for u in unread:
        print(f"{NAME}: note: gh could not read {u}, so it is not checked")
    for p in problems:
        print(f"{NAME}: {p}")
    if problems:
        return 1
    print(f"{NAME}: App {app.get('id')} holds {', '.join(f'{k} {v}' for k, v in sorted(app['permissions'].items()))}; no status, check or organisation permission")
    return 0


def page(state, port):
    action = f"{web_base()}/organizations/{OWNER}/settings/apps/new?state={state}"
    value = html.escape(json.dumps(manifest(port)), quote=True)
    return (f'<!doctype html><html><body><form id="f" method="post" action="{html.escape(action, quote=True)}">'
            f'<input type="hidden" name="manifest" value="{value}">'
            f'<p>Create the {NAME} GitHub App in {OWNER}: GitHub shows its permissions next; click Create there. Then install it on each organisation, All repositories.</p>'
            '<button type="submit">Continue to GitHub</button></form>'
            '<script>document.getElementById("f").submit()</script></body></html>').encode()


def serve(port, timeout, convert=None, out=sys.stdout):
    state = secrets.token_urlsafe(24)
    done = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def reply(self, status, text, location=None):
            body = text if isinstance(text, bytes) else f"<!doctype html><p>{html.escape(text)}</p>".encode()
            self.send_response(status)
            if location:
                self.send_header("Location", location)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urllib.parse.urlsplit(self.path)
            q = dict(urllib.parse.parse_qsl(url.query))
            if url.path == "/":
                if "app" in done:
                    return self.reply(409, f"{NAME} is already created")
                return self.reply(200, page(state, port))
            if url.path == "/callback":
                if "app" in done:
                    return self.reply(409, f"{NAME} is already created")
                if not secrets.compare_digest(q.get("state", ""), state) or not q.get("code"):
                    return self.reply(400, "this callback is not the one this page started")
                try:
                    app = (convert or convert_and_store)(q["code"])
                except Refused as e:
                    done["error"] = str(e)
                    return self.reply(502, f"the App could not be stored: {e}")
                done["app"] = app
                print(f"created {app['slug']} (App {app['id']}); its id and key are in Infisical {PROJECT} {ENV}", file=out, flush=True)
                return self.reply(302, "install the App", f"{web_base()}/apps/{app['slug']}/installations/new")
            if url.path == "/installed":
                if "app" not in done:
                    return self.reply(409, "the App is not created yet")
                done["installation"] = q.get("installation_id", "")
                print(f"installed {done['app']['slug']}: installation {done['installation']}", file=out, flush=True)
                return self.reply(200, f"{NAME} is created and installed. You can close this tab.")
            return self.reply(404, "not found")

        def log_message(self, *a):
            pass

    server = http.server.HTTPServer(("127.0.0.1", port), Handler)
    server.timeout = 1
    print(f"open http://127.0.0.1:{server.server_address[1]}/ in a browser signed in to GitHub as an owner of {OWNER}", file=out, flush=True)
    end = time.time() + timeout
    try:
        while "installation" not in done and "error" not in done and time.time() < end:
            server.handle_request()
    finally:
        server.server_close()
    if "error" in done:
        raise Refused(done["error"])
    if "installation" not in done:
        return 3
    return 0


def convert_and_store(code, pid=None):
    data = api("POST", f"/app-manifests/{urllib.parse.quote(code)}/conversions")
    try:
        app = {"id": data["id"], "slug": data["slug"]}
        pem = data["pem"]
    except (KeyError, TypeError):
        raise Refused("GitHub's conversion answer has no App id, slug or key")
    finally:
        data = None
    pid = pid or project_id(create=True)
    store_secret(pid, ID_SECRET, str(app["id"]))
    store_secret(pid, KEY_SECRET, pem)
    return app


def cmd_create(args):
    port, timeout = PORT, TIMEOUT
    it = iter(args)
    for a in it:
        if a == "--port":
            port = int(next(it))
        elif a == "--timeout":
            timeout = int(next(it))
        else:
            raise Refused(f"create does not take {a}")
    if isinstance(gh_read(f"apps/{NAME}"), dict):
        raise Refused(f"{NAME} already exists on GitHub")
    pid = project_id(create=True)
    code, out, _ = run(["infisical", "secrets", "get", KEY_SECRET, "--plain", "--expand=false", "--silent", "--env", ENV, "--projectId", pid])
    if code == 0 and out.strip():
        raise Refused(f"Infisical {PROJECT} {ENV} already holds {KEY_SECRET}; remove it before creating the App again")
    return serve(port, timeout, convert=lambda c: convert_and_store(c, pid))


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if argv else 2
    cmd, args = argv[0], argv[1:]
    try:
        if cmd == "manifest":
            print(json.dumps(manifest(), indent=1, sort_keys=True))
            return 0
        if cmd == "create":
            return cmd_create(args)
        if cmd == "mint":
            return cmd_mint(args)
        if cmd == "credential":
            return credential(args)
        if cmd == "gh":
            return cmd_gh(args)
        if cmd == "setup":
            return cmd_setup(args)
        if cmd == "check":
            return cmd_check(args)
    except Refused as e:
        print(f"agent_app.py: {e}", file=sys.stderr)
        return 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
