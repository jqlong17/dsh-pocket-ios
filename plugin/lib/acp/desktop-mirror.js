/**
 * Read-only mirror of Antigravity Desktop conversations from
 * `~/.gemini/antigravity/brain/<convId>/.system_generated/logs/transcript.jsonl`.
 * Never writes to brain files; parses incrementally on demand.
 */
import { readdir, readFile, stat } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const DESKTOP_PREFIX = 'desktop:';
export const DESKTOP_DRAFT_PREFIX = 'desktop-draft:';
export const DESKTOP_WORKSPACE_ID = 'ws-antigravity-desktop';
export const DESKTOP_WORKSPACE_TITLE = 'Antigravity Desktop';

/**
 * Ephemeral OS temp directories and internal Antigravity brain/scratch directories
 * should never pollute the mobile workspace list.
 */
export function isEphemeralWorkspacePath(rawPath) {
  const p = String(rawPath ?? '').trim().replace(/\/+$/, '');
  if (!p) return false;
  if (/^\/(?:private\/)?var\/folders\//.test(p)) return true;
  if (/^\/(?:private\/)?tmp(?:\/|$)/.test(p)) return true;
  if (/\/\.gemini\/antigravity(?:-cli)?\/brain(?:\/|$)/.test(p)) return true;
  return false;
}

/**
 * Extract the primary real project path from Antigravity's `workspace_uris`
 * (either a JSON string from sqlite or an array from ConversationService).
 * Returns null for `outside-of-project`, root `/`, or ephemeral temp paths.
 */
export function parseWorkspacePath(rawUris) {
  let list = [];
  if (Array.isArray(rawUris)) {
    list = rawUris;
  } else if (typeof rawUris === 'string' && rawUris.trim()) {
    const trimmed = rawUris.trim();
    if (trimmed.startsWith('[')) {
      try {
        const parsed = JSON.parse(trimmed);
        if (Array.isArray(parsed)) list = parsed;
      } catch { /* ignore malformed json */ }
    } else {
      list = [trimmed];
    }
  }
  for (const item of list) {
    if (typeof item !== 'string' || !item.trim()) continue;
    let p = item.trim();
    if (p.startsWith('file://')) {
      try {
        p = fileURLToPath(p);
      } catch {
        p = decodeURIComponent(p.slice('file://'.length));
      }
    }
    p = p.replace(/\/+$/, '') || '/';
    if (p === '/' || isEphemeralWorkspacePath(p)) continue;
    return p;
  }
  return null;
}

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

function unwrapArgValue(v) {
  if (typeof v !== 'string') return v;
  const trimmed = v.trim();
  if ((trimmed.startsWith('"') && trimmed.endsWith('"'))
    || (trimmed.startsWith('[') && trimmed.endsWith(']'))
    || (trimmed.startsWith('{') && trimmed.endsWith('}'))) {
    try { return JSON.parse(trimmed); } catch { /* keep raw string */ }
  }
  return v;
}

function summarizeSteps(steps) {
  const list = Array.isArray(steps) ? steps : unwrapArgValue(steps);
  if (!Array.isArray(list) || list.length === 0) return '';
  const active = list.find((s) => s?.status === 'in_progress' && typeof s.title === 'string' && s.title.trim());
  if (active) return active.title.trim();
  for (let i = list.length - 1; i >= 0; i -= 1) {
    if (list[i]?.status === 'done' && typeof list[i].title === 'string' && list[i].title.trim()) {
      return `✓ ${list[i].title.trim()}`;
    }
  }
  const first = list.find((s) => typeof s?.title === 'string' && s.title.trim());
  return first ? first.title.trim() : '';
}

/**
 * Normalize Antigravity / ACP tool calls into DSH Pocket `tool/call` `{ name, args }`
 * so `DSHDecoding.argumentDetail` extracts real commands, file paths, queries, and step summaries.
 */
export function normalizeToolCall(rawName, rawInput, { kind = '', title = '', locations = [] } = {}) {
  const cleanKind = String(kind || '').toLowerCase();
  const cleanTitle = String(title || '').trim();
  const rawBase = String(rawName || '').trim().replace(/^Run\s+/i, '');
  const lowerBase = rawBase.toLowerCase();

  const kindToName = {
    execute: 'bash',
    read: 'read_file',
    edit: 'edit_file',
    delete: 'edit_file',
    move: 'edit_file',
    search: 'grep_files',
    fetch: 'web_fetch'
  };
  const aliasToName = {
    run_command: 'bash',
    bash: 'bash',
    read_file: 'read_file',
    view_file: 'read_file',
    edit_file: 'edit_file',
    write_file: 'edit_file',
    replace_file_content: 'edit_file',
    multi_replace_file_content: 'edit_file',
    grep_search: 'grep_files',
    find_by_name: 'grep_files',
    read_url_content: 'web_fetch',
    search_web: 'web_search',
    update_steps: 'update_steps',
    update_focus: 'update_focus'
  };

  const name = kindToName[cleanKind] || aliasToName[lowerBase] || rawBase || cleanTitle || cleanKind || 'tool';

  let parsed = null;
  if (rawInput && typeof rawInput === 'object' && !Array.isArray(rawInput)) {
    parsed = rawInput;
  } else if (typeof rawInput === 'string' && rawInput.trim()) {
    try {
      const obj = JSON.parse(rawInput);
      if (obj && typeof obj === 'object' && !Array.isArray(obj)) parsed = obj;
    } catch { /* plain text input */ }
  }

  const locPath = Array.isArray(locations) ? String(locations[0]?.path || '').trim() : '';

  if (parsed) {
    const out = { ...parsed };
    const command = unwrapArgValue(parsed.command ?? parsed.cmd ?? parsed.CommandLine ?? parsed.commandLine ?? '');
    const path = unwrapArgValue(parsed.path ?? parsed.file_path ?? parsed.filePath ?? parsed.Path ?? parsed.TargetFile ?? parsed.AbsolutePath ?? parsed.SearchPath ?? parsed.DirectoryPath ?? locPath ?? '');
    const query = unwrapArgValue(parsed.query ?? parsed.Query ?? parsed.SearchQuery ?? parsed.Pattern ?? '');
    const url = unwrapArgValue(parsed.url ?? parsed.Url ?? parsed.URL ?? '');
    let description = unwrapArgValue(parsed.description ?? parsed.Description ?? parsed.toolSummary ?? parsed.focus ?? '');
    if (!description && parsed.steps !== undefined) {
      description = summarizeSteps(parsed.steps);
    }
    if (!description && cleanTitle && cleanTitle !== name && cleanTitle !== rawName) {
      description = cleanTitle;
    }

    if (name === 'bash') {
      const effectiveCmd = String(command || description || cleanTitle || '').trim();
      if (effectiveCmd) out.command = effectiveCmd;
    } else {
      if (path) out.path = String(path);
      if (query) out.query = String(query);
      if (url) out.url = String(url);
      if (description) out.description = String(description);
    }
    if (Object.keys(out).length > 0) {
      return { name, args: JSON.stringify(out) };
    }
  } else if (typeof rawInput === 'string' && rawInput.trim()) {
    return { name, args: rawInput };
  }

  if (name === 'bash' && cleanTitle) {
    return { name, args: JSON.stringify({ command: cleanTitle }) };
  }
  if (locPath) {
    return { name, args: JSON.stringify({ path: locPath, ...(cleanTitle && cleanTitle !== name ? { description: cleanTitle } : {}) }) };
  }
  if (cleanTitle && cleanTitle !== name) {
    return { name, args: JSON.stringify({ description: cleanTitle }) };
  }
  return { name, args: '' };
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
      const content = typeof step.content === 'string' ? step.content.trim() : '';
      if (content) {
        const msgPayload = {
          content: [{ type: 'text', text: content }],
          role: 'assistant'
        };
        pushEvent('assistant/message', time, { turn, message: msgPayload, ...msgPayload });
        lastRole = 'assistant';
      }
      if (Array.isArray(step.tool_calls)) {
        for (let i = 0; i < step.tool_calls.length; i += 1) {
          const tc = step.tool_calls[i];
          if (!tc?.name) continue;
          const callId = `desktop-tc-${step.step_index ?? seq}-${i}`;
          const { name, args } = normalizeToolCall(tc.name, tc.args);
          pushEvent('tool/call', time, {
            turn,
            callId,
            name,
            arguments: args
          });
          pushEvent('tool/result', time, {
            turn,
            callId,
            toolCallId: callId,
            isError: false,
            message: { content: [{ type: 'text', text: 'completed' }] }
          });
        }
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

function decodePbtxtString(escaped) {
  const bytes = [];
  for (let i = 0; i < escaped.length; i += 1) {
    const ch = escaped[i];
    if (ch !== '\\' || i + 1 >= escaped.length) {
      bytes.push(...Buffer.from(ch, 'utf8'));
      continue;
    }
    const next = escaped[i + 1];
    if (/[0-7]/.test(next)) {
      const oct = escaped.slice(i + 1, i + 4).match(/^[0-7]{1,3}/)[0];
      bytes.push(parseInt(oct, 8) & 0xff);
      i += oct.length;
    } else if (next === 'n') { bytes.push(0x0a); i += 1; }
    else if (next === 'r') { bytes.push(0x0d); i += 1; }
    else if (next === 't') { bytes.push(0x09); i += 1; }
    else { bytes.push(...Buffer.from(next, 'utf8')); i += 1; }
  }
  return Buffer.from(bytes).toString('utf8').trim();
}

export function parseAnnotationPbtxt(raw) {
  const text = String(raw ?? '');
  const titleMatch = text.match(/(?:^|\s)title\s*:\s*"((?:[^"\\]|\\.)*)"/);
  const title = titleMatch ? decodePbtxtString(titleMatch[1]) : '';
  const archived = /(?:^|\s)archived\s*:\s*true(?:\s|$)/.test(text);
  const pinned = /(?:^|\s)pinned\s*:\s*true(?:\s|$)/.test(text);
  return { title, archived, pinned };
}

async function loadLocalAnnotations(annotationsDir) {
  const map = new Map();
  let entries;
  try {
    entries = await readdir(annotationsDir, { withFileTypes: true });
  } catch {
    return map;
  }
  await Promise.all(entries.map(async (entry) => {
    if (!entry.isFile() || !entry.name.endsWith('.pbtxt')) return;
    const convId = entry.name.slice(0, -'.pbtxt'.length);
    if (!convId) return;
    const raw = await readFile(join(annotationsDir, entry.name), 'utf8').catch(() => '');
    if (!raw) return;
    map.set(convId, parseAnnotationPbtxt(raw));
  }));
  return map;
}

async function loadLocalSummaries(dbPath) {
  const map = new Map();
  if (!existsSync(dbPath)) return map;
  let db = null;
  try {
    const { DatabaseSync } = await import('node:sqlite');
    db = new DatabaseSync(dbPath, { readOnly: true });
    let rows;
    try {
      rows = db.prepare(
        'SELECT conversation_id, title, parent_conversation_id, last_modified_time, workspace_uris FROM conversation_summaries'
      ).all();
    } catch {
      rows = db.prepare(
        'SELECT conversation_id, title, parent_conversation_id, last_modified_time FROM conversation_summaries'
      ).all();
    }
    for (const row of rows) {
      const id = String(row.conversation_id ?? '').trim();
      if (!id) continue;
      map.set(id, {
        title: String(row.title ?? '').trim(),
        parentId: String(row.parent_conversation_id ?? '').trim(),
        updatedAt: parseTimestamp(String(row.last_modified_time ?? '').replace(' ', 'T'), 0),
        workspacePath: parseWorkspacePath(row.workspace_uris)
      });
    }
    try {
      const parentRows = db.prepare('SELECT conversation_id, parent_id FROM conversation_parents').all();
      for (const p of parentRows) {
        const id = String(p.conversation_id ?? '').trim();
        const pid = String(p.parent_id ?? '').trim();
        if (!id || !pid) continue;
        const existing = map.get(id) ?? { title: '', parentId: '', updatedAt: 0, workspacePath: null };
        if (!existing.parentId) existing.parentId = pid;
        map.set(id, existing);
      }
    } catch { /* table optional */ }
  } catch {
    return map;
  } finally {
    try { db?.close(); } catch { /* ignore */ }
  }
  return map;
}

export function createDesktopMirror(opts = {}) {
  const brainDir = opts.brainDir ?? join(homedir(), '.gemini', 'antigravity', 'brain');
  const rootDir = dirname(brainDir);
  const annotationsDir = opts.annotationsDir ?? join(rootDir, 'annotations');
  const summariesDbPath = opts.summariesDbPath ?? join(rootDir, 'conversation_summaries.db');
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
        const summaries = await loadLocalSummaries(summariesDbPath);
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
          const workspacePath = parseWorkspacePath(
            conv?.metadata?.workspaceUris ?? conv?.workspaceUris ?? conv?.state?.workspaceUris
          ) ?? summaries.get(convId)?.workspacePath ?? null;
          items.push({
            sessionId,
            updatedAt,
            running,
            blank: !entry || entry.events.length === 0,
            workspaceId: DESKTOP_WORKSPACE_ID,
            cwd: workspacePath,
            projections: { values: { title } },
            origin: 'antigravity-desktop',
            readOnly: true,
            logPath: transcriptPath(convId)
          });
        }
        return items;
      }

      // 2. Fallback: scan local brain directory + read-only annotations/*.pbtxt & conversation_summaries.db
      //    so real desktop titles, pinned flags, and archived/child filters survive bridge restarts without CSRF env.
      let dirs;
      try {
        dirs = await readdir(brainDir, { withFileTypes: true });
      } catch {
        return [];
      }
      const [annotations, summaries] = await Promise.all([
        loadLocalAnnotations(annotationsDir),
        loadLocalSummaries(summariesDbPath)
      ]);
      pinnedIds.clear();
      const candidates = [];
      for (const d of dirs) {
        if (!d.isDirectory() || d.name.startsWith('.')) continue;
        const ann = annotations.get(d.name);
        const sum = summaries.get(d.name);
        if (ann?.archived) continue;
        if (sum?.parentId) continue;
        const st = await stat(transcriptPath(d.name)).catch(() => null);
        if (st && st.isFile() && st.size > 0) {
          const sortMs = Math.max(st.mtimeMs, sum?.updatedAt || 0);
          candidates.push({ convId: d.name, st, ann, sum, sortMs });
        }
      }
      candidates.sort((a, b) => b.sortMs - a.sortMs);
      const selected = candidates.slice(0, maxConversations);
      const items = [];
      for (const c of selected) {
        const entry = await readConv(c.convId, c.st);
        if (!entry || entry.events.length === 0) continue;
        if (c.ann?.pinned) pinnedIds.add(entry.sessionId);
        const resolvedTitle = (c.ann?.title || c.sum?.title || entry.title || `Desktop ${c.convId.slice(0, 8)}`).trim();
        items.push({
          sessionId: entry.sessionId,
          updatedAt: Math.max(entry.updatedAt, c.sum?.updatedAt || 0),
          running: entry.running,
          blank: false,
          workspaceId: DESKTOP_WORKSPACE_ID,
          cwd: c.sum?.workspacePath ?? null,
          projections: { values: { title: resolvedTitle } },
          origin: 'antigravity-desktop',
          readOnly: true,
          logPath: transcriptPath(c.convId)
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
