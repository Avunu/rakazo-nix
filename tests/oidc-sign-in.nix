# services.rakazo.server.oidc on the real server: users of a provider sign in, and nobody else.
# The provider is a stand-in (support/fake-oidc.py) that checks the client secret and PKCE, and
# says `email_verified: false` of everyone, as authentik does by default. The flow is a browser's,
# made with curl: ask Rakazo for the provider's address, follow it there and back, read the session.
# No bot computers, so no Docker.
{
  lib,
  openssl,
  python3,
  runCommand,
  testers,
  nixosModules,
}:
let
  host = "auth.example.test";
  secretFile = "/var/lib/oidc-test/client-secret";
  userFile = "/var/lib/oidc-test/user.json";
  # Test-only, so the key may be in the store.
  tls = runCommand "oidc-test-tls" { nativeBuildInputs = [ openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=${host} \
      -addext subjectAltName=DNS:${host} -keyout $out/key.pem -out $out/cert.pem
  '';
  python = python3.withPackages (ps: [ ps.cryptography ]);
in
testers.runNixOSTest {
  name = "rakazo-oidc-sign-in";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        nixosModules.server
        ./support/test-secrets.nix
      ];
      virtualisation = {
        memorySize = 4096;
        cores = 4;
        diskSize = 8192;
      };
      environment.systemPackages = [ pkgs.jq ];
      networking.hosts."127.0.0.1" = [ host ];
      security.pki.certificateFiles = [ "${tls}/cert.pem" ];
      services.rakazo.server = {
        enable = true;
        computers.provider = "none";
        oidc = {
          issuer = "https://${host}/application/o/rakazo/";
          clientId = "rakazo";
          clientSecretFile = secretFile;
          name = "Example";
        };
      };
      systemd.services = {
        # Node has its own list of authorities.
        rakazo-api.environment.NODE_EXTRA_CA_CERTS = "${tls}/cert.pem";
        oidc-test-provider = {
          wantedBy = [ "multi-user.target" ];
          before = [ "rakazo-api.service" ];
          preStart = ''
            umask 077
            mkdir -p ${dirOf secretFile}
            touch ${userFile}
            [ -s ${secretFile} ] || ${lib.getExe openssl} rand -hex 32 > ${secretFile}
          '';
          script = "exec ${python}/bin/python3 ${./support/fake-oidc.py} ${host} ${tls}/cert.pem ${tls}/key.pem ${secretFile} ${userFile}";
        };
      };
    };

  testScript = ''
    import json
    import shlex
    import time

    WEB = "http://127.0.0.1:5173"
    JSON = f"-H 'Origin: {WEB}' -H 'Content-Type: application/json'"

    def post(path, body):
        """The status and the body of a request to the API, through the web server. The server
        limits sign-ins to a few in ten seconds: those are asked again, so that a refusal here is
        never the limit's."""
        for _ in range(6):
            out = machine.succeed(
                f"curl -sS -w '\\n%{{http_code}}' -c /tmp/jar -b /tmp/jar {JSON} -d {shlex.quote(json.dumps(body))} {WEB}{path}"
            )
            text, _, status = out.rpartition("\n")
            if status != "429":
                return int(status), text
            time.sleep(10)
        raise AssertionError(f"{path} is still limited")

    def session():
        return json.loads(machine.succeed(f"curl -fsS -b /tmp/jar {WEB}/api/auth/get-session"))

    def sign_in(claims):
        """Sign in as the provider's user with these claims (None: one it does not admit), in a
        fresh browser. Returns the last response's status and address, and the session."""
        machine.succeed(
            f"rm -f /tmp/jar; printf %s {shlex.quote(json.dumps(claims) if claims else str())} > ${userFile}"
        )
        status, body = post("/api/auth/sign-in/social", {"provider": "oidc", "callbackURL": "/app"})
        assert status == 200, body
        address = json.loads(body)["url"]
        assert address.startswith("https://${host}/authorize?"), address
        end = machine.succeed(
            f"curl -sSL -o /dev/null -w '%{{http_code}} %{{url_effective}}' -c /tmp/jar -b /tmp/jar {shlex.quote(address)}"
        )
        return end, session()

    machine.wait_for_unit("rakazo.target", timeout=900)
    machine.wait_until_succeeds(
        f"curl -fsS {WEB}/api/auth/capabilities | jq -e '.sso.availability == \"available\"'", timeout=120
    )

    with subtest("the server offers the provider by its name, and no password"):
        offer = json.loads(machine.succeed(f"curl -fsS {WEB}/api/auth/capabilities"))
        assert offer["sso"]["name"] == "Example" and offer["passwordAuth"] is False, offer

    alice = {"sub": "alice-1", "email": "alice@example.com", "name": "Alice", "email_verified": False}

    with subtest("a first sign-in makes the account, though the provider calls the email unverified"):
        end, first = sign_in(alice)
        assert end.endswith("/app"), end
        assert first and first["user"]["email"] == "alice@example.com", first

    with subtest("a second sign-in is the same account, and another user gets their own"):
        _, again = sign_in(alice)
        assert again["user"]["id"] == first["user"]["id"], again
        _, bob = sign_in({**alice, "sub": "bob-1", "email": "bob@example.com", "name": "Bob"})
        assert bob["user"]["email"] == "bob@example.com" and bob["user"]["id"] != first["user"]["id"], bob

    with subtest("a user the provider does not admit gets no session"):
        end, nobody = sign_in(None)
        assert end.startswith("403 https://${host}/") and not nobody, (end, nobody)

    with subtest("nobody signs up with a password, though signups are on"):
        machine.succeed("rm -f /tmp/jar")
        mallory = {"email": "mallory@example.com", "password": "mallory-password-123", "name": "Mallory"}
        for path in ["/api/auth/sign-up/email", "/api/auth/sign-in/email"]:
            status, body = post(path, mallory)
            assert 400 <= status < 500 and not session(), (path, status, body)
            print(f"{path}: {status} {body}")

    with subtest("the client secret reaches the api, and no unit's settings"):
        secret = machine.succeed("cat ${secretFile}").strip()
        for unit in ["rakazo-api", "rakazo-worker", "rakazo-web"]:
            shown = machine.succeed(f"systemctl show {unit} -p Environment -p ExecStart")
            assert secret not in shown, unit
        # The provider checks it, so a wrong one signs nobody in.
        machine.succeed("echo wrong > ${secretFile}.new; cp ${secretFile} /tmp/right; mv ${secretFile}.new ${secretFile}")
        end, refused = sign_in(alice)
        assert not refused and "/app" not in end.replace("error", ""), (end, refused)
        machine.succeed("cp /tmp/right ${secretFile}")
        assert sign_in(alice)[1], "alice cannot sign in with the right secret again"
  '';
}
