/**
 * ACP <-> DSH Pocket session store & protocol translator.
 * Bridges `agy acp` (interactive) + Antigravity Desktop `transcript.jsonl` (read-only mirror)
 * to the exact `/api/*` RPC and `/api/remote.mux` event contract expected by DSH Pocket iOS.
 */
import { createHash, randomBytes } from 'node:crypto';
import { homedir } from 'node:os';
import { basename, resolve as resolvePath } from 'node:path';
import {
  DESKTOP_DRAFT_PREFIX,
  DESKTOP_WORKSPACE_ID,
  DESKTOP_WORKSPACE_TITLE,
  isDesktopDraftId,
  isDesktopSessionId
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

  const sessions = new Map(); // sessionId -> session metadata
  const timelines = new Map(); // sessionId -> { seq, turn, events: [], loaded, loadingPromise }
  const activeBuffers = new Map(); // sessionId -> { text, thought, activeTurn, activeTools }
  const customWorkspaces = new Map(); // workspaceId -> { workspaceId, path, title }
  const archivedSessionIds = new Set();
  const pinnedSessionIds = new Set();
  const titleOverrides = new Map();
  const draftToRealDesktop = new Map(); // desktop-draft:<id> -> desktop:<convId>
  const draftMeta = new Map(); // desktop-draft:<id> -> { customTitle, model, streamedCount, turnEnded }
  const timelineListeners = new Set();
  const workspaceListeners = new Set();

  const resolveDesktopTargetId = (sessionId) => {
    if (draftToRealDesktop.has(sessionId)) return draftToRealDesktop.get(sessionId);
    return isDesktopSessionId(sessionId) ? sessionId : null;
  };

  let modelCatalog = { ...FALLBACK_MODEL_CATALOG };

  const defaultWsId = workspaceIdForPath(defaultCwd);
  customWorkspaces.set(defaultWsId, {
    workspaceId: defaultWsId,
    path: defaultCwd,
    title: basename(defaultCwd) || defaultCwd
  });

  const log = (level, event, detail = '') => logger?.emit?.(level, 'acp.store', event, detail);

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

  const emitWorkspaceChanged = () => {
    for (const fn of workspaceListeners) {
      try { fn(); } catch { /* ignore */ }
    }
  };

  const appendEvent = (sessionId, type, data, { broadcast = true } = {}) => {
    const tl = ensureTimeline(sessionId);
    tl.seq += 1;
    const event = { type, seq: tl.seq, time: Date.now(), data };
    tl.events.push(event);
    const meta = sessions.get(sessionId);
    if (meta) {
      meta.updatedAt = Date.now();
      meta.blank = false;
    }
    if (broadcast) emitTimelineEvent(sessionId, event);
    return event;
  };

  const appendUserMessage = (sessionId, text, rpcId, { broadcast = true } = {}) => {
    const tl = ensureTimeline(sessionId);
    tl.turn += 1;
    const msg = {
      content: [{ type: 'text', text: text || '(empty)' }],
      source: { kind: 'user', rpcId: rpcId || `rpc-${newId(6)}` },
      role: 'user'
    };
    return appendEvent(sessionId, 'user/message', { turn: tl.turn, message: msg, ...msg }, { broadcast });
  };

  const appendAssistantMessage = (sessionId, text, { broadcast = true } = {}) => {
    const tl = ensureTimeline(sessionId);
    if (tl.turn === 0) tl.turn = 1;
    const msg = {
      content: [{ type: 'text', text }],
      role: 'assistant'
    };
    return appendEvent(sessionId, 'assistant/message', { turn: tl.turn, message: msg, ...msg }, { broadcast });
  };

  // Subscribe to ACP session/update notifications (covers both session/load replay and live prompts)
  const unsubscribeAcp = acp?.onSessionUpdate?.((sessionId, update) => {
    const kind = update?.sessionUpdate;
    if (!kind) return;
    const buf = activeBuffers.get(sessionId);

    if (kind === 'session_info_update' && typeof update.title === 'string' && update.title.trim()) {
      const title = update.title.trim();
      const meta = sessions.get(sessionId);
      if (meta) meta.projections = { values: { title } };
      appendEvent(sessionId, 'session/title', { title }, { broadcast: Boolean(buf?.live) });
      emitWorkspaceChanged();
      return;
    }

    if (!buf) return;

    if (kind === 'user_message_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      if (buf.replay) {
        if (buf.assistantText) {
          appendAssistantMessage(sessionId, buf.assistantText, { broadcast: false });
          buf.assistantText = '';
        }
        buf.userText += chunk;
      }
      return;
    }

    if (kind === 'agent_message_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      if (buf.replay && buf.userText) {
        appendUserMessage(sessionId, buf.userText, `replay-${newId(4)}`, { broadcast: false });
        buf.userText = '';
      }
      buf.assistantText += chunk;
      return;
    }

    if (kind === 'agent_thought_chunk') {
      const chunk = update.content?.type === 'text' ? String(update.content.text ?? '') : '';
      buf.thoughtText += chunk;
      return;
    }

    if (kind === 'tool_call') {
      if (buf.replay && buf.userText) {
        appendUserMessage(sessionId, buf.userText, `replay-${newId(4)}`, { broadcast: false });
        buf.userText = '';
      }
      const tl = ensureTimeline(sessionId);
      const callId = String(update.toolCallId || `tc-${newId(6)}`);
      const name = String(update.title || update.kind || 'tool');
      const args = update.rawInput !== undefined
        ? (typeof update.rawInput === 'string' ? update.rawInput : JSON.stringify(update.rawInput))
        : '';
      appendEvent(sessionId, 'tool/call', {
        turn: tl.turn || 1,
        callId,
        name,
        arguments: args
      }, { broadcast: Boolean(buf.live) });
      return;
    }

    if (kind === 'tool_call_update') {
      const status = String(update.status || '');
      if (status === 'completed' || status === 'failed' || status === 'error') {
        const tl = ensureTimeline(sessionId);
        const callId = String(update.toolCallId || '');
        const text = extractToolText(update);
        appendEvent(sessionId, 'tool/result', {
          turn: tl.turn || 1,
          callId,
          toolCallId: callId,
          isError: status === 'failed' || status === 'error',
          message: { content: [{ type: 'text', text: text || status }] }
        }, { broadcast: Boolean(buf.live) });
      }
    }
  });

  async function refreshAcpSessions() {
    if (!acp) return [];
    try {
      const raw = await acp.listSessions();
      const items = [];
      for (const s of raw) {
        if (!s?.sessionId) continue;
        const cwd = resolvePath(s.cwd || defaultCwd);
        const wsId = workspaceIdForPath(cwd);
        if (!customWorkspaces.has(wsId)) {
          customWorkspaces.set(wsId, {
            workspaceId: wsId,
            path: cwd,
            title: basename(cwd) || cwd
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
          origin: 'antigravity-acp'
        };
        sessions.set(s.sessionId, item);
        items.push(item);
      }
      // Keep locally created sessions that might not appear in session/list yet
      const listedIds = new Set(items.map((i) => i.sessionId));
      for (const [id, meta] of sessions) {
        if (!isDesktopSessionId(id) && !isDesktopDraftId(id) && !listedIds.has(id)) {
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
      const title = titleOverrides.get(d.sessionId) || d.projections?.values?.title;
      if (title) d.projections = { values: { title } };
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

  async function ensureSessionLoaded(sessionId) {
    if (isDesktopDraftId(sessionId)) {
      const tl = ensureTimeline(sessionId);
      tl.loaded = true;
      return tl;
    }
    if (isDesktopSessionId(sessionId)) {
      const tl = ensureTimeline(sessionId);
      const entry = await desktopMirror?.readTimeline(sessionId);
      if (entry) {
        tl.events = entry.events;
        tl.seq = entry.events.length;
        tl.loaded = true;
      }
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
    const hasMore = filtered.length > limit;
    const slice = hasMore ? filtered.slice(filtered.length - limit) : filtered;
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

    let hasDesktop = false;
    for (const s of all) {
      if (isDesktopSessionId(s.sessionId) || isDesktopDraftId(s.sessionId)) {
        hasDesktop = true;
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
      (ws) => ws.workspaceId === defaultWsId || ws.sessionIds.length > 0 || (ws.workspaceId === DESKTOP_WORKSPACE_ID && hasDesktop)
    );

    const mergedPinned = new Set([
      ...pinnedSessionIds,
      ...(desktopMirror?.pinnedSessionIds ?? [])
    ]);

    return {
      type: 'item',
      streamId,
      value: {
        type: 'baseline',
        value: {
          items,
          archivedSessionIds: [...archivedSessionIds],
          pinnedSessionIds: [...mergedPinned]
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
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { pinned: true } });
      }
      emitWorkspaceChanged();
      return { ok: true };
    }
    if (method === 'workspace/unpinSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        pinnedSessionIds.delete(sid);
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { pinned: false } });
      }
      emitWorkspaceChanged();
      return { ok: true };
    }
    if (method === 'workspace/archiveSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        archivedSessionIds.add(sid);
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { archived: true } });
      }
      emitWorkspaceChanged();
      return { ok: true };
    }
    if (method === 'workspace/unarchiveSession') {
      const sid = String(request.sessionId || '');
      if (sid) {
        archivedSessionIds.delete(sid);
        const desktopTarget = resolveDesktopTargetId(sid);
        if (desktopTarget) await desktopMirror?.updateConversation?.({ sessionId: desktopTarget, annotations: { archived: false } });
      }
      emitWorkspaceChanged();
      return { ok: true };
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
    onWorkspaceChanged(listener) {
      if (typeof listener !== 'function') return () => {};
      workspaceListeners.add(listener);
      return () => workspaceListeners.delete(listener);
    },
    async pollDesktopSession(sessionId) {
      if (!desktopMirror) return;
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
        return { items, archivedSessionsExcluded: excludeArchived || archivedSessionIds.size === 0 };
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
          origin: 'antigravity-acp'
        });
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
        if (isDesktopSessionId(sessionId)) {
          return { ok: false, error: 'desktop_session_readonly' };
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

      if (method === 'session/prompt') {
        const sessionId = String(request.sessionId || '');
        const requestId = String(request.requestId || newId(8));
        const text = extractPromptText(request.content).trim();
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
          appendUserMessage(sessionId, text || '(empty)', requestId);
          appendAssistantMessage(
            sessionId,
            'ℹ️ 该会话已在电脑端 Antigravity 侧边栏同步运行（官方 API 暂未开放向已有桌面会话追加第 2 轮消息）。\n\n如需多轮手机双向对话，请在任意项目目录工作区下新建 ACP 会话；或直接回到电脑端继续本对话。'
          );
          return { ok: true, requestId, sessionId };
        }

        await ensureSessionLoaded(sessionId);
        const tl = ensureTimeline(sessionId);
        appendUserMessage(sessionId, text || '(empty)', requestId);
        const currentTurn = tl.turn;
        const meta = sessions.get(sessionId);
        if (meta) meta.running = true;

        appendEvent(sessionId, 'turn/start', { turn: currentTurn });

        const buf = { replay: false, live: true, userText: '', assistantText: '', thoughtText: '' };
        activeBuffers.set(sessionId, buf);

        // Run ACP prompt asynchronously so HTTP POST acks immediately (matches DSH Pocket iOS contract)
        void (async () => {
          let turnError = null;
          try {
            await acp.prompt({
              sessionId,
              prompt: [{ type: 'text', text: text || '(empty)' }]
            });
          } catch (err) {
            turnError = String(err?.message ?? err);
            log('WARN', 'prompt_failed', `session=${sessionId.slice(0, 8)} err=${turnError.slice(0, 80)}`);
          } finally {
            activeBuffers.delete(sessionId);
            if (meta) meta.running = false;
          }

          if (buf.assistantText.trim()) {
            appendAssistantMessage(sessionId, buf.assistantText);
          } else if (turnError) {
            appendAssistantMessage(sessionId, `⚠️ Antigravity ACP 返回错误：${turnError}`);
          }

          const endData = turnError
            ? { turn: currentTurn, reason: { kind: 'error', error: { message: turnError, code: 'ACP_ERROR' } } }
            : { turn: currentTurn };
          appendEvent(sessionId, 'turn/end', endData);
        })();

        return { ok: true, requestId, sessionId };
      }

      if (method === 'session/cancel') {
        const sessionId = String(request.sessionId || '');
        const meta = sessions.get(sessionId);
        if (meta) meta.running = false;
        if (sessionId && !isDesktopSessionId(sessionId)) {
          await acp?.cancel?.({ sessionId }).catch(() => {});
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
