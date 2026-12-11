// Runs one script in an existing Incus computer through upstream's own provider code, with the
// restricted certificate the module made (tests/support/incus-vm.nix). Prints one JSON line:
// { code, output }. Arguments: instance name, bot id, script. Environment: the paths and
// values the module hands the API and worker.
import { readFileSync } from "node:fs";
import type { AdapterContext, ComputerRef } from "@rakazo/adapter-kit";
import { IncusSandboxProvider } from "../../../packages/adapters/src/providers/computer/incus/incus-sandbox.js";

const env = process.env;
const [name, botId, script] = process.argv.slice(2);
if (!name || !botId || script === undefined) throw new Error("usage: incus-exec NAME BOT SCRIPT");

const provider = new IncusSandboxProvider({
  url: env.INCUS_SANDBOX_URL!,
  clientCert: readFileSync(env.INCUS_SANDBOX_CLIENT_CERT!, "utf8"),
  clientKey: readFileSync(env.INCUS_SANDBOX_CLIENT_KEY!, "utf8"),
  serverCert: readFileSync(env.INCUS_SANDBOX_SERVER_CERT!, "utf8"),
  project: env.INCUS_SANDBOX_PROJECT,
  homeMount: env.INCUS_SANDBOX_HOME_MOUNT === "true",
});
const computer: ComputerRef = { id: name, botId, kind: "incus", providerRef: name };
const context: AdapterContext = {
  operationId: "operation",
  traceId: "trace",
  spaceId: "space",
  userId: "user",
  signal: AbortSignal.timeout(600_000),
};

let output = "";
let code: number | undefined;
for await (const event of provider.execute(computer, { argv: ["bash", "-c", script] }, context)) {
  if (event.type === "exit") code = event.code;
  else output += event.data;
}
console.log(`RESULT ${JSON.stringify({ code, output })}`);
