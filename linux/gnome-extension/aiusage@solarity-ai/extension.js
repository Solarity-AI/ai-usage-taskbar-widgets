// AI Usage - GNOME Shell 45+ top-bar pill: weekly Claude, Codex and Antigravity usage, with a details card.
import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import St from 'gi://St';
import Clutter from 'gi://Clutter';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {PALETTES, TOOLS, REFRESH_CHOICES, buildCells, accessibleText, summaryRows, detailRows, detailFooter, isStale, normalizeSettings} from './model.js';
import {PILL, pillSize, drawPill, cardSize, drawCard} from './render.js';
import {Poller, readJSON, writeJSON} from './usage.js';

const CONFIG_DIR = GLib.build_filenamev([GLib.get_user_config_dir(), 'aiusage']);
const CONFIG_FILE = GLib.build_filenamev([CONFIG_DIR, 'settings.json']);
const nowS = () => Date.now() / 1000;

const AiUsageIndicator = GObject.registerClass(
class AiUsageIndicator extends PanelMenu.Button {
    _init(version) {
        super._init(0.5, 'AI Usage');
        this._version = version;
        this._settings = normalizeSettings(readJSON(CONFIG_FILE));
        this._poller = new Poller({
            version, dataDir: CONFIG_DIR,
            alertsOn: () => this._settings.alertsOn,
            onAlert: (title, body) => Main.notify(title, body),
        });
        this._hover = false;

        this._pill = new St.DrawingArea({y_align: Clutter.ActorAlign.CENTER, style_class: 'aiusage-pill'});
        this._pill.connect('repaint', area => this._paintPill(area));
        this.add_child(this._pill);
        this.connect('notify::hover', () => {
            this._hover = this.hover;
            this._pill.queue_repaint();
        });

        // Closed: 1 row per tool with its verdict. Each tool's submenu opens the full card the macOS menu shows.
        this.menu.box.add_style_class_name('aiusage-menu');
        this._summary = this._cardItem(area => this._paintSummary(area));
        this.menu.addMenuItem(this._summary.item);
        this._details = {};
        for (const t of TOOLS) {
            const sub = new PopupMenu.PopupSubMenuMenuItem(`${t.name} details`);
            const card = this._cardItem(area => this._paintDetail(area, t));
            sub.menu.addMenuItem(card.item);
            sub.menu.addAction(`Open ${t.name} usage page`, () => this._open(t.url));
            this.menu.addMenuItem(sub);
            this._details[t.key] = {sub, card};
        }
        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this.menu.addAction('Refresh now', () => this._poll(true));
        this._addRefreshChoice();
        const alerts = new PopupMenu.PopupSwitchMenuItem('Alerts at 75% and 90% used', this._settings.alertsOn);
        alerts.connect('toggled', (_item, on) => {
            this._settings.alertsOn = on;
            this._save();
        });
        this.menu.addMenuItem(alerts);
        this.menu.addAction('Open data folder', () => {
            GLib.mkdir_with_parents(CONFIG_DIR, 0o700);
            this._open(Gio.File.new_for_path(CONFIG_DIR).get_uri());
        });
        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        const about = new PopupMenu.PopupMenuItem(`AI usage widget ${version} for GNOME`, {reactive: false, can_focus: false});
        this.menu.addMenuItem(about);
        this.menu.connect('open-state-changed', (_m, open) => {
            if (open) this._refreshView();
        });

        this._themeCtx = St.ThemeContext.get_for_stage(global.stage);
        this._scaleId = this._themeCtx.connect('notify::scale-factor', () => this._refreshView());
        this._iface = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this._ifaceId = this._iface.connect('changed::color-scheme', () => this._refreshView());
        this._refreshView();
        this._poll(true);
        this._restartTimer();
    }

    _cardItem(paint) {
        const item = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false, style_class: 'aiusage-card-item'});
        const area = new St.DrawingArea();
        area.connect('repaint', a => paint(a));
        item.add_child(area);
        return {item, area};
    }

    _addRefreshChoice() {
        const sub = new PopupMenu.PopupSubMenuMenuItem('Refresh every');
        const items = REFRESH_CHOICES.map(m => {
            const it = new PopupMenu.PopupMenuItem(`${m} min`);
            it.connect('activate', () => {
                this._settings.refreshMinutes = m;
                this._save();
                items.forEach(([v, i]) => i.setOrnament(v === m ? PopupMenu.Ornament.CHECK : PopupMenu.Ornament.NONE));
                this._restartTimer();
            });
            it.setOrnament(this._settings.refreshMinutes === m ? PopupMenu.Ornament.CHECK : PopupMenu.Ornament.NONE);
            sub.menu.addMenuItem(it);
            return [m, it];
        });
        this.menu.addMenuItem(sub);
    }

    _save() {
        writeJSON(CONFIG_FILE, this._settings);
    }

    _open(uri) {
        try {
            Gio.AppInfo.launch_default_for_uri(uri, null);
        } catch (e) {
            console.warn(`AI Usage: could not open ${uri}: ${e.message}`);
        }
    }

    get _sf() {
        return this._themeCtx.scale_factor || 1;
    }

    get _palette() {
        return this._iface.get_string('color-scheme') === 'prefer-light' ? PALETTES.light : PALETTES.dark;
    }

    _setSize(actor, w, h) {
        if (actor.width !== w || actor.height !== h) actor.set_size(w, h);
    }

    _pillScale() {
        // Fit the 34-DIP design into the panel, leaving 3 DIP above and below.
        const panelH = Main.panel.height / this._sf;
        return Math.min(1, Math.max(0.6, (panelH - 6) / PILL.h)) * this._sf;
    }

    _cells() {
        return buildCells(this._poller.states, nowS(), {palette: PALETTES.dark});
    }

    _opts() {
        return {palette: this._palette, refreshMinutes: this._settings.refreshMinutes};
    }

    _refreshView() {
        const now = nowS(), sf = this._sf, cells = this._cells();
        const ps = pillSize(cells, this._pillScale());
        this._setSize(this._pill, ps.w, ps.h);
        this.accessible_name = accessibleText(cells);
        this._pill.queue_repaint();
        const cs = cardSize(summaryRows(this._poller.states, this._poller.history, now, this._opts()), {footer: false});
        this._setSize(this._summary.area, Math.ceil(cs.w * sf), Math.ceil(cs.h * sf));
        this._summary.area.queue_repaint();
        for (const t of TOOLS) {
            const st = this._poller.states[t.key];
            const rows = detailRows(t.key, st, this._poller.history, now, this._opts());
            const ds = cardSize(rows, {footer: !!detailFooter(st, now, this._settings.refreshMinutes)});
            const d = this._details[t.key];
            this._setSize(d.card.area, Math.ceil(ds.w * sf), Math.ceil(ds.h * sf));
            d.card.area.queue_repaint();
        }
    }

    _paintPill(area) {
        const cr = area.get_context();
        const sc = this._pillScale();
        cr.scale(sc, sc);
        drawPill(cr, this._cells(), PALETTES.dark, this._hover);
        cr.$dispose();
    }

    _paintSummary(area) {
        const cr = area.get_context();
        cr.scale(this._sf, this._sf);
        const now = nowS();
        const live = TOOLS.some(t => this._poller.states[t.key].reading && !isStale(this._poller.states[t.key], now, this._settings.refreshMinutes));
        drawCard(cr, summaryRows(this._poller.states, this._poller.history, now, this._opts()), this._palette,
            {title: 'AI usage this week', status: live ? 'Live' : 'Not up to date'});
        cr.$dispose();
    }

    _paintDetail(area, t) {
        const cr = area.get_context();
        cr.scale(this._sf, this._sf);
        const now = nowS(), st = this._poller.states[t.key];
        drawCard(cr, detailRows(t.key, st, this._poller.history, now, this._opts()), this._palette,
            {title: `${t.name} usage`, accent: t.accent, status: st.reading?.plan ? `${st.reading.plan[0].toUpperCase()}${st.reading.plan.slice(1)} plan` : '',
                footer: detailFooter(st, now, this._settings.refreshMinutes)});
        cr.$dispose();
    }

    async _poll(force) {
        await this._poller.pollAll(this._settings.refreshMinutes, force);
        if (this._poller) this._refreshView();
    }

    // A 30-second tick: each tool is read when its own refresh interval or back-off is due.
    _restartTimer() {
        if (this._timer) GLib.source_remove(this._timer);
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_LOW, 30, () => {
            this._poll(false);
            return GLib.SOURCE_CONTINUE;
        });
    }

    destroy() {
        if (this._timer) GLib.source_remove(this._timer);
        this._timer = 0;
        if (this._scaleId) this._themeCtx.disconnect(this._scaleId);
        if (this._ifaceId) this._iface.disconnect(this._ifaceId);
        this._poller?.destroy();
        this._poller = null;
        super.destroy();
    }
});

export default class AiUsageExtension extends Extension {
    enable() {
        this._indicator = new AiUsageIndicator(this.metadata['version-name'] ?? `${this.metadata.version}`);
        Main.panel.addToStatusArea(this.uuid, this._indicator, 0, 'right');
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
