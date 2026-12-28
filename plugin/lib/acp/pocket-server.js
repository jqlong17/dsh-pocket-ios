/**
 * Zero-dependency DSH Pocket iOS compatible HTTP pairing + RPC server.
 * Persists PIN and paired devices under `~/.pocket-acp-bridge/`.
 */
import { createServer } from 'node:http';
import { createHash, randomBytes, randomInt } from 'node:crypto';
import { chmod, mkdir, readdir, readFile, stat, writeFile } from 'node:fs/promises';
import { homedir, hostname as osHostname } from 'node:os';
import { basename, dirname, extname, join, resolve as resolvePath } from 'node:path';
import { attachRemoteMux } from './remote-mux.js';

export const CHANNEL = '/dsh-pocket-ios';
const PAIR_TTL_MS = 10 * 60 * 1000;

const newToken = (n = 24) => randomBytes(n).toString('base64url');
const authCookie = (v) => `dsh-auth=${encodeURIComponent(v)}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400`;
// 用自己的 cookie 名：HTTP cookie 不区分端口，同一 host 上的 DSH 插件与本桥
// 若共用 dsh-pocket-device，会互相覆盖对方的设备凭证（2026-12-12 实测）。
const deviceCookie = (v) => `dsh-acp-device=${encodeURIComponent(v)}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax`;
const isLoopback = (addr = '') => /^(127\.|::1$|::ffff:127\.)/.test(String(addr ?? ''));

const cookieValue = (req, name) => {
  const m = String(req.headers.cookie ?? '').match(new RegExp(`(?:^|;\\s*)${name}=([^;]+)`));
  return m ? decodeURIComponent(m[1]) : '';
};

function deviceTokenFrom(req, body = {}) {
  const bearer = String(req.headers.authorization ?? '').match(/^Bearer\s+(.+)$/i)?.[1]?.trim();
  if (bearer) return bearer;
  const h = String(req.headers['x-device-token'] ?? req.headers['x-dsh-pocket-device'] ?? req.headers['x-dsh-acp-device'] ?? '').trim();
  return h
    || cookieValue(req, 'dsh-acp-device')
    || cookieValue(req, 'dsh-pocket-device')
    || (typeof body.deviceToken === 'string' ? body.deviceToken : '');
}

const isAuthed = (req, devices) => {
  const auth = cookieValue(req, 'dsh-auth');
  if (auth && [...devices.values()].some((d) => d.auth === auth)) return true;
  const dev = deviceTokenFrom(req, {});
  return Boolean(dev && devices.has(dev));
};

const readBody = (req) => new Promise((resolve, reject) => {
  const chunks = [];
  req.on('data', (c) => chunks.push(c));
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
  req.on('error', reject);
});

function parseBody(req, raw) {
  if (!raw) return {};
  if (String(req.headers['content-type'] ?? '').includes('application/json')) {
    try { return JSON.parse(raw); } catch { return {}; }
  }
  return Object.fromEntries(new URLSearchParams(raw).entries());
}

function sendJson(res, status, body, extra = {}) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...extra });
  res.end(JSON.stringify(body));
}

async function readOrCreatePin(pinFile) {
  try {
    const raw = (await readFile(pinFile, 'utf8')).trim();
    if (/^[A-Za-z0-9]{8,64}$/.test(raw)) return raw;
  } catch { /* create */ }
  const pin = String(randomInt(10_000_000, 100_000_000));
  await mkdir(dirname(pinFile), { recursive: true });
  await writeFile(pinFile, `${pin}\n`, { mode: 0o600 });
  try { await chmod(pinFile, 0o600); } catch { /* ignore */ }
  return pin;
}

async function loadDevices(devicesFile) {
  const map = new Map();
  try {
    const raw = JSON.parse(await readFile(devicesFile, 'utf8'));
    if (raw && typeof raw === 'object') {
      for (const [k, v] of Object.entries(raw)) {
        if (v && typeof v === 'object') map.set(k, v);
      }
    }
  } catch { /* fresh */ }
  return map;
}

async function saveDevices(devicesFile, devices) {
  await mkdir(dirname(devicesFile), { recursive: true });
  await writeFile(devicesFile, JSON.stringify(Object.fromEntries(devices.entries()), null, 2), { mode: 0o600 });
  try { await chmod(devicesFile, 0o600); } catch { /* ignore */ }
}

const MAX_SERVED_FILE_BYTES = 32 * 1024 * 1024;
const MIME_BY_EXT = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml',
  '.avif': 'image/avif',
  '.heic': 'image/heic',
  '.bmp': 'image/bmp',
  '.ico': 'image/x-icon',
  '.pdf': 'application/pdf'
};

