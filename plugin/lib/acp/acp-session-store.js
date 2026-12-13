/**
 * ACP <-> DSH Pocket session store & protocol translator.
 * Bridges `agy acp` (interactive) + Antigravity Desktop `transcript.jsonl` (read-only mirror)
 * to the exact `/api/*` RPC and `/api/remote.mux` event contract expected by DSH Pocket iOS.
 */
import { createHash, randomBytes } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, join as joinPath, resolve as resolvePath } from 'node:path';
import {
  DESKTOP_DRAFT_PREFIX,
  DESKTOP_WORKSPACE_ID,
  DESKTOP_WORKSPACE_TITLE,
  isDesktopDraftId,
  isDesktopSessionId,
  isEphemeralWorkspacePath,
  normalizeToolCall,
  parseDesktopTranscript
} from './desktop-mirror.js';

const newId = (n = 8) => randomBytes(n).toString('base64url');
const rpcArgs = (body = {}) => body?.payload?.args ?? body?.args ?? {};

const FALLBACK_MODEL_CATALOG = {
  groups: [
    {
      id: 'google',
      name: 'Gemini',
      models: [
        { id: 'gemini-4-neon-high', name: 'Gemini 4 Neon (High)' },
        { id: 'gemini-4-neon-medium', name: 'Gemini 4 Neon (Medium)' },
        { id: 'gemini-4-carbon-high', name: 'Gemini 4 Carbon (High)' },
        { id: 'gemini-4-hydrogen-high', name: 'Gemini 4 Hydrogen (High)' }
      ]
    },
    {
      id: 'anthropic',
      name: 'Claude',
      models: [
        { id: 'claude-opus-5-5-high', name: 'Claude Opus 5.5 (High)' },
        { id: 'claude-sonnet-5-5-high', name: 'Claude Sonnet 5.5 (High)' }
      ]
    }
  ],
  default: { provider: 'google', model: 'gemini-4-neon-high' }
};

export function workspaceIdForPath(cwd) {
  const norm = resolvePath(cwd || homedir());
  const hash = createHash('sha1').update(norm).digest('hex').slice(0, 12);
  return `ws-acp-${hash}`;
}

export function acpTranscriptPath(acpSessionId, acpBrainDir = joinPath(homedir(), '.gemini', 'antigravity-cli', 'brain')) {
  if (!acpSessionId || typeof acpSessionId !== 'string') return null;
  return joinPath(acpBrainDir, acpSessionId, '.system_generated', 'logs', 'transcript.jsonl');
}

function classifyProvider(modelId) {
  const id = String(modelId ?? '').toLowerCase();
  if (id.includes('claude')) return { id: 'anthropic', name: 'Claude' };
  if (id.includes('orchestrator')) return { id: 'orchestrator', name: 'Orchestrator' };
  return { id: 'google', name: 'Gemini' };
}

export function buildModelCatalogFromAcp(modelsObj) {
  const available = Array.isArray(modelsObj?.availableModels) ? modelsObj.availableModels : [];
  if (available.length === 0) return { ...FALLBACK_MODEL_CATALOG };
  const groupsById = new Map();
  for (const m of available) {
    if (!m?.modelId) continue;
    const prov = classifyProvider(m.modelId);
    if (!groupsById.has(prov.id)) {
      groupsById.set(prov.id, { id: prov.id, name: prov.name, models: [] });
    }
    groupsById.get(prov.id).models.push({
      id: m.modelId,
      name: m.name || m.modelId
    });
  }
  const currentId = modelsObj.currentModelId || available[0].modelId;
  const currentProv = classifyProvider(currentId);
  return {
    groups: [...groupsById.values()],
    default: { provider: currentProv.id, model: currentId }
  };
}

function extractPromptText(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
    .map((b) => b.text)
    .join('');
}

function extractPromptImages(content) {
  if (!Array.isArray(content)) return [];
  const out = [];
  for (const b of content) {
    if (!b || b.type !== 'image' || typeof b.data !== 'string' || !b.data.trim()) continue;
    const base64 = b.data.trim();
    const mediaType = typeof b.mediaType === 'string' && b.mediaType.trim()
      ? b.mediaType.trim()
      : (typeof b.mimeType === 'string' && b.mimeType.trim() ? b.mimeType.trim() : 'image/jpeg');
    const name = typeof b.name === 'string' && b.name.trim() ? b.name.trim() : 'image.jpg';
    const bytes = Math.floor((base64.length * 3) / 4);
    out.push({ mediaType, data: base64, name, bytes });
  }
  return out;
}

function buildAcpPromptBlocks(text, storedImages = []) {
  const blocks = [];
  const cleanText = String(text ?? '').trim();
  if (cleanText) {
    blocks.push({ type: 'text', text: cleanText });
  } else if (storedImages.length === 0) {
    blocks.push({ type: 'text', text: '(empty)' });
  } else {
    blocks.push({ type: 'text', text: '请查看附图。' });
  }
  for (const img of storedImages) {
    blocks.push({ type: 'image', mimeType: img.mediaType, data: img.data });
  }
  return blocks;
}

function extractToolText(update) {
  if (typeof update?.rawOutput === 'string') return update.rawOutput;
  if (update?.rawOutput && typeof update.rawOutput === 'object') {
    try { return JSON.stringify(update.rawOutput); } catch { /* ignore */ }
  }
  if (Array.isArray(update?.content)) {
    return update.content
      .map((item) => {
        if (typeof item === 'string') return item;
        if (typeof item?.text === 'string') return item.text;
        if (typeof item?.content?.text === 'string') return item.content.text;
        return '';
      })
      .filter(Boolean)
      .join('\n');
  }
  return '';
}

const CONTINUATION_HEADER = '[Antigravity 桌面端会话上下文接续]';
const DELTA_SYNC_HEADER = '[Antigravity 桌面端新增进展同步]';
const USER_LATEST_MARKER = '\n\n[用户最新消息]\n';

function formatDesktopTurns(events = [], { maxMessages = 16, maxChars = 12000 } = {}) {
  const turns = [];
  for (const evt of Array.isArray(events) ? events : []) {
    if (evt?.type !== 'user/message' && evt?.type !== 'assistant/message') continue;
    const raw = extractPromptText(evt.data?.message?.content ?? evt.data?.content).trim();
    if (!raw) continue;
    const trimmed = raw.length > 2000
      ? `${raw.slice(0, 1400)}\n...(已截断中间内容)...\n${raw.slice(-400)}`
      : raw;
    turns.push({ role: evt.type === 'user/message' ? '用户' : '助手', text: trimmed });
  }
  const recent = turns.slice(-Math.max(1, maxMessages));
  let budget = Math.max(1000, maxChars);
  const chosen = [];
  for (let i = recent.length - 1; i >= 0; i -= 1) {
    const entry = `[${recent[i].role}] ${recent[i].text}`;
    if (entry.length > budget && chosen.length > 0) break;
    chosen.unshift(entry.slice(0, budget));
    budget -= entry.length + 2;
    if (budget <= 0) break;
  }
  return chosen;
}

export function stripInjectedDesktopContext(text) {
  if (typeof text !== 'string') return '';
  if (!text.startsWith(CONTINUATION_HEADER) && !text.startsWith(DELTA_SYNC_HEADER)) {
    return text;
  }
  const idx = text.lastIndexOf(USER_LATEST_MARKER);
  if (idx < 0) return text;
  return text.slice(idx + USER_LATEST_MARKER.length).trim();
}

export function buildDesktopContinuationContext(events = [], { title = '', maxMessages = 16, maxChars = 12000 } = {}) {
  const lines = [
    CONTINUATION_HEADER,
    title ? `会话标题：${title}` : '',
    '说明：用户此前在电脑端 Antigravity 进行了以下对话，现从手机端继续同一话题。请直接承接上下文回答，不要重复自我介绍或假装不记得前文。'
  ].filter(Boolean);

  const chosen = formatDesktopTurns(events, {
    maxMessages,
    maxChars: Math.max(1000, maxChars - lines.join('\n').length)
  });
  if (chosen.length > 0) {
    lines.push('', '<近期对话历史>', ...chosen);
  }
  return lines.join('\n');
}

export function buildDesktopDeltaContext(newEvents = [], { title = '', maxMessages = 16, maxChars = 10000 } = {}) {
  const headerLines = [
    DELTA_SYNC_HEADER,
    title ? `会话标题：${title}` : '',
    '说明：在你上次回复之后，用户又在 Mac 桌面端继续进行了以下对话。请结合这些最新进展回答用户接下来的消息。'
  ].filter(Boolean);

  const chosen = formatDesktopTurns(newEvents, {
    maxMessages,
    maxChars: Math.max(1000, maxChars - headerLines.join('\n').length)
  });
  if (chosen.length === 0) return '';
  return [...headerLines, '', '<桌面端新增对话>', ...chosen].join('\n');
}

