// AI Usage - reads Claude, Codex and Antigravity usage on this computer. Never blocks GNOME Shell: every
// request is asynchronous (libsoup 3 on GNOME 43+, libsoup 2.4 on GNOME 42). Tokens are read per poll, sent
// only to their own endpoint, and never logged, cached or put on a command line.
import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import Soup from 'gi://Soup';
import * as M from './model.js';

export const URLS = {
    claude: 'https://api.anthropic.com/api/oauth/usage',
    codex: 'https://chatgpt.com/backend-api/wham/usage',
    antigravityPath: '/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary',
};
export const VERSION_TAG = 'gnome';

const decoder = new TextDecoder();
const encoder = new TextEncoder();
const nowS = () => Date.now() / 1000;

// ---------------------------------------------------------------- files

export function readText(path) {
    try {
        const [ok, bytes] = GLib.file_get_contents(path);
        return ok ? decoder.decode(bytes) : null;
    } catch {
        return null;
    }
}

export function readJSON(path) {
    const t = readText(path);
    if (t === null) return null;
    try {
        return JSON.parse(t);
    } catch {
        return null;
    }
}

export function writeJSON(path, value) {
    try {
        GLib.mkdir_with_parents(GLib.path_get_dirname(path), 0o700);
        GLib.file_set_contents(path, JSON.stringify(value));
        return true;
    } catch {
        return false;
    }
}

const isDir = p => GLib.file_test(p, GLib.FileTest.IS_DIR);

/// Entries of a folder with their modification time (Unix s); [] when it can't be read.
export function listDir(path) {
    const out = [];
    try {
        const en = Gio.File.new_for_path(path).enumerate_children('standard::name,standard::type,time::modified',
            Gio.FileQueryInfoFlags.NONE, null);
        let info;
        while ((info = en.next_file(null)) !== null)
            out.push({name: info.get_name(), dir: info.get_file_type() === Gio.FileType.DIRECTORY, mtime: info.get_attribute_uint64('time::modified')});
        en.close(null);
    } catch {}
    return out;
}

/// The last `limit` bytes of a file as lines (the first, partial line dropped unless the whole file was read).
export function readTail(path, limit) {
    try {
        const f = Gio.File.new_for_path(path);
        const size = f.query_info('standard::size', Gio.FileQueryInfoFlags.NONE, null).get_size();
        const s = f.read(null);
        const start = Math.max(0, size - limit);
        if (start > 0) s.seek(start, GLib.SeekType.SET, null);
        const bytes = s.read_bytes(size - start, null);
        s.close(null);
        const lines = decoder.decode(bytes.get_data() ?? new Uint8Array()).split('\n');
        if (start > 0) lines.shift();
        return {lines, whole: start === 0};
    } catch {
        return {lines: [], whole: true};
    }
}

// ---------------------------------------------------------------- where each tool keeps its data

export function homes(env = {}) {
    const get = k => (k in env ? env[k] : GLib.getenv(k));
    const home = get('HOME') || GLib.get_home_dir();
    const pick = (k, def) => {
        const v = get(k);
        return v && v.trim() ? v.trim().replace(/^~(?=\/|$)/, home) : def;
    };
    return {
        home,
        claude: pick('CLAUDE_CONFIG_DIR', `${home}/.claude`),
        codex: pick('CODEX_HOME', `${home}/.codex`),
        antigravity: `${home}/.gemini/antigravity`,
    };
}

// ---------------------------------------------------------------- HTTP

/// One HTTP request without following redirects. Resolves {status, body, retryAfter} or {status: 0, failure:
/// 'offline'|'network'}; never rejects. `direct` skips any proxy (for 127.0.0.1).
export class Http {
    constructor() {
        this._soup3 = Soup.MAJOR_VERSION >= 3;
        this._sessions = {};
        this._cancel = new Gio.Cancellable();
    }

    _session(timeout, direct) {
        const k = `${timeout}:${direct}`;
        if (!this._sessions[k]) {
            const props = {timeout, idle_timeout: timeout};
            if (direct) props.proxy_resolver = Gio.SimpleProxyResolver.new(null, null);
            this._sessions[k] = new Soup.Session(props);
        }
        return this._sessions[k];
    }

