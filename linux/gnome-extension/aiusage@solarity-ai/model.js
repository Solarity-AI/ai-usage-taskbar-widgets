// AI Usage - shared model: parsing, pace, alerts, formatting, the pill cells and the card rows.
// Ported from macos/Sources/Core.swift (Claude) and the Windows collectors codex-usage.ps1 and antigravity-usage.ps1.
// Pure JavaScript (no GNOME imports) so the tests can run it with plain gjs.

export const DASH = '—';
export const DOT = '·';
export const WEEK = 604800;
export const SESSION = 18000;

// The 3 tools, in the order of the pill and the card. Accents and pages match the Windows widgets.
export const TOOLS = [
    {key: 'claude', name: 'Claude', label: 'CLAUDE', accent: '#D97757', url: 'https://claude.ai/settings/usage'},
    {key: 'codex', name: 'Codex', label: 'CODEX', accent: '#6E7BF2', url: 'https://chatgpt.com/codex/settings/usage'},
    {key: 'antigravity', name: 'Antigravity', label: 'ANTIGRAVITY', accent: '#3FB68B', url: 'https://antigravity.google/docs/plans'},
];

export const PALETTES = {
    dark: {
        bg1: '#2A2A40', bg2: '#18182A', text: '#F8FAFC', sub: '#A5ABC3',
        track: [1, 1, 1, 0.14], sep: [1, 1, 1, 0.12], warn: '#FCD34D', crit: '#F87171',
        card1: '#26263B', card2: '#15151F', edge: [0, 0, 0, 0.27], borderAlpha: 0.69, dark: true,
    },
    light: {
        bg1: '#FFFFFF', bg2: '#EEF1F8', text: '#111827', sub: '#5B6478',
        track: [0.07, 0.09, 0.15, 0.18], sep: [0.07, 0.09, 0.15, 0.12], warn: '#92400E', crit: '#B91C1C',
        card1: '#FFFFFF', card2: '#F3F5FB', edge: [0.06, 0.09, 0.16, 0.13], borderAlpha: 0.92, dark: false,
    },
};

// Bar colours by share left, as the macOS app's colorFor(left:): red at 10% left or less, amber at 25% or less.
export const LEVEL_COLORS = {green: ['#34D399', '#22C55E'], amber: ['#FBBF24', '#F59E0B'], red: ['#F59E0B', '#EF4444'], gray: ['#94A3B8', '#64748B']};

// ---------------------------------------------------------------- colours

export function hexToRgb(h) {
    const s = h.replace('#', '');
    return [parseInt(s.slice(0, 2), 16) / 255, parseInt(s.slice(2, 4), 16) / 255, parseInt(s.slice(4, 6), 16) / 255];
}

export function rgbToHex(c) {
    return `#${c.slice(0, 3).map(v => Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16).padStart(2, '0')).join('').toUpperCase()}`;
}

export function mix(a, b, t) {
    const x = hexToRgb(a), y = hexToRgb(b);
    t = Math.max(0, Math.min(1, t));
    return rgbToHex(x.map((v, i) => v + (y[i] - v) * t));
}

export const lighten = (c, t) => mix(c, '#FFFFFF', t);
export const darken = (c, t) => mix(c, '#000000', t);

// ---------------------------------------------------------------- numbers and dates

/// A finite number from a number or numeric string; null for booleans, NaN, Infinity and anything else.
export function parseNumber(v) {
    if (typeof v === 'boolean' || v === null || v === undefined) return null;
    if (typeof v === 'number') return Number.isFinite(v) ? v : null;
    if (typeof v === 'string' && v.trim() !== '' && /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(v.trim())) {
        const d = Number(v.trim());
        return Number.isFinite(d) ? d : null;
    }
    return null;
}

/// Unix seconds, or null after 9999-12-31T23:59:59Z.
const bounded = s => (Number.isFinite(s) && s < 253402300800 ? s : null);

