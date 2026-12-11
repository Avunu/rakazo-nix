# ruff: noqa: F821 - `machine` and `subtest` come from the NixOS test driver
# Test-script helper: sign in through the web UI's proxy, as a browser would, and read
# the session back with the cookie it set.
def sign_in(email, password, origin="http://127.0.0.1:5173"):
    body = f'{{"email":"{email}","password":"{password}"}}'
    machine.succeed(
        f"curl -fsS -c /tmp/cookies -H 'Origin: {origin}' -H 'Content-Type: application/json'"
        f" -d '{body}' http://127.0.0.1:5173/api/auth/sign-in/email"
    )
    session = machine.succeed(
        "curl -fsS -b /tmp/cookies http://127.0.0.1:5173/api/auth/get-session"
    )
    assert email in session, f"no session for {email}: {session}"