    request({method = 'GET', url, headers = {}, body = null, timeout = 12, direct = false}) {
        const session = this._session(timeout, direct);
        const msg = Soup.Message.new(method, url);
        if (!msg) return Promise.resolve({status: 0, failure: 'network'});
        msg.set_flags(Soup.MessageFlags.NO_REDIRECT);
        const rh = this._soup3 ? msg.get_request_headers() : msg.request_headers;
        for (const [k, v] of Object.entries(headers)) rh.append(k, v);
        return new Promise(resolve => {
            if (this._soup3) {
                if (body !== null) msg.set_request_body_from_bytes('application/json', new GLib.Bytes(encoder.encode(body)));
                session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT, this._cancel, (s, res) => {
                    try {
                        const bytes = s.send_and_read_finish(res);
                        // status_code, not get_status(): GJS throws on codes the Soup.Status enum lacks (429 on libsoup 3).
                        resolve({status: msg.status_code, body: decoder.decode(bytes.get_data() ?? new Uint8Array()),
                            retryAfter: msg.get_response_headers().get_one('Retry-After')});
                    } catch (e) {
                        const offline = e instanceof GLib.Error && (e.matches(Gio.ResolverError, Gio.ResolverError.NOT_FOUND) ||
                            e.matches(Gio.ResolverError, Gio.ResolverError.TEMPORARY_FAILURE) ||
                            e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.CONNECTION_REFUSED) ||
                            e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.NETWORK_UNREACHABLE) ||
                            e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.HOST_UNREACHABLE));
                        resolve({status: 0, failure: offline ? 'offline' : 'network'});
                    }
                });
            } else {
                if (body !== null) msg.set_request('application/json', Soup.MemoryUse.COPY, encoder.encode(body));
                session.queue_message(msg, (_s, m) => {
                    const st = m.status_code;
                    if (st < 100) {
                        // libsoup 2.4 transport errors: 2 CANT_RESOLVE, 4 CANT_CONNECT mean no network or no server.
                        resolve({status: 0, failure: st === 2 || st === 4 ? 'offline' : 'network'});
                        return;
                    }
                    resolve({status: st, body: m.response_body?.data ?? '', retryAfter: m.response_headers.get_one('Retry-After')});
                });
            }
        });
    }

    destroy() {
        this._cancel.cancel();
        for (const s of Object.values(this._sessions)) s.abort();
        this._sessions = {};
    }
}

export const sleep = ms => new Promise(r => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    r();
    return GLib.SOURCE_REMOVE;
}));

// ---------------------------------------------------------------- errors (worded as the macOS app, for Linux)

export function claudeError(e) {
    switch (e.code) {
    case 'auth_missing': return {...e, signIn: true, message: 'Claude Code is not signed in on this computer.', hint: 'Install Claude Code, run "claude" in a terminal and sign in.'};
    case 'auth_expired': return {...e, signIn: true, message: 'The Claude Code sign-in on this computer expired.', hint: 'Run "claude" in a terminal to renew it.'};
    default: return httpError(e, 'Claude', 'Run "claude" in a terminal and sign in.');
    }
}

function httpError(e, product, signInHint) {
    const s = e.status;
    if (e.code === 'http' && (s === 401 || s === 403)) return {...e, signIn: true, message: `${product} refused the sign-in (HTTP ${s}).`, hint: signInHint};
    if (e.code === 'http' && s === 429) return {...e, signIn: false, message: 'The usage service is rate limiting (HTTP 429).', hint: 'It retries by itself.'};
    if (e.code === 'http') return {...e, signIn: false, message: `The usage service returned HTTP ${s}.`, hint: 'It retries by itself.'};
    if (e.code === 'redirect') return {...e, signIn: false, message: `The usage service redirected the request (HTTP ${s}); not followed.`, hint: ''};
    if (e.code === 'bad_response') return {...e, signIn: false, message: 'The usage service returned an unexpected response.', hint: ''};
    if (e.code === 'offline') return {...e, signIn: false, message: `Offline: could not reach the ${product} usage service.`, hint: 'It retries by itself.'};
    return {...e, signIn: false, message: `Could not reach the ${product} usage service (network, TLS or timeout).`, hint: 'It retries by itself.'};
}

