// AI Usage Linux tests: run with `gjs -m linux/tests/run.js <png-output-dir>` (see linux/tests/run-docker.sh).
// Checks the parsers, pace, alerts and card model, then the readers against a fake home and a local mock of the
// 3 usage services (linux/tests/mock_usage.py, 127.0.0.1 only, fake tokens, no network), then renders the pill
// and the cards to PNG with the real drawing code.
import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import Cairo from 'cairo';
import System from 'system';
import * as M from '../gnome-extension/aiusage@solarity-ai/model.js';
import * as U from '../gnome-extension/aiusage@solarity-ai/usage.js';
import * as R from '../gnome-extension/aiusage@solarity-ai/render.js';

let pass = 0, fail = 0;
function check(name, ok, detail = '') {
    if (ok) pass++;
    else fail++;
    print(`${ok ? 'PASS' : 'FAIL'} ${name}${ok || !detail ? '' : `  -> ${detail}`}`);
}
const near = (a, b, eps = 0.05) => Math.abs(a - b) <= eps;
const here = GLib.path_get_dirname(GLib.canonicalize_filename(System.programPath, null));
const ext = `${GLib.path_get_dirname(here)}/gnome-extension/aiusage@solarity-ai`;
const NOW = Math.floor(Date.now() / 1000);
const win = (used, kind = 'weekly', resetIn = 86400, id = kind) =>
    ({id, name: '', kind, used, windowSeconds: kind === 'weekly' ? M.WEEK : M.SESSION, resetsAt: resetIn === null ? null : NOW + resetIn});
const reading = (weekly, session = null, scoped = []) => ({weekly, session, scoped, extra: null, plan: null, fetchedAt: NOW});
const live = r => ({...M.emptyState(), present: true, reading: r, source: 'live', at: NOW});

// ---------------------------------------------------------------- numbers and dates
check('parseNumber: numbers and numeric strings', M.parseNumber(12.5) === 12.5 && M.parseNumber(' 61 ') === 61);
check('parseNumber: booleans, NaN, Infinity and words are null',
    M.parseNumber(true) === null && M.parseNumber(NaN) === null && M.parseNumber('1e999') === null && M.parseNumber('12abc') === null);
check('parseDate: ISO with 6 fraction digits and an offset',
    near(M.parseDate('2030-11-13T01:59:59.912345+00:00'), Date.UTC(2030, 10, 13, 1, 59, 59) / 1000 + 0.912345, 1e-3));
check('parseDate: an offset moves the time', M.parseDate('2030-01-01T02:00:00+02:00') === Date.UTC(2030, 0, 1) / 1000);
check('parseDate: no offset means UTC', M.parseDate('2030-01-01T00:00:00') === Date.UTC(2030, 0, 1) / 1000);
check('parseDate: Unix seconds and milliseconds', M.parseDate(1900000000) === 1900000000 && M.parseDate(1900000000000) === 1900000000);
check('parseDate: after the year 9999, zero, junk -> null',
    M.parseDate(1e15) === null && M.parseDate(0) === null && M.parseDate('soon') === null && M.parseDate(true) === null);

// ---------------------------------------------------------------- Claude
const CLAUDE = {
    five_hour: {utilization: 22.5, resets_at: '2030-11-13T01:59:59.912345+00:00'},
    seven_day: {utilization: 61, resets_at: '2030-11-19T02:59:41.5+00:00'},
    seven_day_opus: {utilization: 80, resets_at: '2030-11-19T02:59:41+00:00'},
    seven_day_fable: {utilization: '12', resets_at: null},
    extra_usage: {is_enabled: true, utilization: 25},
};
const c = M.parseClaude(CLAUDE, NOW);
check('claude: weekly and session', c.weekly.used === 61 && c.session.used === 22.5 && c.weekly.kind === 'weekly' && c.session.kind === 'session');
check('claude: scoped limits by name', c.scoped.map(w => w.name).join() === 'Fable,Opus', c.scoped.map(w => w.name).join());
check('claude: extra usage', c.extra.enabled === true && c.extra.utilization === 25);
check('claude: not the usage shape -> null', M.parseClaude({error: 'x'}, NOW) === null && M.parseClaude([], NOW) === null && M.parseClaude(null, NOW) === null);
check('claude: a bad utilization drops only that limit', M.parseClaude({seven_day: {utilization: 'lots'}, five_hour: {utilization: 5}}, NOW).weekly === null);

