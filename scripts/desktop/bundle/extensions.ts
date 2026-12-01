import { copyFile, mkdir, rm } from "node:fs/promises";
import { join } from "node:path";
import { command, plist, root, text } from "../../shared/lib/index.ts";

/** The Mac app's extensions, which embed, configure and validate alike. */
export const desktopExtensions = {
    share: { name: "Share extension", executable: "ToyBoxDesktopShare", suffix: ".share",
        point: "com.apple.share-services", info: "Share-Info.plist" },
    widget: { name: "widget extension", executable: "ToyBoxDesktopWidget", suffix: ".widget",
        point: "com.apple.widgetkit-extension", info: "Widget-Info.plist" },
} as const;
type DesktopExtension = (typeof desktopExtensions)[keyof typeof desktopExtensions];

const widgetAppGroup = "RHFNBL7EG4.dev.toybox.desktop";
export const widgetGroupKey = "ToyBoxWidgetAppGroup";
export function extensionBundle(app: string, extension: DesktopExtension) {
    return join(app, "Contents/PlugIns", `${extension.executable}.appex`);
}

function record(value: unknown): Record<string, unknown> | undefined {
    return value !== null && typeof value === "object" && !Array.isArray(value)
        ? value as Record<string, unknown> : undefined;
}

export function validateControlMetadata(contents: string) {
    const metadata = record(JSON.parse(contents));
    const intent = record(record(metadata?.actions)?.OpenToyBoxControlIntent);
    const parameters = intent?.parameters;
    const target = Array.isArray(parameters) && parameters.length === 1 ? record(parameters[0]) : undefined;
    const enumeration = record(record(record(target?.valueType)?.linkEnumeration)?.wrapper);
    const destinations = Array.isArray(metadata?.enums)
        ? metadata.enums.map(record).find(value => value?.identifier === "ToyBoxControlDestination") : undefined;
    const cases = Array.isArray(destinations?.cases) ? destinations.cases.map(value => record(value)?.identifier) : [];
    if (intent?.fullyQualifiedTypeName !== "ToyBoxControlIntents.OpenToyBoxControlIntent"
        || intent.openAppWhenRun !== true || intent.supportedModes !== 2 || intent.isDiscoverable !== false
        || target?.name !== "target" || target.isOptional !== false
        || enumeration?.identifier !== "ToyBoxControlDestination"
        || destinations?.fullyQualifiedTypeName !== "ToyBoxControlIntents.ToyBoxControlDestination"
        || JSON.stringify(cases.toSorted()) !== JSON.stringify(["needsYou", "quickSend"])) {
        throw new Error("Control metadata requires the shared foreground intent and both typed destinations.");
    }
}

function validateControlExports(symbols: string, isWidget: boolean) {
    const required = [
        "ToyBoxControlIntents.OpenToyBoxControlIntent : AppIntents.AppIntent",
        ...(isWidget ? [
            "ToyBoxDesktopWidget.ToyBoxWidgets : SwiftUI.WidgetBundle",
            "ToyBoxDesktopWidget.QuickSendControl : SwiftUI.ControlWidget",
            "ToyBoxDesktopWidget.NeedsYouControl : SwiftUI.ControlWidget",
        ] : []),
    ];
    for (const name of required) {
        if (!symbols.includes(`protocol conformance descriptor for ${name} in `)) {
            throw new Error(`Missing compiled control conformance: ${name}.`);
        }
    }
}

export async function embedExtensions(bin: string, app: string, sdkVersion: string, minimumOS: string) {
    for (const extension of Object.values(desktopExtensions)) {
        const bundle = extensionBundle(app, extension);
        await rm(bundle, { recursive: true, force: true });
        await mkdir(join(bundle, "Contents/MacOS"), { recursive: true });
        const binary = join(bundle, "Contents/MacOS", extension.executable);
        await copyFile(join(bin, extension.executable), binary);
        await copyFile(join(root, "Resources/Desktop", extension.info), join(bundle, "Contents/Info.plist"));
        // Stamps the SDK version, or macOS draws the extension without Liquid Glass.
        await command(["xcrun", "vtool", "-set-build-version", "macos", minimumOS, sdkVersion,
            "-replace", "-output", binary, binary]);
    }
}

function dictionary(node: Bun.XML.Node) {
    const children = (node: Bun.XML.Node) => node.children.filter((child): child is Bun.XML.Node =>
        typeof child !== "string" && "name" in child);
    const dict = children(node).find(child => child.name === "dict");
    if (!dict) throw new Error("The app and extensions require plist dictionaries.");
    return { dict, elements: children(dict) };
}