/// ISO 8601 with any number of fraction digits and any offset (no offset: UTC), or Unix seconds / milliseconds.
/// Returns Unix seconds or null.
export function parseDate(v) {
    const n = parseNumber(v);
    if (n !== null) {
        if (n <= 0) return null;
        return bounded(n > 100000000000 ? n / 1000 : n);
    }
    if (typeof v !== 'string') return null;
    const m = v.trim().match(/^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:?\d{2})?$/i);
    if (!m) return null;
    let s = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]) / 1000;
    if (!Number.isFinite(s)) return null;
    if (m[7]) s += Number(`0${m[7]}`);
    if (m[8] && m[8].toUpperCase() !== 'Z') {
        const o = m[8].replace(':', '');
        s -= (o[0] === '-' ? -1 : 1) * (Number(o.slice(1, 3)) * 3600 + Number(o.slice(3, 5)) * 60);
    }
    return bounded(s);
}

/// A share or span the widget can show: finite and of a plausible size.
export const plausible = v => Number.isFinite(v) && Math.abs(v) < 1e9;

export function windowKind(secs) {
    return secs === WEEK ? 'weekly' : secs === SESSION ? 'session' : 'other';
}

export const leftOf = w => Math.min(100, Math.max(0, 100 - w.used));

function makeWindow(id, name, used, secs, resetsAt) {
    const u = parseNumber(used), s = parseNumber(secs);
    if (u === null || s === null || s <= 0 || s > 1e9) return null;
    const ws = Math.round(s);
    return {id, name, kind: windowKind(ws), used: u, windowSeconds: ws, resetsAt: resetsAt ?? null};
}

const isObj = v => v !== null && typeof v === 'object' && !Array.isArray(v);
const text = v => (typeof v === 'string' && v.trim() !== '' ? v.trim() : null);

// ---------------------------------------------------------------- Claude (Core.swift parseUsage)

const SCOPED_NAMES = {seven_day_opus: 'Opus', seven_day_sonnet: 'Sonnet', seven_day_oauth_apps: 'OAuth apps', seven_day_claude_code: 'Claude Code'};

function keyWindowSeconds(key) {
    if (key.startsWith('seven_day')) return WEEK;
    if (key.startsWith('five_hour')) return SESSION;
    return null;
}

export function scopedName(key) {
    if (SCOPED_NAMES[key]) return SCOPED_NAMES[key];
    let t = key.replace(/^(seven_day|five_hour)_?/, '');
    if (!t) t = key;
    return t.replace(/_/g, ' ').replace(/\b\w/g, c => c.toUpperCase());
}

/// The Claude usage response, or null when it is not the expected shape (the collector's "bad_response").
export function parseClaude(obj, now) {
    if (!isObj(obj) || !('seven_day' in obj || 'five_hour' in obj)) return null;
    const r = {weekly: null, session: null, scoped: [], extra: null, plan: null, fetchedAt: now};
    for (const key of Object.keys(obj).sort()) {
        const v = obj[key];
        if (!isObj(v) || !('utilization' in v) || key === 'extra_usage') continue;
        const secs = keyWindowSeconds(key);
        if (secs === null) continue;
        const main = key === 'seven_day' || key === 'five_hour';
        const w = makeWindow(key, main ? '' : scopedName(key), v.utilization, secs, parseDate(v.resets_at));
        if (!w) continue;
        if (key === 'seven_day') r.weekly = w;
        else if (key === 'five_hour') r.session = w;
        else r.scoped.push(w);
    }
    if (isObj(obj.extra_usage)) {
        const ex = obj.extra_usage;
        r.extra = {enabled: typeof ex.is_enabled === 'boolean' ? ex.is_enabled : null, utilization: parseNumber(ex.utilization)};
    }
    return r;
}

// ---------------------------------------------------------------- Codex (codex-usage.ps1)

function firstText(o, names) {
    for (const n of names) {
        const v = o?.[n];
        if ((typeof v === 'string' || typeof v === 'number') && `${v}`.trim() !== '') return `${v}`.trim();
    }
    return null;
}

/// Puts a window in weekly or session by its DURATION, never by primary/secondary position.
function placeAccountWindow(r, w) {
    if (!w) return;
    if (w.kind === 'weekly' && !r.weekly) r.weekly = {...w, id: 'weekly', name: ''};
    else if (w.kind === 'session' && !r.session) r.session = {...w, id: 'session', name: ''};
}

