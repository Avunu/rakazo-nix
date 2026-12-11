"""Get a read-only Beeper Desktop token for the bridge, via OAuth with PKCE.

Usage: beeper-bridge-login OUTPUT_FILE

Registers a client with Beeper Desktop, asks for the `read` scope only,
waits for you to approve it in the browser, then writes the token to
OUTPUT_FILE (mode 600) after Beeper confirms its scope is exactly `read`.
"""

from __future__ import annotations

import base64
import hashlib
import http.server
import os
import secrets
import sys
import threading
import urllib.parse
from pathlib import Path

import httpx
from beeper_bridge import TokenError, check_token_is_read_only


def _pkce() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(64)
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .rstrip(b"=")
        .decode()
    )
    return verifier, challenge


def _wait_for_code(
    state: str,
) -> tuple[http.server.HTTPServer, dict[str, str], threading.Event]:
    result: dict[str, str] = {}
    done = threading.Event()

    class Callback(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            query = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(self.path).query))
            if query.get("state") != state:
                self.send_error(400, "state mismatch")
                return
            result.update(query)
            self.send_response(200)
            self.send_header("content-type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(
                b"Done. You can close this tab and go back to the terminal.\n"
            )
            done.set()

        def log_message(self, *args: object) -> None:
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Callback)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, result, done


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = Path(sys.argv[1])
    base = os.environ.get("BEEPER_BASE_URL", "http://127.0.0.1:23373").rstrip("/")
    http = httpx.Client(timeout=15)

    meta = http.get(f"{base}/.well-known/oauth-authorization-server").json()
    if "read" not in meta.get("scopes_supported", []):
        sys.exit(
            f"beeper-bridge-login: Beeper doesn't offer a 'read' scope (it offers {meta.get('scopes_supported')})"
        )

    state = secrets.token_urlsafe(24)
    server, result, done = _wait_for_code(state)
    redirect_uri = f"http://127.0.0.1:{server.server_address[1]}/callback"

    client = http.post(
        meta["registration_endpoint"],
        json={
            "client_name": "Rakazo read-only bridge",
            "redirect_uris": [redirect_uri],
            "grant_types": ["authorization_code"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            "scope": "read",
        },
    )
    client.raise_for_status()
    client_id = client.json()["client_id"]

    verifier, challenge = _pkce()
    url = (
        meta["authorization_endpoint"]
        + "?"
        + urllib.parse.urlencode(
            {
                "response_type": "code",
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "scope": "read",
                "state": state,
                "code_challenge": challenge,
                "code_challenge_method": "S256",
            }
        )
    )
    print(
        "Open this link in a browser on this computer and approve read-only access:\n"
    )
    print(f"  {url}\n")
    print("Waiting for approval (5 minutes)...")
    if not done.wait(timeout=300):
        sys.exit("beeper-bridge-login: timed out waiting for approval")
    server.shutdown()
    if "code" not in result:
        sys.exit(
            f"beeper-bridge-login: approval failed: {result.get('error_description') or result.get('error')}"
        )

    token = http.post(
        meta["token_endpoint"],
        data={
            "grant_type": "authorization_code",
            "code": result["code"],
            "redirect_uri": redirect_uri,
            "client_id": client_id,
            "code_verifier": verifier,
        },
    )
    token.raise_for_status()
    grant = token.json()
    access = grant["access_token"]

    try:
        scope = check_token_is_read_only(base, access, http)
    except TokenError as e:
        sys.exit(f"beeper-bridge-login: not saving the token: {e}")

    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(access + "\n")
    os.replace(tmp, out)
    print(f"Saved a token with scope {scope!r} to {out}.")
    if grant.get("expires_in"):
        print(
            f"Note: Beeper says it expires in {grant['expires_in']} seconds; run this again before then."
        )


if __name__ == "__main__":
    main()
