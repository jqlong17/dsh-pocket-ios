/**
 * Minimal RFC6455 WebSocket `/api/remote.mux` server for DSH Pocket iOS.
 * Supports `$events`, `workspace/follow`, and `session/follow` (snapshot + live push + desktop poll).
 */
import { createHash, randomBytes } from 'node:crypto';
import { homedir } from 'node:os';
import { isDesktopDraftId, isDesktopSessionId } from './desktop-mirror.js';

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

export function wsAcceptKey(secWebSocketKey) {
  return createHash('sha1').update(String(secWebSocketKey) + WS_GUID).digest('base64');
}

export function encodeTextFrame(text) {
  const payload = Buffer.from(String(text), 'utf8');
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.from([0x81, len]);
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x81;
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x81;
    header[1] = 127;
    header.writeUInt32BE(0, 2);
    header.writeUInt32BE(len, 6);
  }
  return Buffer.concat([header, payload]);
}

export function tryDecodeClientFrame(buffer) {
  if (buffer.length < 2) return null;
  const b0 = buffer[0];
  const b1 = buffer[1];
  const opcode = b0 & 0x0f;
  const masked = (b1 & 0x80) !== 0;
  let offset = 2;
  let len = b1 & 0x7f;
  if (len === 126) {
    if (buffer.length < 4) return null;
    len = buffer.readUInt16BE(2);
    offset = 4;
  } else if (len === 127) {
    if (buffer.length < 10) return null;
    len = Number(buffer.readBigUInt64BE(2));
    offset = 10;
  }
  const maskLen = masked ? 4 : 0;
  if (buffer.length < offset + maskLen + len) return null;
  let payload = buffer.subarray(offset + maskLen, offset + maskLen + len);
  if (masked) {
    const mask = buffer.subarray(offset, offset + 4);
    payload = Buffer.from(payload);
    for (let i = 0; i < payload.length; i += 1) payload[i] ^= mask[i % 4];
  }
  return { opcode, payload, rest: buffer.subarray(offset + maskLen + len) };
}

function sendJson(socket, obj) {
  if (!socket.destroyed) socket.write(encodeTextFrame(JSON.stringify(obj)));
}

const WS_PING_FRAME = Buffer.from([0x89, 0x00]);
export const MAX_WS_SNAPSHOT_BYTES = 384 * 1024;

/**
 * Cap WebSocket `session/follow` snapshot payload below Apple URLSessionWebSocketTask's
 * 1 MiB default `maximumMessageSize` (and public tunnel frame limits). Full history is
 * loaded over HTTP `session/page`, so keeping the newest tail inside the byte budget
 * prevents infinite EMSGSIZE reconnect loops on long conversations.
 */
export function trimRecordsForWsSnapshot(records = [], maxBytes = MAX_WS_SNAPSHOT_BYTES) {
  if (!Array.isArray(records) || records.length === 0) {
    return { records: [], trimmed: false };
  }
  const budget = Math.max(4096, Number(maxBytes) || MAX_WS_SNAPSHOT_BYTES);
  const kept = [];
  let used = 256; // envelope overhead
  for (let i = records.length - 1; i >= 0; i -= 1) {
    const rec = records[i];
    const size = Buffer.byteLength(JSON.stringify(rec), 'utf8') + 1;
    if (kept.length > 0 && used + size > budget) {
      return { records: kept.reverse(), trimmed: true };
    }
    if (kept.length === 0 && used + size > budget) {
      // Single newest record exceeds budget: drop bulky text/arguments to stay deliverable.
      const ev = rec?.event ? { ...rec.event } : null;
      if (ev?.data && typeof ev.data === 'object') {
        const data = { ...ev.data };
        for (const k of ['output', 'result', 'arguments', 'text']) {
          if (typeof data[k] === 'string' && data[k].length > 4096) {
            data[k] = `${data[k].slice(0, 4096)}…(truncated)`;
          }
        }
        if (typeof data.message?.content === 'string' && data.message.content.length > 16384) {
          data.message = { ...data.message, content: `${data.message.content.slice(0, 16384)}…(truncated)` };
        }
        ev.data = data;
      }
      kept.push(ev ? { ...rec, event: ev } : rec);
      return { records: kept, trimmed: i > 0 };
    }
    kept.push(rec);
    used += size;
  }
  return { records: kept.reverse(), trimmed: false };
}

