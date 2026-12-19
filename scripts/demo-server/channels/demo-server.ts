// An isolated public-API fixture for client tests and screenshots. No agents or model calls.
import http, { type IncomingMessage, type ServerResponse } from 'node:http';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { type Snapshot as FixtureSnapshot } from './types.ts';
import { catalogEntry } from './catalog-stream.ts';

/** The exported public Channel snapshot; this fixture server treats it as plain JSON. */
type Snapshot = Record<string, any>;
type Resource = { type: string; content: string | Buffer };

/** The server serves an upload by its extension, its type's subtype except for these. */
const uploadExtensions: Record<string, string> = { 'video/quicktime': 'mov', 'video/x-m4v': 'm4v' };

const fixturePath = path.join(import.meta.dir, '..', '..', '..', 'Tests', 'Shared', 'ToyBoxKitTests', 'Fixtures', 'channel-snapshot.json');

const defaultReplies = ['Near the entrance, so visitors can find it', 'Beside the team desks, for quick access',
  'Near the entrance, with a quiet reading nook beside the team desks'];
const designReplies = [
  'Confirm the review, but keep read receipts open until paging finishes',
  'Hold the publish until the notarization ticket is stapled and QA signs off',
  'Ship the Mac build to GitHub Releases now and post the notes in the team channel',
  'Not yet',
];

// TOY_BOX_DEMO_REPLIES=0|2|4|short sets the request's choices. "short" is two labels that fit in
// one row beside Reply; four includes an 80-unit label.
function demoReplies(): string[] | undefined {
  const count = process.env.TOY_BOX_DEMO_REPLIES;
  if (count === undefined) return defaultReplies;
  if (count === '0') return undefined;
  if (count === '2') return designReplies.slice(0, 2);
  if (count === '4') return designReplies;
  if (count === 'short') return ['Yes', 'Not yet'];
  throw new Error(`TOY_BOX_DEMO_REPLIES must be 0, 2, 4, or short, not "${count}"`);
}

// TOY_BOX_DEMO_BOOKMARKS=empty starts with no bookmarks.
/** TOY_BOX_DEMO_INBOX=1 fills the channel list's inboxes: studio-demo's request gains a second, and the
 *  catalog adds channels with a full inbox and with messages but no request. */
export function demoInbox(): boolean {
  const value = process.env.TOY_BOX_DEMO_INBOX;
  if (value === undefined) return false;
  if (value === '1') return true;
  throw new Error(`TOY_BOX_DEMO_INBOX must be 1, not "${value}"`);
}

export function demoBookmarks(seeded: number[]): number[] {
  const value = process.env.TOY_BOX_DEMO_BOOKMARKS;
  if (value === undefined) return seeded;
  if (value === 'empty') return [];
  throw new Error(`TOY_BOX_DEMO_BOOKMARKS must be empty, not "${value}"`);
}

const avatarImage = fs.readFileSync(path.join(import.meta.dir, '..', 'fixtures', 'channel-avatar.png'));

type Avatar = NonNullable<FixtureSnapshot['channel']['avatar']>;

// A project icon, served as the server stores one under a name that hashes its content, or a mark
// on its color.
function avatarFor(kind: string, channelID: string): Avatar | undefined {
  if (kind === 'mark') return { mark: 'M4 17 9 12l4 4 7-8', color: '#2f855a' };
  if (kind !== 'image') return undefined;
  const hash = createHash('sha256').update(avatarImage).digest('hex').slice(0, 16);
  return { image: `/api/serve/machine/demo/.toy-box/channels/${channelID}/avatar-${hash}.png` };
}

// TOY_BOX_DEMO_AVATAR=image|mark gives the channel an avatar. Without it, the channel shows its #.
function demoAvatar(channelID: string): Avatar | undefined {
  const value = process.env.TOY_BOX_DEMO_AVATAR;
  if (value === undefined) return undefined;
  const chosen = avatarFor(value, channelID);
  if (!chosen) throw new Error(`TOY_BOX_DEMO_AVATAR must be image or mark, not "${value}"`);
  return chosen;
}

