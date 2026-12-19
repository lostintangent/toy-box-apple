import { join } from "node:path";
import { plist } from "../../shared/lib/index.ts";
import { appIntentsExtractor, swiftBuildObjects } from "../../shared/lib/app-intents.ts";

/**
 * Writes `Metadata.appintents` for the phone's App Intents: the app's own, then its widget's, which
 * include the intents `ToyBoxMobileIntegrations` shares with it.
 */
export async function mobileAppIntents(scratch: string, device: boolean, configuration: string,
    sdk: string, minimumOS: string, environment: NodeJS.ProcessEnv) {
    const platform = device ? "iphoneos" : "iphonesimulator";
    const extract = await appIntentsExtractor({ family: "iOS", sdk, deploymentTarget: minimumOS,
        triple: `arm64-apple-ios${minimumOS}${device ? "" : "-simulator"}`, environment }, scratch);
    const variant = `${configuration === "release" ? "Release" : "Debug"}-${platform}`;
    async function extractModule(module: string, sources: string, target: string, bundle: string, binaryName: string,
        output: string, dependencies: string[]) {
        return extract({ module, sources, objects: swiftBuildObjects(scratch, variant, target),
            bundleIdentifier: await plist(join(bundle, "Info.plist"), ["Print :CFBundleIdentifier"]),
            binary: join(bundle, binaryName), output, dependencies });
    }
    return {
        app: (app: string) => extractModule("ToyBoxMobile", "Sources/Mobile/ToyBoxMobile", "ToyBoxMobile-p",
            app, "ToyBoxMobile", app, []),
        widget: async (bundle: string) => {
            const shared = await extractModule("ToyBoxMobileIntegrations", "Sources/Mobile/ToyBoxMobileIntegrations",
                "ToyBoxMobileIntegrations-t", bundle, "ToyBoxMobileWidget",
                join(scratch, "appintents/ToyBoxMobileIntegrations/output"), []);
            await extractModule("ToyBoxMobileWidget", "Sources/Mobile/Extensions/ToyBoxMobileWidget",
                "ToyBoxMobileWidget-p", bundle, "ToyBoxMobileWidget", bundle, [shared]);
        },
    };
}
