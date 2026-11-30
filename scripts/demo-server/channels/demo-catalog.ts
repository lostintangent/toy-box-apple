// A demo's catalog: its own channel, then a pinned and an archived one. Each of those is a short,
// read conversation between you and its lead, with no members or request, and older than the demo's
// channel, so that channel stays first in the catalog.
import type { IncomingMessage, ServerResponse } from "node:http";
import { catalogEntry, createCatalogRoute, workingAgents } from "./catalog-stream.ts";
import { createDemoServer, type DemoServer } from "./demo-server.ts";
import { remapChannel, type Snapshot } from "./types.ts";

const channels = [
    {
        group: "pinned", name: "Release checklist", purpose: "Track what each release needs before it ships.",
        age: 3 * 60 * 60_000, messages: [
            "Is the checklist ready for the next release?",
            "Yes. Notarization, the appcast and TestFlight are on it, in the order they run.",
        ],
    },
    {
        group: "archived", name: "Early sketches", purpose: "The workshop's first layouts, kept for reference.",
        age: 9 * 24 * 60 * 60_000, messages: [
            "Can we keep the first sketches somewhere?",
            "They're all here. This channel is archived, so it stays out of the way.",
        ],
    },
] as const;

/** `source` is the demo fixture, and each grouped channel's ID is the demo's and its group, like
 *  `studio-demo-pinned`. The catalog streams every change to any of them. */
export function createDemoCatalog(demo: Pick<DemoServer, "snapshot" | "onChange" | "isDeleted">, source: Snapshot,
                                  now = Date.now()) {
    const base = demo.snapshot().channel.id;
    const demos = channels.map(({ group, name, purpose, age, messages }) => {
        const id = `${base}-${group}`;
        const { lead: { status: _, ...lead }, ...snapshot } = remapChannel(source, id);
        const timestamp = (sequence: number) => new Date(Date.parse("2026-10-01T12:00:00Z") + sequence * 60_000).toISOString();
        return createDemoServer({
            ...snapshot, lead, members: [], presence: {}, request: null, artifacts: [], routines: [], bookmarks: [],
            revision: messages.length,
            channel: {
                ...snapshot.channel, name, purpose, group, tasks: [], latestSequence: messages.length,
                seenThrough: messages.length, completedSequence: null, requestSequence: null,
                updatedAt: timestamp(messages.length),
            },
            messages: messages.map((content, index) => ({
                id: `${id}-${index + 1}`, sequence: index + 1, timestamp: timestamp(index + 1), content,
                sender: index % 2 ? { type: "agent", agentId: id } : { type: "user" },
            })),
        }, now - age);
    });
    const handlers = demos.map(demo => {
        const handler = demo.server.listeners("request")[0] as (request: IncomingMessage, response: ServerResponse) => void;
        return { path: `/api/v1/channels/${encodeURIComponent(demo.snapshot().channel.id)}`, handler };
    });
    const catalog = createCatalogRoute(() => {
        const { lead: { name, role, avatar }, channel, request, members, presence } = demo.snapshot();
        const deleted = demo.isDeleted();
        const grouped = demos.filter(grouped => !grouped.isDeleted()).map(grouped => {
            const { channel, request } = grouped.snapshot();
            return catalogEntry(channel, request);
        });
        return {
            lead: { name, role, avatar },
            channels: [...(deleted ? [] : [catalogEntry(channel, request)]), ...grouped],
            members: deleted ? [] : members,
            working: deleted ? [] : workingAgents(presence),
        };
    });
    for (const source of [demo, ...demos]) source.onChange(catalog.publish);
    return {
        serve: catalog.serve,
        /** Serves either grouped channel's routes, and only those. */
        handle(request: IncomingMessage, response: ServerResponse, url: URL): boolean {
            const route = handlers.find(({ path }) => url.pathname === path || url.pathname.startsWith(`${path}/`));
            route?.handler(request, response);
            return route !== undefined;
        },
        close() {
            catalog.close();
            return Promise.all(demos.map(demo => demo.close()));
        },
    };
}
