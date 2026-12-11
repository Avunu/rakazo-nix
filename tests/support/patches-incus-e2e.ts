// Runs the patched Incus provider against a real Incus server (tests/patches-incus-vm.nix).
// Each RESULT line is read back by the test script.
import { mkdirSync, readFileSync } from "node:fs";
import { request } from "node:https";
import type { AdapterContext, ComputerRef } from "@rakazo/adapter-kit";
import { IncusSandboxProvider } from "../../../packages/adapters/src/providers/computer/incus/incus-sandbox.js";

const env = process.env;
const options = {
  url: env.INCUS_URL!,
  clientCert: readFileSync(env.CLIENT_CERT!, "utf8"),
  clientKey: readFileSync(env.CLIENT_KEY!, "utf8"),
  serverCert: readFileSync(env.SERVER_CERT!, "utf8"),
  project: "computers",
  computerImage: env.IMAGE!,
  readyTimeoutMs: 240_000,
};
const HOMES = env.HOMES!;

const context = (): AdapterContext => ({
  operationId: "operation",
  traceId: "trace",
  spaceId: "space",
  userId: "user",
  signal: AbortSignal.timeout(900_000),
});
const say = (key: string, value: unknown) => console.log(`RESULT ${key} ${JSON.stringify(value)}`);

async function run(provider: IncusSandboxProvider, computer: ComputerRef, script: string) {
  let output = "";
  let code: number | undefined;
  for await (const event of provider.execute(computer, { argv: ["bash", "-c", script] }, context())) {
    if (event.type === "exit") code = event.code;
    else output += event.data;
  }
  return { code, output: output.trim() };
}

/** What Incus says when the restricted certificate asks for something the project forbids. */
function patchInstance(name: string, body: unknown): Promise<string> {
  return new Promise((resolve, reject) => {
    const req = request(
      new URL(`/1.0/instances/${name}?project=computers`, options.url),
      {
        method: "PATCH",
        cert: options.clientCert,
        key: options.clientKey,
        ca: options.serverCert,
        checkServerIdentity: () => undefined,
        headers: { "content-type": "application/json" },
      },
      (response) => {
        let text = "";
        response.on("data", (chunk) => (text += chunk));
        response.on("end", () => resolve(text));
      },
    );
    req.on("error", reject);
    req.end(JSON.stringify(body));
  });
}

const mounted = new IncusSandboxProvider({ ...options, homeMount: true });
const plain = new IncusSandboxProvider(options);

// The mount on: files written by the computer land in the server's home, owned by uid 1000.
const homeA = `${HOMES}/bot-a`;
mkdirSync(homeA, { recursive: true });
const first = await mounted.provision({ botId: "bot-a", homePath: homeA }, context());
say("a.fresh", first.fresh);
say("a.hasMountedHome", await mounted.hasMountedHome(first, context()));
say("a.keepsHome", await mounted.keepsHome(first));
say(
  "a.write",
  await run(
    mounted,
    first,
    [
      "set -e",
      "id -u",
      "echo data > /home/rakazo/a.txt",
      "ln -s a.txt /home/rakazo/link",
      "mkdir -m 700 /home/rakazo/empty",
      "mkdir -p /home/rakazo/proj/.venv/bin",
      "echo x > /home/rakazo/proj/.venv/bin/python",
      "head -c 104857600 /dev/zero > /home/rakazo/big",
    ].join("\n"),
  ),
);
// An instance started with the mount is still reported as mounted once the setting is off.
say("a.offHasMountedHome", await plain.hasMountedHome(first, context()));
say("a.offKeepsHome", await plain.keepsHome(first));
// Incus refuses the device option that would need no id mapping, in a restricted project.
say(
  "a.shiftRefused",
  await patchInstance(first.providerRef!, {
    devices: {
      shifted: { type: "disk", source: homeA, path: "/mnt/shifted", shift: "true" },
    },
  }),
);
await mounted.stop(first, context());

// A new instance, on a later start, sees everything.
const second = await mounted.provision({ botId: "bot-a", homePath: homeA }, context());
say("a2.fresh", second.fresh);
say(
  "a2.read",
  await run(
    mounted,
    second,
    "cat /home/rakazo/a.txt; readlink /home/rakazo/link; stat -c %s /home/rakazo/big; stat -c %a /home/rakazo/empty; cat /home/rakazo/proj/.venv/bin/python",
  ),
);
await mounted.destroy(second, context());

// The mount off: the instance has no device, and the home is the image's own.
const other = await plain.provision(
  { botId: "bot-b", homePath: `${HOMES}/bot-b` },
  context(),
);
say("b.hasMountedHome", await plain.hasMountedHome(other, context()));
say("b.keepsHome", await plain.keepsHome(other));
say("b.write", await run(plain, other, "id -u; touch /home/rakazo/x; ls -a /home/rakazo"));
await plain.destroy(other, context());

// The project decides what may be mounted, whatever the provider asks for.
for (const [key, source] of [
  ["outside", "/etc"],
  ["dotdot", `${HOMES}/../../../etc`],
] as const) {
  try {
    await mounted.provision({ botId: `bot-${key}`, homePath: source }, context());
    say(`c.${key}`, "provisioned");
  } catch (error) {
    say(`c.${key}`, error instanceof Error ? error.message : String(error));
  }
}