function isBlockedFilePath(resolvedPath, stateDir) {
  const norm = resolvedPath.replace(/\\/g, '/');
  const normState = resolvePath(stateDir).replace(/\\/g, '/');
  if (norm === normState || norm.startsWith(`${normState}/`)) return true;
  if (/\/(\.ssh|\.aws|\.gnupg|\.kube|\.netrc)(\/|$)/i.test(norm)) return true;
  const base = basename(norm).toLowerCase();
  if (base === '.env' || base.startsWith('.env.') || base === 'devices.json' || base === 'pin') return true;
  if (base.includes('secret') || base.includes('credential') || base.endsWith('.pem') || base.endsWith('.key')) return true;
  return false;
}

async function handleApiFile(req, res, url, stateDir, homeDir, log) {
  const rawPath = String(url.searchParams.get('path') ?? '').trim();
  if (!rawPath) {
    sendJson(res, 400, { ok: false, error: 'missing path' });
    return;
  }
  const expanded = rawPath.replace(/^~(?=\/|$)/, homeDir);
  const resolved = resolvePath(expanded);
  if (isBlockedFilePath(resolved, stateDir)) {
    log('WARN', 'api_file_blocked', `ext=${extname(resolved) || 'none'}`);
    sendJson(res, 403, { ok: false, error: 'forbidden path' });
    return;
  }
  const ext = extname(resolved).toLowerCase();
  const contentType = MIME_BY_EXT[ext];
  if (!contentType) {
    sendJson(res, 403, { ok: false, error: 'unsupported file type' });
    return;
  }
  let st;
  try {
    st = await stat(resolved);
  } catch {
    sendJson(res, 404, { ok: false, error: 'not found' });
    return;
  }
  if (!st.isFile()) {
    sendJson(res, 404, { ok: false, error: 'not a file' });
    return;
  }
  if (st.size > MAX_SERVED_FILE_BYTES) {
    sendJson(res, 413, { ok: false, error: 'file too large' });
    return;
  }
  const data = req.method === 'HEAD' ? Buffer.alloc(0) : await readFile(resolved);
  res.writeHead(200, {
    'content-type': contentType,
    'content-length': String(st.size),
    'cache-control': 'private, max-age=300',
    'x-content-type-options': 'nosniff'
  });
  res.end(data);
}

async function handleDirList(url, body) {
  const requested = String(body.path ?? url.searchParams.get('path') ?? '').trim();
  const dir = requested ? resolvePath(requested.replace(/^~(?=\/|$)/, homedir())) : homedir();
  const entries = [];
  try {
    const dirents = await readdir(dir, { withFileTypes: true });
    for (const d of dirents) {
      if (!d.isDirectory() || d.name.startsWith('.')) continue;
      entries.push({ name: d.name, path: join(dir, d.name) });
    }
    entries.sort((a, b) => a.name.localeCompare(b.name));
  } catch { /* unreadable */ }
  return { ok: true, path: dir, parent: dirname(dir), entries };
}

const ASCII_HEADER_RE = /^[\x20-\x7e]+$/;

function resolveAcpInstanceId(explicitId, rawHostname) {
  if (explicitId) return explicitId;
  const host = String(rawHostname ?? '').trim();
  const slug = host.replace(/[^a-zA-Z0-9-]/g, '').slice(0, 12);
  if (slug) return `agy-acp-${slug}`;
  const digest = host
    ? createHash('sha256').update(host).digest('hex').slice(0, 8)
    : 'pc';
  return `agy-acp-${digest}`;
}

function safeAcpMachineHeader(label, instanceId) {
  const trimmed = String(label ?? '').trim();
  if (trimmed && ASCII_HEADER_RE.test(trimmed)) return trimmed;
  const seed = trimmed || String(instanceId ?? '').trim();
  if (seed) {
    const digest = createHash('sha256').update(seed).digest('hex').slice(0, 8);
    return `ACP-${digest}`;
  }
  const id = String(instanceId ?? '').replace(/[^a-zA-Z0-9-]/g, '').slice(0, 16);
  return id || 'ACP-PC';
}

