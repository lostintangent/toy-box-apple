#!/usr/bin/env bun
import { parseArgs } from "node:util";
import { catalogEntry, createCatalogRoute, workingAgents } from "./channels/catalog-stream.ts";
import { createDemoServer, loadDemoFixture, type DemoServer } from "./channels/demo-server.ts";
import { createGroupedChannels } from "./channels/grouped-channels.ts";
import { type Snapshot } from "./channels/types.ts";
import { createDemoPushRoutes } from "./channels/push-routes.ts";
import { writeHistoryPage } from "./channels/history-channel.ts";
import { createDemoScreens } from "./channels/screens.ts";
import { createDemoTerminal } from "./channels/terminal.ts";
import { createDemoProviderRoutes } from "./channels/provider-routes.ts";
import { createDemoModelRoutes } from "./channels/model-routes.ts";
import { createDemoServerRoutes } from "./channels/server-routes.ts";

function installDemoCatalogRoutes(demo: Pick<DemoServer, "server" | "snapshot" | "onChange" | "isDeleted">, port: number) {
    const push = createDemoPushRoutes();
    const screens = createDemoScreens();
    const terminal = createDemoTerminal();
    const release = createDemoServerRoutes(demo.server, { id: `studio-demo-${port}`, computer: "Studio Demo" });
    const providers = createDemoProviderRoutes();
    const grouped = createGroupedChannels(loadDemoFixture(), demo.snapshot().channel.id);
    const models = createDemoModelRoutes(() => demo.snapshot() as Snapshot);
    demo.server.on("upgrade", (request, socket, head) => {
        if (!terminal.upgrade(request, socket, head)) screens.upgrade(request, socket, head);
    });
    const catalog = createCatalogRoute(() => {
        const { lead: { name, role, avatar }, channel, request, members, presence } = demo.snapshot();
        const deleted = demo.isDeleted();
        return {
            lead: { name, role, avatar },
            channels: [...(deleted ? [] : [catalogEntry(channel, request)]), ...grouped.entries()],
            members: deleted ? [] : members,
            working: deleted ? [] : workingAgents(presence),
        };
    });
    demo.onChange(catalog.publish);
    grouped.onChange(catalog.publish);
    const handlers = demo.server.listeners("request");
    if (handlers.length !== 1) throw new Error("Expected the demo server's single HTTP handler.");
    const originalHandler = handlers[0];
    demo.server.removeListener("request", originalHandler);
    demo.server.on("request", (request, response) => {
        const url = new URL(request.url ?? "/", "http://127.0.0.1");
        const route = push.match(url.pathname);
        if (route) {
            void push.handle(request, response, route).catch(error => {
                console.error("Demo push registration failed:", error);
                response.writeHead(500, { "Content-Type": "application/json" });
                response.end(JSON.stringify({ error: "Could not register push delivery." }));
            });
            return;
        }
        if (screens.handle(request, response, url)) return;
        if (release.handle(request, response, url)) return;
        const snapshot = demo.snapshot();
        if (request.method === "GET"
            && url.pathname === `/api/v1/channels/${encodeURIComponent(snapshot.channel.id)}/messages`) {
            writeHistoryPage(response, url, snapshot.messages, snapshot.revision);
            return;
        }
        if (request.method === "GET" && url.pathname === "/api/v1/channels") {
            catalog.serve(request, response);
            return;
        }
        if (models.handle(request, response, url)) return;
        if (providers.handle(request, response, url)) return;
        if (grouped.handle(request, response, url)) return;
        originalHandler(request, response);
    });
    return { push, catalog, screens, terminal, release, grouped };
}

if (import.meta.main) {
    const { positionals } = parseArgs({ args: process.argv.slice(2), allowPositionals: true, options: {} });
    if (positionals.length) throw new Error("Usage: bun run demo");
    const port = Number(process.env.TOY_BOX_DEMO_PORT ?? 3210);
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("Invalid TOY_BOX_DEMO_PORT.");
    const snapshotPath = process.env.TOY_BOX_DEMO_SNAPSHOT;
    const initial: Snapshot | undefined = snapshotPath ? await Bun.file(snapshotPath).json() : undefined;
    const demo = createDemoServer(initial);
    // The demo server makes dates recent. Restore an exported snapshot without that adjustment.
    if (initial) demo.replace(initial);
    if (process.env.TOY_BOX_DEMO_LONG_MARKDOWN !== undefined) {
        if (process.env.TOY_BOX_DEMO_LONG_MARKDOWN !== "1") {
            throw new Error("TOY_BOX_DEMO_LONG_MARKDOWN must be 1.");
        }
        const snapshot = demo.snapshot();
        const messages: Snapshot["messages"] = snapshot.messages;
        const message = messages.find(({ id }) => id === "fixture-progress");
        if (!message) throw new Error("The demo snapshot has no fixture-progress message.");
        message.content = (await Bun.file(new URL("./fixtures/progress-message.md", import.meta.url)).text()).trimEnd();
        demo.replace(snapshot);
        const artifacts: Snapshot["artifacts"] = demo.snapshot().artifacts;
        const artifact = artifacts.find(({ id }) => id === "machine:/demo/Interaction notes.md");
        if (!artifact) throw new Error("The demo snapshot has no Interaction notes artifact.");
        demo.setResource(artifact.url, await Bun.file(
            new URL("./fixtures/interaction-notes-long.md", import.meta.url)
        ).text());
    }
    const { catalog, screens, terminal, release, grouped } = installDemoCatalogRoutes(demo, port);
    demo.server.on("error", error => { console.error(error); process.exitCode = 1; });
    demo.server.listen(port, "127.0.0.1", () => {
        console.log(`Toy Box fixture: http://127.0.0.1:${port} · channel ${demo.snapshot().channel.id}`);
        console.log("The catalog serves the fixture's lead profile and each agent's model. No agents or models run.");
    });
    for (const signal of ["SIGINT", "SIGTERM"] as const) {
        process.once(signal, () => {
            catalog.close();
            screens.close();
            terminal.close();
            release.close();
            void grouped.close();
            const wasUp = release.isUp;
            void demo.close().catch(error => {
                // A server down for a restart has stopped listening already.
                if (!wasUp) return;
                console.error(error);
                process.exitCode = 1;
            });
        });
    }
}