export function codexError(e) {
    const signIn = 'Open Codex on this computer and sign in with ChatGPT.';
    switch (e.code) {
    case 'auth_missing': return {...e, signIn: true, message: 'Codex sign-in data (auth.json) was not found and no session log has limits yet.', hint: signIn};
    case 'auth_mode': return {...e, signIn: true, message: 'Codex is not signed in with a ChatGPT account, so it has no usage limits to read.', hint: signIn};
    case 'auth_malformed': return {...e, signIn: true, message: 'Codex sign-in data is incomplete.', hint: signIn};
    default: return httpError(e, 'Codex', signIn);
    }
}

export function antigravityError(e) {
    if (e.code === 'antigravity_closed')
        return {...e, signIn: false, message: 'Antigravity is not running, so its usage can not be read.', hint: 'Open Antigravity on this computer.'};
    if (e.code === 'http') return {...e, signIn: false, message: `The Antigravity language server returned HTTP ${e.status}.`, hint: 'It retries by itself.'};
    return {...e, signIn: false, message: 'The Antigravity language server returned an unexpected answer.', hint: ''};
}

// ---------------------------------------------------------------- Claude

export function readClaudeAuth(dir) {
    const j = readJSON(`${dir}/.credentials.json`);
    const o = j?.claudeAiOauth;
    if (!o || typeof o.accessToken !== 'string' || o.accessToken.length < 8) return {ok: false, error: {code: 'auth_missing'}};
    return {ok: true, access: o.accessToken, plan: typeof o.subscriptionType === 'string' ? o.subscriptionType : null, expiresAt: M.parseDate(o.expiresAt)};
}

/// One Claude reading. Retries 5xx and network errors briefly (0, 1.5 s, 4 s); 4xx stops at once.
export async function fetchClaude(http, auth, {url = URLS.claude, delays = [0, 1500, 4000], version = '0'} = {}) {
    let last = {code: 'network'};
    for (let i = 0; i < delays.length; i++) {
        if (delays[i] > 0) await sleep(delays[i]);
        const r = await http.request({url, headers: {
            'Accept': 'application/json',
            'User-Agent': `claude-usage-widget/${version} (GNOME)`,
            'Authorization': `Bearer ${auth.access}`,
            'anthropic-beta': 'oauth-2025-04-20',
        }});
        if (r.status === 0) {
            if (r.failure === 'offline') return {ok: false, error: {code: 'offline'}};
            last = {code: 'network'};
            continue;
        }
        if (r.status >= 200 && r.status < 300) {
            let reading = null;
            try {
                reading = M.parseClaude(JSON.parse(r.body), nowS());
            } catch {}
            if (!reading) return {ok: false, error: {code: 'bad_response', status: r.status}};
            if (auth.plan) reading.plan = auth.plan;
            return {ok: true, reading};
        }
        if (r.status >= 300 && r.status < 400) return {ok: false, error: {code: 'redirect', status: r.status}};
        last = {code: 'http', status: r.status, retryAfter: M.retryAfterSeconds(r.retryAfter, nowS())};
        if (r.status < 500) return {ok: false, error: last};
    }
    return {ok: false, error: last};
}

export function findClaudeCLI(home, candidates = null) {
    const list = candidates ?? [`${home}/.local/bin/claude`, `${home}/.claude/local/claude`, '/usr/local/bin/claude', '/usr/bin/claude',
        `${home}/.npm-global/bin/claude`, `${home}/.bun/bin/claude`];
    return list.find(p => GLib.file_test(p, GLib.FileTest.IS_EXECUTABLE)) ?? null;
}

/// Lets Claude Code renew ITS OWN sign-in by running its local /usage command (no AI request). Output discarded.
export function runClaudeRenewal(cli, timeoutS = 40) {
    return new Promise(resolve => {
        let proc, timer = 0;
        try {
            const l = new Gio.SubprocessLauncher({flags: Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE});
            for (const k of GLib.listenv()) {
                if (k.startsWith('ANTHROPIC_') || k === 'CLAUDECODE' || k.startsWith('CLAUDE_CODE_')) l.unsetenv(k);
            }
            proc = l.spawnv([cli, '-p', '/usage']);
            proc.get_stdin_pipe()?.close(null);
        } catch {
            resolve(false);
            return;
        }
        timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, timeoutS, () => {
            timer = 0;
            proc.force_exit();
            return GLib.SOURCE_REMOVE;
        });
        proc.wait_async(null, (p, res) => {
            if (timer) GLib.source_remove(timer);
            let ok = false;
            try {
                p.wait_finish(res);
                ok = p.get_if_exited() && p.get_exit_status() === 0;
            } catch {}
            resolve(ok);
        });
    });
}

