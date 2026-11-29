// AI Usage GNOME 42-44 test: converts the extension with linux/legacy/convert.js, then loads the legacy
// modules the way GNOME Shell 42 does (imports + a stub extensionUtils). Run: gjs linux/tests/legacy-test.js
const {GLib} = imports.gi;
const Cairo = imports.cairo;
const System = imports.system;

let pass = 0, fail = 0;
function check(name, ok, detail = '') {
    if (ok) pass++;
    else fail++;
    print(`${ok ? 'PASS' : 'FAIL'} legacy: ${name}${ok || !detail ? '' : `  -> ${detail}`}`);
}

const here = GLib.path_get_dirname(GLib.canonicalize_filename(System.programPath, null));
const linux = GLib.path_get_dirname(here);
const tmp = GLib.dir_make_tmp('aiusage-legacy-XXXXXX');
const [, , err, status] = GLib.spawn_sync(null, ['gjs', '-m', `${linux}/legacy/convert.js`,
    `${linux}/gnome-extension/aiusage@solarity-ai`, `${tmp}/aiext`], null, GLib.SpawnFlags.SEARCH_PATH, null);
check('convert.js succeeds', status === 0, new TextDecoder().decode(err));

GLib.mkdir_with_parents(`${tmp}/misc`, 0o755);
GLib.file_set_contents(`${tmp}/misc/extensionUtils.js`,
    "var getCurrentExtension = () => ({imports: imports.aiext, metadata: {uuid: 'aiusage@solarity-ai', 'version-name': '1.9.0'}});\n");
imports.searchPath.unshift(tmp);

const read = n => new TextDecoder().decode(GLib.file_get_contents(`${tmp}/aiext/${n}`)[1]);
for (const n of ['extension.js', 'model.js', 'render.js', 'usage.js']) {
    const src = read(n);
    let parsed = true;
    try {
        Reflect.parse(src);
    } catch (e) {
        parsed = `${e}`;
    }
    check(`${n} parses as a classic script`, parsed === true, parsed);
    check(`${n} has no import/export left`, !/^\s*(import|export)\b/m.test(src));
}
check('extension.js defines init()', /^function init\(\) \{\n {4}return new \w+\(\);\n\}$/m.test(read('extension.js')));
check('extension.js reads the version from Me.metadata', read('extension.js').includes("Me.metadata['version-name']"));
const meta = JSON.parse(read('metadata.json'));
check('metadata lists shells 42-44', JSON.stringify(meta['shell-version']) === '["42","43","44"]', JSON.stringify(meta['shell-version']));

const M = imports.aiext.model, R = imports.aiext.render, U = imports.aiext.usage;
const now = Date.now() / 1000;
const st = {claude: Object.assign(M.emptyState(), {present: true, source: 'live',
    reading: {weekly: {id: 'seven_day', name: '', kind: 'weekly', used: 61, windowSeconds: M.WEEK, resetsAt: now + 86400}, session: null, scoped: [], extra: null, plan: null, fetchedAt: now}})};
const cells = M.buildCells(st, now);
check('model exports work', cells.length === 1 && M.accessibleText(cells).startsWith('Claude 61% of the week used'), M.accessibleText(cells));
const ps = R.pillSize(cells);
const surf = new Cairo.ImageSurface(Cairo.Format.ARGB32, Math.ceil(ps.w), Math.ceil(ps.h));
const cr = new Cairo.Context(surf);
let drawn = true;
try {
    R.drawPill(cr, cells, M.PALETTES.dark);
} catch (e) {
    drawn = `${e}`;
}
cr.$dispose();
check('render draws the pill', drawn === true, drawn);
check('usage exports work on this GLib', typeof U.Poller === 'function' && typeof U.Http === 'function' && U.listDir('/proc').length > 0);
const http = new U.Http();
check('the HTTP client starts on this libsoup', !!http);
http.destroy();

print(`${pass} passed, ${fail} failed`);
System.exit(fail ? 1 : 0);
