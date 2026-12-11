"""flow_http, the agent tool's HTTP helper, retries a transient failure and nothing else. The servers here are local
fakes that drop connections on cue; none reaches the network."""
import errno
import http.server
import importlib.util
import io
import json
import os
import socket
import ssl
import sys
import threading
import unittest
import urllib.error
import urllib.request

HELPERS = [os.path.join(os.path.dirname(os.path.abspath(__file__)), "flow_http.py")]
DROP = "drop"
NO_DELAYS = (0, 0, 0)


def load(path):
    sys.modules.pop("flow_http", None)
    spec = importlib.util.spec_from_file_location("flow_http_under_test", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size)) if size else None
        out = self.server.answer(self.command, self.path, body)
        if out == DROP:
            self.close_connection = True
            return
        status, payload = out
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PATCH = do_PUT = answer

    def log_message(self, *args):
        pass


class Fake(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, answer):
        super().__init__(("127.0.0.1", 0), Handler)
        self.answer = answer
        threading.Thread(target=self.serve_forever, args=(0.01,), daemon=True).start()

    @property
    def base(self):
        return f"http://127.0.0.1:{self.server_address[1]}"

    def close(self):
        self.shutdown()
        self.server_close()


class Plan:
    """Answers each request with the next step: DROP closes the connection unanswered, a number is that
    status. Once the plan is spent every request is answered 200."""

    def __init__(self, *steps):
        self.steps, self.seen = list(steps), []

    def __call__(self, method, path, body):
        self.seen.append(method)
        step = self.steps.pop(0) if self.steps else 200
        return step if step == DROP else (step, {"request": len(self.seen)})


class Opener:
    """An open_url that raises each queued failure once, then answers."""

    def __init__(self, *failures, answer=b'{"access_token": "tok"}'):
        self.failures, self.answer, self.calls = list(failures), answer, 0

    def __call__(self, req, timeout):
        self.calls += 1
        if self.failures:
            raise self.failures.pop(0)
        return io.BytesIO(self.answer)


def unreachable():
    return urllib.error.URLError(OSError(errno.ENETUNREACH, "Network is unreachable"))