// ---------------------------------------------------------------- Codex
const codex = M.parseCodex({plan_type: 'plus', credits: {balance: '4.5', has_credits: true},
    rate_limit: {primary_window: {used_percent: 80, limit_window_seconds: 604800, reset_at: NOW + 1000},
        secondary_window: {used_percent: 30, limit_window_seconds: 18000, reset_after_seconds: 60}},
    additional_rate_limits: [{limit_name: 'GPT-5 Pro', rate_limit: {primary_window: {used_percent: 5, limit_window_seconds: 604800}}}],
    code_review_rate_limit: {primary_window: {used_percent: 40, limit_window_seconds: 604800}}}, NOW);
check('codex: windows placed by duration, not position', codex.weekly.used === 80 && codex.session.used === 30);
check('codex: reset_after_seconds counts from now', codex.session.resetsAt === NOW + 60);
check('codex: plan and credits', codex.plan === 'plus' && codex.credits.balance === 4.5 && codex.credits.hasCredits === true);
check('codex: additional and code review limits', codex.scoped.map(w => w.name).join() === 'GPT-5 Pro,Code review', codex.scoped.map(w => w.name).join());
check('codex: not the usage shape -> null', M.parseCodex({hello: 1}, NOW) === null);
const line = JSON.stringify({timestamp: new Date((NOW - 60) * 1000).toISOString(), type: 'event_msg',
    payload: {type: 'token_count', rate_limits: {primary: {used_percent: 12, window_minutes: 300, resets_in_seconds: 600},
        secondary: {used_percent: 44, window_minutes: 10080, resets_at: NOW + 5000}}}});
const rl = M.parseCodexRolloutLine(line, NOW);
check('codex log: a token_count event', rl && rl.weekly.used === 44 && rl.session.used === 12 && near(rl.fetchedAt, NOW - 60, 1));
check('codex log: resets_in_seconds counts from the event', rl && near(rl.session.resetsAt, NOW - 60 + 600, 1));
check('codex log: a model-scoped event is skipped', M.parseCodexRolloutLine(line.replace('"rate_limits":{', '"rate_limits":{"limit_id":"gpt-5-pro",'), NOW) === null);
check('codex log: an event dated ahead is skipped', M.parseCodexRolloutLine(line, NOW - 3600) === null);
check('codex log: half-written and other lines are skipped', M.parseCodexRolloutLine(line.slice(0, 80), NOW) === null && M.parseCodexRolloutLine('{"a":1}', NOW) === null);

// ---------------------------------------------------------------- Antigravity
const AGY = {response: {groups: [
    {displayName: 'Claude and GPT models', buckets: [
        {bucketId: '3p-5h', window: '5h', resetTime: '2030-11-13T00:00:00Z'},
        {bucketId: '3p-weekly', window: 'weekly', remainingFraction: 0.25, resetTime: '2030-11-19T00:00:00Z'}]},
    {displayName: 'Gemini Models', buckets: [
        {bucketId: 'gemini-weekly', window: 'weekly', remainingFraction: 0.6, resetTime: '2030-11-19T00:00:00Z'},
        {bucketId: 'gemini-5h', window: '5h', remainingFraction: 0.9}]}]}};
const ag = M.parseAntigravity(AGY, NOW);
check('antigravity: the Gemini pool is the weekly and 5-hour limit, in any order', ag.weekly.used === 40 && ag.session.used === 10);
check('antigravity: the Claude and GPT pool is 2 named rows', ag.scoped.map(w => `${w.name}=${w.used}`).join() === 'Claude and GPT · week=75,Claude and GPT · 5 hours=100',
    ag.scoped.map(w => `${w.name}=${w.used}`).join());
check('antigravity: bucket windows', M.bucketSeconds('weekly') === M.WEEK && M.bucketSeconds('5h') === M.SESSION && M.bucketSeconds('2d') === 172800 && M.bucketSeconds('soon') === null);
check('antigravity: no limits -> null', M.parseAntigravity({response: {groups: []}}, NOW) === null);

