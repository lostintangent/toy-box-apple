// The catalog route the way the server serves it. A plain GET gets the catalog as JSON. One that
// accepts text/event-stream gets a stream that opens with the catalog, sends each channel, member
// and working change after it, and keeps alive every 5 seconds.
import type { IncomingMessage, ServerResponse } from "node:http";

type Entity = { id: string; channelId?: string };
type Catalog = { channels: Entity[]; members: Entity[]; working: string[] };
// The perf fixture's channels share members, so a member is one agent in one channel.
const memberKey = (member: Entity) => JSON.stringify([member.channelId, member.id]);

/** A channel as the catalog lists it, without the tasks only its snapshot carries, with the revision
 *  that orders its rows, its group or null, and its pending request, which leaves out reactions. */
export function catalogEntry({ channel, request, revision }: Record<string, any>) {
    const { tasks: _tasks, ...rest } = channel as Entity & { tasks?: unknown; group?: string | null };
    const entry = { ...rest, revision, group: rest.group ?? null };
    if (!request) return { ...entry, request: null };
    const { reactions: _, ...listed } = request as { reactions?: unknown };
    return { ...entry, request: listed };
}

/** The sorted IDs of the agents a snapshot's presence shows working, which are the ones running,
 *  since the server shows exactly those as working. */
export function workingAgents(presence: Record<string, { state: string }>) {
    return Object.entries(presence).filter(([, status]) => status.state === "working").map(([id]) => id).sort();
}

export function createCatalogRoute(read: () => Catalog) {
    const clients = new Set<ServerResponse>();
    const index = ({ channels, members, working }: Catalog) => ({
        channels: new Map(channels.map(channel => [channel.id, JSON.stringify(channel)])),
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
        /** Sends every channel and member that changed since the last call, and who's working when
         *  that changed, to each open stream. */
        publish() {
            const catalog = read();
            const next = index(catalog);
            for (const channel of catalog.channels) {
                if (sent.channels.get(channel.id) !== next.channels.get(channel.id)) send({ type: "channel.upserted", channel });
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