function groupEventsByTurn(events = [], origin = 0) {
  const groups = [];
  let current = null;
  let lastStartTime = 0;
  for (const evt of Array.isArray(events) ? events : []) {
    const turn = Number(evt?.data?.turn) || 0;
    const rawTime = Number(evt?.time);
    const time = Number.isFinite(rawTime) && rawTime > 0 ? rawTime : lastStartTime;
    const isNewGroup = !current
      || (turn > 0 && current.srcTurn > 0 && turn !== current.srcTurn)
      || (evt?.type === 'user/message' && current.events.length > 0 && current.hasUser);
    if (isNewGroup) {
      const startTime = Math.max(lastStartTime, time);
      lastStartTime = startTime;
      current = {
        origin,
        srcTurn: turn,
        startTime,
        hasUser: evt?.type === 'user/message',
        events: [evt]
      };
      groups.push(current);
    } else {
      if (evt?.type === 'user/message') current.hasUser = true;
      current.events.push(evt);
    }
  }
  return groups;
}

function mergeChronologicalEvents(desktopEvents = [], acpEvents = []) {
  if (!Array.isArray(acpEvents) || acpEvents.length === 0) {
    const events = [...desktopEvents];
    const maxTurn = events.reduce((max, e) => Math.max(max, Number(e?.data?.turn) || 0), 0);
    return { events, nextSeq: events.length, maxTurn };
  }
  const desktopGroups = groupEventsByTurn(desktopEvents, 0);
  const acpGroups = groupEventsByTurn(acpEvents, 1);
  const merged = [];
  let i = 0;
  let j = 0;
  while (i < desktopGroups.length && j < acpGroups.length) {
    if (desktopGroups[i].startTime <= acpGroups[j].startTime) {
      merged.push(desktopGroups[i]);
      i += 1;
    } else {
      merged.push(acpGroups[j]);
      j += 1;
    }
  }
  while (i < desktopGroups.length) { merged.push(desktopGroups[i]); i += 1; }
  while (j < acpGroups.length) { merged.push(acpGroups[j]); j += 1; }

  const events = [];
  let nextSeq = 0;
  let turnNum = 0;
  for (const grp of merged) {
    turnNum += 1;
    for (const evt of grp.events) {
      nextSeq += 1;
      events.push({
        ...evt,
        seq: nextSeq,
        data: { ...(evt.data ?? {}), turn: turnNum }
      });
    }
  }
  return { events, nextSeq, maxTurn: turnNum };
}

function mapAcpToolCall(update) {
  return normalizeToolCall(update?.title || update?.kind || 'tool', update?.rawInput, {
    kind: update?.kind || '',
    title: update?.title || '',
    locations: update?.locations || []
  });
}

const WORKSPACE_METHODS = new Set([
  'workspace/initializeDefault',
  'workspace/create',
  'workspace/rename',
  'workspace/insertBefore',
  'workspace/pinSession',
  'workspace/unpinSession',
  'workspace/archiveSession',
  'workspace/unarchiveSession'
]);

