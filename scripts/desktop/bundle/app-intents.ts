import { join } from "node:path";
import { plist } from "../../shared/lib/index.ts";
import { appIntentsExtractor, swiftBuildObjects } from "../../shared/lib/app-intents.ts";
import { desktopExtensions, extensionBundle, validateControlMetadata } from "./extensions.ts";

/** What Siri and Shortcuts need from the Mac app's own App Intents. */
function validateShortcutsMetadata(contents: string) {
    const metadata = JSON.parse(contents) as { actions?: object; entities?: object };
    const missing = ["CatchMeUpIntent", "OpenChannelIntent", "SendMessageIntent", "CatchUpSnippetIntent", "ReplyIntent",
        "OpenToyBoxControlIntent", "OpenRequestIntent", "ReplyToRequestIntent"]
        .filter(intent => !Object.hasOwn(metadata.actions ?? {}, intent));
    if (!Object.hasOwn(metadata.entities ?? {}, "WaitingRequestEntity")) missing.push("WaitingRequestEntity");
    if (!contents.includes('"com.apple.appintents.entity.Indexed"')) missing.push("the Indexed entity protocol");
    if (missing.length) throw new Error(`Siri and Shortcuts metadata is missing ${missing.join(", ")}.`);
}

export async function extractAppIntents(app: string, scratch: string, configuration: string,
    sdk: string, minimumOS: string) {
    const extract = await appIntentsExtractor({ family: "macOS", sdk, deploymentTarget: minimumOS,
        triple: `arm64-apple-macos${minimumOS}` }, scratch);
    const variant = configuration === "release" ? "Release" : "Debug";
    async function extractModule(module: string, sources: string, target: string, bundle: string, binaryName: string,
        output: string, dependencies: string[]) {
        const metadata = await extract({ module, sources, objects: swiftBuildObjects(scratch, variant, target),
            bundleIdentifier: await plist(join(bundle, "Contents/Info.plist"), ["Print :CFBundleIdentifier"]),
            binary: join(bundle, "Contents/MacOS", binaryName), output, dependencies });
        validateControlMetadata(await Bun.file(metadata).text());
        return metadata;
    }

    const shared = await extractModule("ToyBoxControlIntents", "Sources/Desktop/ToyBoxControlIntents",
        "ToyBoxControlIntents-t", app, "ToyBoxDesktop", join(scratch, "appintents/ToyBoxControlIntents/output"), []);
    const desktop = await extractModule("ToyBoxDesktop", "Sources/Desktop/ToyBoxDesktop", "ToyBoxDesktop-p", app,
        "ToyBoxDesktop", join(app, "Contents/Resources"), [shared]);
    validateShortcutsMetadata(await Bun.file(desktop).text());
    const widget = extensionBundle(app, desktopExtensions.widget);
    await extractModule("ToyBoxDesktopWidget", "Sources/Desktop/Extensions/ToyBoxDesktopWidget", "ToyBoxDesktopWidget-p",
        widget, "ToyBoxDesktopWidget", join(widget, "Contents/Resources"), [shared]);
}