function codexReset(w, now) {
    const at = parseDate(w.reset_at);
    if (at !== null) return at;
    const after = parseNumber(w.reset_after_seconds);
    return after !== null ? now + after : null;
}

function addCodexScoped(r, entry, defId, defName, now) {
    if (!isObj(entry)) return;
    const id = firstText(entry, ['metered_feature', 'limit_id', 'id', 'feature', 'limit_name', 'name']) ?? defId;
    const name = firstText(entry, ['limit_name', 'display_name', 'name', 'metered_feature', 'limit_id', 'id']) ?? defName ?? id;
    const rl = isObj(entry.rate_limit) ? entry.rate_limit : entry;
    for (const slot of ['primary_window', 'secondary_window']) {
        const w = rl[slot];
        if (!isObj(w)) continue;
        const win = makeWindow(`${id}:${slot}`, name, w.used_percent, w.limit_window_seconds, codexReset(w, now));
        if (win) r.scoped.push(win);
    }
}

function codexCredits(c) {
    if (!isObj(c)) return null;
    return {
        balance: parseNumber(c.balance),
        hasCredits: typeof c.has_credits === 'boolean' ? c.has_credits : null,
        unlimited: typeof c.unlimited === 'boolean' ? c.unlimited : null,
    };
}

/// GET chatgpt.com/backend-api/wham/usage, or null when it is not the expected shape.
export function parseCodex(obj, now) {
    if (!isObj(obj) || (!isObj(obj.rate_limit) && text(obj.plan_type) === null)) return null;
    const r = {weekly: null, session: null, scoped: [], extra: null, plan: text(obj.plan_type), credits: codexCredits(obj.credits), fetchedAt: now};
    const rl = isObj(obj.rate_limit) ? obj.rate_limit : {};
    for (const slot of ['primary_window', 'secondary_window']) {
        const w = rl[slot];
        if (isObj(w)) placeAccountWindow(r, makeWindow(slot, '', w.used_percent, w.limit_window_seconds, codexReset(w, now)));
    }
    if (Array.isArray(obj.additional_rate_limits)) obj.additional_rate_limits.forEach(e => addCodexScoped(r, e, 'additional', null, now));
    if (isObj(obj.code_review_rate_limit))
        addCodexScoped(r, {id: 'code_review', name: 'Code review', rate_limit: obj.code_review_rate_limit}, 'code_review', 'Code review', now);
    return r;
}

/// One line of a Codex session log (~/.codex/sessions/**/rollout-*.jsonl): the account-wide rate limits of a
/// token_count event, or null. now guards against events dated more than 5 minutes ahead.
export function parseCodexRolloutLine(line, now) {
    if (typeof line !== 'string' || !line.includes('"rate_limits"')) return null;
    let ev;
    try {
        ev = JSON.parse(line);
    } catch {
        return null;   // a malformed or half-written record
    }
    const rl = ev?.payload?.rate_limits;
    if (!isObj(rl)) return null;
    if (rl.limit_id && rl.limit_id !== 'codex') return null;   // a model- or feature-scoped event
    const t = parseDate(ev.timestamp);
    if (t === null || t > now + 300) return null;
    const r = {weekly: null, session: null, scoped: [], extra: null, plan: text(rl.plan_type), credits: codexCredits(rl.credits), fetchedAt: t};
    for (const slot of ['primary', 'secondary']) {
        const w = rl[slot];
        if (!isObj(w)) continue;
        const mins = parseNumber(w.window_minutes);
        let reset = parseDate(w.resets_at);
        if (reset === null) {
            const inS = parseNumber(w.resets_in_seconds);
            if (inS !== null) reset = t + inS;
        }
        placeAccountWindow(r, makeWindow(slot, '', w.used_percent, mins === null ? null : mins * 60, reset));
    }
    return r.weekly || r.session ? r : null;
}

// ---------------------------------------------------------------- Antigravity (antigravity-usage.ps1)

/// "weekly" / "5h" (also "<n>h", "<n>d", "daily") -> seconds; null when unknown.
export function bucketSeconds(win) {
    if (typeof win !== 'string') return null;
    const w = win.trim().toLowerCase();
    if (w === 'weekly' || w === 'week') return WEEK;
    if (w === 'daily' || w === 'day') return 86400;
    const m = w.match(/^(\d{1,4})\s*(h|d)$/);
    return m ? Number(m[1]) * (m[2] === 'd' ? 86400 : 3600) : null;
}