// TOY_BOX_DEMO_WIDGETS=1 shares Designer's three channel widgets in studio-demo, with Shearwater's
// specimen beside them. They were written on December 18, 2026, so their dates move by whole days to
// today, which keeps Holiday's list and countdown live.
function demoWidgets(): boolean {
  const value = process.env.TOY_BOX_DEMO_WIDGETS;
  if (value === undefined) return false;
  if (value === '1') return true;
  throw new Error(`TOY_BOX_DEMO_WIDGETS must be 1, not "${value}"`);
}

// Newest first, so Shipping, the one with a button, is studio-demo's widget.
const widgetNames = ['Shipping', 'Holiday', 'Shearwater'];
const widgetFolder = path.join(import.meta.dir, '..', '..', '..', 'Tests', 'Shared', 'ToyBoxKitTests', 'Fixtures', 'Widgets');

function widgetResources(now: number): [string, Resource][] {
  const today = new Date(now);
  const days = Math.round((Date.UTC(today.getFullYear(), today.getMonth(), today.getDate()) - Date.UTC(2026, 11, 18)) / 86_400_000);
  const moved = (text: string) => text.replace(/(\d{4})-(\d{2})-(\d{2})T/g, (_, year, month, day) =>
    new Date(Date.UTC(Number(year), Number(month) - 1, Number(day) + days)).toISOString().slice(0, 11));
  return [
    ...widgetNames.map((name): [string, Resource] => [`/api/serve/machine/demo/${name}.widget`, {
      type: 'application/json; charset=utf-8',
      content: moved(fs.readFileSync(path.join(widgetFolder, `${name}.widget`), 'utf8')),
    }]),
    ['/api/serve/machine/demo/Specimen.png', { type: 'image/png', content: fs.readFileSync(path.join(import.meta.dir, '..', 'fixtures', 'specimen.png')) }],
  ];
}

// The library request's two floor plans, which the demo serves as the server serves an attachment.
const requestImages = new Map(['library-entrance.png', 'library-desks.png'].map(name =>
  [name, fs.readFileSync(path.join(import.meta.dir, '..', 'fixtures', name))]));

// The fixture stays the contract snapshot, so the demo adds the replies and floor plans its library
// request would carry, any avatar, and bookmarks the lead's handoff to two agents, which only a
// bookmark keeps in the Yours view, and the request.
/** A request's JSON body, or undefined when it isn't JSON. */
export async function readJSON(request: IncomingMessage): Promise<any> {
  const chunks: Buffer[] = [];
  for await (const chunk of request) chunks.push(chunk);
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { return undefined; }
}

// An agent's @mention, as the server derives it from a name.
const mention = (name: string) => name.normalize('NFKD').replace(/\p{M}+/gu, '').toLowerCase()
  .replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 48).replace(/-+$/g, '');

export function loadDemoFixture(): FixtureSnapshot {
  const snapshot: FixtureSnapshot = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
  const replies = demoReplies();
  for (const message of snapshot.messages) {
    if (message?.id !== 'fixture-request') continue;
    if (replies) message.replies = replies;
    else delete message.replies;
    // Like the server, each picture carries its size, which a PNG keeps in its header.
    message.attachments = [...requestImages].map(([name, image]) => ({
      name, mimeType: 'image/png',
      url: `/api/serve/machine/demo/.toy-box/channels/${snapshot.channel.id}/attachments/${message.id}/${name}`,
      width: image.readUInt32BE(16), height: image.readUInt32BE(20),
    }));
  }
  if (demoInbox()) {
    const asked = snapshot.messages.find((message: Snapshot) => message.id === 'fixture-request')!;
    const sequence = snapshot.channel.latestSequence + 1;
    const second = {
      id: 'fixture-second-request', sequence, sender: asked.sender, request: true, replies: ['Inter', 'SF Pro'],
      timestamp: new Date(Date.parse(asked.timestamp) + 60_000).toISOString(),
      content: 'And which typeface should the signage use?',
    };
    snapshot.messages.push(second);
    Object.assign(snapshot.channel, { latestSequence: sequence, requestSequence: sequence, updatedAt: second.timestamp });
    snapshot.revision++;
  }
  if (demoWidgets()) {
    for (const [index, name] of widgetNames.entries()) {
      const sharedAt = new Date(Date.parse(snapshot.channel.updatedAt) - index * 60_000).toISOString();
      snapshot.artifacts.push({ id: `machine:/demo/${name}.widget`, file: { kind: 'machine', path: `/demo/${name}.widget` },
        title: name, sharedAt, url: `/api/serve/machine/demo/${name}.widget` });
    }
  }
  snapshot.bookmarks = demoBookmarks([9, 15]);
  const avatar = demoAvatar(snapshot.channel.id);
  if (avatar) snapshot.channel.avatar = avatar;
  return snapshot;
}