/** Gives an extension its host's identity and version, and the widget its app group in production. */
export async function configureExtension(app: string, extension: DesktopExtension, production: boolean) {
    const appKeys = dictionary(Bun.XML.parse(await Bun.file(join(app, "Contents/Info.plist")).text(), { compact: false }))
        .elements;
    const path = join(extensionBundle(app, extension), "Contents/Info.plist");
    const extensionNode = Bun.XML.parse(await Bun.file(path).text(), { compact: false });
    const extensionKeys = dictionary(extensionNode).elements;
    for (const key of ["CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"]) {
        const source = appKeys[appKeys.findIndex(node => node.name === "key" && node.children.join("") === key) + 1];
        const target = extensionKeys[extensionKeys.findIndex(node => node.name === "key" && node.children.join("") === key) + 1];
        if (source?.name !== "string" || target?.name !== "string") throw new Error(`Missing bundle metadata: ${key}.`);
        target.children = [source.children.join("") + (key === "CFBundleIdentifier" ? extension.suffix : "")];
    }
    await Bun.write(path, `<?xml version="1.0" encoding="UTF-8"?>\n${Bun.XML.stringify(extensionNode)}\n`);
    if (extension !== desktopExtensions.widget) return;
    for (const path of [join(app, "Contents/Info.plist"), join(extensionBundle(app, extension), "Contents/Info.plist")]) {
        const node = Bun.XML.parse(await Bun.file(path).text(), { compact: false });
        const { dict, elements } = dictionary(node);
        const index = elements.findIndex(child => child.name === "key" && child.children.join("") === widgetGroupKey);
        if (index >= 0) elements.splice(index, 2);
        if (production) elements.push(
            Bun.XML.parse(`<key>${widgetGroupKey}</key>`, { compact: false }),
            Bun.XML.parse(`<string>${widgetAppGroup}</string>`, { compact: false }),
        );
        dict.children = elements;
        await Bun.write(path, `<?xml version="1.0" encoding="UTF-8"?>\n${Bun.XML.stringify(node)}\n`);
    }
}

export async function validateExtensions(app: string) {
    const host = join(app, "Contents/Info.plist");
    const production = (await Bun.file(host).text()).includes(`<string>${widgetAppGroup}</string>`);
    for (const extension of Object.values(desktopExtensions)) {
        const bundle = extensionBundle(app, extension), info = join(bundle, "Contents/Info.plist");
        const isWidget = extension === desktopExtensions.widget;
        for (const key of ["CFBundleVersion", "CFBundleShortVersionString"]) {
            if (await plist(info, [`Print :${key}`]) !== await plist(host, [`Print :${key}`])) {
                throw new Error(`The ${extension.name} ${key} must match its containing app.`);
            }
        }
        if (await plist(info, ["Print :CFBundleIdentifier"]) !== `${await plist(host, ["Print :CFBundleIdentifier"])}${extension.suffix}`
            || await plist(info, ["Print :NSExtension:NSExtensionPointIdentifier"]) !== extension.point) {
            throw new Error(`The ${extension.name} identity or extension point is invalid.`);
        }
        const binary = join(bundle, "Contents/MacOS", extension.executable);
        if (await text(["xcrun", "lipo", "-archs", binary]) !== "arm64") {
            throw new Error(`The ${extension.name} must contain only arm64.`);
        }
        const versions = await text(["xcrun", "vtool", "-show-build", binary]);
        const sdks = [...versions.matchAll(/^\s*sdk\s+(\S+)/gm)].map(match => match[1]);
        if (!sdks.length || sdks.some(version => !/^\d+(?:\.\d+)*$/.test(version) || Number(version.split(".")[0]) < 27)) {
            throw new Error(`The ${extension.name} requires a macOS SDK 27 or later stamp.`);
        }
        if (isWidget) {
            for (const [path, executable] of [[app, "ToyBoxDesktop"], [bundle, extension.executable]]) {
                validateControlMetadata(await Bun.file(join(path, "Contents/Resources/Metadata.appintents/extract.actionsdata")).text());
                const symbols = await text(["xcrun", "swift-demangle"], {
                    input: await text(["xcrun", "nm", "-U", join(path, "Contents/MacOS", executable)]),
                });
                validateControlExports(symbols, path === bundle);
            }
        }
        await command(["codesign", "--verify", "--strict", bundle]);
        const display = await command(["codesign", "--display", "--verbose=4", bundle], { quiet: true });
        const signature = display.stdout.toString() + display.stderr.toString();
        if (!/flags=.*runtime/.test(signature)) throw new Error(`The ${extension.name} signature is missing hardened runtime.`);
        const parsed = Bun.XML.parse(await text(["codesign", "--display", "--entitlements", "-", "--xml", bundle])) as {
            plist?: { dict?: { key?: string | string[]; true?: unknown; array?: { string?: string } } };
        };
        const dict = parsed.plist?.dict;
        const keys = typeof dict?.key === "string" ? [dict.key] : dict?.key;
        const grouped = isWidget && production;
        const expected = ["com.apple.security.app-sandbox", ...(grouped ? ["com.apple.security.application-groups"] : [])];
        if (!dict || !Object.hasOwn(dict, "true") || JSON.stringify(keys?.toSorted()) !== JSON.stringify(expected.toSorted())
            || (grouped && dict.array?.string !== widgetAppGroup)) {
            throw new Error(`The ${extension.name} must be sandboxed with only ${grouped ? "its production app group" : "App Sandbox"}.`);
        }
        if (!grouped) continue;
        if (!signature.includes(`TeamIdentifier=${widgetAppGroup.split(".")[0]}`)) {
            throw new Error("The widget signing team must own its app group.");
        }
        const hostEntitlements = Bun.XML.parse(await text(["codesign", "--display", "--entitlements", "-", "--xml", app])) as {
            plist?: { dict?: { key?: string[]; array?: { string?: string } } };
        };
        if (hostEntitlements.plist?.dict?.array?.string !== widgetAppGroup
            || JSON.stringify(hostEntitlements.plist.dict.key?.toSorted()) !== JSON.stringify([
                "com.apple.security.application-groups", "com.apple.security.device.audio-input",
            ])) {
            throw new Error("The host must have only audio-input and its widget app group.");
        }
        for (const path of [host, info]) {
            if (await plist(path, [`Print :${widgetGroupKey}`]) !== widgetAppGroup) {
                throw new Error("The host and widget must use the same app group.");
            }
        }
    }
}