/// RetrieveUserQuotaSummary: the Gemini pool is weekly / session, the Claude and GPT pool 2 scoped rows.
/// Buckets are mapped by id (gemini-*, 3p-*) or pool name, never by position. null without any limit.
export function parseAntigravity(obj, now) {
    if (!isObj(obj)) return null;
    const resp = isObj(obj.response) ? obj.response : obj;
    const r = {weekly: null, session: null, scoped: [], extra: null, plan: null, fetchedAt: now};
    const third = {};
    for (const g of Array.isArray(resp.groups) ? resp.groups : []) {
        if (!isObj(g)) continue;
        const gname = typeof g.displayName === 'string' ? g.displayName : '';
        for (const b of Array.isArray(g.buckets) ? g.buckets : []) {
            if (!isObj(b)) continue;
            const id = typeof b.bucketId === 'string' ? b.bucketId : '';
            const secs = bucketSeconds(b.window);
            if (secs === null) continue;
            // protobuf JSON leaves out zero values: a bucket without remainingFraction has nothing left.
            const frac = Math.min(1, Math.max(0, parseNumber(b.remainingFraction) ?? 0));
            const w = makeWindow(id, '', Math.round((1 - frac) * 10000) / 100, secs, parseDate(b.resetTime));
            if (!w) continue;
            const pool = /^gemini/.test(id) || (id === '' && /Gemini/.test(gname)) ? 'gemini'
                : /^3p/.test(id) || (id === '' && /Claude|GPT/.test(gname)) ? '3p' : 'other';
            if (pool === 'gemini' && w.kind === 'weekly' && !r.weekly) r.weekly = w;
            else if (pool === 'gemini' && w.kind === 'session' && !r.session) r.session = w;
            else if (pool === '3p' && (w.kind === 'weekly' || w.kind === 'session') && !third[w.kind]) third[w.kind] = w;
        }
    }
    if (third.weekly) r.scoped.push({...third.weekly, id: 'claude-gpt-weekly', name: `Claude and GPT ${DOT} week`});
    if (third.session) r.scoped.push({...third.session, id: 'claude-gpt-5h', name: `Claude and GPT ${DOT} 5 hours`});
    return r.weekly || r.session || r.scoped.length ? r : null;
}

// ---------------------------------------------------------------- limits and labels

/// The limit that runs out first: the 5-hour session when less of it is left (and it hasn't reset), else weekly.
export function bindingLimit(r, now) {
    if (!r) return null;
    const s = r.session;
    if (s && s.resetsAt !== null && s.resetsAt > now && (!r.weekly || leftOf(s) < leftOf(r.weekly))) return s;
    return r.weekly ?? s ?? null;
}

/// Row title for a limit window, as Get-WindowLabel in the Windows widget.
export function windowLabel(w, tool = 'claude') {
    const hours = w.windowSeconds > 0 ? Math.round(w.windowSeconds / 3600) : 5;
    if (w.name) {
        if (w.name.includes(DOT)) return w.name;
        return w.kind === 'weekly' ? `Weekly ${DOT} ${w.name}` : w.kind === 'session' ? `Session ${DOT} ${w.name}` : w.name;
    }
    if (tool === 'antigravity') return w.kind === 'session' ? `Gemini ${DOT} ${hours} hours` : `Gemini ${DOT} week`;
    if (w.kind === 'session') return `Current session ${DOT} ${hours} hours`;
    return tool === 'claude' ? `Weekly ${DOT} all models` : 'Weekly limit';
}

// ---------------------------------------------------------------- formatting

/// "61%", or "105%" over the limit. A share that isn't plausible shows as "—".
export function formatPct(v) {
    return plausible(v) ? `${Math.round(v)}%` : DASH;
}

/// "45m", "2h 5m", "2d 3h". A span that isn't plausible shows as "—".
export function formatSpan(h) {
    if (!plausible(h)) return DASH;
    const mins = Math.round(h * 60);
    if (mins < 60) return `${Math.max(0, mins)}m`;
    const hrs = Math.floor(mins / 60);
    if (hrs < 24) return mins % 60 === 0 ? `${hrs}h` : `${hrs}h ${mins % 60}m`;
    return hrs % 24 === 0 ? `${hrs / 24}d` : `${Math.floor(hrs / 24)}d ${hrs % 24}h`;
}

