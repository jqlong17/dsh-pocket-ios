/**
 * Zero-dependency ACP (Agent Client Protocol) JSON-RPC 2.0 stdio client.
 * Speaks newline-delimited JSON-RPC over child_process stdin/stdout (e.g. `agy acp`).
 */
import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename } from 'node:path';

const DEFAULT_TIMEOUT_MS = 60_000;
const PROMPT_IDLE_TIMEOUT_MS = 10 * 60_000;
const PROMPT_MAX_TIMEOUT_MS = 60 * 60_000;

export function resolveDefaultAgyBinary(env = process.env) {
  if (env.ACP_COMMAND && env.ACP_COMMAND.trim()) return env.ACP_COMMAND.trim();
  const homeBin = `${homedir()}/.local/bin/agy`;
  if (existsSync(homeBin)) return homeBin;
  return 'agy';
}

/**
 * Split a command string like `npx -y @zed-industries/claude-code-acp` or
 * `"/path with spaces/agent" --acp` into argv tokens without invoking a shell.
 */
export function splitCommandTokens(raw) {
  const input = String(raw ?? '').trim();
  if (!input) return [];
  const tokens = [];
  let cur = '';
  let quote = null;
  let escape = false;
  for (let i = 0; i < input.length; i++) {
    const ch = input[i];
    if (escape) {
      cur += ch;
      escape = false;
      continue;
    }
    if (ch === '\\' && quote !== "'") {
      escape = true;
      continue;
    }
    if (quote) {
      if (ch === quote) quote = null;
      else cur += ch;
      continue;
    }
    if (ch === '"' || ch === "'") {
      quote = ch;
      continue;
    }
    if (/\s/.test(ch)) {
      if (cur.length > 0) {
        tokens.push(cur);
        cur = '';
      }
      continue;
    }
    cur += ch;
  }
  if (cur.length > 0) tokens.push(cur);
  return tokens;
}

/**
 * Resolve `--cmd` / `ACP_COMMAND` into `{ command, args, isAntigravity }`.
 * - Omitted -> defaults to `agy acp`.
 * - Single `agy` binary (e.g. `agy` or `/Users/.../.local/bin/agy`) -> defaults args to `['acp']`.
 * - Any other binary or multi-token command (e.g. `claude-code-acp`, `npx -y @zed-industries/codex-acp`,
 *   `gemini --experimental-acp`) -> preserves exact parsed `[command, ...args]` without injecting `acp`.
 */
export function parseAcpCommandSpec(rawCommand, env = process.env) {
  const raw = String(rawCommand ?? '').trim() || resolveDefaultAgyBinary(env);
  const tokens = splitCommandTokens(raw);
  const command = tokens[0] || 'agy';
  const base = basename(command).toLowerCase();
  const isAntigravity = base === 'agy' || base === 'agy.exe';
  const parsedArgs = tokens.slice(1);
  const args = parsedArgs.length > 0 ? parsedArgs : (isAntigravity ? ['acp'] : []);
  return { command, args, isAntigravity };
}

export function pickPermissionOption(options = [], policy = 'auto-allow-once') {
  if (!Array.isArray(options) || options.length === 0) return null;
  const byKind = (kind) => options.find((o) => o?.kind === kind);
  if (policy === 'reject') {
    return byKind('reject_once') ?? byKind('reject_always') ?? options[options.length - 1];
  }
  if (policy === 'auto-allow-always') {
    return byKind('allow_always') ?? byKind('allow_once') ?? options[0];
  }
  return byKind('allow_once') ?? byKind('allow_always') ?? options[0];
}

export class AcpClient {
  constructor(opts = {}) {
    this.command = opts.command ?? resolveDefaultAgyBinary(opts.env);
    this.args = Array.isArray(opts.args) ? opts.args : ['acp'];
    this.cwd = opts.cwd ?? process.cwd();
    this.env = opts.env ?? process.env;
    this.permissionPolicy = opts.permissionPolicy ?? (opts.env?.ACP_PERMISSION_POLICY || 'auto-allow-once');
    this.clientInfo = opts.clientInfo ?? { name: 'pocket-acp-bridge', version: '0.1.0' };
    this.logger = opts.logger ?? null;
    this.promptIdleTimeoutMs = Number(opts.promptIdleTimeoutMs) > 0 ? Number(opts.promptIdleTimeoutMs) : PROMPT_IDLE_TIMEOUT_MS;
    this.promptMaxTimeoutMs = Number(opts.promptMaxTimeoutMs) > 0 ? Number(opts.promptMaxTimeoutMs) : PROMPT_MAX_TIMEOUT_MS;

    this._proc = null;
    this._readyPromise = null;
    this._initialized = false;
    this._agentInfo = null;
    this._capabilities = null;
    this._nextId = 1;
    this._pending = new Map();
    this._stdoutBuf = '';
    this._updateListeners = new Set();
    this._permissionListeners = new Set();
  }

