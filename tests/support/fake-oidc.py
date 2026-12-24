"""A stand-in OpenID Connect provider for the tests: discovery, one signing key, and an
authorization code flow with PKCE that signs in whoever USER_FILE holds, with no questions.

    fake-oidc.py HOST CERT KEY SECRET_FILE USER_FILE

The issuer is https://HOST/application/o/rakazo/. The client id is `rakazo`. The token
endpoint refuses a wrong client secret and a wrong PKCE verifier. The claims are USER_FILE's
JSON, read at each authorization; an empty file refuses the user, as a provider does whose
rules do not admit them.
"""

import base64
import hashlib
import json
import secrets
import ssl
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlencode, urlsplit

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

HOST, CERT, KEY, SECRET_FILE, USER_FILE = sys.argv[1:]
ISSUER = f"https://{HOST}/application/o/rakazo/"
SIGNING_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
CODES: dict[str, dict] = {}


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def number(value: int) -> str:
    return b64(value.to_bytes((value.bit_length() + 7) // 8, "big"))


def id_token(claims: dict) -> str:
    header = b64(json.dumps({"alg": "RS256", "kid": "test"}).encode())
    body = f"{header}.{b64(json.dumps(claims).encode())}"
    signature = SIGNING_KEY.sign(body.encode(), padding.PKCS1v15(), hashes.SHA256())
    return f"{body}.{b64(signature)}"


class Provider(BaseHTTPRequestHandler):
    def reply(self, status: int, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        url = urlsplit(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/application/o/rakazo/.well-known/openid-configuration":
            self.reply(
                200,
                {
                    "issuer": ISSUER,
                    "authorization_endpoint": f"https://{HOST}/authorize",
                    "token_endpoint": f"https://{HOST}/token",
                    "userinfo_endpoint": f"https://{HOST}/userinfo",
                    "jwks_uri": f"https://{HOST}/jwks",
                    "response_types_supported": ["code"],
                    "subject_types_supported": ["public"],
                    "id_token_signing_alg_values_supported": ["RS256"],
                    "code_challenge_methods_supported": ["S256"],
                },
            )
        elif url.path == "/jwks":
            public = SIGNING_KEY.public_key().public_numbers()
            key = {"kty": "RSA", "kid": "test", "use": "sig", "alg": "RS256"}
            self.reply(
                200, {"keys": [{**key, "n": number(public.n), "e": number(public.e)}]}
            )
        elif url.path == "/authorize":
            user = Path(USER_FILE).read_text().strip()
            if not user:
                self.reply(403, {"error": "access_denied"})
                return
            code = secrets.token_urlsafe(16)
            CODES[code] = {"query": query, "user": json.loads(user)}
            back = urlencode({"code": code, "state": query["state"]})
            self.send_response(302)
            self.send_header("Location", f"{query['redirect_uri']}?{back}")
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            self.reply(404, {})

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        form = {k: v[0] for k, v in parse_qs(self.rfile.read(length).decode()).items()}
        client, secret = form.get("client_id"), form.get("client_secret")
        header = self.headers.get("Authorization", "")
        if header.startswith("Basic "):
            pair = base64.b64decode(header[6:]).decode().partition(":")
            client, secret = unquote(pair[0]), unquote(pair[2])
        grant = CODES.pop(form.get("code", ""), None)
        if (client, secret) != ("rakazo", Path(SECRET_FILE).read_text().strip()):
            self.reply(401, {"error": "invalid_client"})
            return
        verifier = hashlib.sha256(form.get("code_verifier", "").encode()).digest()
        if grant is None or grant["query"].get("code_challenge") != b64(verifier):
            self.reply(400, {"error": "invalid_grant"})
            return
        now = int(time.time())
        claims = {
            "iss": ISSUER,
            "aud": "rakazo",
            "iat": now,
            "exp": now + 300,
            **grant["user"],
        }
        if "nonce" in grant["query"]:
            claims["nonce"] = grant["query"]["nonce"]
        self.reply(
            200,
            {
                "access_token": secrets.token_urlsafe(16),
                "token_type": "Bearer",
                "expires_in": 300,
                "id_token": id_token(claims),
            },
        )


server = ThreadingHTTPServer(("127.0.0.1", 443), Provider)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(CERT, KEY)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