const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const two = n => `${n}`.padStart(2, '0');
const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();

/// "today 14:05", "tomorrow 09:00", "Tue 14:05", or "Tue 3 Dec, 14:05" 6 days or more ahead. 24-hour, local time.
export function formatDayTime(t, now) {
    const d = new Date(t * 1000), n = new Date(now * 1000);
    const hm = `${two(d.getHours())}:${two(d.getMinutes())}`;
    if (sameDay(d, n)) return `today ${hm}`;
    const tm = new Date(n.getFullYear(), n.getMonth(), n.getDate() + 1);
    if (sameDay(d, tm)) return `tomorrow ${hm}`;
    return t - now < 6 * 86400 ? `${DAYS[d.getDay()]} ${hm}` : `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}, ${hm}`;
}

export const formatHM = t => {
    const d = new Date(t * 1000);
    return `${two(d.getHours())}:${two(d.getMinutes())}`;
};

export function resetText(w, now) {
    if (w.resetsAt === null || w.resetsAt <= now) return '';
    return `Resets ${formatDayTime(w.resetsAt, now)} ${DOT} in ${formatSpan((w.resetsAt - now) / 3600)}`;
}

// ---------------------------------------------------------------- history and pace (Core.swift)

/// One reading per window at most every 5 minutes (and at every reset); older than 15 days dropped.
export function addSample(list, t, w) {
    if (w.resetsAt === null) return list;
    const last = list[list.length - 1];
    if (last) {
        if (t <= last.t) return list;
        if (Math.abs(last.r - w.resetsAt) <= 3600 && t - last.t < 300) return list;
    }
    return [...list, {t, u: 100 - leftOf(w), r: w.resetsAt}].filter(s => t - s.t <= 15 * 86400);
}

export function paceInfo(w, samples, now) {
    if (!w || w.resetsAt === null || !(w.windowSeconds > 0)) return null;
    const left = leftOf(w), used = 100 - left;
    const remS = w.resetsAt - now;
    if (remS <= 0) return null;
    const winH = w.windowSeconds / 3600, remH = Math.min(winH, remS / 3600), elH = winH - remH;
    const evenRate = 100 / winH;
    const avgRate = elH >= 0.25 ? used / elH : null;
    const [minSpan, maxSpan] = winH > 24 ? [2, 6] : [0.5, 2];
    let best = null;
    for (const s of samples || []) {
        if (Math.abs(s.r - w.resetsAt) > 3600) continue;
        const age = (now - s.t) / 3600;
        if (age < minSpan || age > maxSpan) continue;
        if (!best || s.t < best.t) best = s;
    }
    const recentRate = best ? Math.max(0, used - best.u) / ((now - best.t) / 3600) : null;
    const rate = recentRate ?? avgRate;
    const speedPct = rate !== null && elH >= Math.min(1, winH * 0.05) ? (rate / evenRate - 1) * 100 : null;
    const p = {used, left, windowH: winH, remainingH: remH, elapsedH: elH, reset: w.resetsAt, rate, speedPct,
        limited: left <= 0, runsOut: false, runOutAt: null, leftAtReset: null};
    if (left > 0 && rate !== null) {
        if (rate > 0.0001 && left / rate < remH) {
            p.runsOut = true;
            p.runOutAt = now + left / rate * 3600;
        } else {
            p.leftAtReset = Math.max(0, left - rate * remH);
        }
    }
    return p;
}

/// "Pace this week" or "Pace this 5-hour session".
export const paceTitle = p => (p.windowH > 24 ? 'Pace this week' : `Pace this ${Math.round(p.windowH)}-hour session`);