// ---------------------------------------------------------------- Codex

export function readCodexAuth(dir) {
    const j = readJSON(`${dir}/auth.json`);
    if (j === null || typeof j !== 'object' || Array.isArray(j)) return {ok: false, error: {code: 'auth_missing'}};
    if (j.auth_mode !== 'chatgpt') return {ok: false, error: {code: 'auth_mode'}};
    const t = j.tokens;
    if (typeof t?.access_token !== 'string' || t.access_token.length < 8 || typeof t.account_id !== 'string' || !t.account_id)
        return {ok: false, error: {code: 'auth_malformed'}};
    return {ok: true, access: t.access_token, account: t.account_id};
}

export async function fetchCodex(http, auth, {url = URLS.codex, delays = [0, 1500, 4000], version = '0'} = {}) {
    let last = {code: 'network'};
    for (let i = 0; i < delays.length; i++) {
        if (delays[i] > 0) await sleep(delays[i]);
        const r = await http.request({url, headers: {
            'Accept': 'application/json',
            'User-Agent': `codex-usage-widget/${version} (GNOME)`,
            'Authorization': `Bearer ${auth.access}`,
            'chatgpt-account-id': auth.account,
        }});
        if (r.status === 0) {
            if (r.failure === 'offline') return {ok: false, error: {code: 'offline'}};
            last = {code: 'network'};
            continue;
        }
        if (r.status >= 200 && r.status < 300) {
            let reading = null;
            try {
                reading = M.parseCodex(JSON.parse(r.body), nowS());
            } catch {}
            return reading ? {ok: true, reading} : {ok: false, error: {code: 'bad_response', status: r.status}};
        }
        if (r.status >= 300 && r.status < 400) return {ok: false, error: {code: 'redirect', status: r.status}};
        last = {code: 'http', status: r.status, retryAfter: M.retryAfterSeconds(r.retryAfter, nowS())};
        if (r.status < 500) return {ok: false, error: last};
    }
    return {ok: false, error: last};
}

/// The newest account-wide rate-limit event in the most recently written session logs
/// (<codex>/sessions/YYYY/MM/DD/rollout-*.jsonl): the newest 12 files, their last 1 MB (8 MB when that has none).
export function findRolloutReading(dir, now) {
    const files = [];
    const walk = (path, depth) => {
        const entries = listDir(path).sort((a, b) => (a.name < b.name ? 1 : -1));
        for (const e of entries) {
            if (files.length >= 40) return;
            if (e.dir && depth < 3) walk(`${path}/${e.name}`, depth + 1);
            else if (!e.dir && /^rollout-.*\.jsonl$/.test(e.name)) files.push({path: `${path}/${e.name}`, mtime: e.mtime});
        }
    };
    walk(`${dir}/sessions`, 0);
    files.sort((a, b) => b.mtime - a.mtime);
    let best = null;
    for (const f of files.slice(0, 12)) {
        if (best && f.mtime + 5 < best.fetchedAt) break;
        for (const limit of [1 << 20, 8 << 20]) {
            const tail = readTail(f.path, limit);
            let found = false;
            for (let i = tail.lines.length - 1; i >= 0; i--) {
                const r = M.parseCodexRolloutLine(tail.lines[i], now);
                if (!r) continue;
                found = true;
                if (!best || r.fetchedAt > best.fetchedAt) best = r;
                break;
            }
            if (found || tail.whole) break;
        }
    }
    return best;
}

// ---------------------------------------------------------------- Antigravity

/// Usable hub_<port>.json files of the local language server, newest first: {port, token}.
export function antigravityHubs(dir) {
    const out = [];
    for (const e of listDir(`${dir}/daemon`).filter(x => !x.dir && /^hub_\d+\.json$/.test(x.name)).sort((a, b) => b.mtime - a.mtime)) {
        const j = readJSON(`${dir}/daemon/${e.name}`);
        const port = M.parseNumber(j?.httpPort), token = j?.csrfToken;
        if (port === null || port < 1 || port > 65535 || port !== Math.floor(port) || typeof token !== 'string' || !/^[\x21-\x7E]{8,256}$/.test(token)) continue;
        out.push({port, token});
    }
    return out;
}

