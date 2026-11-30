// A pinned and an archived channel beside a demo's own. Each is a
// short, read conversation between you and its lead, with no members or request, and older than the
// demo's channel, so that channel stays first in the catalog.
import type { IncomingMessage, ServerResponse } from "node:http";
import { catalogEntry } from "./catalog-stream.ts";
import { createDemoServer } from "./demo-server.ts";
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

/** `source` is the demo fixture, and each channel's ID is `base` and its group, like `studio-demo-pinned`. */
export function createGroupedChannels(source: Snapshot, base: string, now = Date.now()) {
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
    return {
        /** The channels as the catalog lists them. */
        entries: () => demos.filter(demo => !demo.isDeleted()).map(demo => {
            const { channel, request } = demo.snapshot();
            return catalogEntry(channel, request);
        }),
        /** Calls `listener` after each change to either channel. */
        onChange(listener: () => void) { for (const demo of demos) demo.onChange(listener); },
        /** Serves either channel's routes, and only those. */
        handle(request: IncomingMessage, response: ServerResponse, url: URL): boolean {
            const route = handlers.find(({ path }) => url.pathname === path || url.pathname.startsWith(`${path}/`));
            route?.handler(request, response);
            return route !== undefined;
        },
        close: () => Promise.all(demos.map(demo => demo.close())),
    };
}
