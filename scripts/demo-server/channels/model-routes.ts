import type { IncomingMessage, ServerResponse } from "node:http";
import type { Snapshot } from "./types.ts";

const efforts = { supportedReasoningEfforts: ["low", "medium", "high", "xhigh"], defaultReasoningEffort: "medium" };
const tiers = (longContext: number) =>
    [{ name: "default", tokenWindow: 200_000 }, { name: "long_context", tokenWindow: longContext }];

// The fixture agents' models, named as the server names them, with Copilot's Claude context tiers.
const models = [
    { id: "claude-opus-5.5", name: "Claude Opus 5.5", provider: "copilot", providerName: "GitHub Copilot",
      ...efforts, supportedContextTiers: tiers(1_000_000) },
    { id: "claude-sonnet-5.5", name: "Claude Sonnet 5.5", provider: "copilot", providerName: "GitHub Copilot",
      ...efforts, supportedContextTiers: tiers(936_000) },
    { id: "gpt-5.5", name: "GPT-5.5", provider: "copilot", providerName: "GitHub Copilot", ...efforts },
    { id: "gpt-5.5", name: "GPT-5.5", provider: "codex", providerName: "OpenAI Codex", ...efforts },
    { id: "gpt-5.5-mini", name: "GPT-5.5 Mini", provider: "codex", providerName: "OpenAI Codex", ...efforts },
    { id: "claude-opus-5.5", name: "Claude Opus 5.5", provider: "claude", providerName: "Claude Agent", ...efforts },
    { id: "claude-sonnet-5.5", name: "Claude Sonnet 5.5", provider: "claude", providerName: "Claude Agent" },
];

function reply(response: ServerResponse, status: number, body: unknown) {
    response.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store" });
    response.end(JSON.stringify(body));
}

/** `/api/v1/models` and each member's `/models`, as the server serves them, with the lead's model as
 *  the workspace default. */
export function createDemoModelRoutes(snapshot: () => Snapshot) {
    return {
        handle(request: IncomingMessage, response: ServerResponse, url: URL): boolean {
            if (request.method !== "GET") return false;
            const { channel, members } = snapshot();
            const defaultModel = channel.model;
            if (url.pathname === "/api/v1/models") {
                reply(response, 200, { models, defaultModel });
                return true;
            }
            const prefix = `/api/v1/channels/${encodeURIComponent(channel.id)}/members/`;
            const agentId = url.pathname.startsWith(prefix) && url.pathname.endsWith("/models")
                ? url.pathname.slice(prefix.length, -"/models".length) : undefined;
            if (agentId === undefined) return false;
            const member = members.find(({ id }) => id === agentId);
            if (!member) {
                reply(response, 404, { error: "Channel member not found." });
                return true;
            }
            const provider = member.model?.provider;
            reply(response, 200, {
                provider,
                models: models.filter(model => model.provider === provider),
                defaultModel: provider === defaultModel.provider ? defaultModel : null,
            });
            return true;
        },
    };
}
