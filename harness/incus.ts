// Upstream's Incus provider, with two things it does not do: mount the server's copy of a bot's
// home (INCUS_SANDBOX_HOME_MOUNT=true) and start a computer from an image already on the Incus
// server (INCUS_SANDBOX_COMPUTER_IMAGE=incus-image://<alias>).
//
// Everything else stays upstream's. The provider makes its instances with one request, so this
// changes that request on its way to Incus, and refuses a computer whose request it did not see.
import { AsyncLocalStorage } from "node:async_hooks";
import path from "node:path";
import type { AdapterContext, ComputerRef } from "@rakazo/adapter-kit";
import type { ComputerProviderDefinition } from "../../../../packages/adapters/src/computers/computer-provider-descriptor.js";
import { incusComputer } from "../../../../packages/adapters/src/providers/computer/incus/incus-computer.js";
import {
  type IncusClient,
  type IncusSandboxOptions,
  IncusSandboxProvider,
} from "../../../../packages/adapters/src/providers/computer/incus/incus-sandbox.js";

// The computer image's user and its home.
const IMAGE_USER = 1000;
const HOME = "/home/rakazo";
const HOME_DEVICE = "rakazo-home";
const SERVER_IMAGE_PREFIX = "incus-image://";

interface InstanceSpec {
  source: { type?: string; protocol?: string };
  config: Record<string, string>;
  devices?: Record<string, Record<string, string>>;
}

interface Start {
  homePath: string;
  rewritten: boolean;
}

export interface NixIncusOptions extends IncusSandboxOptions {
  /**
   * Bind-mount the server's copy of each home into its instance, as Docker computers do, instead
   * of copying files in and out. Incus must see `DATA_DIR/homes` at the same path as the server,
   * and the server must run as uid and gid 1000, the computer image's user.
   */
  homeMount?: boolean;
}

/** The alias in `incus-image://<alias>`, an image already on the Incus server; else undefined. */
export function serverImageAlias(image: string | undefined): string | undefined {
  const name = image?.trim();
  return name?.startsWith(SERVER_IMAGE_PREFIX) ? name.slice(SERVER_IMAGE_PREFIX.length) : undefined;
}

export class NixIncusSandbox extends IncusSandboxProvider {
  private readonly starts = new AsyncLocalStorage<Start>();
  private readonly homeMount: boolean;
  private readonly serverImage: string | undefined;

  constructor(options: NixIncusOptions, client?: IncusClient) {
    super(options, client);
    this.homeMount = options.homeMount === true;
    this.serverImage = serverImageAlias(options.computerImage);
    // Upstream does not export its HTTP client, so take the one it made.
    const incus = this["client"];
    if (typeof incus?.request !== "function") {
      throw new Error("harness: upstream's Incus provider no longer keeps its client in `client`");
    }
    const rewriting: IncusClient = {
      websocket: (...args) => incus.websocket(...args),
      request: (method, url, body, signal) =>
        incus.request(
          method,
          url,
          method === "POST" && url.split("?")[0] === "/1.0/instances" ? this.rewrite(body) : body,
          signal,
        ),
    };
    Object.defineProperty(this, "client", { value: rewriting });
  }

  override async provision(...args: Parameters<IncusSandboxProvider["provision"]>) {
    const [request, context] = args;
    if (this.homeMount && !path.isAbsolute(request.homePath)) {
      throw new Error("Incus can only mount a home from an absolute path");
    }
    const start: Start = { homePath: request.homePath, rewritten: false };
    const computer = await this.starts.run(start, () => super.provision(...args));
    if (computer.fresh && !start.rewritten) {
      await this.destroy(computer, context);
      throw new Error("harness: an Incus computer was made by a request the harness did not see");
    }
    return computer;
  }

  /**
   * The mounted home needs an id mapping that lets the image's user own it: host uid and gid 1000
   * appear as the same ids inside. `raw.idmap` rather than the device's `shift`, which Incus
   * refuses for a project that restricts disk source paths.
   *
   * An image on the server is a whole system, whose init starts the desktop as the image's user.
   * Incus refuses the `oci.*` keys for it.
   */
  private rewrite(body: unknown): InstanceSpec {
    const start = this.starts.getStore();
    if (!start) throw new Error("harness: an Incus instance was requested outside a start");
    const spec = body as InstanceSpec;
    if (spec?.source?.type !== "image" || !spec.config) {
      throw new Error("harness: upstream's request for an Incus instance has another shape");
    }
    const out: InstanceSpec = { ...spec, config: { ...spec.config } };
    if (this.serverImage !== undefined) {
      Object.assign(out, { source: { type: "image", alias: this.serverImage } });
      for (const key of Object.keys(out.config)) {
        if (key.startsWith("oci.")) delete out.config[key];
      }
    }
    if (this.homeMount) {
      if (out.config["raw.idmap"] || out.devices) {
        throw new Error("harness: upstream now sets an id map or devices on Incus instances");
      }
      out.config["raw.idmap"] = `both ${IMAGE_USER} ${IMAGE_USER}`;
      out.devices = { [HOME_DEVICE]: { type: "disk", source: start.homePath, path: HOME } };
    }
    start.rewritten = true;
    return out;
  }

  protected override persistentHome(): boolean {
    return this.homeMount;
  }

  /** Per computer: an instance started before the setting was turned on still needs saving. */
  async keepsHome(computer: ComputerRef): Promise<boolean> {
    return this.homeMount && this.mountsHome(computer, AbortSignal.timeout(30_000));
  }

  /**
   * Asked of the instance even with the setting off: one started with it on mounts the home until
   * it stops, and exporting over that folder would delete its live files.
   */
  async hasMountedHome(computer: ComputerRef, context: AdapterContext): Promise<boolean> {
    return this.mountsHome(computer, context.signal);
  }

  private async mountsHome(computer: ComputerRef, signal: AbortSignal): Promise<boolean> {
    if (computer.kind !== "incus") return false;
    const instance = await this["instance"](computer.providerRef ?? computer.id, signal);
    const devices = (instance as Partial<InstanceSpec> | undefined)?.devices;
    return (
      instance?.config?.["user.rakazo-bot-id"] === computer.botId &&
      devices?.[HOME_DEVICE]?.path === HOME
    );
  }
}

/** Upstream's definition of the Incus provider, making the class above. */
export const nixIncusComputer: ComputerProviderDefinition = {
  ...incusComputer,
  // Mounted only with INCUS_SANDBOX_HOME_MOUNT; the provider answers per instance.
  capabilities: { ...incusComputer.capabilities, serverHomeMount: "optional" },
  // The options are upstream's (incus-computer.ts); harness.test.ts fails when it reads another.
  async create(opts) {
    return new NixIncusSandbox({
      url: opts.incusUrl!,
      clientCert: opts.incusClientCert!,
      clientKey: opts.incusClientKey!,
      serverCert: opts.incusServerCert,
      project: opts.incusProject,
      computerImage: opts.incusComputerImage,
      cpuLimit: opts.incusCpuLimit,
      memoryLimit: opts.incusMemoryLimit,
      processLimit: opts.incusProcessLimit,
      unreferencedMachines: opts.unreferencedMachines,
      homeMount: process.env.INCUS_SANDBOX_HOME_MOUNT === "true",
    });
  },
};
