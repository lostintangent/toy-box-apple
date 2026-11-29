import { join } from "node:path";
import { command, main, root } from "../../shared/lib/index.ts";
import { configureExtension, desktopExtensions, extensionBundle } from "./extensions.ts";

export async function signApp(app: string, options = ["--force", "--timestamp=none", "--sign", "-"], entitlements?: string) {
    const production = options[options.indexOf("--sign") + 1] !== "-";
    const extensionOptions = options.includes("--options") ? options : [...options, "--options", "runtime"];
    let productionWidget = false;
    for (const extension of Object.values(desktopExtensions)) {
        const bundle = extensionBundle(app, extension);
        if (!await Bun.file(join(bundle, "Contents/Info.plist")).exists()) continue;
        await configureExtension(app, extension, production);
        const grouped = production && extension === desktopExtensions.widget;
        productionWidget ||= grouped;
        await command(["codesign", ...extensionOptions, "--entitlements",
            join(root, `Resources/Desktop/${grouped ? "Widget" : "Share"}.entitlements`), bundle]);
        await command(["codesign", "--verify", "--strict", bundle]);
    }
    const framework = join(app, "Contents/Frameworks/Sparkle.framework");
    for (const component of [
        join(framework, "Versions/Current/Autoupdate"),
        join(framework, "Versions/Current/Updater.app"), framework,
    ]) {
        await command(["codesign", ...options, component]);
        await command(["codesign", "--verify", "--strict", component]);
    }
    await command(["codesign", ...options, "--entitlements", entitlements
        ?? join(root, productionWidget ? "Resources/Desktop/WidgetHost.entitlements" : "Resources/Desktop/Release.entitlements"), app]);
    await command(["codesign", "--verify", "--strict", app]);
}

if (import.meta.main) await main(async () => {
    const [app, ...options] = process.argv.slice(2);
    if (!app) throw new Error("Usage: bun scripts/desktop/bundle/sign.ts APP [codesign options]");
    await signApp(app, options.length ? options : undefined);
});