export async function createPocketBridgeServer(opts = {}) {
  const host = opts.host ?? '127.0.0.1';
  const port = opts.port ?? 3098;
  const homeDir = opts.homeDir ?? homedir();
  const stateDir = opts.stateDir ?? join(homeDir, '.pocket-acp-bridge');
  const pinFile = join(stateDir, 'pin');
  const devicesFile = join(stateDir, 'devices.json');
  const rawHost = opts.hostname ?? osHostname();
  const machineLabel = opts.machineName ?? `Antigravity (${rawHost})`;
  const instanceId = resolveAcpInstanceId(opts.instanceId, rawHost);
  const machineHeaderValue = safeAcpMachineHeader(machineLabel, instanceId);
  const publicBaseUrl = opts.publicBaseUrl ? String(opts.publicBaseUrl).replace(/\/+$/, '') : null;
  const sessions = opts.sessions;
  const logger = opts.logger ?? null;
  const log = (level, event, detail = '') => logger?.emit?.(level, 'pocket.http', event, detail);

  const pin = await readOrCreatePin(pinFile);
  const devices = opts.devices instanceof Map ? opts.devices : await loadDevices(devicesFile);
  const pairTokens = new Map();

  const getRelayStatus = typeof opts.getRelayStatus === 'function' ? opts.getRelayStatus : null;
  const buildRelayPairUrl = typeof opts.buildRelayPairUrl === 'function' ? opts.buildRelayPairUrl : null;

  const authHeaders = (issued) => ({
    'set-cookie': [authCookie(issued.auth), deviceCookie(issued.deviceToken)],
    'x-dsh-machine': machineHeaderValue,
    'x-dsh-instance': instanceId,
    'access-control-expose-headers': 'x-dsh-machine, x-dsh-instance'
  });

  const issueDevice = (name = 'iOS') => {
    const deviceToken = `dev_${newToken(18)}`;
    const auth = `sess_${newToken(18)}`;
    devices.set(deviceToken, { name, auth, createdAt: Date.now() });
    void saveDevices(devicesFile, devices).catch(() => {});
    return { deviceToken, auth };
  };

  const createPairToken = (baseOverride) => {
    const actualPort = httpServer.address()?.port ?? port;
    const base = (baseOverride || publicBaseUrl || `http://127.0.0.1:${actualPort}`).replace(/\/+$/, '');
    const pairToken = newToken(24);
    const expiresAt = Date.now() + PAIR_TTL_MS;
    pairTokens.set(pairToken, { expiresAt, consumed: false });
    return {
      url: `${base}/?pair=${encodeURIComponent(pairToken)}`,
      pairToken,
      expiresAt,
      expiresIn: Math.floor(PAIR_TTL_MS / 1000)
    };
  };

  const httpServer = createServer(async (req, res) => {
    try {
      const url = new URL(req.url ?? '/', `http://${req.headers.host ?? '127.0.0.1'}`);
      const raw = ['POST', 'PUT', 'PATCH'].includes(req.method ?? '') ? await readBody(req) : '';
      const body = parseBody(req, raw);

      // 服务身份握手（免认证）：App 用它把设备凭证按 instanceId 归档。
      if (url.pathname === `${CHANNEL}/whoami`) {
        sendJson(res, 200, { ok: true, value: { instanceId, machineName: machineLabel, kind: 'acp', protocol: 1 } }, {
          'x-dsh-machine': machineHeaderValue,
          'x-dsh-instance': instanceId,
          'access-control-expose-headers': 'x-dsh-machine, x-dsh-instance'
        });
        return;
      }

      if (url.pathname === '/health') {
        const relay = getRelayStatus ? getRelayStatus() : null;
        sendJson(res, 200, { ok: true, bridge: 'pocket-acp-bridge', hostname: machineLabel, instanceId, relay });
        return;
      }

      if (url.pathname === '/api/file') {
        if (req.method !== 'GET' && req.method !== 'HEAD') { sendJson(res, 405, { ok: false }); return; }
        if (!isAuthed(req, devices)) {
          log('WARN', 'api_rejected', 'path=/api/file');
          sendJson(res, 401, { ok: false });
          return;
        }
        await handleApiFile(req, res, url, stateDir, homeDir, log);
        return;
      }

      if (url.pathname.startsWith('/api/')) {
        if (req.method !== 'POST') { sendJson(res, 405, { ok: false }); return; }
        if (!isAuthed(req, devices)) {
          log('WARN', 'api_rejected', `path=${url.pathname}`);
          sendJson(res, 401, { ok: false });
          return;
        }
        const method = decodeURIComponent(url.pathname.slice('/api/'.length));
        const value = await Promise.resolve(sessions.handle(method, body));
        if (!value) { sendJson(res, 404, { ok: false }); return; }
        sendJson(res, 200, {
          type: 'server-response',
          rpcId: body.rpcId ?? null,
          result: { value }
        }, { 'x-dsh-machine': machineHeaderValue });
        return;
      }

      if (!url.pathname.startsWith(`${CHANNEL}/`)) {
        sendJson(res, 404, { ok: false });
        return;
      }
      const endpoint = url.pathname.slice(CHANNEL.length + 1);

      if (endpoint === 'dir.list') {
        if (!isAuthed(req, devices)) { sendJson(res, 401, { ok: false }); return; }
        sendJson(res, 200, await handleDirList(url, body));
        return;
      }

      if (endpoint === 'cli.pair') {
        if (req.method !== 'POST') { sendJson(res, 405, { ok: false }); return; }
        if (!isLoopback(req.socket?.remoteAddress)) { sendJson(res, 403, { ok: false }); return; }
        const wantRelay = body.relay === true || body.mode === 'relay';
        const out = createPairToken(typeof body.base === 'string' ? body.base : null);
        if (wantRelay) {
          const relayPairUrl = buildRelayPairUrl ? buildRelayPairUrl(out.pairToken) : null;
          if (!relayPairUrl) {
            sendJson(res, 503, { ok: false, error: 'ACP Pocket Relay 未开启（启动时使用了 --no-relay）' });
            return;
          }
          sendJson(res, 200, {
            ok: true,
            pairURL: relayPairUrl,
            url: relayPairUrl,
            relay: true,
            expiresAt: out.expiresAt,
            expiresIn: out.expiresIn
          });
          return;
        }
        sendJson(res, 200, { ok: true, pairURL: out.url, url: out.url, expiresAt: out.expiresAt, expiresIn: out.expiresIn });
        return;
      }

      if (endpoint === 'pair') {
        const token = String(body.token ?? body.pair ?? url.searchParams.get('token') ?? url.searchParams.get('pair') ?? '');
        const rec = pairTokens.get(token);
        if (!rec || rec.expiresAt < Date.now() || rec.consumed) {
          pairTokens.delete(token);
          sendJson(res, 401, { ok: false });
          return;
        }
        rec.consumed = true;
        pairTokens.delete(token);
        const issued = issueDevice('qr-pair');
        log('INFO', 'pair_ok', `devices=${devices.size}`);
        sendJson(res, 200, { ok: true, deviceToken: issued.deviceToken, instanceId, hostname: machineLabel }, authHeaders(issued));
        return;
      }

      if (endpoint === 'login') {
        const expected = await readOrCreatePin(pinFile);
        const attempt = String(body.pin ?? body.token ?? url.searchParams.get('token') ?? '').trim();
        if (attempt !== expected) {
          sendJson(res, 401, { ok: false });
          return;
        }
        const issued = issueDevice('pin-login');
        log('INFO', 'login_ok', `devices=${devices.size}`);
        sendJson(res, 200, { ok: true, deviceToken: issued.deviceToken, instanceId, hostname: machineLabel }, authHeaders(issued));
        return;
      }

      if (endpoint === 'refresh') {
        const deviceToken = deviceTokenFrom(req, body);
        const rec = devices.get(deviceToken);
        if (!rec) { sendJson(res, 401, { ok: false }); return; }
        rec.auth = `sess_${newToken(18)}`;
        void saveDevices(devicesFile, devices).catch(() => {});
        sendJson(res, 200, { ok: true }, authHeaders({ auth: rec.auth, deviceToken }));
        return;
      }

      if (endpoint === 'identity') {
        const deviceToken = deviceTokenFrom(req, body);
        if (!devices.has(deviceToken)) { sendJson(res, 401, { ok: false }); return; }
        sendJson(res, 200, { ok: true, instanceId, hostname: machineLabel, mode: 'tailscale' });
        return;
      }

      sendJson(res, 404, { ok: false });
    } catch (err) {
      log('ERROR', 'handler_error', String(err?.message ?? err));
      sendJson(res, 500, { ok: false });
    }
  });

  const mux = attachRemoteMux(httpServer, {
    isAuthed,
    devices,
    sessions,
    log,
    keepaliveIntervalMs: opts.keepaliveIntervalMs,
    maxSnapshotBytes: opts.maxSnapshotBytes
  });

  await new Promise((resolve, reject) => {
    httpServer.once('error', reject);
    httpServer.listen(port, host, resolve);
  });

  return {
    port: httpServer.address().port,
    host,
    pin,
    instanceId,
    machineLabel,
    createPairToken,
    async close() {
      mux.destroyAll();
      httpServer.closeAllConnections?.();
      await new Promise((resolve) => httpServer.close(resolve));
    }
  };
}
