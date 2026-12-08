/**
 * Read-only mirror of Antigravity Desktop conversations from
 * `~/.gemini/antigravity/brain/<convId>/.system_generated/logs/transcript.jsonl`.
 * Never writes to brain files; parses incrementally on demand.
 */
import { readdir, readFile, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';

export const DESKTOP_PREFIX = 'desktop:';
export const DESKTOP_DRAFT_PREFIX = 'desktop-draft:';
export const DESKTOP_WORKSPACE_ID = 'ws-antigravity-desktop';
export const DESKTOP_WORKSPACE_TITLE = 'Antigravity Desktop';

export function isDesktopSessionId(sessionId) {
  return typeof sessionId === 'string' && sessionId.startsWith(DESKTOP_PREFIX);
}

export function isDesktopDraftId(sessionId) {
  return typeof sessionId === 'string' && sessionId.startsWith(DESKTOP_DRAFT_PREFIX);
}

export function extractDesktopConvId(sessionId) {
  return isDesktopSessionId(sessionId) ? sessionId.slice(DESKTOP_PREFIX.length) : null;
}

export function cleanUserRequestText(raw) {
  if (typeof raw !== 'string') return '';
  let text = raw;
  const reqMatch = text.match(/<USER_REQUEST>\s*([\s\S]*?)\s*<\/USER_REQUEST>/);
  if (reqMatch) {
    text = reqMatch[1];
  } else {
    text = text.replace(/<ADDITIONAL_METADATA>[\s\S]*?<\/ADDITIONAL_METADATA>/g, '');
  }
  return text.trim();
}

function summarizeTitle(text, fallback) {
  const clean = String(text ?? '')
    .replace(/\s+/g, ' ')
    .trim();
  if (!clean) return fallback;
  return clean.length > 48 ? `${clean.slice(0, 48)}…` : clean;
}

function parseTimestamp(iso, fallback = Date.now()) {
  if (typeof iso !== 'string') return fallback;
  const t = Date.parse(iso);
  return Number.isFinite(t) ? t : fallback;
}

/**
 * Parse raw JSONL text from Antigravity's `transcript.jsonl` into DSH-compatible events.
 */
export function parseDesktopTranscript(rawText, { fallbackTime = Date.now() } = {}) {
  const events = [];
  let seq = 0;
  let turn = 0;
  let title = '';
  let lastRole = null;

  const pushEvent = (type, time, data) => {
    seq += 1;
    events.push({ type, seq, time, data });
  };

  const lines = String(rawText ?? '').split('\n');
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    let step;
    try {
      step = JSON.parse(line);
    } catch {
      continue;
    }
    const time = parseTimestamp(step.created_at, fallbackTime);

    if (step.type === 'USER_INPUT' && step.source === 'USER_EXPLICIT') {
      const text = cleanUserRequestText(step.content);
      if (!text) continue;
      turn += 1;
      if (!title) title = summarizeTitle(text, '');
      const msgPayload = {
        content: [{ type: 'text', text }],
        source: { kind: 'user', rpcId: `desktop-step-${step.step_index ?? seq}` },
        role: 'user'
      };
      pushEvent('user/message', time, { turn, message: msgPayload, ...msgPayload });
      lastRole = 'user';
      continue;
    }

    if (step.type === 'PLANNER_RESPONSE') {
      if (turn === 0) turn = 1;
      if (Array.isArray(step.tool_calls)) {
        for (let i = 0; i < step.tool_calls.length; i += 1) {
          const tc = step.tool_calls[i];
          if (!tc?.name) continue;
          const callId = `desktop-tc-${step.step_index ?? seq}-${i}`;
          const argsStr = typeof tc.args === 'string'
            ? tc.args
            : JSON.stringify(tc.args ?? {});
          pushEvent('tool/call', time, {
            turn,
            callId,
            name: String(tc.name),
            arguments: argsStr
          });
        }
      }
      const content = typeof step.content === 'string' ? step.content.trim() : '';
      if (content) {
        const msgPayload = {
          content: [{ type: 'text', text: content }],
          role: 'assistant'
        };
        pushEvent('assistant/message', time, { turn, message: msgPayload, ...msgPayload });
        lastRole = 'assistant';
      }
    }
  }

  return {
    title,
    events,
    running: lastRole === 'user' && (Date.now() - fallbackTime) < 120_000
  };
}