export function paceSummary(p, now) {
    if (!p) return null;
    const gone = formatPct(100 * p.elapsedH / p.windowH);
    const period = p.windowH > 24 ? 'the week' : 'the session';
    const plain = `${formatPct(p.used)} used ${DOT} ${gone} of ${period} gone`;
    if (p.limited) return {status: 'Limit reached', level: 'red', text: `Resets ${formatDayTime(p.reset, now)} ${DOT} in ${formatSpan(p.remainingH)}`};
    if (p.speedPct === null) return {status: 'Too early to tell', level: 'gray', text: plain};
    if (p.runsOut && p.runOutAt !== null)
        return {status: 'Too fast', level: 'red', text: `At this rate it runs out ${formatDayTime(p.runOutAt, now)} ${DOT} ${plain}`};
    const s = {status: 'On pace', level: 'green', text: plain};
    if (p.leftAtReset !== null && p.leftAtReset < 5) {
        s.status = 'Cutting close';
        s.level = 'amber';
    }
    if (p.rate !== null && p.rate > 0.0001)
        s.text = `At this rate it runs out ${formatDayTime(now + p.left / p.rate * 3600, now)}, after the reset ${DOT} ${plain}`;
    else
        s.text = `No use lately, so it lasts until the reset ${DOT} ${plain}`;
    return s;
}

/// The 5-hour pace row when no session is running, so both limits always have a pace row.
export function idleSessionPace(w, now) {
    if (w.kind !== 'session') return null;
    if (w.resetsAt !== null && w.resetsAt > now) return null;
    const hours = w.windowSeconds > 0 && w.windowSeconds < 1e7 ? Math.round(w.windowSeconds / 3600) : 5;
    return {title: `Pace this ${hours}-hour session`,
        summary: {status: 'No session', level: 'gray', text: `${formatPct(w.used)} used ${DOT} a new ${hours}-hour session starts with your next message`}};
}

// ---------------------------------------------------------------- alerts (Core.swift weeklyAlert)

export const ALERT_THRESHOLDS = [25, 10];   // shares LEFT: 75% and 90% used

/// Which weekly alert to show, if any, and the alert state to keep; null without a reset time or a plausible share.
/// A threshold, the limit and a too-fast pace each alert once per week; a reset more than an hour away starts a new week.
export function weeklyAlert(product, w, thresholds, state, samples, now) {
    if (!w || w.resetsAt === null || !plausible(w.used)) return null;
    let st = isObj(state) && Array.isArray(state.fired) ? {reset: Number(state.reset) || 0, fired: [...state.fired]} : {reset: 0, fired: []};
    if (Math.abs(st.reset - w.resetsAt) > 3600) st = {reset: w.resetsAt, fired: []};
    const marks = thresholds.filter(t => Number.isFinite(t) && t > 0 && t <= 100);
    let send = null;
    const rt = `Resets ${formatDayTime(w.resetsAt, now)} ${DOT} in ${formatSpan((w.resetsAt - now) / 3600)}`;
    const left = leftOf(w);
    if (left <= 0) {
        if (!st.fired.includes('limit')) {
            st.fired.push('limit');
            send = {title: `${product}: weekly limit reached`, body: rt};
        }
    } else {
        for (const t of [...marks].sort((a, b) => a - b)) {
            if (left > t) continue;
            if (!st.fired.includes(`${Math.trunc(t)}`)) {
                st.fired.push(...marks.filter(m => m >= t).map(m => `${Math.trunc(m)}`));
                send = {title: `${product}: ${formatPct(w.used)} of the week used`, body: rt};
            }
            break;
        }
        const ps = paceSummary(paceInfo(w, samples, now), now);
        if (ps && ps.status === 'Too fast' && !st.fired.includes('pace')) {
            st.fired.push('pace');
            send = send ?? {title: `${product}: on track to run out before the reset`, body: ps.text};
        }
    }
    return {state: st, alert: send};
}

// ---------------------------------------------------------------- tool state -> pill cells and card rows

/// A tool's state as the poller keeps it: {present, reading, error: {code, message, signIn}|null, source, at}.
export function emptyState() {
    return {present: false, reading: null, error: null, source: 'none', at: 0};
}

/// Not up to date: an error after the last reading, or a reading older than 3 refresh intervals (10 minutes at least).
export function isStale(st, now, refreshMinutes) {
    if (!st.reading) return true;
    return st.error !== null || now - st.reading.fetchedAt > Math.max(600, refreshMinutes * 60 * 3);
}

