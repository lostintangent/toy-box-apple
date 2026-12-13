// A demo's catalog: its own channel, then a pinned and an archived one. Each of those is a short,
// read conversation between you and its lead, with no members or request, and older than the demo's
// channel, so that channel stays first in the catalog.
import type { IncomingMessage, ServerResponse } from "node:http";
import { catalogEntry, createCatalogRoute, workingAgents } from "./catalog-stream.ts";
import { createDemoServer, demoInbox, readJSON, type DemoServer } from "./demo-server.ts";
import { remapChannel, type Snapshot } from "./types.ts";

type Handler = (request: IncomingMessage, response: ServerResponse) => void;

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

// With TOY_BOX_DEMO_INBOX=1, Release checklist's lead posts 7 updates you haven't read, so its inbox
// holds the newest 5, and Launch notes has two beside a handoff, which stays out.
const inboxChannels = [
    {
        group: "pinned", name: "Release checklist", purpose: "Track what each release needs before it ships.",
        age: 3 * 60 * 60_000, messages: ["Post each step as it lands, please."],
        unread: Array.from({ length: 7 }, (_, index) => `Step ${index + 1} of 7 is done.`),
    },
    {
        group: null, name: "Launch notes", purpose: "Collect what changed for the launch post.",
        age: 2 * 60 * 60_000, messages: ["Keep me posted on the launch notes."],
        unread: ["The changelog is drafted.", "@ada, check the screenshots in the notes.", "The screenshots are in."],
    },
    channels[1],
] as const;

/** `source` is the demo fixture, and each channel's ID is the demo's and its group, or its name when
 *  it has none, like `studio-demo-pinned` and `studio-demo-launch-notes`. The catalog streams every
 *  change to any of them. Creating a channel adds one more, empty and read, as the server's begins. */
export function createDemoCatalog(demo: Pick<DemoServer, "snapshot" | "onChange" | "isDeleted">, source: Snapshot,
                                  now = Date.now()) {
    const base = demo.snapshot().channel.id;
    /** `messages` alternate between you and the lead, all read, and then the lead posts `unread`. */
    const conversation = (id: string, channel: Record<string, unknown>, messages: readonly string[], at: number,
                          unread: readonly string[] = []) => {
        const { lead: { status: _, ...lead }, ...snapshot } = remapChannel(source, id);
        const timestamp = (sequence: number) => new Date(Date.parse("2026-10-01T12:00:00Z") + sequence * 60_000).toISOString();
        const read = messages.map((content, index) => ({
            content, sender: index % 2 ? { type: "agent", agentId: id } : { type: "user" },
        }));
        const posted = [...read, ...unread.map(content => ({ content, sender: { type: "agent", agentId: id } }))];
        return createDemoServer({
            ...snapshot, lead, members: [], presence: {}, artifacts: [], routines: [], bookmarks: [],
            revision: posted.length,
            channel: {
                ...snapshot.channel, ...channel, tasks: [], latestSequence: posted.length,
                seenThrough: read.length, completedSequence: null, requestSequence: null,
                updatedAt: timestamp(posted.length),
            },
            messages: posted.map((message, index) => ({
                id: `${id}-${index + 1}`, sequence: index + 1, timestamp: timestamp(index + 1), ...message,
            })),
        }, at);
    };
    const demos = (demoInbox() ? inboxChannels : channels).map(({ group, name, purpose, age, messages, ...rest }) =>
        conversation(`${base}-${group ?? name.toLowerCase().replaceAll(" ", "-")}`, { name, purpose, group }, messages, now - age,
                     "unread" in rest ? rest.unread : []));
    const catalog = createCatalogRoute(() => {
        const { lead: { name, role, avatar } } = demo.snapshot();
        const live = [demo, ...demos].filter(channel => !channel.isDeleted()).map(channel => channel.snapshot());
        return {
            lead: { name, role, avatar },
            channels: live.map(catalogEntry),
            members: live.flatMap(snapshot => snapshot.members),
            working: workingAgents(Object.assign({}, ...live.map(snapshot => snapshot.presence))),
        };
    });
    for (const source of [demo, ...demos]) source.onChange(catalog.publish);

    // Creates a channel as the server does, answering with its catalog entry.
    async function create(request: IncomingMessage, response: ServerResponse) {
        const body = await readJSON(request);
        const valid = body && typeof body === "object" && !Array.isArray(body)
            && Object.keys(body).every(key => ["name", "purpose", "directory", "model"].includes(key))
            && typeof body.name === "string" && body.name.trim() && body.name.trim().length <= 100
            && (body.purpose === undefined || (typeof body.purpose === "string" && body.purpose.trim()))
            && (body.directory === undefined || typeof body.directory === "string")
            && typeof body.model?.provider === "string" && typeof body.model?.name === "string";
        response.writeHead(valid ? 201 : 400, { "Content-Type": "application/json", "Cache-Control": "no-store" });
        if (!valid) return response.end(JSON.stringify({ error: "Invalid request." }));
        const { name, purpose, directory, model } = body;
        const created = conversation(crypto.randomUUID(),
            { name: name.trim(), purpose: purpose?.trim(), directory, model, preview: undefined }, [], Date.now());
        demos.push(created);
        created.onChange(catalog.publish);
        catalog.publish();
        response.end(JSON.stringify(catalogEntry(created.snapshot())));
    }

    return {
        serve: catalog.serve,
        /** Creates a channel, or serves a grouped or created channel's routes and the attachments sent
         *  to it, and only those. Like the server's, an attachment's link names its message, not its
         *  channel. */
        handle(request: IncomingMessage, response: ServerResponse, url: URL): boolean {
            if (request.method === "POST" && url.pathname === "/api/v1/channels") {
                void create(request, response);
                return true;
            }
            const target = demos.find(channel => {
                const path = `/api/v1/channels/${encodeURIComponent(channel.snapshot().channel.id)}`;
                return url.pathname === path || url.pathname.startsWith(`${path}/`)
                    || (request.method === "GET" && url.pathname.startsWith("/api/serve/attachments/")
                        && channel.serves(url.pathname));
            });
            (target?.server.listeners("request")[0] as Handler | undefined)?.(request, response);
            return target !== undefined;
        },
        close() {
            catalog.close();
            return Promise.all(demos.map(demo => demo.close()));
        },
    };
}