// ---------------------------------------------------------------- limits, labels and formatting
check('binding: a tighter running session wins', M.bindingLimit(reading(win(40), win(95, 'session', 600)), NOW).kind === 'session');
check('binding: a session whose reset passed does not', M.bindingLimit(reading(win(40), win(95, 'session', -60)), NOW).kind === 'weekly');
check('labels: Claude, Codex, Antigravity and scoped', M.windowLabel(win(1)) === 'Weekly · all models' && M.windowLabel(win(1), 'codex') === 'Weekly limit' &&
    M.windowLabel(win(1, 'session'), 'antigravity') === 'Gemini · 5 hours' && M.windowLabel({...win(1), name: 'Opus'}) === 'Weekly · Opus' &&
    M.windowLabel({...win(1), name: 'Claude and GPT · week'}, 'antigravity') === 'Claude and GPT · week');
check('formatSpan', M.formatSpan(0.75) === '45m' && M.formatSpan(2 + 5 / 60) === '2h 5m' && M.formatSpan(51) === '2d 3h' && M.formatSpan(48) === '2d' && M.formatSpan(NaN) === '—');
check('formatPct', M.formatPct(61.4) === '61%' && M.formatPct(105) === '105%' && M.formatPct(Infinity) === '—');
const noon = Math.floor(new Date(2030, 10, 12, 12, 0).getTime() / 1000);
check('formatDayTime: today, tomorrow, weekday, date (24-hour)',
    M.formatDayTime(noon + 2 * 3600 + 300, noon) === 'today 14:05' && M.formatDayTime(noon + 21 * 3600, noon) === 'tomorrow 09:00' &&
    M.formatDayTime(noon + 3 * 86400, noon) === 'Fri 12:00' && M.formatDayTime(noon + 8 * 86400, noon) === 'Wed 20 Nov, 12:00',
    [M.formatDayTime(noon + 2 * 3600 + 300, noon), M.formatDayTime(noon + 21 * 3600, noon), M.formatDayTime(noon + 3 * 86400, noon), M.formatDayTime(noon + 8 * 86400, noon)].join(' | '));

// ---------------------------------------------------------------- history and pace (the macOS app's rules)
const w60 = win(60, 'weekly', 3 * 86400);   // 4 of 7 days gone, 60% used: a bit fast but lasts
let samples = M.addSample([], NOW - 4 * 3600, {...w60, used: 50});
samples = M.addSample(samples, NOW - 4 * 3600 + 60, {...w60, used: 51});
check('history: 1 sample per 5 minutes', samples.length === 1);
samples = M.addSample(samples, NOW - 3 * 3600, {...w60, used: 55});
check('history: later samples are kept', samples.length === 2);
check('history: older than 15 days dropped', M.addSample([{t: NOW - 16 * 86400, u: 1, r: w60.resetsAt}], NOW, w60).length === 1);
const fast = M.paceSummary(M.paceInfo(w60, samples, NOW), NOW);
check('pace: 10% in 4 h with 72 h left runs out before the reset', fast.status === 'Too fast' && fast.level === 'red', JSON.stringify(fast));
const calm = M.paceSummary(M.paceInfo(win(30, 'weekly', 3 * 86400), [], NOW), NOW);
check('pace: 30% in 4 days is on pace', calm.status === 'On pace' && calm.text.includes('after the reset'), JSON.stringify(calm));
check('pace: limit reached', M.paceSummary(M.paceInfo(win(100), [], NOW), NOW).status === 'Limit reached');
check('pace: too early to tell in the first minutes', M.paceSummary(M.paceInfo(win(1, 'weekly', M.WEEK - 60), [], NOW), NOW).status === 'Too early to tell');
check('pace: titles', M.paceTitle(M.paceInfo(win(5), [], NOW)) === 'Pace this week' && M.paceTitle(M.paceInfo(win(5, 'session', 3600), [], NOW)) === 'Pace this 5-hour session');
const idle = M.idleSessionPace(win(0, 'session', null), NOW);
check('pace: an idle 5-hour session still gets its row', idle.title === 'Pace this 5-hour session' && idle.summary.status === 'No session');