def closed_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class FetchTest(unittest.TestCase):
    def each(self):
        for rel in HELPERS:
            with self.subTest(copy=rel):
                yield load(rel)

    def serve(self, plan):
        server = Fake(plan)
        self.addCleanup(server.close)
        return server

    def fetch(self, http_, url, method="GET", **kw):
        sleeps, log = [], io.StringIO()
        req = urllib.request.Request(url, method=method, data=b"{}" if method in ("POST", "PATCH", "PUT") else None)
        try:
            return http_.fetch(req, timeout=5, sleep=sleeps.append, log=log, **kw), sleeps, log.getvalue()
        finally:
            self.sleeps, self.log = sleeps, log.getvalue()

    def test_four_attempts_with_backoff(self):
        for http_ in self.each():
            self.assertEqual(4, http_.ATTEMPTS)
            self.assertEqual((1, 2, 4), http_.DELAYS)

    def test_dropped_connections_are_retried_until_answered(self):
        for http_ in self.each():
            plan = Plan(DROP, DROP, DROP)
            body, sleeps, log = self.fetch(http_, self.serve(plan).base + "/x?per_page=100")
            self.assertEqual({"request": 4}, json.loads(body))
            self.assertEqual([1, 2, 4], sleeps)
            self.assertEqual(3, len(log.splitlines()))
            for n in (1, 2, 3):
                self.assertIn(f"attempt {n} of 4", log)
            self.assertNotIn("per_page", log)

    def test_gives_up_after_four_attempts(self):
        for http_ in self.each():
            plan = Plan(DROP, DROP, DROP, DROP, DROP)
            with self.assertRaises(urllib.error.URLError) as caught:
                self.fetch(http_, self.serve(plan).base + "/x")
            self.assertNotIsInstance(caught.exception, urllib.error.HTTPError)
            self.assertEqual(4, len(plan.seen))
            self.assertEqual([1, 2, 4], self.sleeps)

    def test_gateway_statuses_are_retried(self):
        for http_ in self.each():
            plan = Plan(502, 503, 504)
            body, sleeps, _ = self.fetch(http_, self.serve(plan).base + "/x")
            self.assertEqual({"request": 4}, json.loads(body))
            self.assertEqual([1, 2, 4], sleeps)

    def test_a_gateway_status_that_persists_is_raised(self):
        for http_ in self.each():
            plan = Plan(502, 502, 502, 502)
            with self.assertRaises(urllib.error.HTTPError) as caught:
                self.fetch(http_, self.serve(plan).base + "/x")
            self.assertEqual(502, caught.exception.code)
            self.assertEqual(4, len(plan.seen))

    def test_a_4xx_is_never_retried(self):
        for http_ in self.each():
            for code in (400, 401, 403, 404, 409, 429):
                for method in ("GET", "POST"):
                    with self.subTest(code=code, method=method):
                        plan = Plan(code)
                        with self.assertRaises(urllib.error.HTTPError) as caught:
                            self.fetch(http_, self.serve(plan).base + "/x", method=method, replay=True)
                        self.assertEqual(code, caught.exception.code)
                        self.assertEqual(1, len(plan.seen))
                        self.assertEqual([], self.sleeps)

    def test_other_server_errors_are_not_retried(self):
        for http_ in self.each():
            plan = Plan(500)
            with self.assertRaises(urllib.error.HTTPError):
                self.fetch(http_, self.serve(plan).base + "/x")
            self.assertEqual(1, len(plan.seen))

    def test_a_post_is_not_sent_again_once_it_may_have_arrived(self):
        for http_ in self.each():
            for step in (DROP, 502):
                with self.subTest(step=step):
                    plan = Plan(step)
                    with self.assertRaises(urllib.error.URLError):
                        self.fetch(http_, self.serve(plan).base + "/x", method="POST")
                    self.assertEqual(["POST"], plan.seen)

    def test_a_post_marked_replay_is_sent_again(self):
        for http_ in self.each():
            plan = Plan(DROP, 504)
            body, sleeps, _ = self.fetch(http_, self.serve(plan).base + "/x", method="POST", replay=True)
            self.assertEqual({"request": 3}, json.loads(body))
            self.assertEqual(["POST"] * 3, plan.seen)

    def test_put_and_patch_are_sent_again(self):
        for http_ in self.each():
            for method in ("PUT", "PATCH"):
                with self.subTest(method=method):
                    plan = Plan(DROP)
                    body, _, _ = self.fetch(http_, self.serve(plan).base + "/x", method=method)
                    self.assertEqual({"request": 2}, json.loads(body))

    def test_a_refused_connection_is_retried_even_for_a_post(self):
        for http_ in self.each():
            with self.assertRaises(urllib.error.URLError) as caught:
                self.fetch(http_, f"http://127.0.0.1:{closed_port()}/x", method="POST")
            self.assertEqual(errno.ECONNREFUSED, caught.exception.reason.errno)
            self.assertEqual([1, 2, 4], self.sleeps)

    def test_an_unreachable_network_is_retried_even_for_a_post(self):
        for http_ in self.each():
            opener = Opener(unreachable(), unreachable())
            req = urllib.request.Request("https://api.github.com/x", data=b"{}", method="POST")
            sleeps, log = [], io.StringIO()
            self.assertEqual(b'{"access_token": "tok"}', http_.fetch(req, 30, opener, sleep=sleeps.append, log=log))
            self.assertEqual(3, opener.calls)
            self.assertEqual([1, 2], sleeps)
            self.assertIn("Network is unreachable", log.getvalue())

    def test_a_timeout_and_a_reset_are_retried_when_replayable(self):
        for http_ in self.each():
            for failure in (TimeoutError("timed out"), ConnectionResetError(errno.ECONNRESET, "reset"),
                            urllib.error.URLError(TimeoutError("timed out"))):
                with self.subTest(failure=failure):
                    opener = Opener(failure)
                    req = urllib.request.Request("https://api.github.com/x")
                    self.assertEqual(b'{"access_token": "tok"}', http_.fetch(req, 30, opener, sleep=lambda s: None, log=io.StringIO()))
                    self.assertEqual(2, opener.calls)
                    opener = Opener(failure)
                    post = urllib.request.Request("https://api.github.com/x", data=b"{}", method="POST")
                    with self.assertRaises(urllib.error.URLError):
                        http_.fetch(post, 30, opener, sleep=lambda s: None, log=io.StringIO())
                    self.assertEqual(1, opener.calls)

    def test_a_refused_certificate_is_not_retried(self):
        for http_ in self.each():
            opener = Opener(urllib.error.URLError(ssl.SSLCertVerificationError("certificate verify failed")))
            with self.assertRaises(urllib.error.URLError):
                http_.fetch(urllib.request.Request("https://api.github.com/x"), 30, opener, sleep=lambda s: None)
            self.assertEqual(1, opener.calls)




if __name__ == "__main__":
    unittest.main()
