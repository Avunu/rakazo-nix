// Puts the harness's providers in upstream's table, which the factory, the environment, Settings
// and the capabilities all read. Imported before anything of upstream's runs.
import { computerProviders } from "../../../../packages/adapters/src/computers/computer-providers.js";
import { nixIncusComputer } from "./incus.js";

computerProviders.incus = nixIncusComputer;