// ---------------------------------------------------------------- alerts
let a = M.weeklyAlert('Claude', win(76), M.ALERT_THRESHOLDS, null, [], NOW);
check('alert: 75% used', a.alert?.title === 'Claude: 76% of the week used', JSON.stringify(a));
const st76 = a.state;
a = M.weeklyAlert('Claude', win(77), M.ALERT_THRESHOLDS, st76, [], NOW);
check('alert: once per threshold', a.alert === null);
a = M.weeklyAlert('Codex', win(95), M.ALERT_THRESHOLDS, null, [], NOW);
check('alert: a jump to 95% alerts once, for 90%', a.alert?.title === 'Codex: 95% of the week used' && a.state.fired.includes('25') && a.state.fired.includes('10'));
a = M.weeklyAlert('Claude', win(100), M.ALERT_THRESHOLDS, null, [], NOW);
check('alert: limit reached', a.alert?.title === 'Claude: weekly limit reached');
a = M.weeklyAlert('Claude', w60, M.ALERT_THRESHOLDS, null, samples, NOW);
check('alert: too fast', a.alert?.title === 'Claude: on track to run out before the reset', JSON.stringify(a));
a = M.weeklyAlert('Claude', win(80, 'weekly', 6 * 86400), M.ALERT_THRESHOLDS, st76, [], NOW);
check('alert: a new week starts over', a.alert?.title === 'Claude: 80% of the week used');
check('alert: no reset time -> nothing', M.weeklyAlert('Claude', win(99, 'weekly', null), M.ALERT_THRESHOLDS, null, [], NOW) === null);

// ---------------------------------------------------------------- pill cells and cards
const states = {claude: live(reading(win(61), win(22, 'session', 3600))), codex: M.emptyState(), antigravity: {...live(reading(win(92))), present: true}};
let cells = M.buildCells(states, NOW);
check('cells: tools not on this computer are left out', cells.map(x => x.label).join() === 'CLAUDE,ANTIGRAVITY', cells.map(x => x.label).join());
check('cells: share used of the limit that runs out first', cells[0].value === '61%' && cells[1].value === '92%');
check('cells: 90% used is red', cells[1].level === 2 && cells[0].level === 0);
check('cells: spoken text', M.accessibleText(cells) === 'Claude 61% of the week used, Antigravity 92% of the week used', M.accessibleText(cells));
cells = M.buildCells({}, NOW);
check('cells: Claude stays with a dash when nothing is read yet', cells.length === 1 && cells[0].value === M.DASH);
check('cells: a stale reading is grey', M.buildCells({claude: {...live(reading(win(61))), error: {code: 'network'}}}, NOW)[0].level === 0);
const sum = M.summaryRows(states, {}, NOW);
check('summary: 1 row per tool', sum.length === 3 && sum[0].title === 'Claude · week' && sum[0].value === '61% used', JSON.stringify(sum[0]));
check('summary: a missing tool says so', sum[1].sub === 'Codex was not found on this computer', sum[1].sub);
check('summary: verdict and reset', sum[0].sub.startsWith('On pace · Resets '), sum[0].sub);
const det = M.detailRows('claude', live(c), {}, NOW);
check('details: pace rows first, then every limit, then extra usage',
    det.map(r => r.title).join('|') === 'Pace this week|Pace this 5-hour session|Weekly · all models|Current session · 5 hours|Weekly · Fable|Weekly · Opus|Extra usage',
    det.map(r => r.title).join('|'));
const errSt = {...live(null), error: U.claudeError({code: 'auth_expired'})};
const errRows = M.detailRows('claude', errSt, {}, NOW);
check('details: a sign-in error says what to do', errRows[0].title === 'Sign-in needed' && errRows[0].sub2 === 'Run "claude" in a terminal to renew it.');
check('details: footer', M.detailFooter({...live({...c, plan: 'max'}), source: 'live'}, NOW) === `Updated ${M.formatHM(NOW)} · from this computer · Max plan`,
    M.detailFooter({...live({...c, plan: 'max'})}, NOW));
