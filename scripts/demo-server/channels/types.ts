import type fixture from "../../../Tests/Shared/ToyBoxKitTests/Fixtures/channel-snapshot.json";
import type { ServerResponse } from "node:http";

export type Status = { state: string; text?: string; wakeAt?: string; workingOn?: number };
export type ModelConfiguration = { provider: string; name: string; reasoningEffort?: string; contextTier?: string };
export type Agent = {
    id: string; name: string; role: string; avatar: { mark: string; color: string };
    channelId?: string; status?: Status; model?: ModelConfiguration;
};
export type Message = {
    id: string; sequence: number; timestamp: string;
    sender: { type: string; agentId?: string }; content: string; request?: boolean; replies?: string[];
    attachments?: { name: string; url: string; mimeType?: string }[];
};
export type Snapshot = Omit<typeof fixture, "lead" | "members" | "messages" | "request" | "channel" | "presence"
    | "bookmarks"> & {
    lead: Agent; members: Agent[]; messages: Message[]; request: Message | null;
    presence: Record<string, Status>;
    bookmarks: number[];
    channel: Omit<typeof fixture.channel, "requestSequence" | "completedSequence"> & {
        requestSequence: number | null; completedSequence: number | null; group?: "pinned" | "archived" | null;
        avatar?: { mark: string; color: string } | { image: string };
    };
};
export type Response = ServerResponse;

export function remapChannel<T>(value: T, channel: string): T {
    if (value === "studio-demo") return channel as T;
    if (Array.isArray(value)) return value.map(child => remapChannel(child, channel)) as T;
    if (value && typeof value === "object") {
        return Object.fromEntries(Object.entries(value).map(([key, child]) =>
            [key === "studio-demo" ? channel : key, remapChannel(child, channel)])) as T;
    }
    return value;
}