export function pickConversationTitle(conv, fallbackTitle) {
  const annotated = typeof conv?.annotations?.title === 'string' ? conv.annotations.title.trim() : '';
  if (annotated) return annotated;
  const summary = typeof conv?.state?.summary === 'string' ? summarizeTitle(conv.state.summary, '') : '';
  if (summary) return summary;
  return fallbackTitle;
}

async function callConversationService(method, payload, { lsAddress, csrfToken, timeoutMs = 4000, fetchImpl = fetch } = {}) {
  if (!lsAddress || !csrfToken) return null;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetchImpl(`http://${lsAddress}/product.v1.ConversationService/${method}`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Connect-Protocol-Version': '1',
        'x-antigravity-csrf-token': csrfToken
      },
      body: JSON.stringify(payload ?? {}),
      signal: controller.signal
    });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export async function fetchDesktopConversations({ lsAddress, csrfToken, pageSize = 50, fetchImpl = fetch } = {}) {
  const data = await callConversationService(
    'ListConversations',
    { pageSize, includeArchived: false },
    { lsAddress, csrfToken, timeoutMs: 2500, fetchImpl }
  );
  return Array.isArray(data?.conversations) ? data.conversations : null;
}

export function createDesktopMirror(opts = {}) {
  const brainDir = opts.brainDir ?? join(homedir(), '.gemini', 'antigravity', 'brain');
  const maxConversations = opts.maxConversations ?? 20;
  const env = opts.env ?? process.env;
  const lsAddress = opts.lsAddress !== undefined ? opts.lsAddress : (env.ANTIGRAVITY_LS_ADDRESS || '');
  const csrfToken = opts.csrfToken !== undefined ? opts.csrfToken : (env.ANTIGRAVITY_CSRF_TOKEN || '');
  const fetchImpl = opts.fetchImpl ?? fetch;
  const cache = new Map(); // convId -> { mtimeMs, size, title, events, running }
  let inferredProjectId = env.ANTIGRAVITY_PROJECT_ID || '';
  const pinnedIds = new Set();

  const transcriptPath = (convId) => join(brainDir, convId, '.system_generated', 'logs', 'transcript.jsonl');

  async function readConv(convId, st) {
    const file = transcriptPath(convId);
    const fileStat = st ?? await stat(file).catch(() => null);
    if (!fileStat || !fileStat.isFile() || fileStat.size === 0) return null;

    const cached = cache.get(convId);
    if (cached && cached.mtimeMs === fileStat.mtimeMs && cached.size === fileStat.size) {
      return cached;
    }
    const raw = await readFile(file, 'utf8').catch(() => '');
    const parsed = parseDesktopTranscript(raw, { fallbackTime: Math.floor(fileStat.mtimeMs) });
    const entry = {
      convId,
      sessionId: `${DESKTOP_PREFIX}${convId}`,
      mtimeMs: fileStat.mtimeMs,
      size: fileStat.size,
      updatedAt: Math.floor(fileStat.mtimeMs),
      title: parsed.title || `Desktop ${convId.slice(0, 8)}`,
      events: parsed.events,
      running: parsed.running
    };
    cache.set(convId, entry);
    return entry;
  }

  return {
    brainDir,
    get hasService() { return Boolean(lsAddress && csrfToken); },
    get pinnedSessionIds() { return [...pinnedIds]; },

    async listSessions() {
      // 1. Prefer official ConversationService (gives real user-renamed titles, runState, and excludes archived/child convs)
      const remoteConvs = await fetchDesktopConversations({
        lsAddress,
        csrfToken,
        pageSize: maxConversations,
        fetchImpl
      });
      if (Array.isArray(remoteConvs) && remoteConvs.length > 0) {
        pinnedIds.clear();
        const items = [];
        for (const conv of remoteConvs.slice(0, maxConversations)) {
          const convId = String(conv?.id || '').trim();
          if (!convId) continue;
          if (!inferredProjectId && conv?.metadata?.projectId) {
            inferredProjectId = String(conv.metadata.projectId);
          }
          const sessionId = `${DESKTOP_PREFIX}${convId}`;
          if (conv?.annotations?.pinned) pinnedIds.add(sessionId);
          const entry = await readConv(convId);
          const title = pickConversationTitle(conv, entry?.title || `Desktop ${convId.slice(0, 8)}`);
          const updatedAt = parseTimestamp(conv?.state?.updateTime, entry?.updatedAt || Date.now());
          const running = conv?.state?.runState === 'RUN_STATE_RUNNING';
          items.push({
            sessionId,
            updatedAt,
            running,
            blank: !entry || entry.events.length === 0,
            workspaceId: DESKTOP_WORKSPACE_ID,
            cwd: brainDir,
            projections: { values: { title } },
            origin: 'antigravity-desktop',
            readOnly: true
          });
        }
        return items;
      }

      // 2. Fallback: scan local brain directory when ConversationService env is unavailable
      let dirs;
      try {
        dirs = await readdir(brainDir, { withFileTypes: true });
      } catch {
        return [];
      }
      const candidates = [];
      for (const d of dirs) {
        if (!d.isDirectory() || d.name.startsWith('.')) continue;
        const st = await stat(transcriptPath(d.name)).catch(() => null);
        if (st && st.isFile() && st.size > 0) {
          candidates.push({ convId: d.name, st });
        }
      }
      candidates.sort((a, b) => b.st.mtimeMs - a.st.mtimeMs);
      const selected = candidates.slice(0, maxConversations);
      const items = [];
      for (const c of selected) {
        const entry = await readConv(c.convId, c.st);
        if (!entry || entry.events.length === 0) continue;
        items.push({
          sessionId: entry.sessionId,
          updatedAt: entry.updatedAt,
          running: entry.running,
          blank: false,
          workspaceId: DESKTOP_WORKSPACE_ID,
          cwd: brainDir,
          projections: { values: { title: entry.title } },
          origin: 'antigravity-desktop',
          readOnly: true
        });
      }
      return items;
    },

    async createConversation({ prompt, title = '', model = '', projectId = '' } = {}) {
      if (!lsAddress || !csrfToken) {
        return { ok: false, error: 'conversation_service_unavailable' };
      }
      const text = String(prompt ?? '').trim();
      const body = {};
      const resolvedProjectId = String(projectId || inferredProjectId || '').trim();
      if (resolvedProjectId) body.projectId = resolvedProjectId;
      if (title && String(title).trim()) body.title = String(title).trim();
      if (model && String(model).trim()) body.model = String(model).trim();
      if (text) body.prompt = [{ text }];

      const data = await callConversationService('CreateConversation', body, {
        lsAddress,
        csrfToken,
        timeoutMs: 8000,
        fetchImpl
      });
      const conv = data?.conversation;
      if (!conv?.id) return { ok: false, error: 'create_conversation_failed' };
      const convId = String(conv.id);
      return {
        ok: true,
        conversationId: convId,
        sessionId: `${DESKTOP_PREFIX}${convId}`,
        title: pickConversationTitle(conv, title || summarizeTitle(text, `Desktop ${convId.slice(0, 8)}`)),
        running: conv?.state?.runState === 'RUN_STATE_RUNNING'
      };
    },

    async updateConversation({ sessionId, annotations } = {}) {
      const convId = extractDesktopConvId(sessionId);
      if (!convId || !lsAddress || !csrfToken || !annotations || typeof annotations !== 'object') {
        return { ok: false, error: 'invalid_or_unavailable' };
      }
      const data = await callConversationService(
        'UpdateConversation',
        { conversationId: convId, annotations },
        { lsAddress, csrfToken, timeoutMs: 5000, fetchImpl }
      );
      if (!data?.conversation) return { ok: false, error: 'update_conversation_failed' };
      if (typeof annotations.pinned === 'boolean') {
        if (annotations.pinned) pinnedIds.add(sessionId);
        else pinnedIds.delete(sessionId);
      }
      return { ok: true, conversation: data.conversation };
    },

    async getRunState(sessionId) {
      const convId = extractDesktopConvId(sessionId);
      if (!convId || !lsAddress || !csrfToken) return null;
      const data = await callConversationService(
        'GetConversation',
        { conversationId: convId },
        { lsAddress, csrfToken, timeoutMs: 3000, fetchImpl }
      );
      return data?.conversation?.state?.runState ?? null;
    },

    async readTimeline(sessionId) {
      const convId = extractDesktopConvId(sessionId);
      if (!convId) return null;
      return readConv(convId);
    }
  };
}