check('details: session-log footer', M.detailFooter({...live(rl), source: 'session_log'}, NOW).includes('from the local Codex session log'));
check('settings: defaults and bad values', JSON.stringify(M.normalizeSettings({refreshMinutes: 3, alertsOn: 'no'})) === '{"refreshMinutes":2,"alertsOn":true}' &&
    JSON.stringify(M.normalizeSettings({refreshMinutes: 10, alertsOn: false})) === '{"refreshMinutes":10,"alertsOn":false}');
check('backoff: Retry-After wins, capped at 30 minutes', M.backoffDelay(90, 2) === 120 && M.backoffDelay(600, 2) === 600 && M.backoffDelay(99999, 2) === 1800);
check('Retry-After: seconds and HTTP dates', M.retryAfterSeconds('90', NOW) === 90 && near(M.retryAfterSeconds(new Date((NOW + 120) * 1000).toUTCString(), NOW), 120, 1) && M.retryAfterSeconds('', NOW) === null);

// ---------------------------------------------------------------- metadata and version
const meta = JSON.parse(U.readText(`${ext}/metadata.json`));
check('metadata: uuid matches the folder', meta.uuid === 'aiusage@solarity-ai');
const log = U.readText('/changelog/CHANGELOG.md') ?? U.readText(`${GLib.path_get_dirname(GLib.path_get_dirname(here))}/CHANGELOG.md`);
const newest = log?.match(/^## (\d+\.\d+\.\d+)/m)?.[1];
check('metadata: version-name is the newest CHANGELOG version', meta['version-name'] === newest, `${meta['version-name']} vs ${newest}`);

// ---------------------------------------------------------------- readers against a fake home and the mock services
function write(root, rel, txt) {
    const path = `${root}/${rel}`;
    GLib.mkdir_with_parents(GLib.path_get_dirname(path), 0o755);
    GLib.file_set_contents(path, txt);
}
const rmrf = p => GLib.spawn_command_line_sync(`rm -rf ${GLib.shell_quote(p)}`);

function startMock(logFile) {
    const proc = Gio.Subprocess.new(['python3', `${here}/mock_usage.py`, logFile], Gio.SubprocessFlags.STDOUT_PIPE);
    const port = Number(new Gio.DataInputStream({base_stream: proc.get_stdout_pipe()}).read_line_utf8(null)[0]);
    return {proc, port};
}

async function readers() {
    const home = GLib.dir_make_tmp('aiusage-home-XXXXXX');
    const logFile = `${home}/requests.log`;
    const {proc, port} = startMock(logFile);
    const base = `http://127.0.0.1:${port}`;
    const requests = () => U.readText(logFile) ?? '';
    const env = {HOME: home, CLAUDE_CONFIG_DIR: '', CODEX_HOME: ''};
    const mk = (urls, extra = {}) => new U.Poller({env, urls, dataDir: `${home}/data`, delays: [0, 10, 10], version: '1.9.0', cliCandidates: [], ...extra});
    const cred = (token, expiresAt = (NOW + 3600) * 1000) => write(home, '.claude/.credentials.json',
        JSON.stringify({claudeAiOauth: {accessToken: token, expiresAt, subscriptionType: 'max'}}));
    try {
        check('mock: started', port > 0);
        check('http: this libsoup', [2, 3].includes(Number((await import('gi://Soup')).default.MAJOR_VERSION)));

        // Claude
        let p = mk({claude: `${base}/claude/ok`});
        await p.poll('claude', 2, true);
        check('claude reader: no sign-in -> sign-in needed, no request', p.states.claude.error?.code === 'auth_missing' && p.states.claude.error.signIn && requests() === '');
        cred('claude-test-token-1');
        await p.poll('claude', 2, true);
        let s = p.states.claude;
        check('claude reader: a live reading', s.reading?.weekly.used === 61 && s.reading.session.used === 22.5 && s.error === null && s.source === 'live', JSON.stringify(s.error));
        check('claude reader: the plan comes from the sign-in', s.reading?.plan === 'max');
        check('claude reader: the headers the macOS app sends', requests().includes('GET /claude/ok Authorization=Bearer claude-test-token-1 anthropic-beta=oauth-2025-04-20') &&
            requests().includes('User-Agent=claude-usage-widget/1.9.0 (GNOME)'), requests());
        check('claude reader: history saved without the token', (U.readText(`${home}/data/history.json`) ?? '').includes('claude:seven_day') &&
            !(U.readText(`${home}/data/history.json`) ?? '').includes('claude-test-token'));
        await p.poll('claude', 2, false);
        check('claude reader: not read again before the refresh interval', requests().split('\n').filter(Boolean).length === 1);

        p = mk({claude: `${base}/claude/429`});
        await p.poll('claude', 2, true);
        check('claude reader: 429 is a rate limit that retries by itself', p.states.claude.error?.message === 'The usage service is rate limiting (HTTP 429).', JSON.stringify(p.states.claude.error));
        check('claude reader: 429 waits for Retry-After (90 s) or the 2-minute back-off', p._next.claude - Date.now() / 1000 > 100 && p._backoff.claude === 2);
        p = mk({claude: `${base}/claude/401`});
        await p.poll('claude', 2, true);
        check('claude reader: 401 is sign-in needed', p.states.claude.error?.signIn === true && p.states.claude.error.message === 'Claude refused the sign-in (HTTP 401).');
        p = mk({claude: `${base}/claude/500`});
        const before = requests().split('\n').length;
        await p.poll('claude', 2, true);
        check('claude reader: 5xx is retried 3 times', requests().split('\n').length - before === 3 && p.states.claude.error?.message === 'The usage service returned HTTP 500.');
        p = mk({claude: `${base}/claude/html`});
        await p.poll('claude', 2, true);
        check('claude reader: an HTML answer is an unexpected response', p.states.claude.error?.code === 'bad_response');
        p = mk({claude: `${base}/claude/redirect`});
        await p.poll('claude', 2, true);
        check('claude reader: a redirect is not followed', p.states.claude.error?.code === 'redirect' && !requests().includes('/elsewhere'));
        p = mk({claude: 'http://127.0.0.1:1/claude/ok'});
        await p.poll('claude', 2, true);
        check('claude reader: nothing listening is offline', p.states.claude.error?.code === 'offline', JSON.stringify(p.states.claude.error));

        // Renewal: an expired sign-in runs Claude Code's /usage, which writes a new sign-in.
        cred('claude-test-token-old', (NOW - 60) * 1000);
        p = mk({claude: `${base}/claude/auth`});
        await p.poll('claude', 2, true);
        check('claude reader: expired and no Claude Code -> renew message, no request',
            p.states.claude.error?.code === 'auth_expired' && !requests().includes('claude-test-token-old'));
        const cli = `${home}/bin/claude`;
        const renewed = JSON.stringify({claudeAiOauth: {accessToken: 'renewed-claude-test-token', expiresAt: (NOW + 3600) * 1000}});
        write(home, 'bin/claude', `#!/bin/sh\n[ "$1 $2" = "-p /usage" ] || exit 2\n[ -z "$ANTHROPIC_API_KEY" ] || exit 3\nprintf '%s' '${renewed}' > ${home}/.claude/.credentials.json\n`);
        GLib.spawn_command_line_sync(`chmod +x ${cli}`);
        GLib.setenv('ANTHROPIC_API_KEY', 'not-for-the-cli', true);
        p = mk({claude: `${base}/claude/auth`}, {cliCandidates: [cli]});
        await p.poll('claude', 2, true);
        check('claude reader: Claude Code renews its own sign-in, then it reads', p.states.claude.reading?.weekly.used === 61, JSON.stringify(p.states.claude.error));
        GLib.unsetenv('ANTHROPIC_API_KEY');
        cred('claude-test-token-refused');
        p = mk({claude: `${base}/claude/auth`}, {cliCandidates: [cli]});
        await p.poll('claude', 2, true);
        check('claude reader: a 401 also asks Claude Code to renew', p.states.claude.reading?.weekly.used === 61, JSON.stringify(p.states.claude.error));

        // Codex
        p = mk({codex: `${base}/codex/ok`});
        await p.poll('codex', 2, true);
        check('codex reader: no Codex folder -> left out of the pill', p.states.codex.present === false);
        write(home, '.codex/auth.json', JSON.stringify({auth_mode: 'chatgpt', tokens: {access_token: 'codex-test-token-1', account_id: 'acct-test-1'}}));
        let alerts = [];
        p = mk({codex: `${base}/codex/ok`}, {onAlert: (t, b) => alerts.push(`${t} | ${b}`)});
        await p.poll('codex', 2, true);
        s = p.states.codex;
        check('codex reader: a live reading', s.present && s.reading?.weekly.used === 80 && s.reading.session.used === 30 && s.reading.plan === 'plus', JSON.stringify(s.error));
        check('codex reader: the Windows collector headers', requests().includes('GET /codex/ok Authorization=Bearer codex-test-token-1 anthropic-beta=None chatgpt-account-id=acct-test-1'), requests());
        check('codex reader: the 75% alert', alerts.length === 1 && alerts[0].startsWith('Codex: 80% of the week used | Resets '), alerts.join());
        await p.poll('codex', 2, true);
        check('codex reader: the alert fires once', alerts.length === 1);
        p = mk({codex: `${base}/codex/ok`}, {alertsOn: () => false, dataDir: `${home}/data2`, onAlert: (t, b) => alerts.push(`${t} | ${b}`)});
        await p.poll('codex', 2, true);
        check('codex reader: no alert when alerts are off', alerts.length === 1);
        write(home, '.codex/auth.json', JSON.stringify({auth_mode: 'apikey'}));
        p = mk({codex: `${base}/codex/ok`});
        await p.poll('codex', 2, true);
        check('codex reader: an API-key sign-in has no limits', p.states.codex.error?.code === 'auth_mode' && p.states.codex.error.signIn);
        write(home, '.codex/sessions/2030/11/12/rollout-2030-11-12T10-00-00-old.jsonl', `${line.replace('"used_percent":44', '"used_percent":33').replace(/"timestamp":"[^"]+"/, `"timestamp":"${new Date((NOW - 7200) * 1000).toISOString()}"`)}\n`);
        write(home, '.codex/sessions/2030/11/12/rollout-2030-11-12T11-00-00-new.jsonl', `{"type":"session_meta"}\n${line}\n{"timestamp":"x","payload":{"rate_limits":`);
        p = mk({codex: `${base}/codex/ok`});
        await p.poll('codex', 2, true);
        s = p.states.codex;
        check('codex reader: without a sign-in, the newest session-log limits', s.reading?.weekly.used === 44 && s.source === 'session_log' && s.error === null, JSON.stringify(s));

        // Antigravity
        p = mk({});
        await p.poll('antigravity', 2, true);
        check('antigravity reader: no Antigravity folder -> left out of the pill', p.states.antigravity.present === false);
        write(home, '.gemini/antigravity/daemon/hub_1.json', JSON.stringify({httpPort: port, csrfToken: 'agy-test-csrf-token'}));
        GLib.usleep(1100000);
        write(home, '.gemini/antigravity/daemon/hub_2.json', JSON.stringify({httpPort: 1, csrfToken: 'agy-stale-csrf-token'}));
        write(home, '.gemini/antigravity/daemon/hub_3.json', '{"httpPort": "nope"');
        p = mk({}, {antigravityHost: '127.0.0.1'});
        await p.poll('antigravity', 2, true);
        s = p.states.antigravity;
        check('antigravity reader: an old hub file that answers is used', s.reading?.weekly.used === 40 && s.reading.scoped.length === 2, JSON.stringify(s.error));
        check('antigravity reader: the CSRF header goes to 127.0.0.1 only', requests().includes(`POST ${M.TOOLS && U.URLS.antigravityPath} `) && requests().includes('X-Codeium-Csrf-Token=agy-test-csrf-token Connect-Protocol-Version=1'), requests());
        rmrf(`${home}/.gemini/antigravity/daemon/hub_1.json`);
        await p.poll('antigravity', 2, true);
        check('antigravity reader: closed -> keeps the last reading, says to open it',
            p.states.antigravity.error?.code === 'antigravity_closed' && p.states.antigravity.reading?.weekly.used === 40);
        const data = (U.readText(`${home}/data/history.json`) ?? '') + (U.readText(`${home}/data/alerts.json`) ?? '');
        check('no token, account or CSRF value in the saved files', !/test-token|acct-test|csrf/.test(data));
        p.destroy();
    } finally {
        proc.force_exit();
        rmrf(home);
    }
}

// ---------------------------------------------------------------- render PNGs with the real drawing code
function renders(out) {
    GLib.mkdir_with_parents(out, 0o755);
    const sess = win(22, 'session', 2 * 3600);
    const normal = {
        claude: live({...c, weekly: win(39, 'weekly', 3 * 86400 + 5 * 3600, 'seven_day'), session: sess, plan: 'max'}),
        codex: live({...codex, weekly: win(54, 'weekly', 2 * 86400), session: win(12, 'session', 3600)}),
        antigravity: live({...ag, weekly: win(18, 'weekly', 5 * 86400), session: win(5, 'session', 4000)}),
    };
    const hot = {
        claude: live({...c, weekly: win(93, 'weekly', 86400, 'seven_day'), session: win(40, 'session', 3600)}),
        codex: live({...codex, weekly: win(78, 'weekly', 2 * 86400), session: win(12, 'session', 3600)}),
        antigravity: {...live(null), error: U.antigravityError({code: 'antigravity_closed'})},
    };
    const unknown = {claude: {...live(null), error: U.claudeError({code: 'auth_missing'})}, codex: M.emptyState(), antigravity: M.emptyState()};
    const history = {'claude:seven_day': [{t: NOW - 4 * 3600, u: 36, r: normal.claude.reading.weekly.resetsAt}]};
    for (const [name, states] of Object.entries({normal, hot, unknown})) {
        for (const scale of [1, 2]) {
            const cl = M.buildCells(states, NOW);
            const sz = R.pillSize(cl, scale);
            const surf = new Cairo.ImageSurface(Cairo.Format.ARGB32, sz.w + 40 * scale, Math.ceil(40 * scale));
            const cr = new Cairo.Context(surf);
            cr.setSourceRGB(0.11, 0.11, 0.11);   // GNOME top bar
            cr.paint();
            cr.translate(20 * scale, (40 * scale - sz.h) / 2);
            cr.scale(scale, scale);
            R.drawPill(cr, cl, M.PALETTES.dark);
            cr.$dispose();
            surf.writeToPNG(`${out}/gnome-pill-${name}-${scale * 100}.png`);
        }
        for (const theme of ['dark', 'light']) {
            const pal = M.PALETTES[theme];
            const cards = [['summary', M.summaryRows(states, history, NOW, {palette: pal}), {title: 'AI usage this week', status: name === 'unknown' ? 'Not up to date' : 'Live'}]];
            for (const t of M.TOOLS) {
                cards.push([t.key, M.detailRows(t.key, states[t.key], history, NOW, {palette: pal}),
                    {title: `${t.name} usage`, accent: t.accent, status: states[t.key].reading?.plan ? `${states[t.key].reading.plan[0].toUpperCase()}${states[t.key].reading.plan.slice(1)} plan` : '', footer: M.detailFooter(states[t.key], NOW)}]);
            }
            for (const [card, rows, opts] of cards) {
                const cs = R.cardSize(rows, {footer: !!opts.footer});
                const surf = new Cairo.ImageSurface(Cairo.Format.ARGB32, cs.w + 24, cs.h + 24);
                const cr = new Cairo.Context(surf);
                if (theme === 'dark') cr.setSourceRGB(0.14, 0.14, 0.16);
                else cr.setSourceRGB(0.96, 0.96, 0.97);
                cr.paint();
                cr.translate(12, 12);
                R.drawCard(cr, rows, pal, opts);
                cr.$dispose();
                surf.writeToPNG(`${out}/gnome-${card}-${theme}-${name}.png`);
            }
        }
    }
    check('render: PNGs written', GLib.file_test(`${out}/gnome-pill-normal-200.png`, GLib.FileTest.EXISTS) && GLib.file_test(`${out}/gnome-claude-light-normal.png`, GLib.FileTest.EXISTS));
}

const loop = new GLib.MainLoop(null, false);
readers().catch(e => check('readers ran without an exception', false, `${e}\n${e.stack}`)).finally(() => loop.quit());
loop.run();
renders(ARGV[0] || GLib.get_tmp_dir());
print(`${pass} passed, ${fail} failed`);
System.exit(fail ? 1 : 0);