export function leftLevel(left) {
    if (!plausible(left)) return 'gray';
    return left <= 10 ? 'red' : left <= 25 ? 'amber' : 'green';
}

const levelNum = l => (l === 'red' ? 2 : l === 'amber' ? 1 : 0);
const valueColor = (lvl, p) => (lvl === 'red' ? p.crit : lvl === 'amber' ? p.warn : p.text);
export const labelTint = (accent, p) => (p.dark ? lighten(accent, 0.2) : darken(accent, 0.45));
const barTone = (c, p) => (p.dark ? c : darken(c, 0.1));

/// The pill: 1 cell per tool found on this computer (Claude always, so the pill never vanishes).
export function buildCells(states, now, {palette = PALETTES.dark} = {}) {
    const p = palette, cells = [];
    for (const t of TOOLS) {
        const st = states[t.key] ?? emptyState();
        if (!st.present && t.key !== 'claude') continue;
        const b = bindingLimit(st.reading, now);
        const lvl = b ? leftLevel(leftOf(b)) : 'gray';
        const [a, z] = LEVEL_COLORS[lvl];
        const stale = isStale(st, now, 2) && st.reading !== null;
        const spoken = b ? `${t.name} ${formatPct(b.used)} of the ${b.kind === 'session' ? '5-hour session' : 'week'} used${stale ? ', not up to date' : ''}`
            : `${t.name} ${st.error?.signIn ? 'sign-in needed' : 'unknown'}`;
        cells.push({
            key: t.key, label: t.label, value: b ? formatPct(b.used) : DASH, spoken,
            frac: b ? b.used / 100 : NaN, bar1: barTone(a, p), bar2: barTone(z, p),
            labelColor: labelTint(t.accent, p), valueColor: stale ? p.sub : valueColor(lvl, p), level: stale ? 0 : levelNum(lvl),
        });
    }
    return cells;
}

/// What a screen reader announces for the pill.
export function accessibleText(cells) {
    return cells.map(c => c.spoken).join(', ');
}

function unavailableText(t, st) {
    if (st.error) return st.error.message;
    if (!st.present) return t.key === 'antigravity' ? 'Antigravity was not found on this computer' : `${t.name} was not found on this computer`;
    return `Reading ${t.name} usage${String.fromCharCode(0x2026)}`;
}

/// The closed card: 1 row per tool with its verdict and key numbers.
export function summaryRows(states, history, now, {palette = PALETTES.dark, refreshMinutes = 2} = {}) {
    const p = palette, rows = [];
    for (const t of TOOLS) {
        const st = states[t.key] ?? emptyState();
        const w = st.reading?.weekly ?? bindingLimit(st.reading, now);
        if (!w) {
            rows.push({title: t.name, sub: unavailableText(t, st), value: DASH, frac: NaN, a: t.accent, b: t.accent, dot: t.accent, valueColor: p.sub});
            continue;
        }
        const lvl = leftLevel(leftOf(w));
        const ps = paceSummary(paceInfo(w, history[`${t.key}:${w.id}`] ?? [], now), now);
        const parts = [];
        if (ps) parts.push(ps.status);
        const rs = resetText(w, now);
        if (rs) parts.push(rs);
        if (isStale(st, now, refreshMinutes)) parts.push('not up to date');
        const [a, b] = LEVEL_COLORS[lvl];
        rows.push({title: `${t.name} ${DOT} ${w.kind === 'session' ? '5 hours' : 'week'}`, sub: parts.join(` ${DOT} `), value: `${formatPct(w.used)} used`,
            frac: w.used / 100, a, b, dot: t.accent, valueColor: valueColor(lvl, p)});
    }
    return rows;
}

function splitNote(s) {
    const i = s.indexOf(` ${DOT} `);
    return i < 0 ? [s, ''] : [s.slice(0, i), s.slice(i + 3)];
}