export function createAcpSessionStore(opts = {}) {
  const acp = opts.acpClient;
  const desktopMirror = opts.desktopMirror ?? null;
  const logger = opts.logger ?? null;
  const defaultCwd = resolvePath(opts.defaultCwd ?? process.cwd());
  const defaultMode = opts.defaultMode ?? (opts.env?.ACP_MODE || 'auto');
  const stateDir = opts.stateDir ? resolvePath(opts.stateDir) : null;
  const acpBrainDir = opts.acpBrainDir
    ? resolvePath(opts.acpBrainDir)
    : joinPath(homedir(), '.gemini', 'antigravity-cli', 'brain');
  const bindingsFile = stateDir ? joinPath(stateDir, 'desktop-bindings.json') : null;
  const workspaceStateFile = stateDir ? joinPath(stateDir, 'workspace-state.json') : null;
  const attachmentsDir = stateDir ? joinPath(stateDir, 'attachments') : null;
  const attachmentIndexFile = attachmentsDir ? joinPath(attachmentsDir, 'index.json') : null;
  const attachmentStore = new Map(); // attachmentId -> { attachmentId, mediaType, data, bytes, name }
  const attachmentIndex = []; // [{ sessionId, acpSessionId, text, createdAt, attachments: [{ attachmentId, mediaType, bytes, name }] }]

  const normMatchText = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();

  if (attachmentIndexFile && existsSync(attachmentIndexFile)) {
    try {
      const parsed = JSON.parse(readFileSync(attachmentIndexFile, 'utf8'));
      if (Array.isArray(parsed)) {
        for (const item of parsed) {
          if (item && Array.isArray(item.attachments) && item.attachments.length > 0) {
            attachmentIndex.push(item);
          }
        }
      }
    } catch { /* ignore malformed attachment index */ }
  }

  const saveAttachmentIndex = () => {
    if (!attachmentIndexFile) return;
    try {
      mkdirSync(attachmentsDir, { recursive: true });
      writeFileSync(attachmentIndexFile, JSON.stringify(attachmentIndex, null, 2), 'utf8');
    } catch { /* best-effort disk persistence */ }
  };

  const recordPromptAttachmentIndex = (sessionId, acpSessionId, text, storedImages = []) => {
    if (!Array.isArray(storedImages) || storedImages.length === 0) return null;
    const entry = {
      sessionId,
      acpSessionId: acpSessionId || null,
      text: normMatchText(text || '请查看附图。'),
      createdAt: Date.now(),
      attachments: storedImages.map((img) => ({
        attachmentId: img.attachmentId,
        mediaType: img.mediaType,
        bytes: img.bytes,
        name: img.name
      }))
    };
    attachmentIndex.push(entry);
    saveAttachmentIndex();
    return entry;
  };

  const hydrateReplayedUserAttachments = (sessionId, acpSessionId, events = []) => {
    const candidates = attachmentIndex.filter((e) =>
      e.sessionId === sessionId || (acpSessionId && e.acpSessionId === acpSessionId)
    );
    if (candidates.length === 0) return;
    const used = new Set();
    for (const evt of events) {
      if (evt?.type !== 'user/message') continue;
      const content = evt.data?.message?.content ?? evt.data?.content;
      if (!Array.isArray(content)) continue;
      if (content.some((b) => b?.type === 'image')) continue;
      const msgText = normMatchText(extractPromptText(content));
      const idx = candidates.findIndex((c, i) => !used.has(i) && c.text === msgText);
      if (idx < 0) continue;
      used.add(idx);
      const imageBlocks = candidates[idx].attachments.map((att) => ({
        type: 'image',
        attachment: {
          attachmentId: att.attachmentId,
          mediaType: att.mediaType,
          bytes: att.bytes,
          name: att.name
        }
      }));
      const merged = [...content, ...imageBlocks];
      if (evt.data?.message) evt.data.message.content = merged;
      evt.data.content = merged;
    }
  };

  const storePromptImages = (rawImages = []) => {
    const stored = [];
    for (const img of rawImages) {
      const attachmentId = `att-${newId(10)}`;
      const rec = {
        attachmentId,
        mediaType: img.mediaType,
        data: img.data,
        bytes: img.bytes,
        name: img.name
      };
      attachmentStore.set(attachmentId, rec);
      if (attachmentsDir) {
        try {
          mkdirSync(attachmentsDir, { recursive: true });
          writeFileSync(joinPath(attachmentsDir, `${attachmentId}.json`), JSON.stringify(rec), 'utf8');
        } catch { /* best-effort disk persistence */ }
      }
      stored.push(rec);
    }
    return stored;
  };

  const loadAttachmentRecord = (attachmentId) => {
    const clean = String(attachmentId || '').trim();
    if (!clean || !/^[A-Za-z0-9._-]+$/.test(clean)) return null;
    if (attachmentStore.has(clean)) return attachmentStore.get(clean);
    if (attachmentsDir) {
      const file = joinPath(attachmentsDir, `${clean}.json`);
      if (existsSync(file)) {
        try {
          const parsed = JSON.parse(readFileSync(file, 'utf8'));
          if (parsed && typeof parsed.data === 'string') {
            attachmentStore.set(clean, parsed);
            return parsed;
          }
        } catch { /* ignore corrupt attachment */ }
      }
    }
    return null;
  };

  const sessions = new Map(); // sessionId -> session metadata
  const timelines = new Map(); // sessionId -> { seq, turn, events: [], loaded, loadingPromise }
  const activeBuffers = new Map(); // sessionId -> { text, thought, activeTurn, activeTools }
  const customWorkspaces = new Map(); // workspaceId -> { workspaceId, path, title }
  const archivedSessionIds = new Set();
  const pinnedSessionIds = new Set();
  const titleOverrides = new Map();
  const draftToRealDesktop = new Map(); // desktop-draft:<id> -> desktop:<convId>
  const draftMeta = new Map(); // desktop-draft:<id> -> { customTitle, model, streamedCount, turnEnded }
  const desktopToAcp = new Map(); // desktop:<convId> | desktop-draft:<id> -> backing acpSessionId
  const desktopContinuationActive = new Set(); // desktop sessionIds currently being continued (before newSession returns)
  const desktopSeqFloors = new Map(); // desktop sessionId -> persisted maxSeq watermark (prevents seq reset on restart)
  const desktopSyncedEventCounts = new Map(); // desktop sessionId -> desktop transcript event count already synced into ACP
  const desktopMirroredEventCounts = new Map(); // desktop sessionId -> desktop transcript event count already mirrored into in-memory timeline
  const desktopBindingUpdatedAt = new Map(); // desktop sessionId -> persisted updatedAt fallback for legacy bindings without cursor
  const loadedAcpSessions = new Set(); // ACP sessionIds already created or loadSession'd in current agy process
  const acpToUiSession = new Map(); // backing acpSessionId -> desktop:<convId> | desktop-draft:<id>
  const desktopModelOverrides = new Map(); // desktop sessionId -> modelId selected before continuation
  const sessionQueues = new Map(); // uiSessionId -> Promise<void> (serial per-session execution)
  const pendingTurnCounts = new Map(); // uiSessionId -> queued + active turn count
  const timelineListeners = new Set();
  const streamListeners = new Set();
  const workspaceListeners = new Set();

  const saveDesktopBindings = (touchedSessionId = null) => {
    if (!bindingsFile) return;
    try {
      mkdirSync(dirname(bindingsFile), { recursive: true });
      const now = Date.now();
      if (touchedSessionId) {
        desktopBindingUpdatedAt.set(touchedSessionId, now);
      }
      const payload = {};
      for (const [deskId, acpId] of desktopToAcp.entries()) {
        const tlSeq = timelines.get(deskId)?.seq ?? 0;
        const floor = Math.max(tlSeq, desktopSeqFloors.get(deskId) ?? 0);
        desktopSeqFloors.set(deskId, floor);
        const existingUpdatedAt = desktopBindingUpdatedAt.get(deskId);
        const updatedAt = Number.isFinite(existingUpdatedAt) && existingUpdatedAt > 0 ? existingUpdatedAt : now;
        desktopBindingUpdatedAt.set(deskId, updatedAt);
        const rec = { acpSessionId: acpId, maxSeq: floor, updatedAt };
        const syncedCount = desktopSyncedEventCounts.get(deskId);
        if (Number.isInteger(syncedCount) && syncedCount >= 0) {
          rec.syncedDesktopEventCount = syncedCount;
        }
        payload[deskId] = rec;
      }
      writeFileSync(bindingsFile, JSON.stringify(payload, null, 2), 'utf8');
    } catch { /* best-effort persistence */ }
  };

  const saveWorkspaceState = () => {
    if (!workspaceStateFile) return;
    try {
      mkdirSync(dirname(workspaceStateFile), { recursive: true });
      const payload = {
        archivedSessionIds: [...archivedSessionIds],
        pinnedSessionIds: [...pinnedSessionIds],
        titleOverrides: Object.fromEntries(titleOverrides.entries())
      };
      writeFileSync(workspaceStateFile, JSON.stringify(payload, null, 2), 'utf8');
    } catch { /* best-effort persistence */ }
  };

  if (workspaceStateFile && existsSync(workspaceStateFile)) {
    try {
      const saved = JSON.parse(readFileSync(workspaceStateFile, 'utf8'));
      if (Array.isArray(saved?.archivedSessionIds)) {
        for (const id of saved.archivedSessionIds) {
          if (typeof id === 'string' && id.trim()) archivedSessionIds.add(id.trim());
        }
      }
      if (Array.isArray(saved?.pinnedSessionIds)) {
        for (const id of saved.pinnedSessionIds) {
          if (typeof id === 'string' && id.trim() && !archivedSessionIds.has(id.trim())) {
            pinnedSessionIds.add(id.trim());
          }
        }
      }
      if (saved?.titleOverrides && typeof saved.titleOverrides === 'object') {
        for (const [id, title] of Object.entries(saved.titleOverrides)) {
          if (typeof id === 'string' && id.trim() && typeof title === 'string' && title.trim()) {
            titleOverrides.set(id.trim(), title.trim());
          }
        }
      }
    } catch { /* ignore malformed workspace state file */ }
  }

  const mergedPinnedSessionIds = () => {
    const merged = new Set([
      ...pinnedSessionIds,
      ...(desktopMirror?.pinnedSessionIds ?? [])
    ]);
    for (const id of archivedSessionIds) merged.delete(id);
    return [...merged];
  };

  if (bindingsFile && existsSync(bindingsFile)) {
    try {
      const saved = JSON.parse(readFileSync(bindingsFile, 'utf8'));
      if (saved && typeof saved === 'object') {
        for (const [deskId, rec] of Object.entries(saved)) {
          const acpId = typeof rec === 'string' ? rec : rec?.acpSessionId;
          if (!acpId || typeof acpId !== 'string') continue;
          desktopToAcp.set(deskId, acpId);
          acpToUiSession.set(acpId, deskId);
          const savedMaxSeq = Number(rec?.maxSeq) || 0;
          if (savedMaxSeq > 0) desktopSeqFloors.set(deskId, savedMaxSeq);
          if (Number.isInteger(rec?.syncedDesktopEventCount) && rec.syncedDesktopEventCount >= 0) {
            desktopSyncedEventCounts.set(deskId, rec.syncedDesktopEventCount);
          }
          const savedUpdatedAt = Number(rec?.updatedAt) || 0;
          if (savedUpdatedAt > 0) desktopBindingUpdatedAt.set(deskId, savedUpdatedAt);
        }
      }
    } catch { /* ignore malformed bindings file */ }
  }

  const resolveDesktopTargetId = (sessionId) => {
    if (draftToRealDesktop.has(sessionId)) return draftToRealDesktop.get(sessionId);
    return isDesktopSessionId(sessionId) ? sessionId : null;
  };

  const resolveSyncedDesktopCount = (sessionId, desktopEvents = []) => {
    const total = Array.isArray(desktopEvents) ? desktopEvents.length : 0;
    if (desktopSyncedEventCounts.has(sessionId)) {
      return Math.min(desktopSyncedEventCounts.get(sessionId), total);
    }
    const legacyUpdatedAt = desktopBindingUpdatedAt.get(sessionId) || 0;
    if (legacyUpdatedAt > 0) {
      let lastIdxBefore = -1;
      for (let i = 0; i < total; i += 1) {
        const t = Number(desktopEvents[i]?.time) || 0;
        if (t > 0 && t <= legacyUpdatedAt) {
          lastIdxBefore = i;
        }
      }
      return lastIdxBefore + 1;
    }
    return total;
  };

  const cleanReplayedAcpUserMessages = (events = []) => {
    for (const evt of events) {
      if (evt?.type !== 'user/message') continue;
      const content = evt.data?.message?.content ?? evt.data?.content;
      if (!Array.isArray(content)) continue;
      let changed = false;
      const cleaned = content.map((block) => {
        if (block?.type === 'text' && typeof block.text === 'string') {
          const stripped = stripInjectedDesktopContext(block.text);
          if (stripped !== block.text) {
            changed = true;
            return { ...block, text: stripped };
          }
        }
        return block;
      });
      if (changed) {
        if (evt.data?.message) evt.data.message.content = cleaned;
        evt.data.content = cleaned;
      }
    }
  };

  let modelCatalog = { ...FALLBACK_MODEL_CATALOG };

  const defaultWsId = workspaceIdForPath(defaultCwd);
  customWorkspaces.set(defaultWsId, {
    workspaceId: defaultWsId,
    path: defaultCwd,
    title: basename(defaultCwd) || defaultCwd
  });

  const log = (level, event, detail = '') => logger?.emit?.(level, 'acp.store', event, detail);

  const enqueueSessionTurn = (uiSessionId, taskFn) => {
    const nextCount = (pendingTurnCounts.get(uiSessionId) ?? 0) + 1;
    pendingTurnCounts.set(uiSessionId, nextCount);
    const meta = sessions.get(uiSessionId);
    if (meta) meta.running = true;

    const prev = sessionQueues.get(uiSessionId) ?? Promise.resolve();
    const run = prev.then(taskFn, taskFn);
    const settled = run.finally(() => {
      const rem = Math.max(0, (pendingTurnCounts.get(uiSessionId) ?? 1) - 1);
      if (rem === 0) {
        pendingTurnCounts.delete(uiSessionId);
        const curMeta = sessions.get(uiSessionId);
        if (curMeta) curMeta.running = false;
      } else {
        pendingTurnCounts.set(uiSessionId, rem);
      }
      if (sessionQueues.get(uiSessionId) === settled) {
        sessionQueues.delete(uiSessionId);
      }
    });
    sessionQueues.set(uiSessionId, settled);
    return settled;
  };

  const ensureTimeline = (sessionId) => {
    if (!timelines.has(sessionId)) {
      timelines.set(sessionId, { seq: 0, turn: 0, events: [], loaded: false, loadingPromise: null });
    }
    return timelines.get(sessionId);
  };

  const emitTimelineEvent = (sessionId, event) => {
    for (const fn of timelineListeners) {
      try { fn(sessionId, event); } catch { /* ignore */ }
    }
  };

  const emitAssistantStream = (sessionId, frame) => {
    for (const fn of streamListeners) {
      try { fn(sessionId, frame); } catch { /* ignore */ }
    }
  };

  const finishActiveStream = (sessionId, buf, outcomeKind = 'committed') => {
    if (!buf?.streamStarted || !buf.attemptId) return;
    emitAssistantStream(sessionId, {
      type: 'end',
      attemptId: buf.attemptId,
      index: buf.streamIndex ?? 0,
      time: Date.now(),
      outcome: { kind: outcomeKind }
    });
    buf.streamStarted = false;
    buf.attemptId = `acp-${newId(6)}`;
    buf.streamIndex = 0;
  };

  const emitWorkspaceChanged = () => {
    for (const fn of workspaceListeners) {
      try { fn(); } catch { /* ignore */ }
    }
  };

  const appendEvent = (sessionId, type, data, { broadcast = true } = {}) => {
    const tl = ensureTimeline(sessionId);
    const floor = desktopSeqFloors.get(sessionId) ?? 0;
    if (tl.seq < floor) tl.seq = floor;
    tl.seq += 1;
    const event = { type, seq: tl.seq, time: Date.now(), data };
    tl.events.push(event);
    if (desktopToAcp.has(sessionId) && tl.seq > floor) {
      desktopSeqFloors.set(sessionId, tl.seq);
      if (type === 'user/message' || type === 'assistant/message' || type === 'turn/end') {
        saveDesktopBindings(sessionId);
      }
    }
    const meta = sessions.get(sessionId);
    if (meta) {
      meta.updatedAt = Date.now();
      meta.blank = false;
    }
    if (broadcast) emitTimelineEvent(sessionId, event);
    return event;
  };

  const appendUserMessage = (sessionId, text, rpcId, { broadcast = true, images = [] } = {}) => {
    const tl = ensureTimeline(sessionId);
    tl.turn += 1;
    const content = [];
    if (text && String(text).trim()) {
      content.push({ type: 'text', text: String(text) });
    }
    for (const img of images) {
      content.push({
        type: 'image',
        attachment: {
          attachmentId: img.attachmentId,
          mediaType: img.mediaType,
          bytes: img.bytes,
          name: img.name
        }
      });
    }
    if (content.length === 0) {
      content.push({ type: 'text', text: '(empty)' });
    }
    const msg = {
      content,
      source: { kind: 'user', rpcId: rpcId || `rpc-${newId(6)}` },
      role: 'user'
    };
    return appendEvent(sessionId, 'user/message', { turn: tl.turn, message: msg, ...msg }, { broadcast });
  };

  const appendAssistantMessage = (sessionId, text, { broadcast = true, turn = null } = {}) => {
    const tl = ensureTimeline(sessionId);
    if (tl.turn === 0) tl.turn = 1;
    const effectiveTurn = Number.isFinite(turn) && turn > 0 ? turn : tl.turn;
    const msg = {
      content: [{ type: 'text', text }],
      role: 'assistant'
    };
    return appendEvent(sessionId, 'assistant/message', { turn: effectiveTurn, message: msg, ...msg }, { broadcast });
  };

  // Subscribe to ACP session/update notifications (covers both session/load replay and live prompts)
  const unsubscribeAcp = acp?.onSessionUpdate?.((rawSessionId, update) => {
    const kind = update?.sessionUpdate;
    if (!kind) return;
    const uiSessionId = acpToUiSession.get(rawSessionId) || rawSessionId;
    const buf = activeBuffers.get(rawSessionId) || activeBuffers.get(uiSessionId);

    if (kind === 'session_info_update' && typeof update.title === 'string' && update.title.trim()) {
      if (acpToUiSession.has(rawSessionId)) return; // preserve original desktop conversation title
      const title = update.title.trim();
      const meta = sessions.get(uiSessionId);
      if (meta) meta.projections = { values: { title } };
      appendEvent(uiSessionId, 'session/title', { title }, { broadcast: Boolean(buf?.live) });
      emitWorkspaceChanged();
      return;
    }

    if (!buf) return;

    if (kind === 'user_message_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      if (buf.replay) {
        if (buf.assistantText) {
          appendAssistantMessage(uiSessionId, buf.assistantText, { broadcast: false });
          buf.assistantText = '';
        }
        buf.userText += chunk;
      }
      return;
    }

    if (kind === 'agent_message_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      if (buf.replay && buf.userText) {
        appendUserMessage(uiSessionId, buf.userText, `replay-${newId(4)}`, { broadcast: false });
        buf.userText = '';
      }
      buf.assistantText += chunk;
      if (buf.live && chunk) {
        const turn = Number.isFinite(buf.turn) && buf.turn > 0 ? buf.turn : (ensureTimeline(uiSessionId).turn || 1);
        if (!buf.attemptId) buf.attemptId = `acp-${newId(6)}`;
        if (!buf.streamStarted) {
          buf.streamStarted = true;
          buf.streamIndex = 0;
          emitAssistantStream(uiSessionId, {
            type: 'start',
            attemptId: buf.attemptId,
            turn,
            step: 1,
            time: Date.now()
          });
        }
        emitAssistantStream(uiSessionId, {
          type: 'chunk',
          attemptId: buf.attemptId,
          index: buf.streamIndex++,
          time: Date.now(),
          chunk: { type: 'text-delta', index: 0, text: chunk }
        });
      }
      return;
    }

    if (kind === 'agent_thought_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      buf.thoughtText += chunk;
      return;
    }

    if (kind === 'tool_call') {
      if (buf.replay && buf.userText) {
        appendUserMessage(uiSessionId, buf.userText, `replay-${newId(4)}`, { broadcast: false });
        buf.userText = '';
      }
      const tl = ensureTimeline(uiSessionId);
      const turn = Number.isFinite(buf.turn) && buf.turn > 0 ? buf.turn : (tl.turn || 1);
      if (buf.assistantText.trim()) {
        appendAssistantMessage(uiSessionId, buf.assistantText.trim(), { broadcast: Boolean(buf.live), turn });
        buf.assistantText = '';
        if (buf.live) finishActiveStream(uiSessionId, buf, 'committed');
      }
      const callId = String(update.toolCallId || `tc-${newId(6)}`);
      const { name, args } = mapAcpToolCall(update);
      appendEvent(uiSessionId, 'tool/call', {
        turn,
        callId,
        name,
        arguments: args
      }, { broadcast: Boolean(buf.live) });
      return;
    }

    if (kind === 'tool_call_update') {
      const status = String(update.status || '');
      if (status === 'completed' || status === 'failed' || status === 'error') {
        const tl = ensureTimeline(uiSessionId);
        const callId = String(update.toolCallId || '');
        const text = extractToolText(update);
        const isError = status === 'failed' || status === 'error';
        const turn = Number.isFinite(buf.turn) && buf.turn > 0 ? buf.turn : (tl.turn || 1);
        // Store full message body for session/page step expansion, but broadcast WITHOUT `data.message`
        // so DSHKit's LiveFrameRouter classifies the live WS frame as `.event` (not `.message`) and marks the step finished!
        const stored = appendEvent(uiSessionId, 'tool/result', {
          turn,
          callId,
          toolCallId: callId,
          isError,
          message: { content: [{ type: 'text', text: text || status }] }
        }, { broadcast: false });
        if (buf.live) {
          emitTimelineEvent(uiSessionId, {
            ...stored,
            data: { turn, callId, toolCallId: callId, isError }
          });
        }
      }
    }
  });

  async function refreshAcpSessions() {
    if (!acp) return [];
    try {
      const raw = await acp.listSessions();
      const items = [];
      for (const s of raw) {
        if (!s?.sessionId || acpToUiSession.has(s.sessionId)) continue;
        const rawCwd = typeof s.cwd === 'string' && s.cwd.trim() ? resolvePath(s.cwd.trim()) : defaultCwd;
        const candidateWsId = workspaceIdForPath(rawCwd);
        // Filter out ephemeral OS temp / internal brain scratch sessions (e.g. /var/folders/.../notta-acp-live-*)
        // while still allowing tests where defaultCwd or an explicit custom workspace itself lives in tmpdir().
        if (isEphemeralWorkspacePath(rawCwd) && rawCwd !== defaultCwd && !customWorkspaces.has(candidateWsId)) {
          continue;
        }
        // Historical LaunchAgent sessions created under bare root `/` fold into "Other sessions" instead of a `/` workspace.
        const isRootOnly = rawCwd === '/';
        const cwd = isRootOnly ? null : rawCwd;
        const wsId = isRootOnly ? defaultWsId : candidateWsId;
        if (!isRootOnly && !customWorkspaces.has(wsId)) {
          customWorkspaces.set(wsId, {
            workspaceId: wsId,
            path: rawCwd,
            title: basename(rawCwd) || rawCwd
          });
        }
        const prev = sessions.get(s.sessionId);
        const title = titleOverrides.get(s.sessionId)
          || prev?.projections?.values?.title
          || s.title
          || `Antigravity ${s.sessionId.slice(0, 8)}`;
        const updatedAt = Date.parse(s.updatedAt || '') || prev?.updatedAt || Date.now();
        const item = {
          sessionId: s.sessionId,
          updatedAt,
          running: Boolean(prev?.running),
          blank: false,
          workspaceId: wsId,
          cwd,
          projections: { values: { title } },
          model: prev?.model ?? modelCatalog.default.model,
          provider: prev?.provider ?? modelCatalog.default.provider,
          origin: 'antigravity-acp',
          logPath: acpTranscriptPath(s.sessionId, acpBrainDir)
        };
        sessions.set(s.sessionId, item);
        items.push(item);
      }
      // Keep locally created sessions that might not appear in session/list yet
      const listedIds = new Set(items.map((i) => i.sessionId));
      for (const [id, meta] of sessions) {
        if (!isDesktopSessionId(id) && !isDesktopDraftId(id) && !acpToUiSession.has(id) && !listedIds.has(id)) {
          items.push(meta);
        }
      }
      return items;
    } catch (err) {
      log('WARN', 'acp_list_failed', String(err?.message ?? err));
      return [...sessions.values()].filter((s) => !isDesktopSessionId(s.sessionId) && !isDesktopDraftId(s.sessionId));
    }
  }

  async function listAllSessions({ excludeArchived = false } = {}) {
    const [acpItems, desktopItems] = await Promise.all([
      refreshAcpSessions(),
      desktopMirror ? desktopMirror.listSessions() : Promise.resolve([])
    ]);
    for (const d of desktopItems) {
      const prev = sessions.get(d.sessionId);
      const title = titleOverrides.get(d.sessionId) || d.projections?.values?.title;
      if (title) d.projections = { values: { title } };
      if (desktopToAcp.has(d.sessionId)) {
        const boundAcpId = desktopToAcp.get(d.sessionId);
        d.readOnly = false;
        d.logPath = acpTranscriptPath(boundAcpId, acpBrainDir);
        if (prev) {
          d.running = Boolean(prev.running);
          d.updatedAt = Math.max(prev.updatedAt || 0, d.updatedAt || 0);
          if (prev.model) d.model = prev.model;
          if (prev.provider) d.provider = prev.provider;
        }
      }
      sessions.set(d.sessionId, d);
    }
    // Include unlaunched desktop drafts (hide once materialized to avoid duplicates)
    const activeDrafts = [];
    for (const [id, meta] of sessions) {
      if (isDesktopDraftId(id) && !draftToRealDesktop.has(id)) {
        activeDrafts.push(meta);
      }
    }
    const all = [...acpItems, ...desktopItems, ...activeDrafts];
    all.sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0));
    if (excludeArchived) {
      return all.filter((s) => !archivedSessionIds.has(s.sessionId));
    }
    return all;
  }

  const syncDesktopTimelineDelta = async (sessionId, { broadcast = true } = {}) => {
    const desktopTargetId = resolveDesktopTargetId(sessionId);
    if (!desktopMirror || !desktopTargetId) return null;
    const entry = await desktopMirror.readTimeline(desktopTargetId);
    if (!entry) return null;
    const tl = ensureTimeline(sessionId);
    const total = entry.events.length;
    const mirrored = desktopMirroredEventCounts.get(sessionId) ?? 0;
    if (total <= mirrored) {
      return { entry, addedCount: 0 };
    }
    const added = entry.events.slice(mirrored);
    desktopMirroredEventCounts.set(sessionId, total);
    const srcTurnMap = new Map();
    for (const evt of added) {
      const srcTurn = Number(evt?.data?.turn) || 0;
      let mappedTurn;
      if (srcTurn > 0 && srcTurnMap.has(srcTurn)) {
        mappedTurn = srcTurnMap.get(srcTurn);
      } else if (srcTurn > 0 || evt.type === 'user/message') {
        tl.turn += 1;
        mappedTurn = tl.turn;
        if (srcTurn > 0) srcTurnMap.set(srcTurn, mappedTurn);
      } else {
        if (tl.turn === 0) tl.turn = 1;
        mappedTurn = tl.turn;
      }
      const nextData = { ...(evt.data ?? {}), turn: mappedTurn };
      if (evt.type === 'tool/result') {
        const stored = appendEvent(sessionId, 'tool/result', nextData, { broadcast: false });
        if (broadcast) {
          const { message: _omit, ...liveData } = nextData;
          emitTimelineEvent(sessionId, { ...stored, data: liveData });
        }
      } else {
        appendEvent(sessionId, evt.type, nextData, { broadcast });
      }
    }
    return { entry, addedCount: added.length };
  };

  async function ensureSessionLoaded(sessionId, { syncDelta = true, broadcastDelta = true } = {}) {
    if (isDesktopDraftId(sessionId)) {
      const tl = ensureTimeline(sessionId);
      tl.loaded = true;
      return tl;
    }
    if (isDesktopSessionId(sessionId)) {
      const tl = ensureTimeline(sessionId);
      if (tl.loaded && (desktopToAcp.has(sessionId) || desktopContinuationActive.has(sessionId))) {
        if (syncDelta && desktopToAcp.has(sessionId) && (pendingTurnCounts.get(sessionId) ?? 0) === 0) {
          await syncDesktopTimelineDelta(sessionId, { broadcast: broadcastDelta });
        }
        return tl;
      }
      const entry = await desktopMirror?.readTimeline(sessionId);
      const desktopEvents = entry ? [...entry.events] : [];
      desktopMirroredEventCounts.set(sessionId, desktopEvents.length);

      let merged = {
        events: desktopEvents,
        nextSeq: desktopEvents.length,
        maxTurn: desktopEvents.reduce((max, e) => Math.max(max, Number(e?.data?.turn) || 0), 0)
      };

      const boundAcpId = desktopToAcp.get(sessionId);
      if (boundAcpId) {
        if (!desktopSyncedEventCounts.has(sessionId)) {
          desktopSyncedEventCounts.set(sessionId, resolveSyncedDesktopCount(sessionId, desktopEvents));
        }
        const acpFile = acpTranscriptPath(boundAcpId, acpBrainDir);
        const rawAcp = acpFile ? await readFile(acpFile, 'utf8').catch(() => '') : '';
        if (rawAcp) {
          const parsedAcp = parseDesktopTranscript(rawAcp);
          cleanReplayedAcpUserMessages(parsedAcp.events);
          hydrateReplayedUserAttachments(sessionId, boundAcpId, parsedAcp.events);
          merged = mergeChronologicalEvents(desktopEvents, parsedAcp.events);
        }
      }

      tl.events = merged.events;
      tl.seq = Math.max(merged.nextSeq, desktopSeqFloors.get(sessionId) ?? 0);
      tl.turn = merged.maxTurn;
      tl.loaded = true;
      return tl;
    }

    const tl = ensureTimeline(sessionId);
    if (tl.loaded) return tl;
    if (tl.loadingPromise) return tl.loadingPromise;

    const meta = sessions.get(sessionId);
    const cwd = meta?.cwd || defaultCwd;

    tl.loadingPromise = (async () => {
      if (!acp) {
        tl.loaded = true;
        return tl;
      }
      const buf = { replay: true, live: false, userText: '', assistantText: '', thoughtText: '' };
      activeBuffers.set(sessionId, buf);
      try {
        const res = await acp.loadSession({ sessionId, cwd, mcpServers: [] });
        if (res?.models) modelCatalog = buildModelCatalogFromAcp(res.models);
        if (meta && res?.models?.currentModelId) {
          meta.model = res.models.currentModelId;
          meta.provider = classifyProvider(meta.model).id;
        }
        if (buf.userText) appendUserMessage(sessionId, buf.userText, `replay-${newId(4)}`, { broadcast: false });
        if (buf.assistantText) appendAssistantMessage(sessionId, buf.assistantText, { broadcast: false });
        hydrateReplayedUserAttachments(sessionId, sessionId, tl.events);
        tl.loaded = true;
      } catch (err) {
        log('WARN', 'acp_load_failed', `session=${sessionId.slice(0, 8)} err=${String(err?.message ?? err)}`);
        tl.loaded = true;
      } finally {
        activeBuffers.delete(sessionId);
        tl.loadingPromise = null;
      }
      return tl;
    })();
    return tl.loadingPromise;
  }

  function paginateTimeline(tl, { beforeSeq, maxMessages = 100 } = {}) {
    const all = tl.events;
    let filtered = all;
    if (typeof beforeSeq === 'number' && Number.isFinite(beforeSeq) && beforeSeq > 0) {
      filtered = all.filter((e) => e.seq < beforeSeq);
    }
    const limit = Math.max(1, Number(maxMessages) || 100);
    const maxRawEvents = 2000;
    let msgCount = 0;
    let startIdx = 0;
    for (let i = filtered.length - 1; i >= 0; i -= 1) {
      const t = filtered[i]?.type;
      if (t === 'user/message' || t === 'assistant/message') {
        msgCount += 1;
        if (msgCount >= limit) {
          startIdx = i;
          break;
        }
      }
      if (filtered.length - i >= maxRawEvents) {
        startIdx = i;
        break;
      }
    }
    const hasMore = startIdx > 0;
    const slice = hasMore ? filtered.slice(startIdx) : filtered;
    const records = slice.map((event) => ({ event }));
    return {
      records,
      events: records,
      hasMore,
      nextBeforeSeq: slice[0]?.seq ?? null,
      throughSeq: slice[slice.length - 1]?.seq ?? 0
    };
  }

  async function buildWorkspaceBaseline(streamId) {
    const all = await listAllSessions({ excludeArchived: false });
    const byWs = new Map();

    // Ensure default workspace exists
    byWs.set(defaultWsId, {
      workspaceId: defaultWsId,
      path: defaultCwd,
      title: customWorkspaces.get(defaultWsId)?.title ?? basename(defaultCwd),
      sessionIds: []
    });

    for (const [id, ws] of customWorkspaces) {
      if (!byWs.has(id)) {
        byWs.set(id, { workspaceId: ws.workspaceId, path: ws.path, title: ws.title, sessionIds: [] });
      }
    }

    let hasDesktopFallback = false;
    for (const s of all) {
      if (isDesktopSessionId(s.sessionId) || isDesktopDraftId(s.sessionId)) {
        const realPath = typeof s.cwd === 'string' && s.cwd.trim() && s.cwd !== '/' && !isEphemeralWorkspacePath(s.cwd)
          ? resolvePath(s.cwd)
          : null;
        if (realPath) {
          const wsId = workspaceIdForPath(realPath);
          if (!byWs.has(wsId)) {
            byWs.set(wsId, {
              workspaceId: wsId,
              path: realPath,
              title: basename(realPath) || realPath,
              sessionIds: []
            });
          }
          byWs.get(wsId).sessionIds.push(s.sessionId);
          continue;
        }
        hasDesktopFallback = true;
        if (!byWs.has(DESKTOP_WORKSPACE_ID)) {
          byWs.set(DESKTOP_WORKSPACE_ID, {
            workspaceId: DESKTOP_WORKSPACE_ID,
            path: desktopMirror?.brainDir ?? `${homedir()}/.gemini/antigravity/brain`,
            title: DESKTOP_WORKSPACE_TITLE,
            sessionIds: []
          });
        }
        byWs.get(DESKTOP_WORKSPACE_ID).sessionIds.push(s.sessionId);
        continue;
      }
      const wsId = s.workspaceId || defaultWsId;
      if (!byWs.has(wsId)) {
        const p = s.cwd || defaultCwd;
        byWs.set(wsId, { workspaceId: wsId, path: p, title: basename(p) || p, sessionIds: [] });
      }
      byWs.get(wsId).sessionIds.push(s.sessionId);
    }

    const items = [...byWs.values()].filter(
      (ws) => ws.workspaceId === defaultWsId
        || (ws.workspaceId === DESKTOP_WORKSPACE_ID && hasDesktopFallback)
        || (ws.sessionIds.length > 0 && ws.path !== '/' && (!isEphemeralWorkspacePath(ws.path) || ws.path === defaultCwd))
    );

    return {
      type: 'item',
      streamId,
      value: {
        type: 'baseline',
        value: {
          items,
          archivedSessionIds: [...archivedSessionIds],
          pinnedSessionIds: mergedPinnedSessionIds()
        }
      }
    };
  }

  async function handleWorkspaceMethod(method, request = {}) {
    if (method === 'workspace/initializeDefault') {
      return { workspaceId: defaultWsId, path: defaultCwd, title: basename(defaultCwd) };
    }
    if (method === 'workspace/create') {
      const p = resolvePath(String(request.path || defaultCwd));
      const wsId = workspaceIdForPath(p);
      const title = String(request.title || '').trim() || basename(p) || p;
      customWorkspaces.set(wsId, { workspaceId: wsId, path: p, title });
      emitWorkspaceChanged();
      return { workspaceId: wsId, path: p, title };
    }
    if (method === 'workspace/rename') {
      const wsId = String(request.workspaceId || '');
      const title = String(request.title || '').trim();
      const ws = customWorkspaces.get(wsId);
      if (ws && title) {
        ws.title = title;
        emitWorkspaceChanged();
      }
      return { ok: true, workspaceId: wsId, title };
    }
    if (method === 'workspace/pinSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        pinnedSessionIds.add(sid);
        saveWorkspaceState();
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { pinned: true } });
      }
      emitWorkspaceChanged();
      return { ok: true, pinnedSessionIds: mergedPinnedSessionIds() };
    }
    if (method === 'workspace/unpinSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        pinnedSessionIds.delete(sid);
        saveWorkspaceState();
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { pinned: false } });
      }
      emitWorkspaceChanged();
      return { ok: true, pinnedSessionIds: mergedPinnedSessionIds() };
    }
    if (method === 'workspace/archiveSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        archivedSessionIds.add(sid);
        pinnedSessionIds.delete(sid);
        saveWorkspaceState();
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { archived: true } });
      }
      emitWorkspaceChanged();
      return { ok: true, archivedSessionIds: [...archivedSessionIds] };
    }
    if (method === 'workspace/unarchiveSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        archivedSessionIds.delete(sid);
        saveWorkspaceState();
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { archived: false } });
      }
      emitWorkspaceChanged();
      return { ok: true, archivedSessionIds: [...archivedSessionIds] };
    }
    return { ok: true };
  }

  return {
    defaultWorkspace: { workspaceId: defaultWsId, path: defaultCwd, title: basename(defaultCwd) },
    list: () => [...sessions.values()],
    workspaceBaseline: (streamId) => buildWorkspaceBaseline(streamId),
    onTimelineEvent(listener) {
      if (typeof listener !== 'function') return () => {};
      timelineListeners.add(listener);
      return () => timelineListeners.delete(listener);
    },
    onAssistantStream(listener) {
      if (typeof listener !== 'function') return () => {};
      streamListeners.add(listener);
      return () => streamListeners.delete(listener);
    },
    onWorkspaceChanged(listener) {
      if (typeof listener !== 'function') return () => {};
      workspaceListeners.add(listener);
      return () => workspaceListeners.delete(listener);
    },
    async pollDesktopSession(sessionId) {
      if (!desktopMirror) return;
      if (desktopToAcp.has(sessionId)) {
        if ((pendingTurnCounts.get(sessionId) ?? 0) === 0) {
          await syncDesktopTimelineDelta(sessionId, { broadcast: true });
        }
        return;
      }
      if (desktopContinuationActive.has(sessionId)) return;
      if (isDesktopDraftId(sessionId)) {
        const realId = draftToRealDesktop.get(sessionId);
        const draft = draftMeta.get(sessionId);
        if (!realId || !draft) return;
        const entry = await desktopMirror.readTimeline(realId);
        if (entry) {
          // Skip the first USER_INPUT event (already echoed on draft timeline)
          const mirrorEvents = entry.events.filter((e, idx) => !(idx === 0 && e.type === 'user/message'));
          if (mirrorEvents.length > draft.streamedCount) {
            const added = mirrorEvents.slice(draft.streamedCount);
            draft.streamedCount = mirrorEvents.length;
            for (const evt of added) {
              if (evt.type === 'assistant/message') {
                appendAssistantMessage(sessionId, evt.data?.message?.content?.[0]?.text ?? '');
              } else {
                appendEvent(sessionId, evt.type, evt.data);
              }
            }
          }
        }
        if (!draft.turnEnded) {
          const runState = await desktopMirror.getRunState?.(realId);
          if (runState && runState !== 'RUN_STATE_RUNNING') {
            draft.turnEnded = true;
            const tl = ensureTimeline(sessionId);
            appendEvent(sessionId, 'turn/end', { turn: tl.turn || 1 });
          }
        }
        return;
      }
      if (!isDesktopSessionId(sessionId)) return;
      const tl = ensureTimeline(sessionId);
      const prevLen = tl.events.length;
      const entry = await desktopMirror.readTimeline(sessionId);
      if (!entry || entry.events.length <= prevLen) return;
      const added = entry.events.slice(prevLen);
      tl.events = entry.events;
      tl.seq = entry.events.length;
      for (const evt of added) emitTimelineEvent(sessionId, evt);
    },

    async handle(method, body = {}) {
      const args = rpcArgs(body);
      const request = args.request && typeof args.request === 'object' ? args.request : {};

      if (WORKSPACE_METHODS.has(method)) {
        return handleWorkspaceMethod(method, request);
      }

      if (method === 'session/list') {
        const excludeArchived = Boolean(args?._request?.excludeArchived ?? request.excludeArchived);
        const items = await listAllSessions({ excludeArchived });
        return {
          items,
          archivedSessionsExcluded: excludeArchived || archivedSessionIds.size === 0,
          archivedSessionIds: [...archivedSessionIds],
          pinnedSessionIds: mergedPinnedSessionIds()
        };
      }

      if (method === 'session/create') {
        const isDesktopCreate = Boolean(desktopMirror?.hasService) && (
          request.workspaceId === DESKTOP_WORKSPACE_ID
          || (request.cwd && resolvePath(String(request.cwd)) === resolvePath(desktopMirror.brainDir))
        );
        if (isDesktopCreate) {
          const sessionId = `${DESKTOP_DRAFT_PREFIX}${newId(8)}`;
          const customTitle = typeof request.title === 'string' && request.title.trim() ? request.title.trim() : '';
          draftMeta.set(sessionId, { customTitle, model: '', streamedCount: 0, turnEnded: false });
          sessions.set(sessionId, {
            sessionId,
            updatedAt: Date.now(),
            running: false,
            blank: true,
            workspaceId: DESKTOP_WORKSPACE_ID,
            cwd: desktopMirror.brainDir,
            projections: { values: { title: customTitle || '新桌面任务' } },
            origin: 'antigravity-desktop'
          });
          const tl = ensureTimeline(sessionId);
          tl.loaded = true;
          emitWorkspaceChanged();
          log('INFO', 'desktop_draft_created', `session=${sessionId}`);
          return { sessionId };
        }

        const requestedWs = request.workspaceId ? customWorkspaces.get(request.workspaceId) : null;
        const cwd = resolvePath(String(request.cwd || requestedWs?.path || defaultCwd));
        const wsId = workspaceIdForPath(cwd);
        if (!customWorkspaces.has(wsId)) {
          customWorkspaces.set(wsId, { workspaceId: wsId, path: cwd, title: basename(cwd) || cwd });
        }
        const created = await acp.newSession({ cwd, mcpServers: [] });
        const sessionId = created.sessionId;
        if (created.models) modelCatalog = buildModelCatalogFromAcp(created.models);
        if (defaultMode && created.modes?.currentModeId !== defaultMode) {
          await acp.setMode({ sessionId, modeId: defaultMode }).catch(() => {});
        }
        const title = typeof request.title === 'string' && request.title.trim() ? request.title.trim() : 'Antigravity 新对话';
        const currentModel = created.models?.currentModelId || modelCatalog.default.model;
        sessions.set(sessionId, {
          sessionId,
          updatedAt: Date.now(),
          running: false,
          blank: true,
          workspaceId: wsId,
          cwd,
          projections: { values: { title } },
          model: currentModel,
          provider: classifyProvider(currentModel).id,
          origin: 'antigravity-acp',
          logPath: acpTranscriptPath(sessionId, acpBrainDir)
        });
        loadedAcpSessions.add(sessionId);
        const tl = ensureTimeline(sessionId);
        tl.loaded = true;
        emitWorkspaceChanged();
        log('INFO', 'session_created', `session=${sessionId.slice(0, 8)} cwd=${basename(cwd)}`);
        return { sessionId };
      }

      if (method === 'session/rename') {
        const sessionId = String(request.sessionId || '').trim();
        const title = String(request.title || '').trim();
        if (!sessionId || !title) return { ok: false, error: 'invalid_params' };
        titleOverrides.set(sessionId, title);
        const meta = sessions.get(sessionId);
        if (meta) meta.projections = { values: { title } };
        if (draftMeta.has(sessionId)) draftMeta.get(sessionId).customTitle = title;
        const desktopTarget = resolveDesktopTargetId(sessionId);
        if (desktopTarget) {
          titleOverrides.set(desktopTarget, title);
          await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { title } });
        }
        saveWorkspaceState();
        emitWorkspaceChanged();
        return { ok: true, sessionId, title };
      }

      if (method === 'session/modelCatalog') {
        return { ...modelCatalog };
      }

      if (method === 'session/selectModel') {
        const sessionId = String(request.sessionId || '');
        const modelId = String(request.model || '');
        if (!sessionId || !modelId) return { ok: false, error: 'invalid_params' };
        if (isDesktopDraftId(sessionId) && draftMeta.has(sessionId)) {
          draftMeta.get(sessionId).model = modelId;
          return { ok: true, sessionId, provider: classifyProvider(modelId).id, model: modelId };
        }
        if (isDesktopSessionId(sessionId) || draftToRealDesktop.has(sessionId)) {
          desktopModelOverrides.set(sessionId, modelId);
          const boundAcpId = desktopToAcp.get(sessionId);
          if (boundAcpId && acp) {
            await acp.setModel({ sessionId: boundAcpId, modelId }).catch(() => {});
          }
          const meta = sessions.get(sessionId);
          if (meta) {
            meta.model = modelId;
            meta.provider = classifyProvider(modelId).id;
          }
          return { ok: true, sessionId, provider: classifyProvider(modelId).id, model: modelId };
        }
        await ensureSessionLoaded(sessionId);
        await acp.setModel({ sessionId, modelId });
        const meta = sessions.get(sessionId);
        if (meta) {
          meta.model = modelId;
          meta.provider = classifyProvider(modelId).id;
        }
        return { ok: true, sessionId, provider: classifyProvider(modelId).id, model: modelId };
      }

      if (method === 'session/page') {
        const sessionId = String(request.address?.sessionId ?? request.sessionId ?? '');
        if (!sessionId) return { records: [], events: [], hasMore: false, nextBeforeSeq: null, throughSeq: 0 };
        const tl = await ensureSessionLoaded(sessionId);
        return paginateTimeline(tl, {
          beforeSeq: request.beforeSeq,
          maxMessages: request.maxMessages
        });
      }

      if (method === 'session/attachment') {
        const attId = request.attachment?.attachmentId ?? request.attachmentId ?? '';
        const rec = loadAttachmentRecord(attId);
        if (!rec) return { ok: false, error: 'attachment_not_found' };
        return { data: rec.data, mediaType: rec.mediaType, bytes: rec.bytes, name: rec.name };
      }

      if (method === 'session/prompt') {
        const sessionId = String(request.sessionId || '');
        const requestId = String(request.requestId || newId(8));
        const text = extractPromptText(request.content).trim();
        const storedImages = storePromptImages(extractPromptImages(request.content));
        if (!sessionId) return { ok: false, error: 'session_not_found' };

        // First prompt on a Desktop draft launches a REAL Antigravity Desktop conversation!
        if (isDesktopDraftId(sessionId) && !draftToRealDesktop.has(sessionId)) {
          const draft = draftMeta.get(sessionId) ?? { customTitle: '', model: '', streamedCount: 0, turnEnded: false };
          draftMeta.set(sessionId, draft);
          appendUserMessage(sessionId, text || '(empty)', requestId);
          const tl = ensureTimeline(sessionId);
          appendEvent(sessionId, 'turn/start', { turn: tl.turn });

          void (async () => {
            const res = await desktopMirror?.createConversation?.({
              prompt: text || '(empty)',
              title: draft.customTitle,
              model: draft.model
            });
            if (!res?.ok) {
              draft.turnEnded = true;
              appendAssistantMessage(sessionId, `⚠️ 无法在 Antigravity 桌面端创建任务（${res?.error ?? 'service_unavailable'}）。`);
              appendEvent(sessionId, 'turn/end', { turn: tl.turn, reason: { kind: 'error', error: { message: res?.error ?? 'failed', code: 'DESKTOP_CREATE_FAILED' } } });
              return;
            }
            draftToRealDesktop.set(sessionId, res.sessionId);
            const meta = sessions.get(sessionId);
            if (meta) {
              meta.projections = { values: { title: res.title } };
              meta.running = true;
            }
            appendEvent(sessionId, 'session/title', { title: res.title });
            emitWorkspaceChanged();
            log('INFO', 'desktop_conversation_launched', `draft=${sessionId} conv=${res.conversationId.slice(0, 8)}`);
          })();
          return { ok: true, requestId, sessionId };
        }

        if (isDesktopSessionId(sessionId) || draftToRealDesktop.has(sessionId)) {
          if (!acp) {
            appendUserMessage(sessionId, text, requestId, { images: storedImages });
            appendAssistantMessage(sessionId, '⚠️ 当前未连接 Antigravity ACP 引擎，无法接续该桌面会话。');
            return { ok: true, requestId, sessionId };
          }

          const tl = await ensureSessionLoaded(sessionId, { syncDelta: false });
          const desktopTargetId = resolveDesktopTargetId(sessionId);
          const isBusy = (pendingTurnCounts.get(sessionId) ?? 0) > 0;
          if (desktopToAcp.has(sessionId) && !isBusy) {
            await syncDesktopTimelineDelta(sessionId, { broadcast: true });
          }
          desktopContinuationActive.add(sessionId);
          const priorEvents = [...tl.events];
          const initialDesktopCount = desktopMirroredEventCounts.get(sessionId) ?? 0;
          const attachmentIndexEntry = recordPromptAttachmentIndex(sessionId, desktopToAcp.get(sessionId), text, storedImages);
          let immediateTurn = null;
          if (isBusy) {
            // A turn is already running: acknowledge receipt via `agent/inbox/spliced` so iOS marks
            // the message delivered, and defer appending `user/message` until the running turn ends
            // so user/assistant pairs stay in strict chronological order with clean turn numbers.
            appendEvent(sessionId, 'agent/inbox/spliced', {
              turn: tl.turn || 1,
              inserted: [{ source: { kind: 'user', rpcId: requestId } }]
            });
          } else {
            appendUserMessage(sessionId, text, requestId, { images: storedImages });
            immediateTurn = tl.turn;
          }
          const meta = sessions.get(sessionId);
          if (meta) meta.readOnly = false;

          void enqueueSessionTurn(sessionId, async () => {
            let currentTurn = immediateTurn;
            if (currentTurn == null) {
              if (desktopToAcp.has(sessionId)) {
                await syncDesktopTimelineDelta(sessionId, { broadcast: true });
              }
              appendUserMessage(sessionId, text, requestId, { images: storedImages });
              currentTurn = tl.turn;
            }
            appendEvent(sessionId, 'turn/start', { turn: currentTurn });
            let turnError = null;
            let acpSessionId = desktopToAcp.get(sessionId);
            let promptText = text;
            let pendingSyncedDesktopCount = null;
            const buf = { replay: false, live: true, turn: currentTurn, userText: '', assistantText: '', thoughtText: '', attemptId: `acp-${newId(6)}`, streamStarted: false, streamIndex: 0 };

            try {
              if (!acpSessionId) {
                await acp.ensureReady?.();
                const latestEntry = desktopTargetId ? await desktopMirror?.readTimeline(desktopTargetId) : null;
                const baselineCount = initialDesktopCount > 0 ? initialDesktopCount : (latestEntry?.events?.length ?? 0);
                const title = titleOverrides.get(sessionId) || meta?.projections?.values?.title || latestEntry?.title || '';
                const continuationCtx = buildDesktopContinuationContext(priorEvents, { title });
                const supportsAppend = Boolean(acp.supportsSystemPromptAppend);
                const created = await acp.newSession({
                  cwd: defaultCwd,
                  mcpServers: [],
                  systemPromptAppend: supportsAppend ? continuationCtx : ''
                });
                acpSessionId = created.sessionId;
                desktopToAcp.set(sessionId, acpSessionId);
                acpToUiSession.set(acpSessionId, sessionId);
                loadedAcpSessions.add(acpSessionId);
                desktopSyncedEventCounts.set(sessionId, baselineCount);
                desktopMirroredEventCounts.set(sessionId, Math.max(desktopMirroredEventCounts.get(sessionId) ?? 0, baselineCount));
                desktopContinuationActive.delete(sessionId);
                saveDesktopBindings(sessionId);
                if (attachmentIndexEntry) {
                  attachmentIndexEntry.acpSessionId = acpSessionId;
                  saveAttachmentIndex();
                }
                if (meta) meta.logPath = acpTranscriptPath(acpSessionId, acpBrainDir);
                emitWorkspaceChanged();
                if (created.models) modelCatalog = buildModelCatalogFromAcp(created.models);
                if (defaultMode && created.modes?.currentModeId !== defaultMode) {
                  await acp.setMode?.({ sessionId: acpSessionId, modeId: defaultMode }).catch(() => {});
                }
                const overrideModel = desktopModelOverrides.get(sessionId) || draftMeta.get(sessionId)?.model;
                if (overrideModel) {
                  await acp.setModel?.({ sessionId: acpSessionId, modelId: overrideModel }).catch(() => {});
                }
                if (!supportsAppend && continuationCtx) {
                  promptText = `${continuationCtx}${USER_LATEST_MARKER}${promptText || '请查看附图。'}`;
                }
                log('INFO', 'desktop_continued_to_acp', `desktop=${sessionId.slice(0, 16)} acp=${acpSessionId.slice(0, 8)} append=${supportsAppend}`);
              } else {
                desktopContinuationActive.delete(sessionId);
                if (!loadedAcpSessions.has(acpSessionId)) {
                  await acp.ensureReady?.();
                  await acp.loadSession?.({ sessionId: acpSessionId, cwd: defaultCwd, mcpServers: [] }).catch(() => {});
                  loadedAcpSessions.add(acpSessionId);
                  if (defaultMode) {
                    await acp.setMode?.({ sessionId: acpSessionId, modeId: defaultMode }).catch(() => {});
                  }
                  const overrideModel = desktopModelOverrides.get(sessionId);
                  if (overrideModel) {
                    await acp.setModel?.({ sessionId: acpSessionId, modelId: overrideModel }).catch(() => {});
                  }
                }
                if (desktopMirror && desktopTargetId) {
                  const latestEntry = await desktopMirror.readTimeline(desktopTargetId);
                  const latestEvents = latestEntry?.events ?? [];
                  const lastSyncedCount = resolveSyncedDesktopCount(sessionId, latestEvents);
                  if (latestEvents.length > lastSyncedCount) {
                    const unsyncedEvents = latestEvents.slice(lastSyncedCount);
                    const title = titleOverrides.get(sessionId) || meta?.projections?.values?.title || latestEntry?.title || '';
                    const deltaCtx = buildDesktopDeltaContext(unsyncedEvents, { title });
                    if (deltaCtx) {
                      promptText = `${deltaCtx}${USER_LATEST_MARKER}${promptText || '请查看附图。'}`;
                      log('INFO', 'desktop_delta_synced', `desktop=${sessionId.slice(0, 16)} acp=${acpSessionId.slice(0, 8)} events=${unsyncedEvents.length}`);
                    }
                    pendingSyncedDesktopCount = latestEvents.length;
                  }
                }
              }

              activeBuffers.set(acpSessionId, buf);
              await acp.prompt({
                sessionId: acpSessionId,
                prompt: buildAcpPromptBlocks(promptText, storedImages)
              });
              if (pendingSyncedDesktopCount != null) {
                desktopSyncedEventCounts.set(sessionId, pendingSyncedDesktopCount);
                saveDesktopBindings(sessionId);
              }
            } catch (err) {
              turnError = String(err?.message ?? err);
              log('WARN', 'desktop_continue_failed', `session=${sessionId.slice(0, 16)} err=${turnError.slice(0, 80)}`);
            } finally {
              if (!desktopToAcp.has(sessionId)) {
                desktopContinuationActive.delete(sessionId);
              }
              if (acpSessionId && activeBuffers.get(acpSessionId) === buf) {
                activeBuffers.delete(acpSessionId);
              }
            }

            if (buf.assistantText.trim()) {
              appendAssistantMessage(sessionId, buf.assistantText.trim(), { turn: currentTurn });
            } else if (turnError) {
              appendAssistantMessage(sessionId, `⚠️ Antigravity ACP 接续失败：${turnError}`, { turn: currentTurn });
            }
            finishActiveStream(sessionId, buf, turnError ? 'error' : 'committed');

            const endData = turnError
              ? { turn: currentTurn, reason: { kind: 'error', error: { message: turnError, code: 'ACP_ERROR' } } }
              : { turn: currentTurn };
            appendEvent(sessionId, 'turn/end', endData);
          });

          return { ok: true, requestId, sessionId };
        }

        await ensureSessionLoaded(sessionId);
        const tl = ensureTimeline(sessionId);
        recordPromptAttachmentIndex(sessionId, sessionId, text, storedImages);
        const isBusy = (pendingTurnCounts.get(sessionId) ?? 0) > 0;
        let immediateTurn = null;
        if (isBusy) {
          appendEvent(sessionId, 'agent/inbox/spliced', {
            turn: tl.turn || 1,
            inserted: [{ source: { kind: 'user', rpcId: requestId } }]
          });
        } else {
          appendUserMessage(sessionId, text, requestId, { images: storedImages });
          immediateTurn = tl.turn;
        }

        // Run ACP prompts serially per session so mid-turn follow-ups never interleave or drop replies
        void enqueueSessionTurn(sessionId, async () => {
          let currentTurn = immediateTurn;
          if (currentTurn == null) {
            appendUserMessage(sessionId, text, requestId, { images: storedImages });
            currentTurn = tl.turn;
          }
          appendEvent(sessionId, 'turn/start', { turn: currentTurn });
          const buf = { replay: false, live: true, turn: currentTurn, userText: '', assistantText: '', thoughtText: '', attemptId: `acp-${newId(6)}`, streamStarted: false, streamIndex: 0 };
          activeBuffers.set(sessionId, buf);
          let turnError = null;
          try {
            await acp.prompt({
              sessionId,
              prompt: buildAcpPromptBlocks(text, storedImages)
            });
          } catch (err) {
            turnError = String(err?.message ?? err);
            log('WARN', 'prompt_failed', `session=${sessionId.slice(0, 8)} err=${turnError.slice(0, 80)}`);
          } finally {
            if (activeBuffers.get(sessionId) === buf) {
              activeBuffers.delete(sessionId);
            }
          }

          if (buf.assistantText.trim()) {
            appendAssistantMessage(sessionId, buf.assistantText.trim(), { turn: currentTurn });
          } else if (turnError) {
            appendAssistantMessage(sessionId, `⚠️ Antigravity ACP 返回错误：${turnError}`, { turn: currentTurn });
          }
          finishActiveStream(sessionId, buf, turnError ? 'error' : 'committed');

          const endData = turnError
            ? { turn: currentTurn, reason: { kind: 'error', error: { message: turnError, code: 'ACP_ERROR' } } }
            : { turn: currentTurn };
          appendEvent(sessionId, 'turn/end', endData);
        });

        return { ok: true, requestId, sessionId };
      }

      if (method === 'session/cancel') {
        const sessionId = String(request.sessionId || '');
        const meta = sessions.get(sessionId);
        if (meta) meta.running = false;
        const targetAcpId = desktopToAcp.get(sessionId) || (!isDesktopSessionId(sessionId) ? sessionId : null);
        if (targetAcpId) {
          await acp?.cancel?.({ sessionId: targetAcpId }).catch(() => {});
        }
        return { ok: true, sessionId };
      }

      if (method === 'settings/describe') {
        return { sections: [], revision: 1 };
      }
      if (method === 'settings/mutate') {
        return { ok: true, revision: 1 };
      }
      if (method === '$events/result') {
        return { ok: true };
      }

      return null;
    },

    close() {
      unsubscribeAcp?.();
    }
  };
}