  get agentInfo() { return this._agentInfo; }
  get capabilities() { return this._capabilities; }
  get supportsSystemPromptAppend() { return Boolean(this._capabilities?._meta?.antigravity?.systemPrompt?.append); }
  get isRunning() { return Boolean(this._proc && !this._proc.killed && this._proc.exitCode === null); }

  onSessionUpdate(listener) {
    if (typeof listener !== 'function') return () => {};
    this._updateListeners.add(listener);
    return () => this._updateListeners.delete(listener);
  }

  onPermissionRequest(listener) {
    if (typeof listener !== 'function') return () => {};
    this._permissionListeners.add(listener);
    return () => this._permissionListeners.delete(listener);
  }

  _log(level, event, detail = '') {
    this.logger?.emit?.(level, 'acp.client', event, detail);
  }

  async ensureReady() {
    if (this._initialized && this.isRunning) return this._agentInfo;
    if (this._readyPromise) return this._readyPromise;
    this._readyPromise = this._startAndInitialize().finally(() => {
      this._readyPromise = null;
    });
    return this._readyPromise;
  }

  async _startAndInitialize() {
    this._spawn();
    const result = await this._rawRequest('initialize', {
      protocolVersion: 1,
      clientCapabilities: {
        fs: { readTextFile: false, writeTextFile: false },
        terminal: false
      },
      clientInfo: this.clientInfo
    }, DEFAULT_TIMEOUT_MS);
    this._initialized = true;
    this._agentInfo = result?.agentInfo ?? null;
    this._capabilities = result?.agentCapabilities ?? null;
    this._log('INFO', 'initialized', `agent=${this._agentInfo?.name ?? 'unknown'} ver=${this._agentInfo?.version ?? '?'}`);
    return this._agentInfo;
  }

  _spawn() {
    if (this.isRunning) return;
    this._initialized = false;
    this._stdoutBuf = '';
    const proc = spawn(this.command, this.args, {
      cwd: this.cwd,
      env: this.env,
      stdio: ['pipe', 'pipe', 'pipe']
    });
    this._proc = proc;
    this._log('INFO', 'spawned', `cmd=${this.command} pid=${proc.pid}`);

    proc.stdout.on('data', (chunk) => this._onStdout(chunk));
    proc.stderr.on('data', (chunk) => {
      const line = chunk.toString('utf8').trim();
      if (line) this._log('DEBUG', 'stderr', line.slice(0, 200));
    });
    proc.on('error', (err) => {
      this._log('ERROR', 'process_error', String(err?.message ?? err));
      this._failAllPending(err);
    });
    proc.on('exit', (code, signal) => {
      this._log('WARN', 'process_exit', `code=${code} signal=${signal ?? 'none'}`);
      this._initialized = false;
      this._proc = null;
      this._failAllPending(new Error(`ACP process exited (code=${code}, signal=${signal ?? 'none'})`));
    });
  }

  _failAllPending(err) {
    for (const [, entry] of this._pending) {
      clearTimeout(entry.timer);
      if (entry.maxTimer) clearTimeout(entry.maxTimer);
      entry.reject(err);
    }
    this._pending.clear();
  }

  _touchPendingSession(sessionId) {
    if (!sessionId) return;
    for (const [, entry] of this._pending) {
      if (entry.sessionId === sessionId && typeof entry.resetIdle === 'function') {
        entry.resetIdle();
      }
    }
  }

  _onStdout(chunk) {
    this._stdoutBuf += chunk.toString('utf8');
    const lines = this._stdoutBuf.split('\n');
    this._stdoutBuf = lines.pop() ?? '';
    for (const rawLine of lines) {
      const line = rawLine.trim();
      if (!line) continue;
      let msg;
      try {
        msg = JSON.parse(line);
      } catch {
        this._log('WARN', 'bad_json', `len=${line.length}`);
        continue;
      }
      this._dispatchMessage(msg);
    }
  }

  _dispatchMessage(msg) {
    // Response to our request
    if (msg.id !== undefined && msg.method === undefined) {
      const entry = this._pending.get(msg.id);
      if (!entry) return;
      this._pending.delete(msg.id);
      clearTimeout(entry.timer);
      if (entry.maxTimer) clearTimeout(entry.maxTimer);
      if (msg.error) {
        const err = new Error(msg.error.message || 'ACP JSON-RPC error');
        err.code = msg.error.code;
        err.data = msg.error.data;
        entry.reject(err);
      } else {
        entry.resolve(msg.result);
      }
      return;
    }

    // Server -> client notification
    if (msg.method === 'session/update') {
      const sessionId = msg.params?.sessionId;
      const update = msg.params?.update;
      if (sessionId) this._touchPendingSession(sessionId);
      if (sessionId && update) {
        for (const fn of this._updateListeners) {
          try { fn(sessionId, update); } catch { /* ignore */ }
        }
      }
      return;
    }

    // Server -> client request (e.g. session/request_permission)
    if (msg.id !== undefined && typeof msg.method === 'string') {
      this._handleServerRequest(msg);
    }
  }