export async function fetchAntigravity(http, hubs, {host = '127.0.0.1', version = '0'} = {}) {
    let status = null, bad = false;
    for (const h of hubs) {
        const r = await http.request({method: 'POST', url: `http://${host}:${h.port}${URLS.antigravityPath}`, timeout: 5, direct: true,
            headers: {'Accept': 'application/json', 'Connect-Protocol-Version': '1', 'X-Codeium-Csrf-Token': h.token,
                'User-Agent': `antigravity-usage-widget/${version} (GNOME)`},
            body: '{"metadata":{"ideName":"antigravity"}}'});
        if (r.status === 0) continue;
        if (r.status < 200 || r.status >= 300) {
            status = r.status;
            continue;
        }
        let reading = null;
        try {
            reading = M.parseAntigravity(JSON.parse(r.body), nowS());
        } catch {}
        if (reading) return {ok: true, reading};
        bad = true;
    }
    if (bad) return {ok: false, error: {code: 'bad_response'}};
    if (status !== null) return {ok: false, error: {code: 'http', status}};
    return {ok: false, error: {code: 'antigravity_closed'}};
}

// ---------------------------------------------------------------- the poller

/// Keeps each tool's state, its history (for the pace) and its alert state, and reads each tool when it is due.
/// opts: env, urls, http, version, dataDir, cliCandidates, delays (tests), onAlert(title, body), alertsOn().
export class Poller {
    constructor(opts = {}) {
        this._o = opts;
        this._http = opts.http ?? new Http();
        this.states = {};
        for (const t of M.TOOLS) this.states[t.key] = M.emptyState();
        this._backoff = {claude: 0, codex: 0, antigravity: 0};
        this._next = {claude: 0, codex: 0, antigravity: 0};
        this._busy = {};
        this._lastRenewal = 0;
        this._dataDir = opts.dataDir ?? GLib.build_filenamev([GLib.get_user_config_dir(), 'aiusage']);
        this.history = readJSON(`${this._dataDir}/history.json`) ?? {};
        this._alerts = readJSON(`${this._dataDir}/alerts.json`) ?? {};
        this._destroyed = false;
    }

    get dataDir() {
        return this._dataDir;
    }

    /// Reads every tool that is due (all of them with force), in parallel. Resolves when all are done.
    pollAll(refreshMinutes, force = false) {
        return Promise.all(M.TOOLS.map(t => this.poll(t.key, refreshMinutes, force)));
    }

    async poll(key, refreshMinutes, force = false) {
        const now = nowS();
        if (this._busy[key] || this._destroyed) return;
        if (!force && now < this._next[key]) return;
        this._busy[key] = true;
        try {
            const res = await this['_read_' + key]();
            if (this._destroyed) return;
            this._apply(key, res, refreshMinutes);
        } catch (e) {
            console.warn(`AI Usage: ${key} reading failed: ${e?.message ?? e}`);
        } finally {
            this._busy[key] = false;
        }
    }

    _apply(key, res, refreshMinutes) {
        const st = this.states[key], now = nowS();
        st.present = res.present;
        st.at = now;
        if (res.ok) {
            st.reading = res.reading;
            st.error = null;
            st.source = res.source ?? 'live';
            this._backoff[key] = 0;
            this._next[key] = now + refreshMinutes * 60;
            this._record(key, res.reading);
            return;
        }
        st.error = res.error ?? null;
        const e = res.error;
        if (e && (e.code === 'http' && (e.status === 429 || e.status >= 500))) {
            this._backoff[key] = Math.min(30, Math.max(2, this._backoff[key] * 2));
            this._next[key] = now + M.backoffDelay(e.retryAfter ?? null, this._backoff[key]);
        } else if (e && (e.code === 'network' || e.code === 'offline')) {
            this._backoff[key] = Math.min(30, Math.max(2, this._backoff[key] * 2));
            this._next[key] = now + this._backoff[key] * 60;
        } else {
            this._next[key] = now + refreshMinutes * 60;
        }
    }

