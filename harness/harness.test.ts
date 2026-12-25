import { mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import type { AdapterContext, ComputerRef } from "@rakazo/adapter-kit";
import { afterEach, describe, expect, it, vi } from "vitest";
import { incusComputer } from "../../../../packages/adapters/src/providers/computer/incus/incus-computer.js";
import {
  FakeIncus as UpstreamFake,
  running,
} from "../../../../packages/adapters/src/providers/computer/incus/incus-sandbox.test-support.js";
import { type NixIncusOptions, NixIncusSandbox, nixIncusComputer } from "./incus.js";

const context: AdapterContext = {
  operationId: "operation",
  traceId: "trace",
  spaceId: "space",
  userId: "user",
  signal: new AbortController().signal,
};
const HOME = "/var/lib/rakazo/homes/bot-a";
const MOUNT = { "rakazo-home": { type: "disk", source: HOME, path: "/home/rakazo" } };

/** Upstream's in-memory Incus, which also remembers an instance's devices. */
class FakeIncus extends UpstreamFake {
  readonly devices = new Map<string, unknown>();

  override async request(...args: Parameters<UpstreamFake["request"]>) {
    const [method, url, body] = args;
    const response = await super.request(...args);
    if (method === "POST" && url.startsWith("/1.0/instances?")) {
      const { name, devices } = body as { name: string; devices?: unknown };
      if (devices) this.devices.set(name, devices);
    }
    const [, name] = /^\/1\.0\/instances\/([^/?]+)\?/.exec(url) ?? [];
    if (method !== "GET" || !name || !this.devices.has(name)) return response;
    return {
      ...response,
      metadata: { ...(response.metadata as object), devices: this.devices.get(name) },
    };
  }
}

const providerFor = (fake: FakeIncus, options: Partial<NixIncusOptions> = {}) => {
  const provider = new NixIncusSandbox(
    { url: "https://incus.test:8443", clientCert: "cert", clientKey: "key", ...options },
    fake,
  );
  vi.spyOn(
    provider as unknown as { screenGatewayUp: () => Promise<boolean> },
    "screenGatewayUp",
  ).mockResolvedValue(true);
  return provider;
};
const created = (fake: FakeIncus) =>
  fake.requests.find((entry) => entry.method === "POST" && entry.path.startsWith("/1.0/instances?"))
    ?.body as { source: unknown; config: Record<string, string>; devices?: unknown };

async function start(options: Partial<NixIncusOptions>) {
  const fake = new FakeIncus();
  const provider = providerFor(fake, options);
  const computer = await provider.provision({ botId: "bot-a", homePath: HOME }, context);
  return { fake, provider, computer };
}

const roots: string[] = [];
afterEach(async () => {
  await Promise.all(roots.splice(0).map((root) => rm(root, { recursive: true, force: true })));
});

describe("home mount", () => {
  it("is off by default and leaves the instance as it was", async () => {
    const { fake, provider, computer } = await start({});
    expect(created(fake)).not.toHaveProperty("devices");
    expect(created(fake).config).not.toHaveProperty("raw.idmap");
    expect(provider.describe().capabilities.persistentHome).toBe(false);
    await expect(provider.keepsHome(computer)).resolves.toBe(false);
    await expect(provider.hasMountedHome(computer, context)).resolves.toBe(false);
  });

  it("mounts the server's home at the computer's home, mapped to the image's user", async () => {
    const { fake, provider, computer } = await start({ homeMount: true });
    expect(created(fake).devices).toEqual(MOUNT);
    expect(created(fake).config).toMatchObject({
      "raw.idmap": "both 1000 1000",
      "security.idmap.isolated": "true",
      "security.privileged": "false",
    });
    expect(provider.describe().capabilities.persistentHome).toBe(true);
    await expect(provider.keepsHome(computer)).resolves.toBe(true);
    await expect(provider.hasMountedHome(computer, context)).resolves.toBe(true);
  });

  it("gives each of several starts at once its own home", async () => {
    const fake = new FakeIncus();
    const provider = providerFor(fake, { homeMount: true });
    const bots = ["bot-a", "bot-b", "bot-c"];
    await Promise.all(
      bots.map((botId) => provider.provision({ botId, homePath: `/homes/${botId}` }, context)),
    );
    const mounts = fake.requests
      .filter((entry) => entry.method === "POST" && entry.path.startsWith("/1.0/instances?"))
      .map((entry) => entry.body as ReturnType<typeof created>)
      .map((body) => [
        body.config["user.rakazo-bot-id"],
        (body.devices as typeof MOUNT)["rakazo-home"].source,
      ]);
    expect(mounts.sort()).toEqual(bots.map((botId) => [botId, `/homes/${botId}`]));
  });

  it("refuses a relative home path before asking Incus for anything", async () => {
    const fake = new FakeIncus();
    await expect(
      providerFor(fake, { homeMount: true }).provision(
        { botId: "bot-a", homePath: "data/homes/bot-a" },
        context,
      ),
    ).rejects.toThrow("absolute path");
    expect(fake.requests).toEqual([]);
  });

  it("answers per instance, whatever the setting says now", async () => {
    const fake = new FakeIncus();
    for (const [name, botId] of [
      ["mounted", "bot-a"],
      ["plain", "bot-a"],
      ["other", "bot-b"],
    ] as const) {
      fake.instances.set(name, running(botId));
      if (name !== "plain") fake.devices.set(name, MOUNT);
    }
    const ref = (id: string): ComputerRef => ({
      id,
      botId: "bot-a",
      kind: "incus",
      providerRef: id,
    });
    const off = providerFor(fake);
    const on = providerFor(fake, { homeMount: true });
    // Started with the setting on, then the setting turned off: still never exported over.
    await expect(off.hasMountedHome(ref("mounted"), context)).resolves.toBe(true);
    // Started before the setting was turned on: still saved by copying.
    await expect(on.hasMountedHome(ref("plain"), context)).resolves.toBe(false);
    await expect(on.keepsHome(ref("plain"))).resolves.toBe(false);
    await expect(on.hasMountedHome(ref("other"), context)).resolves.toBe(false);
    await expect(on.hasMountedHome(ref("gone"), context)).resolves.toBe(false);
  });
});

describe("an image on the Incus server", () => {
  it("starts a system container from it, with the same isolation and no OCI settings", async () => {
    const { fake } = await start({ computerImage: "incus-image://nixos-abc" });
    const body = created(fake);
    expect(body.source).toEqual({ type: "image", alias: "nixos-abc" });
    expect(Object.keys(body.config).filter((key) => key.startsWith("oci."))).toEqual([]);
    expect(body.config).toMatchObject({
      "user.rakazo-bot-id": "bot-a",
      "security.privileged": "false",
      "security.nesting": "false",
      "security.idmap.isolated": "true",
    });
  });

  it("leaves registry images as they were", async () => {
    const body = created(
      (await start({ computerImage: "registry.example.test/rakazo/computer:v1" })).fake,
    );
    expect(body.source).toMatchObject({ protocol: "oci" });
    expect(body.config["oci.uid"]).toBe("1000");
  });
});

describe("when upstream changes under the harness", () => {
  it("refuses, and removes, a computer made by a request it did not see", async () => {
    const fake = new FakeIncus();
    const provider = providerFor(fake, { homeMount: true });
    // As if upstream made instances some other way.
    Object.defineProperty(provider, "client", { value: fake });
    await expect(
      provider.provision({ botId: "bot-a", homePath: HOME }, context),
    ).rejects.toThrow("did not see");
    expect(fake.instances.size).toBe(0);
  });

  it("passes on every setting upstream's Incus provider reads", () => {
    expect(Object.keys(incusComputer.env ?? {}).sort()).toEqual([
      "incusClientCert",
      "incusClientKey",
      "incusComputerImage",
      "incusCpuLimit",
      "incusMemoryLimit",
      "incusProcessLimit",
      "incusProject",
      "incusServerCert",
      "incusUrl",
    ]);
  });
});

it.each([
  [undefined, false],
  ["", false],
  ["1", false],
  ["true", true],
])("reads INCUS_SANDBOX_HOME_MOUNT=%s", async (value, persistent) => {
  vi.stubEnv("INCUS_SANDBOX_HOME_MOUNT", value);
  const provider = await nixIncusComputer.create({
    incusUrl: "https://incus.test:8443",
    incusClientCert: "cert",
    incusClientKey: "key",
  });
  expect(provider.describe().capabilities.persistentHome).toBe(persistent);
});

describe("registered in upstream's table", () => {
  // A fresh module graph: the table is shared, and upstream's own tests read it.
  const registered = async () => {
    vi.resetModules();
    await import("./register.js");
    const [adapters, kinds, workspace, homes, harness] = await Promise.all([
      import("../../../../packages/adapters/src/index.js"),
      import(
        "../../../../packages/adapters/src/computers/sandbox/sandbox-kind-capabilities.js"
      ),
      import("../../../../packages/adapters/src/computers/computer-workspace.js"),
      import("../../../../packages/adapters/src/storage/home.js"),
      import("./incus.js"),
    ]);
    return { ...adapters, ...kinds, ...workspace, ...homes, ...harness };
  };

  it("is what upstream's factory makes", async () => {
    const upstream = await registered();
    const provider = await upstream.createSandboxProvider("incus", {
      incusUrl: "https://incus.test:8443",
      incusClientCert: "cert",
      incusClientKey: "key",
    });
    expect(provider).toBeInstanceOf(upstream.NixIncusSandbox);
    expect(upstream.sandboxKindCapabilities("incus").serverHomeMount).toBe("optional");
  });

  it.each([
    [false, 1],
    [true, 0],
  ])("with the mount %s, upstream copies the home %i times each way", async (homeMount, copies) => {
    const upstream = await registered();
    const root = await mkdtemp(path.join(os.tmpdir(), "rakazo-incus-home-"));
    roots.push(root);
    const home = new upstream.LocalAgentHomeStore(root);
    const { provider, computer } = await start({ homeMount });
    const imported = vi.spyOn(provider, "importWorkspace").mockResolvedValue(undefined);
    const exported = vi
      .spyOn(provider, "exportWorkspace")
      .mockImplementation(async function* () {});
    await upstream.restoreComputerWorkspace(home, provider, "bot-a", computer, context);
    await upstream.checkpointComputerWorkspace(home, provider, "bot-a", computer, context);
    expect(imported).toHaveBeenCalledTimes(copies);
    expect(exported).toHaveBeenCalledTimes(copies);
  });
});