  _handleServerRequest(msg) {
    if (msg.method === 'session/request_permission') {
      const params = msg.params ?? {};
      if (params.sessionId) this._touchPendingSession(params.sessionId);
      const picked = pickPermissionOption(params.options, this.permissionPolicy);
      const outcome = picked
        ? { outcome: 'selected', optionId: picked.optionId }
        : { outcome: 'cancelled' };
      this._log('INFO', 'permission_responded', `session=${String(params.sessionId ?? '').slice(0, 8)} policy=${this.permissionPolicy} option=${picked?.optionId ?? 'cancelled'}`);
      for (const fn of this._permissionListeners) {
        try { fn(params, outcome); } catch { /* ignore */ }
      }
      this._sendRaw({ jsonrpc: '2.0', id: msg.id, result: { outcome } });
      return;
    }
    this._sendRaw({
      jsonrpc: '2.0',
      id: msg.id,
      error: { code: -32601, message: `Method not implemented by bridge: ${msg.method}` }
    });
  }

  _sendRaw(obj) {
    if (!this.isRunning || !this._proc?.stdin?.writable) {
      throw new Error('ACP process is not running');
    }
    this._proc.stdin.write(`${JSON.stringify(obj)}\n`);
  }

  _rawRequest(method, params, timeoutMs = DEFAULT_TIMEOUT_MS, opts = {}) {
    const id = this._nextId++;
    return new Promise((resolve, reject) => {
      const sessionId = typeof opts.sessionId === 'string' ? opts.sessionId : null;
      const maxTimeoutMs = Number(opts.maxTimeoutMs) > 0 ? Number(opts.maxTimeoutMs) : 0;
      const entry = { resolve, reject, timer: null, maxTimer: null, method, sessionId, resetIdle: null };
      const failTimeout = (labelMs) => {
        if (!this._pending.delete(id)) return;
        clearTimeout(entry.timer);
        if (entry.maxTimer) clearTimeout(entry.maxTimer);
        reject(new Error(`ACP request timeout: ${method} (${labelMs}ms)`));
      };
      const armIdle = () => {
        clearTimeout(entry.timer);
        entry.timer = setTimeout(() => failTimeout(timeoutMs), timeoutMs);
      };
      entry.resetIdle = sessionId ? armIdle : null;
      armIdle();
      if (maxTimeoutMs > timeoutMs) {
        entry.maxTimer = setTimeout(() => failTimeout(maxTimeoutMs), maxTimeoutMs);
      }
      this._pending.set(id, entry);
      try {
        this._sendRaw({ jsonrpc: '2.0', id, method, params });
      } catch (err) {
        clearTimeout(entry.timer);
        if (entry.maxTimer) clearTimeout(entry.maxTimer);
        this._pending.delete(id);
        reject(err);
      }
    });
  }

  async request(method, params = {}, timeoutMs = DEFAULT_TIMEOUT_MS, opts = {}) {
    await this.ensureReady();
    return this._rawRequest(method, params, timeoutMs, opts);
  }

  async notify(method, params = {}) {
    await this.ensureReady();
    this._sendRaw({ jsonrpc: '2.0', method, params });
  }

  async listSessions(params = {}) {
    const res = await this.request('session/list', params);
    return Array.isArray(res?.sessions) ? res.sessions : [];
  }

  async newSession({ cwd, mcpServers = [], systemPromptAppend = '' } = {}) {
    await this.ensureReady();
    const params = { cwd: cwd || this.cwd, mcpServers };
    const append = typeof systemPromptAppend === 'string' ? systemPromptAppend.trim() : '';
    if (append && this.supportsSystemPromptAppend) {
      params._meta = { antigravity: { systemPrompt: { append } } };
    }
    return this._rawRequest('session/new', params);
  }

  async loadSession({ sessionId, cwd, mcpServers = [] }) {
    return this.request('session/load', { sessionId, cwd: cwd || this.cwd, mcpServers });
  }

  async prompt({ sessionId, prompt }) {
    return this.request(
      'session/prompt',
      { sessionId, prompt },
      this.promptIdleTimeoutMs,
      { sessionId, maxTimeoutMs: this.promptMaxTimeoutMs }
    );
  }

  async cancel({ sessionId }) {
    await this.notify('session/cancel', { sessionId });
    return { ok: true };
  }

  async setModel({ sessionId, modelId }) {
    return this.request('session/set_model', { sessionId, modelId });
  }

  async setMode({ sessionId, modeId }) {
    return this.request('session/set_mode', { sessionId, modeId });
  }

  async close() {
    this._initialized = false;
    this._failAllPending(new Error('ACP client closed'));
    const proc = this._proc;
    this._proc = null;
    if (proc && proc.exitCode === null) {
      try { proc.kill('SIGTERM'); } catch { /* already gone */ }
      const forceTimer = setTimeout(() => {
        if (proc.exitCode === null && !proc.killed) {
          try { proc.kill('SIGKILL'); } catch { /* ignore */ }
        }
      }, 1500);
      if (typeof forceTimer.unref === 'function') forceTimer.unref();
    }
  }
}
