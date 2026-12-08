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

export function attachRemoteMux(httpServer, ctx) {
  const log = ctx.log ?? (() => {});
  const liveSockets = new Set();
  const sessionFollowers = new Map(); // socket -> Map<streamId, sessionId>
  const workspaceFollowers = new Map(); // socket -> Set<streamId>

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

  const destroyAll = () => {
    clearInterval(desktopPollTimer);
    unsubscribeTimeline?.();
    unsubscribeWorkspace?.();
    sessionFollowers.clear();
    workspaceFollowers.clear();
    for (const s of liveSockets) {
      try { s.destroy(); } catch { /* ignore */ }
    }
    liveSockets.clear();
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
      liveSockets.add(socket);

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
            }
            continue;
          }
          if (msg?.type !== 'open' || typeof msg.streamId !== 'string') continue;

          const streamId = msg.streamId;
          const endpoint = String(msg.endpoint ?? '');

          if (endpoint === '$events') {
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
                const records = Array.isArray(page?.records) ? page.records : [];
                sendJson(socket, {
                  type: 'item',
                  streamId,
                  value: {
                    type: 'snapshot',
                    sessionId,
                    records,
                    events: records,
                    hasMore: Boolean(page?.hasMore)
                  }
                });
              })
              .catch(() => {});
          }
        }
      });

      const cleanup = () => {
        liveSockets.delete(socket);
        sessionFollowers.delete(socket);
        workspaceFollowers.delete(socket);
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