    _record(key, r) {
        const t = nowS();
        let changed = false;
        for (const w of [r.weekly, r.session, ...r.scoped].filter(Boolean)) {
            const k = `${key}:${w.id}`;
            const before = this.history[k] ?? [];
            const after = M.addSample(before, t, w);
            if (after !== before) {
                this.history[k] = after;
                changed = true;
            }
        }
        if (changed) writeJSON(`${this._dataDir}/history.json`, this.history);
        if (!r.weekly || !(this._o.alertsOn?.() ?? true)) return;
        const name = M.TOOLS.find(x => x.key === key).name;
        const res = M.weeklyAlert(name, r.weekly, M.ALERT_THRESHOLDS, this._alerts[key], this.history[`${key}:${r.weekly.id}`] ?? [], t);
        if (!res) return;
        this._alerts[key] = res.state;
        writeJSON(`${this._dataDir}/alerts.json`, this._alerts);
        if (res.alert) this._o.onAlert?.(res.alert.title, res.alert.body);
    }

    get _homes() {
        return homes(this._o.env);
    }

    get _urls() {
        return {...URLS, ...this._o.urls};
    }

    _fetchOpts(url) {
        return {url, version: this._o.version ?? '0', ...(this._o.delays ? {delays: this._o.delays} : {})};
    }

    async _read_claude() {
        const h = this._homes, now = nowS();
        const cli = () => findClaudeCLI(h.home, this._o.cliCandidates);
        // Claude Code renews its own sign-in when the widget runs its /usage command, at most every 10 minutes.
        const renew = async () => {
            const c = cli();
            if (!c || nowS() - this._lastRenewal <= 600) return null;
            this._lastRenewal = nowS();
            await runClaudeRenewal(c);
            const a = readClaudeAuth(h.claude);
            return a.ok && !(a.expiresAt !== null && a.expiresAt <= nowS() + 30) ? a : null;
        };
        let auth = readClaudeAuth(h.claude);
        if (!auth.ok) return {present: true, ok: false, error: claudeError(auth.error)};
        if (auth.expiresAt !== null && auth.expiresAt <= now + 30) {
            auth = await renew();
            if (!auth) return {present: true, ok: false, error: claudeError({code: 'auth_expired'})};
        }
        let r = await fetchClaude(this._http, auth, this._fetchOpts(this._urls.claude));
        if (!r.ok && r.error.code === 'http' && (r.error.status === 401 || r.error.status === 403)) {
            const a = await renew();
            if (a) r = await fetchClaude(this._http, a, this._fetchOpts(this._urls.claude));
        }
        return r.ok ? {present: true, ok: true, reading: r.reading, source: 'live'} : {present: true, ok: false, error: claudeError(r.error)};
    }

    async _read_codex() {
        const h = this._homes, now = nowS();
        const present = isDir(h.codex);
        if (!present) return {present: false, ok: false, error: null};
        const auth = readCodexAuth(h.codex);
        let err = auth.ok ? null : auth.error;
        if (auth.ok) {
            const r = await fetchCodex(this._http, auth, this._fetchOpts(this._urls.codex));
            if (r.ok) return {present, ok: true, reading: r.reading, source: 'live'};
            err = r.error;
        }
        // No usable sign-in or no answer: the newest limits Codex itself wrote to its session log.
        const fromLog = findRolloutReading(h.codex, now);
        if (fromLog && (!this.states.codex.reading || fromLog.fetchedAt >= this.states.codex.reading.fetchedAt))
            return {present, ok: true, reading: fromLog, source: 'session_log'};
        return {present, ok: false, error: codexError(err)};
    }

    async _read_antigravity() {
        const h = this._homes;
        const present = isDir(h.antigravity);
        if (!present) return {present: false, ok: false, error: null};
        const r = await fetchAntigravity(this._http, antigravityHubs(h.antigravity), {host: this._o.antigravityHost ?? '127.0.0.1', version: this._o.version ?? '0'});
        return r.ok ? {present, ok: true, reading: r.reading, source: 'live'} : {present, ok: false, error: antigravityError(r.error)};
    }

    destroy() {
        this._destroyed = true;
        this._http.destroy();
    }
}