/// The open card for one tool: what the macOS menu shows, in the same order. Pace this week and this 5-hour
/// session, then a bar for each limit with its reset time, extra usage when it is on, and when it was read.
export function detailRows(tool, st, history, now, {palette = PALETTES.dark, refreshMinutes = 2} = {}) {
    const t = TOOLS.find(x => x.key === tool), p = palette, rows = [];
    if (st.error) rows.push({title: st.error.signIn ? 'Sign-in needed' : 'Not up to date', sub: st.error.message, sub2: st.error.hint ?? '', value: '', frac: NaN, a: '#F59E0B', b: '#F59E0B', dot: '#F59E0B', valueColor: p.warn});
    const r = st.reading;
    if (!r) {
        if (!st.error) rows.push({title: t.name, sub: unavailableText(t, st), value: DASH, frac: NaN, a: t.accent, b: t.accent, dot: t.accent, valueColor: p.sub});
        return rows;
    }
    for (const w of [r.weekly, r.session].filter(Boolean)) {
        const pi = paceInfo(w, history[`${tool}:${w.id}`] ?? [], now);
        const ps = paceSummary(pi, now);
        let title, sum, marker = NaN;
        if (ps) {
            title = paceTitle(pi);
            sum = ps;
            marker = pi.elapsedH / pi.windowH;
        } else {
            const idle = idleSessionPace(w, now);
            if (!idle) continue;
            title = idle.title;
            sum = idle.summary;
        }
        const [a, b] = LEVEL_COLORS[sum.level];
        const [s1, s2] = splitNote(sum.text);
        rows.push({title, sub: s1, sub2: s2, value: sum.status, frac: w.used / 100, marker, a, b, dot: b,
            valueColor: sum.level === 'gray' ? p.sub : valueColor(sum.level, p)});
    }
    for (const w of [r.weekly, r.session].filter(Boolean).concat(r.scoped)) {
        const lvl = leftLevel(leftOf(w));
        const [a, b] = LEVEL_COLORS[lvl];
        rows.push({title: windowLabel(w, tool), sub: resetText(w, now), value: `${formatPct(w.used)} used`, frac: w.used / 100, a, b, valueColor: valueColor(lvl, p)});
    }
    if (r.extra && r.extra.enabled === true && r.extra.utilization !== null) {
        const u = r.extra.utilization, lvl = leftLevel(100 - u);
        const [a, b] = LEVEL_COLORS[lvl];
        rows.push({title: 'Extra usage', sub: `${formatPct(u)} of the monthly limit used`, value: `${formatPct(u)} used`, frac: u / 100, a, b, valueColor: valueColor(lvl, p)});
    }
    return rows;
}

const SOURCE_TEXT = {live: 'from this computer', session_log: 'from the local Codex session log'};

/// The open card's footer: "Updated 14:05 · from this computer · Pro plan", plus "· not up to date".
export function detailFooter(st, now, refreshMinutes = 2) {
    if (!st.reading) return '';
    const parts = [`Updated ${formatHM(st.reading.fetchedAt)}`];
    if (SOURCE_TEXT[st.source]) parts.push(SOURCE_TEXT[st.source]);
    if (st.reading.plan) parts.push(`${st.reading.plan.charAt(0).toUpperCase()}${st.reading.plan.slice(1)} plan`);
    if (isStale(st, now, refreshMinutes)) parts.push('not up to date');
    return parts.join(` ${DOT} `);
}

// ---------------------------------------------------------------- settings

export const REFRESH_CHOICES = [1, 2, 5, 10];

/// Settings read from disk, each wrong or missing value replaced by the macOS app's default (2 min, alerts on).
export function normalizeSettings(raw) {
    const r = isObj(raw) ? raw : {};
    return {
        refreshMinutes: REFRESH_CHOICES.includes(r.refreshMinutes) ? r.refreshMinutes : 2,
        alertsOn: r.alertsOn !== false,
    };
}

/// Wait before the next try after a 429 or 5xx: the server's Retry-After or the doubling back-off, never over 30 minutes.
export function backoffDelay(retryAfter, backoffMinutes) {
    return Math.min(1800, Math.max(retryAfter ?? 0, backoffMinutes * 60));
}

/// Retry-After as seconds: a number, or an HTTP date. null when missing or unreadable.
export function retryAfterSeconds(v, now) {
    if (typeof v !== 'string' || v.trim() === '') return null;
    const n = parseNumber(v);
    if (n !== null) return Math.max(0, n);
    const d = Date.parse(v);
    return Number.isFinite(d) ? Math.max(0, d / 1000 - now) : null;
}
