"""Open an HTTP request for the flow runtime and read its answer, retrying a transient failure.

  flow_http.fetch(req, timeout=30, open_url=urllib.request.urlopen, replay=None) -> the answer's bytes

A connection that was never made (network or host unreachable or down, refused, a name that did
not resolve yet) is retried for every request, since nothing reached the server. A connection that
was made and then failed (reset, closed with no answer, timed out, cut short) and a 502, 503 or 504
from a gateway are retried only for a request that is safe to send again: every method but POST,
and a POST whose caller passes replay=True because a second copy changes nothing. Any other HTTP
status, every 4xx included, is never retried. ATTEMPTS attempts in all, waiting DELAYS seconds
between them, and each retry is logged to stderr naming its attempt. Once the attempts are spent the
last failure is raised: urllib.error.HTTPError for a status, else urllib.error.URLError.
"""
import errno
import http.client
import socket
import ssl
import sys
import time
import urllib.error
import urllib.request

ATTEMPTS = 4
DELAYS = (1, 2, 4)
GATEWAY = frozenset({502, 503, 504})
UNSENT = frozenset({errno.ENETUNREACH, errno.ENETDOWN, errno.EHOSTUNREACH, errno.EHOSTDOWN, errno.ECONNREFUSED})
REPLAYED = frozenset({"GET", "HEAD", "OPTIONS", "PUT", "PATCH", "DELETE"})


def reason_of(error):
    return error.reason if isinstance(error, urllib.error.URLError) else error


def unsent(error):
    """Whether the request never reached the server: the connection itself could not be made."""
    if isinstance(error, urllib.error.HTTPError):
        return False
    reason = reason_of(error)
    return isinstance(reason, socket.gaierror) or getattr(reason, "errno", None) in UNSENT


def transient(error):
    """Whether the failure may pass on its own: a gateway status, or a connection or protocol failure
    other than a certificate the client refuses."""
    if isinstance(error, urllib.error.HTTPError):
        return error.code in GATEWAY
    reason = reason_of(error)
    return isinstance(reason, (OSError, http.client.HTTPException)) and not isinstance(reason, ssl.SSLCertVerificationError)


def retried(error, replay):
    return unsent(error) or (replay and transient(error))


def describe(error):
    if isinstance(error, urllib.error.HTTPError):
        return f"HTTP {error.code}"
    reason = reason_of(error)
    return f"{type(reason).__name__}: {reason}" if str(reason) else type(reason).__name__


def fetch(req, timeout=30, open_url=urllib.request.urlopen, replay=None, sleep=time.sleep, log=None):
    """The body of req's answer, after up to ATTEMPTS attempts (see the module's usage)."""
    method = req.get_method()
    replay = method in REPLAYED if replay is None else replay
    for attempt in range(1, ATTEMPTS + 1):
        try:
            with open_url(req, timeout=timeout) as resp:
                return resp.read()
        except (OSError, http.client.HTTPException) as e:
            error = e if isinstance(e, urllib.error.URLError) else urllib.error.URLError(e)
            if attempt == ATTEMPTS or not retried(error, replay):
                if error is e:
                    raise
                raise error from e
            if isinstance(error, urllib.error.HTTPError):
                error.close()
            delay = DELAYS[min(attempt, len(DELAYS)) - 1]
            print(f"flow_http: {method} {req.full_url.split('?')[0]} failed ({describe(error)}); "
                  f"attempt {attempt} of {ATTEMPTS}, retrying in {delay}s", file=log or sys.stderr, flush=True)
            sleep(delay)
