import { parseArgs } from "node:util";
import { join } from "node:path";
import { CommandFailure, bundleIdentity, command, main, plist, root, scratchPath } from "../../shared/lib/index.ts";
import { isolateIntegrations } from "./isolate.ts";
import { signApp } from "../bundle/sign.ts";

if (import.meta.main) await main(async () => {
    const args = process.argv.slice(2);
    const { values } = parseArgs({ args, strict: false, allowPositionals: true, options: {
        server: { type: "string" }, snapshot: { type: "string" }, help: { type: "boolean" },
    } });
    const usage = "Usage: bun run snapshot --server <url> --channel <id> --appearance light|dark "
        + "--size 1280x840 --snapshot <file.png> [--state <name>]";
    if (values.help) { console.log(usage); return; }
    if (!values.server || !values.snapshot) {
        throw new CommandFailure(64, `${usage}\nSnapshot rendering requires an explicit server and PNG destination.`);
    }
    // The harness exists only in debug builds, so a release CONFIGURATION can't take a snapshot.
    const result = await command([process.execPath, join(root, "scripts/desktop/bundle/index.ts"), "--no-open"],
        { quiet: true, env: { CONFIGURATION: "debug" } });
    process.stderr.write(result.stdout);
    process.stderr.write(result.stderr);
    const app = join(scratchPath(), "Toy Box.app");
    // Its own identifier keeps a pose's settings out of the user's app.
    await plist(join(app, "Contents/Info.plist"), [`Set :CFBundleIdentifier ${bundleIdentity}.snapshot`]);
    await isolateIntegrations(app);
    await signApp(app);
    await command([join(scratchPath(), "Toy Box.app/Contents/MacOS/ToyBoxDesktop"), ...args]);
});
