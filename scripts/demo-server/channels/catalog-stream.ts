// The catalog route the way the server serves it. A plain GET gets the catalog as JSON. One that
// accepts text/event-stream gets a stream that opens with the catalog, sends each channel, inbox,
// member and working change after it, and keeps alive every 5 seconds.
import type { IncomingMessage, ServerResponse } from "node:http";

type Entity = { id: string; channelId?: string; inbox?: unknown[] };
type Message = { sequence: number; sender: { type: string; agentId?: string }; content: unknown; request?: boolean };
type Catalog = { channels: Entity[]; members: Entity[]; working: string[] };
// The perf fixture's channels share members, so a member is one agent in one channel.
const memberKey = (member: Entity) => JSON.stringify([member.channelId, member.id]);

// Like the server, an inbox holds every open request and the newest 6 unread messages for the user,
// so a count can say "5+".
const inboxLimit = 5;
const leadingMention = /^\s*@([a-z0-9][a-z0-9-]*)(?=[\s,:]|$)/i;
const userMention = /(?:^|[^a-z0-9-])@user(?![a-z0-9-])/i;

/** Whether a message is for the user, as the server's `isForUser` decides: any agent's that mentions
 *  the reserved `@user`, and the lead's request or message that doesn't open with a mention. */
export function isForUser(message: Message, leadID: string) {
    if (message.sender.type !== "agent" || typeof message.content !== "string") return false;
    if (userMention.test(message.content)) return true;
    return message.sender.agentId === leadID && (message.request === true || !leadingMention.test(message.content));
}

/** A channel as the catalog lists it, without the tasks only its snapshot carries, with the revision
 *  that orders its rows, its group or null, and its inbox, oldest first and without reactions. */
export function catalogEntry({ channel, messages = [], lead, revision }: Record<string, any>) {
    const { tasks: _tasks, ...rest } = channel as Entity & { tasks?: unknown; group?: string | null; seenThrough: number };
    // A request stays open until the user's next message.
    const answered = Math.max(0, ...(messages as Message[]).filter(message => message.sender.type === "user")
        .map(message => message.sequence));
    const requests = (messages as Message[]).filter(message => message.request && message.sequence > answered);
    const unread = (messages as Message[])
        .filter(message => message.sequence > rest.seenThrough && !message.request && isForUser(message, lead?.id))
        // The server reads the newest unread first, so the inbox keeps those.
        .slice(-(inboxLimit + 1));
    const inbox = [...requests, ...unread]
        .sort((left, right) => left.sequence - right.sequence)
        .map(({ reactions: _, ...listed }: Message & { reactions?: unknown }) => listed);
    return { ...rest, revision, group: rest.group ?? null, inbox };
}

/** The sorted IDs of the agents a snapshot's presence shows working, which are the ones running,
 *  since the server shows exactly those as working. */
export function workingAgents(presence: Record<string, { state: string }>) {
    return Object.entries(presence).filter(([, status]) => status.state === "working").map(([id]) => id).sort();
}

export function createCatalogRoute(read: () => Catalog) {
    const clients = new Set<ServerResponse>();
    const index = ({ channels, members, working }: Catalog) => ({
        channels: new Map(channels.map(({ inbox: _, ...channel }) => [channel.id, JSON.stringify(channel)])),
        inboxes: new Map(channels.map(channel => [channel.id, JSON.stringify(channel.inbox ?? [])])),
        members: new Map(members.map(member => [memberKey(member), JSON.stringify(member)])),
        working: JSON.stringify(working),
    });
    let sent = index(read());
    const send = (event: unknown) => {
        for (const client of clients) client.write(`data: ${JSON.stringify(event)}\n\n`);
    };
    const heartbeat = setInterval(() => { for (const client of clients) client.write(": keepalive\n\n"); }, 5000);
    heartbeat.unref();
    return {
        serve(request: IncomingMessage, response: ServerResponse) {
            const catalog = read();
            if (!request.headers.accept?.includes("text/event-stream")) {
                response.writeHead(200, { "Content-Type": "application/json", "Cache-Control": "no-store" });
                response.end(JSON.stringify(catalog));
                return;
            }
            response.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-cache" });
            response.write("retry: 1000\n\n");
            response.write(`data: ${JSON.stringify({ type: "snapshot", catalog })}\n\n`);
            clients.add(response);
            response.on("close", () => clients.delete(response));
        },
        /** Sends every channel, inbox and member that changed since the last call, and who's working
         *  when that changed, to each open stream. Like the server's, an upsert leaves out the inbox,
         *  which travels on its own as `channel.inbox`. */
        publish() {
            const catalog = read();
            const next = index(catalog);
            for (const { inbox, ...channel } of catalog.channels) {
                if (sent.channels.get(channel.id) !== next.channels.get(channel.id)) send({ type: "channel.upserted", channel });
                if (sent.inboxes.get(channel.id) !== next.inboxes.get(channel.id)) {
                    send({ type: "channel.inbox", channelId: channel.id, inbox: inbox ?? [] });
                }
            }
            for (const channelId of sent.channels.keys()) {
                if (!next.channels.has(channelId)) send({ type: "channel.deleted", channelId });
            }
            for (const member of catalog.members) {
                const key = memberKey(member);
                if (sent.members.get(key) !== next.members.get(key)) send({ type: "channel.member.upserted", member });
            }
            for (const [key, member] of sent.members) {
                const { channelId, id: agentId } = JSON.parse(member) as Entity;
                if (!next.members.has(key)) send({ type: "channel.member.deleted", channelId, agentId });
            }
            if (sent.working !== next.working) send({ type: "working", working: catalog.working });
            sent = next;
        },
        close() {
            clearInterval(heartbeat);
            for (const client of clients) client.end();
        },
    };
}