const fixture = loadDemoFixture();

/** `olderMessages` reaches messages the snapshot no longer holds, so they can be bookmarked too. */
export function createDemoServer(initial: Snapshot = fixture, now = Date.now(), olderMessages: Snapshot[] = []) {
  let snapshot = structuredClone(initial);
  // The server keeps a channel's group on its catalog entry only, so the channel's stream never sends it.
  let group = snapshot.channel.group ?? null;
  delete snapshot.channel.group;
  // Keep the exported fixture immutable, but make its history recent on each demo launch.
  const dates: { value: Record<string, string>; key: string; time: number }[] = [];
  const dateKeys = new Set(['timestamp', 'updatedAt', 'sharedAt', 'wakeAt']);
  function collectDates(value: unknown) {
    if (!value || typeof value !== 'object') return;
    for (const [key, child] of Object.entries(value)) {
      if (dateKeys.has(key) && typeof child === 'string' && Number.isFinite(Date.parse(child))) {
        dates.push({ value: value as Record<string, string>, key, time: Date.parse(child) });
      } else collectDates(child);
    }
  }
  collectDates(snapshot);
  const history = dates.filter(({ key }) => key !== 'wakeAt');
  if (history.length) {
    const offset = now - Math.max(...history.map(({ time }) => time));
    for (const { value, key, time } of dates) value[key] = new Date(time + offset).toISOString();
  }
  const clients = new Set<ServerResponse>();
  const replayHistory: Snapshot[] = [];
  // Like the server, a repeated ID returns its stored message, even after the snapshot drops it.
  const storedMessages = new Map<string, Snapshot>(snapshot.messages.map((message: Snapshot) => [message.id, message]));
  const watchers = new Map<string, Set<ServerResponse>>();
  let resourceRevision = 1;
  const resourceEvent = (url: string) => ({ type: resources.has(url) ? "changed" : "deleted", timestamp: resourceRevision });
  const publishResource = (url: string) => { resourceRevision++; for (const watcher of watchers.get(url) ?? []) watcher.write(`data: ${JSON.stringify(resourceEvent(url))}\n\n`); };
  const channelPath = `/api/v1/channels/${encodeURIComponent(snapshot.channel.id)}`;
  const resources = new Map<string, Resource>(snapshot.artifacts.map((artifact: Snapshot) => [artifact.url, {
    type: 'text/markdown; charset=utf-8',
    content: `# ${artifact.title}\n\nThis public Channel artifact is part of the canonical client fixture.\n\nThe workshop keeps the public conversation, shared work, and team presence visible together.\n`,
  }]));
  if (demoWidgets()) for (const [url, resource] of widgetResources(now)) resources.set(url, resource);
  const messages = [...olderMessages, ...snapshot.messages];
  const previewImage = messages.flatMap((message: Snapshot) => message.attachments ?? [])
    .find((attachment: Snapshot) => typeof attachment === 'object' && attachment.base64);
  for (const message of messages) {
    for (const {name, url} of message.attachments ?? []) {
      if (!url?.startsWith('/api/serve/')) continue;
      const image = requestImages.get(name) ?? (previewImage && Buffer.from(previewImage.base64, 'base64'));
      if (image) resources.set(url, { type: 'image/png', content: image });
    }
  }
  const serveAvatar = (avatar: Avatar | undefined) => {
    if (avatar && 'image' in avatar) resources.set(avatar.image, { type: 'image/png', content: avatarImage });
  };
  serveAvatar(snapshot.channel.avatar);
  const json = (response: ServerResponse, status: number, value: unknown) => {
    response.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
    response.end(JSON.stringify(value));
  };
  const resumed = () => ({ type: 'resumed', presence: snapshot.presence });
  const send = (client: ServerResponse, event: Snapshot) => {
    client.write(`data: ${JSON.stringify(event)}\n\n`);
  };
  const changeListeners = new Set<() => void>();
  let deleted = false;
  const publish = (event: Snapshot) => {
    if ('revision' in event) {
      replayHistory.push(structuredClone(event));
      if (replayHistory.length > 500) replayHistory.shift();
    }
    for (const client of clients) send(client, event);
    for (const listener of changeListeners) listener();
  };
  // Records a change to the channel as the server does, with a system message that moves its activity.
  const appendSystemMessage = (content: Snapshot) => {
    const timestamp = new Date().toISOString();
    const message = { id: crypto.randomUUID(), sequence: snapshot.channel.latestSequence + 1, timestamp, sender: { type: 'system' }, content };
    storedMessages.set(message.id, message);
    snapshot.messages = [...snapshot.messages, message].slice(-100);
    snapshot.revision++;
    Object.assign(snapshot.channel, { latestSequence: message.sequence, updatedAt: timestamp });
    publish({ type: 'message', revision: snapshot.revision, message });
    return message;
  };
  const server = http.createServer(async (request, response) => {
    const url = new URL(request.url ?? '/', 'http://localhost');
    const pathname = url.pathname;
    if (deleted && (pathname === channelPath || pathname.startsWith(`${channelPath}/`))) {
      return json(response, 404, { error: 'Channel not found.' });
    }
    if (request.method === 'GET' && pathname === '/api/v1/channels') {
      return json(response, 200, { channels: [snapshot.channel], members: snapshot.members });
    }
    if (request.method === 'GET' && pathname.startsWith('/api/watch/')) {
      const url = pathname.replace('/api/watch/', '/api/serve/');
      response.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' });
      const subscribed = watchers.get(url) ?? new Set(); watchers.set(url, subscribed); subscribed.add(response);
      response.write(`data: ${JSON.stringify(resourceEvent(url))}\n\n`);
      response.on('close', () => { subscribed.delete(response); if (!subscribed.size) watchers.delete(url); });
      return;
    }
    if (request.method === 'GET' && resources.has(pathname)) {
      const resource = resources.get(pathname)!;
      const content = typeof resource.content === 'string' ? Buffer.from(resource.content) : resource.content;
      // Like the server, a byte range is served on its own, so a player can stream a video, and one
      // past the end gets the whole file.
      const range = /^bytes=(\d+)-(\d*)$/.exec(request.headers.range ?? '');
      const start = range ? Number(range[1]) : 0;
      const end = Math.min(range?.[2] ? Number(range[2]) : content.length - 1, content.length - 1);
      if (range && start <= end) {
        response.writeHead(206, { 'Content-Type': resource.type, 'Accept-Ranges': 'bytes',
          'Content-Range': `bytes ${start}-${end}/${content.length}` });
        response.end(content.subarray(start, end + 1));
        return;
      }
      response.writeHead(200, { 'Content-Type': resource.type, 'Accept-Ranges': 'bytes' });
      response.end(content);
      return;
    }
    if (request.method === 'GET' && pathname === channelPath) {
      response.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' });
      const cursor = url.searchParams.get('after');
      const after = cursor == null ? NaN : Number(cursor);
      const valid = Number.isSafeInteger(after) && after >= 0;
      const replay = valid ? replayHistory.filter(({ revision }) => revision > after && revision <= snapshot.revision) : [];
      if (valid && replay.length === snapshot.revision - after
          && replay.every(({ revision }, index) => revision === after + index + 1)) {
        for (const event of replay) send(response, event);
        send(response, resumed());
      } else send(response, { type: 'snapshot', state: snapshot });
      clients.add(response);
      response.on('close', () => clients.delete(response));
      return;
    }
    // Edits the channel as the server does, answering with its catalog entry. A rename or a purpose
    // change is the user's activity, announced by a system message, and a model change is an event.
    // A group alone moves neither `updatedAt` nor the revision, so only the catalog hears it.
    if (request.method === 'PATCH' && pathname === channelPath) {
      const body: Snapshot | undefined = await readJSON(request);
      const valid = body && typeof body === 'object' && !Array.isArray(body)
        && Object.keys(body).every((key) => ['name', 'purpose', 'model', 'group'].includes(key))
        && (body.name === undefined || (typeof body.name === 'string' && body.name.trim() && body.name.length <= 100))
        && (body.purpose === undefined || body.purpose === null || typeof body.purpose === 'string')
        && (body.model === undefined || (typeof body.model?.provider === 'string' && typeof body.model?.name === 'string'))
        && (body.group === undefined || [null, 'pinned', 'archived'].includes(body.group));
      if (!valid) return json(response, 400, { error: 'Invalid request.' });
      if (body!.group !== undefined) group = body!.group;
      if (body!.name !== undefined && body!.name !== snapshot.channel.name) {
        snapshot.channel.name = body!.name;
        appendSystemMessage({ type: 'channel_renamed', actor: { type: 'user' }, name: body!.name });
      }
      const purpose = body!.purpose === undefined ? snapshot.channel.purpose : body!.purpose || undefined;
      if (purpose !== snapshot.channel.purpose) {
        snapshot.channel.purpose = purpose;
        appendSystemMessage({ type: 'channel_purpose_changed', actor: { type: 'user' }, purpose: purpose ?? null });
      }
      if (body!.model && JSON.stringify(body!.model) !== JSON.stringify(snapshot.channel.model)) {
        snapshot.channel.model = body!.model;
        snapshot.channel.updatedAt = new Date().toISOString();
        publish({ type: 'model', revision: ++snapshot.revision, model: body!.model, updatedAt: snapshot.channel.updatedAt });
      }
      for (const listener of changeListeners) listener();
      return json(response, 200, catalogEntry({ ...snapshot, channel: { ...snapshot.channel, group } }));
    }
    // Adds a member as the server does, on the workspace's default model unless it names one, and
    // announces it with a join. Its mention can't be the lead's, a reserved one or another member's.
    if (request.method === 'POST' && pathname === `${channelPath}/members`) {
      const body = await readJSON(request);
      const valid = body && typeof body === 'object' && !Array.isArray(body)
        && Object.keys(body).every((key) => ['name', 'role', 'model'].includes(key))
        && typeof body.name === 'string' && body.name.trim() && body.name.trim().length <= 80
        && (body.role === undefined || (typeof body.role === 'string' && body.role.trim()))
        && (body.model === undefined || (typeof body.model?.provider === 'string' && typeof body.model?.name === 'string'));
      if (!valid) return json(response, 400, { error: 'Invalid request.' });
      const name = body.name.trim(), handle = mention(name);
      const taken = snapshot.members.find((member: Snapshot) => mention(member.name) === handle);
      if (taken || ['lead', 'user', 'everyone'].includes(handle)) {
        return json(response, 422, { error: taken ? `${taken.name} already uses the @${handle} mention.`
          : handle === 'lead' ? 'The intrinsic lead already uses the @lead mention.' : `The @${handle} mention is reserved.` });
      }
      const member = { channelId: snapshot.channel.id, id: crypto.randomUUID(), name, model: body.model ?? snapshot.channel.model,
        ...(body.role ? { role: body.role.trim() } : {}) };
      snapshot.members = [...snapshot.members, member].sort((a: Snapshot, b: Snapshot) => a.name.localeCompare(b.name));
      appendSystemMessage({ type: 'member_joined', member });
      return json(response, 201, member);
    }
    // Removes a member as the server does, recording the user as its remover and unassigning its tasks.
    const memberPath = `${channelPath}/members/`;
    if (request.method === 'DELETE' && pathname.startsWith(memberPath) && !pathname.slice(memberPath.length).includes('/')) {
      const agentId = decodeURIComponent(pathname.slice(memberPath.length));
      const member = snapshot.members.find((candidate: Snapshot) => candidate.id === agentId);
      if (!member) return json(response, 404, { error: 'Channel member not found.' });
      const unassign = (tasks: Snapshot[]): Snapshot[] => tasks.map(({ owner, children, ...task }) => ({
        ...task,
        ...(owner?.type === 'agent' && owner.agentId === agentId ? {} : owner ? { owner } : {}),
        ...(children ? { children: unassign(children) } : {}),
      }));
      snapshot.members = snapshot.members.filter((candidate: Snapshot) => candidate.id !== agentId);
      snapshot.channel.tasks = unassign(snapshot.channel.tasks);
      delete snapshot.presence[agentId];
      appendSystemMessage({ type: 'member_left', actor: { type: 'user' }, member });
      response.writeHead(204);
      return response.end();
    }
    // Deleting the channel ends its streams with `deleted`, and from then on it's gone.
    if (request.method === 'DELETE' && pathname === channelPath) {
      deleted = true;
      for (const client of clients) { send(client, { type: 'deleted', channelId: snapshot.channel.id }); client.end(); }
      clients.clear();
      for (const listener of changeListeners) listener();
      response.writeHead(204);
      response.end();
      return;
    }
    if (request.method === 'POST' && [ `${channelPath}/messages`, `${channelPath}/read` ].includes(pathname)) {
      let length = 0;
      const chunks: Buffer[] = [];
      try {
        for await (const chunk of request) {
          length += chunk.length;
          // A 20 MB video, or ten images at the composer's 1.5 MB each, as base64.
          if (length > 32 << 20) { json(response, 413, { error: 'Message is too large.' }); return; }
          chunks.push(chunk);
        }
        if (request.headers['content-type']?.split(';')[0]?.trim() !== 'application/json') {
          json(response, 400, { error: 'Expected a JSON request.' }); return;
        }
        const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        if (pathname.endsWith('/read')) {
          if (!body || typeof body !== 'object' || Array.isArray(body)
              || Object.keys(body).some((key) => key !== 'sequence')
              || !Number.isInteger(body.sequence) || body.sequence < 0) {
            json(response, 400, { error: 'Expected a non-negative sequence.' }); return;
          }
          const previous = snapshot.channel.seenThrough;
          snapshot.channel.seenThrough = Math.max(previous,
            Math.min(body.sequence, snapshot.channel.latestSequence));
          if (snapshot.channel.seenThrough !== previous) {
            snapshot.revision++;
            publish({ type: 'read', revision: snapshot.revision,
              seenThrough: snapshot.channel.seenThrough });
          }
          json(response, 200, { seenThrough: snapshot.channel.seenThrough });
          return;
        }
        const uploads = body?.attachments ?? [];
        if (!body || typeof body !== 'object' || Array.isArray(body)
            || Object.keys(body).some((key) => !['id', 'content', 'attachments'].includes(key))
            || typeof body.id !== 'string' || !body.id.trim() || body.id.length > 255
            || typeof body.content !== 'string' || body.content.length > 12000
            || !Array.isArray(uploads) || !uploads.every((upload: Snapshot) => typeof upload?.base64 === 'string'
              && typeof upload.mimeType === 'string' && /^(image|video)\/[a-z0-9.+-]+$/.test(upload.mimeType))
            || (!body.content.trim() && !uploads.length)) {
          json(response, 400, { error: 'Expected a user message with id and content.' }); return;
        }
        const stored = storedMessages.get(body.id);
        if (stored) { json(response, 201, stored); return; }
        const timestamp = new Date().toISOString();
        const sequence = snapshot.channel.latestSequence + 1;
        // Like the server, each upload becomes a file named by its type, echoed in the order sent.
        const taken = new Set<string>();
        const attachments = uploads.map(({ mimeType, base64 }: Snapshot) => {
          const [kind, subtype] = mimeType.split(/[/+]/);
          const extension = uploadExtensions[mimeType] ?? subtype;
          let name = `${kind}.${extension}`;
          for (let suffix = 2; taken.has(name); suffix++) name = `${kind}-${suffix}.${extension}`;
          taken.add(name);
          const url = `/api/serve/attachments/${encodeURIComponent(body.id)}/${name}`;
          resources.set(url, { type: mimeType, content: Buffer.from(base64, 'base64') });
          return { name, url, mimeType };
        });
        const message = { id: body.id, content: body.content.trim(), sender: { type: 'user' }, sequence, timestamp,
          ...(attachments.length ? { attachments } : {}) };
        storedMessages.set(message.id, message);
        snapshot.messages.push(message);
        snapshot.messages = snapshot.messages.slice(-100);
        snapshot.revision++;
        // Like Toy Box 0.4.5, the user's message reads the channel through itself.
        Object.assign(snapshot.channel, { latestSequence: sequence, seenThrough: sequence, requestSequence: null,
          updatedAt: timestamp });
        publish({ type: 'message', revision: snapshot.revision, message });
        json(response, 201, message);
      } catch { json(response, 400, { error: 'Invalid JSON message.' }); }
      return;
    }
    if (request.method === 'DELETE' && pathname.startsWith(`${channelPath}/artifacts/`)) {
      const encoded = pathname.slice(`${channelPath}/artifacts/`.length);
      let artifactId: string;
      try { artifactId = decodeURIComponent(encoded); }
      catch { json(response, 400, { error: 'Invalid Channel request.' }); return; }
      if (!artifactId || encoded.includes('/')) { json(response, 400, { error: 'Invalid Channel request.' }); return; }
      const artifact = snapshot.artifacts.find(({ id }: Snapshot) => id === artifactId);
      if (!artifact) { json(response, 404, { error: 'Artifact not found.' }); return; }
      const unlink = (tasks: Snapshot[]): Snapshot[] => tasks.map(({ artifactId: linked, children, ...task }) => ({
        ...task,
        ...(linked && linked !== artifactId ? { artifactId: linked } : {}),
        ...(children ? { children: unlink(children) } : {}),
      }));
      snapshot.channel.tasks = unlink(snapshot.channel.tasks);
      snapshot.artifacts = snapshot.artifacts.filter(({ id }: Snapshot) => id !== artifactId);
      appendSystemMessage({ type: 'artifact_removed', actor: { type: 'user' }, artifact: { id: artifact.id, file: artifact.file, title: artifact.title, url: artifact.url } });
      response.writeHead(204);
      response.end();
      return;
    }
    // Changes the avatar as the lead does, announced by a system message as a rename is.
    // `?avatar=image|mark` picks one, and otherwise it switches between them.
    if (request.method === 'POST' && pathname === '/demo/avatar') {
      const kind = url.searchParams.get('avatar') ?? (snapshot.channel.avatar?.image ? 'mark' : 'image');
      const next = avatarFor(kind, snapshot.channel.id);
      if (!next) { json(response, 400, { error: 'Expected avatar=image or avatar=mark.' }); return; }
      serveAvatar(next);
      snapshot.channel.avatar = next;
      json(response, 201, appendSystemMessage({ type: 'channel_avatar_changed', actor: { type: 'agent', agentId: snapshot.lead.id }, avatar: next }));
      return;
    }
    // The lead posts a message, as its reply does. With `request`, it asks the user, which stays open
    // until their next message, and `replies` offers its choices.
    if (request.method === 'POST' && pathname === '/demo/lead') {
      const body = await readJSON(request);
      const valid = body && typeof body.content === 'string' && body.content.trim()
        && (body.request === undefined || typeof body.request === 'boolean')
        && (body.replies === undefined || (Array.isArray(body.replies) && body.replies.every((reply: unknown) => typeof reply === 'string')));
      if (!valid) { json(response, 400, { error: 'Expected the lead message\'s content.' }); return; }
      const timestamp = new Date().toISOString();
      const sequence = snapshot.channel.latestSequence + 1;
      const message = { id: crypto.randomUUID(), sequence, timestamp, sender: { type: 'agent', agentId: snapshot.lead.id },
        content: body.content.trim(), ...(body.request ? { request: true, ...(body.replies ? { replies: body.replies } : {}) } : {}) };
      storedMessages.set(message.id, message);
      snapshot.messages = [...snapshot.messages, message].slice(-100);
      snapshot.revision++;
      Object.assign(snapshot.channel, { latestSequence: sequence, updatedAt: timestamp });
      if (message.request) snapshot.channel.requestSequence = sequence;
      publish({ type: 'message', revision: snapshot.revision, message });
      json(response, 201, message);
      return;
    }
    // An agent reacts to a message, as a working agent's status does. Without `reaction`, it removes its reaction.
    if (request.method === 'POST' && pathname === '/demo/reaction') {
      const sequence = Number(url.searchParams.get('sequence') ?? snapshot.channel.latestSequence);
      const agentId = url.searchParams.get('agentId') ?? snapshot.lead.id;
      const reaction = url.searchParams.get('reaction');
      const copies = snapshot.messages.filter((candidate: Snapshot) => candidate.sequence === sequence);
      if (!copies.length || copies[0].sender.type === 'system') {
        json(response, 422, { error: 'React to a loaded user or agent message.' }); return;
      }
      const reactions = (copies[0].reactions ?? []).filter((existing: Snapshot) => existing.agentId !== agentId);
      if (reaction) reactions.push({ agentId, reaction });
      for (const copy of copies) {
        if (reactions.length) copy.reactions = reactions; else delete copy.reactions;
      }
      snapshot.revision++;
      publish({ type: 'reaction', revision: snapshot.revision, sequence, agentId, reaction: reaction || null });
      json(response, 200, { sequence, reactions });
      return;
    }
    const bookmarkPath = `${channelPath}/bookmarks/`;
    if ((request.method === 'PUT' || request.method === 'DELETE') && pathname.startsWith(bookmarkPath)) {
      const segment = pathname.slice(bookmarkPath.length);
      const sequence = Number(segment);
      if (!/^[1-9]\d*$/.test(segment) || !Number.isSafeInteger(sequence)) {
        json(response, 400, { error: 'Invalid Channel request.' }); return;
      }
      const bookmarked = request.method === 'PUT';
      const current: number[] = snapshot.bookmarks;
      if (current.includes(sequence) !== bookmarked) {
        const message = [...olderMessages, ...snapshot.messages].find((candidate) => candidate.sequence === sequence);
        if (bookmarked && (!message || message.sender.type === 'system')) {
          json(response, 422, { error: 'Bookmark a user or agent message in this Channel.' }); return;
        }
        snapshot.bookmarks = bookmarked ? [...current, sequence].sort((left, right) => left - right)
          : current.filter((bookmark) => bookmark !== sequence);
        snapshot.revision++;
        publish({ type: 'bookmarks', bookmarks: snapshot.bookmarks, revision: snapshot.revision });
      }
      response.writeHead(204);
      response.end();
      return;
    }
    if (request.method === 'GET' && (pathname === '/' || pathname === '/demo-preview')) {
      response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      response.end('<!doctype html><title>Toy Box workshop demo</title><main style="font:18px system-ui;max-width:640px;margin:12vh auto;padding:24px"><h1>Toy Box workshop demo</h1><p>This is an isolated client fixture. It never starts agents or contacts a model provider.</p><p>In a real channel, this action opens the Toy Box workspace or the channel preview.</p></main>');
      return;
    }
    json(response, 404, { error: 'Channel not found.' });
  });
  const heartbeat = setInterval(() => { for (const client of [...clients, ...[...watchers.values()].flatMap((set) => [...set])]) client.write(': keepalive\n\n'); }, 5000);
  heartbeat.unref();
  return {
    server,
    snapshot: (): Snapshot => structuredClone({ ...snapshot, channel: { ...snapshot.channel, group } }),
    /** Whether the channel was deleted, which only a restart brings back. */
    isDeleted: () => deleted,
    /** Calls `listener` after each change the channel's streams hear. */
    onChange(listener: () => void) { changeListeners.add(listener); },
    replace(next: Snapshot) {
      snapshot = structuredClone(next);
      replayHistory.length = 0;
      storedMessages.clear();
      for (const message of snapshot.messages) storedMessages.set(message.id, message);
      publish({ type: 'snapshot', state: snapshot });
    },
    setResource(url: string, content: string, type = 'text/markdown; charset=utf-8') { resources.set(url, { type, content }); publishResource(url); },
    deleteResource(url: string) { resources.delete(url); publishResource(url); },
    /** Whether a GET for `pathname` answers with one of this channel's files. */
    serves(pathname: string) { return resources.has(pathname); },
    async close() {
      clearInterval(heartbeat);
      for (const client of [...clients, ...[...watchers.values()].flatMap((set) => [...set])]) client.end();
      // A channel served through another demo's port never listens itself.
      if (!server.listening) return;
      await new Promise<void>((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
    },
  };
}

export type DemoServer = ReturnType<typeof createDemoServer>;