export function attachRemoteMux(httpServer, ctx) {
  const log = ctx.log ?? (() => {});
  const liveSockets = new Set();
  const relayedSockets = new Set();
  const sessionFollowers = new Map(); // socket -> Map<streamId, sessionId>
  const workspaceFollowers = new Map(); // socket -> Set<streamId>
  const eventFollowers = new Map(); // socket -> Set<streamId>

  const unsubscribeTimeline = ctx.sessions?.onTimelineEvent?.((sessionId, event) => {
    for (const [sock, streams] of sessionFollowers.entries()) {
      if (sock.destroyed) continue;
      for (const [streamId, watchedId] of streams.entries()) {
        if (watchedId === sessionId) {
          try { sendJson(sock, { type: 'item', streamId, value: { event } }); } catch { /* ignore */ }
        }
      }
    }
  });

  const unsubscribeStream = ctx.sessions?.onAssistantStream?.((sessionId, frame) => {
    for (const [sock, streams] of sessionFollowers.entries()) {
      if (sock.destroyed) continue;
      for (const [streamId, watchedId] of streams.entries()) {
        if (watchedId === sessionId) {
          try {
            sendJson(sock, { type: 'item', streamId, value: { type: 'assistant-stream', frame } });
          } catch { /* ignore */ }
        }
      }
    }
  });

  const unsubscribeWorkspace = ctx.sessions?.onWorkspaceChanged?.(() => {
    for (const [sock, streamIds] of workspaceFollowers.entries()) {
      if (sock.destroyed) continue;
      for (const streamId of streamIds) {
        Promise.resolve(ctx.sessions.workspaceBaseline(streamId))
          .then((frame) => { if (!sock.destroyed && frame) sendJson(sock, frame); })
          .catch(() => {});
      }
    }
  });

  // Poll actively watched Antigravity Desktop sessions & launched drafts every 1.5s
  const desktopPollTimer = setInterval(() => {
    const watchedDesktopIds = new Set();
    for (const streams of sessionFollowers.values()) {
      for (const sid of streams.values()) {
        if (isDesktopSessionId(sid) || isDesktopDraftId(sid)) watchedDesktopIds.add(sid);
      }
    }
    for (const sid of watchedDesktopIds) {
      void ctx.sessions?.pollDesktopSession?.(sid).catch(() => {});
    }
  }, 1500);
  desktopPollTimer.unref?.();

  // Keepalive heartbeats:
  // - Direct sockets: every 15s on session/follow (keeps iOS 25s active-turn watchdog happy),
  //   every 30s RFC6455 WS ping (Tailscale Serve / NAT tunnels), every 60s `$events` emit.
  // - Relayed sockets (`x-dsh-relay-transport: 1` over loopback): skip session/follow JSON
  //   heartbeats (relay.js maintains $0 plain-text ping/pong at 60s and iOS relay LiveStream
  //   has no idle watchdog) and relax `$events` keepalive to 120s (still < App Store 1.4.0's 180s cap).
  let keepaliveTick = 0;
  const keepaliveMs = Number(ctx.keepaliveIntervalMs) > 0 ? Number(ctx.keepaliveIntervalMs) : 15_000;
  const keepaliveTimer = setInterval(() => {
    keepaliveTick += 1;
    const now = Date.now();
    for (const [sock, streams] of sessionFollowers.entries()) {
      if (sock.destroyed || relayedSockets.has(sock)) continue;
      for (const streamId of streams.keys()) {
        try { sendJson(sock, { type: 'item', streamId, value: { type: 'heartbeat', time: now } }); } catch { /* ignore */ }
      }
    }
    if (keepaliveTick % 2 === 0) {
      for (const sock of liveSockets) {
        if (!sock.destroyed && !relayedSockets.has(sock)) {
          try { sock.write(WS_PING_FRAME); } catch { /* ignore */ }
        }
      }
    }
    if (keepaliveTick % 4 === 0) {
      const sendRelayedEvents = keepaliveTick % 8 === 0;
      for (const [sock, streamIds] of eventFollowers.entries()) {
        if (sock.destroyed) continue;
        if (relayedSockets.has(sock) && !sendRelayedEvents) continue;
        for (const streamId of streamIds) {
          try {
            sendJson(sock, {
              type: 'item',
              streamId,
              value: { type: 'emit', event: 'bridge/keepalive', args: [now] }
            });
          } catch { /* ignore */ }
        }
      }
    }
  }, keepaliveMs);
  keepaliveTimer.unref?.();

  const destroyAll = () => {
    clearInterval(desktopPollTimer);
    clearInterval(keepaliveTimer);
    unsubscribeTimeline?.();
    unsubscribeStream?.();
    unsubscribeWorkspace?.();
    sessionFollowers.clear();
    workspaceFollowers.clear();
    eventFollowers.clear();
    for (const s of liveSockets) {
      try { s.destroy(); } catch { /* ignore */ }
    }
    liveSockets.clear();
    relayedSockets.clear();
  };
  httpServer.on('close', destroyAll);

  httpServer.on('upgrade', (req, socket, head) => {
    try {
      const url = new URL(req.url ?? '/', 'http://127.0.0.1');
      if (url.pathname !== '/api/remote.mux') {
        socket.write('HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n');
        socket.destroy();
        return;
      }
      if (!ctx.isAuthed(req, ctx.devices)) {
        log('WARN', 'mux_rejected', 'reason=unauthenticated');
        socket.write('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
        socket.destroy();
        return;
      }
      const key = req.headers['sec-websocket-key'];
      if (!key) { socket.destroy(); return; }

      socket.write(
        'HTTP/1.1 101 Switching Protocols\r\n'
        + 'Upgrade: websocket\r\n'
        + 'Connection: Upgrade\r\n'
        + `Sec-WebSocket-Accept: ${wsAcceptKey(key)}\r\n\r\n`
      );
      socket.setTimeout?.(0);
      socket.setNoDelay?.(true);
      socket.setKeepAlive?.(true, 30_000);
      liveSockets.add(socket);
      const remoteAddr = String(socket.remoteAddress || '');
      const isLoopback = remoteAddr === '127.0.0.1' || remoteAddr === '::1' || remoteAddr === '::ffff:127.0.0.1';
      if (isLoopback && req.headers['x-dsh-relay-transport'] === '1') {
        relayedSockets.add(socket);
      }

      let buf = Buffer.from(head ?? []);
      socket.on('data', (chunk) => {
        buf = Buffer.concat([buf, chunk]);
        for (;;) {
          const decoded = tryDecodeClientFrame(buf);
          if (!decoded) break;
          buf = decoded.rest;
          if (decoded.opcode === 0x8) { socket.end(); return; }
          if (decoded.opcode === 0x9) {
            const pong = Buffer.alloc(2 + decoded.payload.length);
            pong[0] = 0x8a;
            pong[1] = decoded.payload.length;
            decoded.payload.copy(pong, 2);
            socket.write(pong);
            continue;
          }
          if (decoded.opcode !== 0x1) continue;
          let msg;
          try { msg = JSON.parse(decoded.payload.toString('utf8')); } catch { continue; }

          if (msg?.type === 'close' || msg?.type === 'cancel') {
            if (typeof msg.streamId === 'string') {
              sessionFollowers.get(socket)?.delete(msg.streamId);
              workspaceFollowers.get(socket)?.delete(msg.streamId);
              eventFollowers.get(socket)?.delete(msg.streamId);
            }
            continue;
          }
          if (msg?.type !== 'open' || typeof msg.streamId !== 'string') continue;

          const streamId = msg.streamId;
          const endpoint = String(msg.endpoint ?? '');

          if (endpoint === '$events') {
            if (!eventFollowers.has(socket)) eventFollowers.set(socket, new Set());
            eventFollowers.get(socket).add(streamId);
            sendJson(socket, {
              type: 'item',
              streamId,
              value: {
                type: 'ready',
                clientId: `acp-client-${randomBytes(5).toString('hex')}`,
                host: { home: homedir() }
              }
            });
            continue;
          }

          if (endpoint === 'workspace/follow') {
            if (!workspaceFollowers.has(socket)) workspaceFollowers.set(socket, new Set());
            workspaceFollowers.get(socket).add(streamId);
            Promise.resolve(ctx.sessions.workspaceBaseline(streamId))
              .then((frame) => { if (!socket.destroyed && frame) sendJson(socket, frame); })
              .catch(() => {});
            continue;
          }

          if (endpoint === 'session/follow') {
            const request = msg.payload?.args?.request ?? {};
            const sessionId = String(request.address?.sessionId ?? request.sessionId ?? '');
            const maxMessages = Number(request.maxMessages) || 200;
            if (!sessionFollowers.has(socket)) sessionFollowers.set(socket, new Map());
            sessionFollowers.get(socket).set(streamId, sessionId);
            Promise.resolve(ctx.sessions.handle('session/page', {
              payload: { args: { request: { sessionId, maxMessages } } }
            }))
              .then((page) => {
                if (socket.destroyed) return;
                const rawRecords = Array.isArray(page?.records) ? page.records : [];
                const { records, trimmed } = trimRecordsForWsSnapshot(rawRecords, ctx.maxSnapshotBytes);
                sendJson(socket, {
                  type: 'item',
                  streamId,
                  value: {
                    type: 'snapshot',
                    sessionId,
                    records,
                    hasMore: Boolean(page?.hasMore) || trimmed
                  }
                });
              })
              .catch(() => {});
          }
        }
      });

      const cleanup = () => {
        liveSockets.delete(socket);
        relayedSockets.delete(socket);
        sessionFollowers.delete(socket);
        workspaceFollowers.delete(socket);
        eventFollowers.delete(socket);
      };
      socket.on('close', cleanup);
      socket.on('error', cleanup);
    } catch (err) {
      log('ERROR', 'mux_upgrade_error', String(err?.message ?? err));
      try { socket.destroy(); } catch { /* ignore */ }
    }
  });

  return { destroyAll };
}
