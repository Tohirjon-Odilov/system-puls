// Paneldagi yozuv va ochiladigan menyu.
import Clutter from 'gi://Clutter';
import GObject from 'gi://GObject';
import Pango from 'gi://Pango';
import St from 'gi://St';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {fmtBytes, fmtPair, fmtRate, fmtIdle, keepReason, filterPorts, MIB} from './core.js';

const HISTORY = 60;
const MAX_ROWS = 8;
const VERTICAL = Clutter.Orientation.VERTICAL;
const CENTER = Clutter.ActorAlign.CENTER;

const MODES = [['off', "O'chiq"], ['suggest', 'Taklif'], ['auto', 'Avtomatik']];
const MODE_HINTS = {
    off: "RAM to'lsa ham hech narsa qilinmaydi",
    suggest: "RAM to'lsa, nimani yopish mumkinligini so'raydi",
    auto: "RAM to'lsa, ogohlantirib o'zi yopadi",
};
const REASONS = {
    protected: 'himoyalangan',
    visible: 'hozir ochiq turibdi',
    audio: "ovoz yoki mikrofon ishlayapti",
    busy: 'fonda ishlayapti',
};

// Rang o'rniga shaffoflik: yorug' va qorong'i mavzuda birdek o'qiladi.
const DIM = 180;

const level = (value, warn, crit) =>
    (value >= crit ? 'puls-crit' : value >= warn ? 'puls-warn' : '');

function setLevel(actor, name) {
    for (const c of ['puls-warn', 'puls-crit'])
        c === name ? actor.add_style_class_name(c) : actor.remove_style_class_name(c);
}

/** Tarix grafigi (points > 1) yoki to'lish chizig'i. */
const Meter = GObject.registerClass(
class PulsMeter extends St.DrawingArea {
    _init(kind) {
        super._init({style_class: `puls-${kind}`, x_expand: true});
        this._kind = kind;
        this._values = [];
    }

    push(value) {
        this._values.push(value);
        if (this._values.length > (this._kind === 'graph' ? HISTORY : 1))
            this._values.shift();
        this.queue_repaint();
    }

    vfunc_repaint() {
        const cr = this.get_context();
        const [w, h] = this.get_surface_size();
        const c = this.get_theme_node().get_foreground_color();
        const paint = a => cr.setSourceRGBA(c.red / 255, c.green / 255, c.blue / 255, a);
        if (this._kind === 'graph')
            this._drawGraph(cr, w, h, paint);
        else
            this._drawBar(cr, w, h, paint);
        cr.$dispose();
    }

    _drawGraph(cr, w, h, paint) {
        const n = this._values.length;
        const step = w / (HISTORY - 1);
        const y = v => h - 1 - (h - 2) * v / 100;
        paint(0.2);
        cr.rectangle(0, h - 1, w, 1);
        cr.fill();
        if (n < 2)
            return;
        const x0 = w - (n - 1) * step;
        const trace = () => this._values.forEach((v, i) => cr.lineTo(x0 + i * step, y(v)));
        cr.moveTo(x0, h);
        trace();
        cr.lineTo(w, h);
        cr.closePath();
        paint(0.18);
        cr.fill();
        trace();
        paint(1);
        cr.setLineWidth(1.5);
        cr.stroke();
    }

    _drawBar(cr, w, h, paint) {
        const r = h / 2;
        const pill = width => {
            cr.newPath();
            cr.arc(r, r, r, Math.PI / 2, Math.PI * 1.5);
            cr.arc(Math.max(r, width - r), r, r, Math.PI * 1.5, Math.PI / 2);
            cr.closePath();
            cr.fill();
        };
        paint(0.2);
        pill(w);
        if (this._values[0] > 0) {
            paint(1);
            pill(w * this._values[0] / 100);
        }
    }
});

const Tile = GObject.registerClass(
class PulsTile extends St.BoxLayout {
    _init(title, kind) {
        super._init({style_class: 'puls-tile', orientation: VERTICAL, x_expand: true});
        const head = new St.BoxLayout({x_expand: true});
        head.add_child(new St.Label({text: title, style_class: 'puls-dim', opacity: DIM, x_expand: true}));
        this._value = new St.Label({style_class: 'puls-value'});
        head.add_child(this._value);
        this.add_child(head);
        this._meter = new Meter(kind);
        this.add_child(this._meter);
    }

    set(text, percent, levelName = '') {
        this._value.text = text;
        this._meter.push(percent);
        setLevel(this._value, levelName);
        setLevel(this._meter, levelName);
    }
});

const AppRow = GObject.registerClass(
class PulsAppRow extends PopupMenu.PopupBaseMenuItem {
    _init(group, guard, onChange) {
        super._init({style_class: 'puls-app'});
        this._guard = guard;
        this._onChange = onChange;
        this.closing = false;

        this.add_child(group.apps[0].create_icon_texture(28));
        const text = new St.BoxLayout({orientation: VERTICAL, x_expand: true, y_align: CENTER});
        this._name = new St.Label({text: group.name, style_class: 'puls-name'});
        this._name.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        this._sub = new St.Label({style_class: 'puls-dim', opacity: DIM});
        this._sub.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        text.add_child(this._name);
        text.add_child(this._sub);
        this.add_child(text);

        this._mem = new St.Label({style_class: 'puls-value', y_align: CENTER});
        this.add_child(this._mem);
        this._lock = this._button(() => {
            this._guard.setProtected(this._group, !this._group.protected);
            this._onChange();
        });
        this._close = this._button(() => {
            this.closing = true;
            this.update(this._group);
            this._guard.close([this._group])
                .catch(e => console.error(`Puls: ${e.message}`));
        });
        this._close.child.icon_name = 'window-close-symbolic';
        this._close.accessible_name = `${group.name} ilovasini yopish`;

        this.connect('activate', () => this._group.apps[0].activate());
        this.update(group);
    }

    _button(fn) {
        const button = new St.Button({
            style_class: 'puls-icon-button', can_focus: true, y_align: CENTER,
            child: new St.Icon({icon_size: 16}),
        });
        button.connect('clicked', fn);
        this.add_child(button);
        return button;
    }

    update(group) {
        this._group = group;
        const reason = keepReason(group, this._guard.options());
        this._mem.text = fmtBytes(group.anon);
        const swap = group.swap > 50 * MIB ? `, swapda ${fmtBytes(group.swap)}` : '';
        this._sub.text = this.closing
            ? 'yopilmoqda…'
            : (REASONS[reason] ?? fmtIdle(group.idleMs)) + swap;
        this._lock.child.icon_name = group.protected
            ? 'changes-prevent-symbolic' : 'changes-allow-symbolic';
        this._lock.accessible_name = group.protected
            ? `${group.name}: himoyani olib tashlash` : `${group.name}: yopishdan himoyalash`;
        this._lock.opacity = group.protected ? 255 : 130;
        const canClose = !group.protected && !this.closing;
        this._close.reactive = canClose;
        this._close.can_focus = canClose;
        this._close.opacity = canClose ? 255 : 60;
    }
});

const PortRow = GObject.registerClass(
class PulsPortRow extends St.BoxLayout {
    _init(item, onStop) {
        super._init({style_class: 'puls-port-row', x_expand: true, reactive: true, track_hover: true});
        this._onStop = onStop;

        this._badge = new St.Label({style_class: 'puls-port-badge', y_align: CENTER});
        this.add_child(this._badge);

        const text = new St.BoxLayout({orientation: VERTICAL, x_expand: true, y_align: CENTER});
        this._title = new St.Label({style_class: 'puls-name'});
        this._title.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        this._sub = new St.Label({style_class: 'puls-dim', opacity: DIM});
        this._sub.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        text.add_child(this._title);
        text.add_child(this._sub);
        this.add_child(text);

        this._stop = new St.Button({
            style_class: 'puls-icon-button',
            can_focus: true,
            y_align: CENTER,
            child: new St.Icon({icon_name: 'window-close-symbolic', icon_size: 16}),
        });
        this._stop.connect('clicked', () => {
            if (this._item?.canStop)
                this._onStop(this._item);
        });
        this.add_child(this._stop);

        this.update(item, false);
    }

    update(item, stopping) {
        this._item = item;
        this._badge.text = `:${item.port}`;
        this._title.text = item.project ? `${item.name} · ${item.project}` : item.name;

        if (stopping) {
            this._sub.text = "to'xtatilmoqda…";
        } else if (item.kind === 'docker') {
            const arrow = item.targetPort && item.targetPort !== item.port ? ` → ${item.targetPort}` : '';
            this._sub.text = `Docker · ${item.image}${arrow} · ${item.host}`;
        } else if (item.kind === 'process') {
            const mem = item.ram >= MIB ? ` · ${fmtBytes(item.ram)}` : '';
            const prot = item.protected ? ' · himoyalangan' : '';
            this._sub.text = `${item.host} · PID ${item.pid}${mem}${prot}`;
        } else {
            this._sub.text = `${item.host} · tizim xizmati`;
        }

        const enabled = item.canStop && !stopping;
        this._stop.reactive = enabled;
        this._stop.can_focus = enabled;
        this._stop.opacity = enabled ? 255 : 55;
        this._stop.accessible_name = `Port :${item.port} (${item.name}) to'xtatish`;
    }
});

export const Indicator = GObject.registerClass(
class PulsIndicator extends PanelMenu.Button {
    _init({settings, tracker, ports, guard, openPreferences, onOpen}) {
        super._init(0.5, 'Puls');
        this._settings = settings;
        this._tracker = tracker;
        this._ports = ports;
        this._guard = guard;
        this._rows = new Map();
        this._portRows = new Map();
        this._stoppingPorts = new Set();
        this._tab = 'apps';
        this._showAllPorts = false;

        this._box = new St.BoxLayout({style_class: 'puls-panel', y_align: CENTER});
        this.add_child(this._box);
        this._buildPanel();
        this._buildMenu(openPreferences);

        settings.connectObject(
            'changed', (_s, key) => {
                if (key.startsWith('show-'))
                    this._buildPanel();
                else if (key === 'mode')
                    this._syncMode();
                else {
                    this.refreshApps();
                    this.refreshPorts();
                }
            }, this);
        this.menu.connect('open-state-changed', (_m, open) => {
            if (!open)
                return;
            // Tartib faqat ochilganda belgilanadi: ro'yxat sakrab, noto'g'ri ilova
            // bosilib ketmasligi uchun.
            this._clearRows();
            this.refreshApps();
            this.refreshPorts();
            onOpen();
        });
        this.connect('destroy', () => settings.disconnectObject(this));
    }

    _buildPanel() {
        this._box.destroy_all_children();
        this._cells = {};
        const captions = {net: null, cpu: 'CPU', temp: null, ram: 'RAM', swap: 'Swap', disk: 'Disk'};
        for (const [key, caption] of Object.entries(captions)) {
            if (!this._settings.get_boolean(`show-${key}`))
                continue;
            const cell = new St.BoxLayout({style_class: 'puls-cell'});
            if (caption) {
                cell.add_child(new St.Label({
                    text: caption, style_class: 'puls-caption', opacity: DIM, y_align: CENTER,
                }));
            }
            const label = new St.Label({style_class: `puls-num puls-num-${key}`, y_align: CENTER});
            cell.add_child(label);
            this._box.add_child(cell);
            this._cells[key] = label;
        }
        if (!Object.keys(this._cells).length) {
            this._box.add_child(new St.Icon({
                icon_name: 'utilities-system-monitor-symbolic', style_class: 'system-status-icon',
            }));
        }
        if (this._metrics)
            this._updatePanel(this._metrics);
    }

    _buildMenu(openPreferences) {
        this.menu.box.add_style_class_name('puls-menu');

        const stats = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        const grid = new St.BoxLayout({orientation: VERTICAL, x_expand: true, style_class: 'puls-grid'});
        const line = (...tiles) => {
            const box = new St.BoxLayout({x_expand: true, style_class: 'puls-line'});
            box.layout_manager.homogeneous = true;
            tiles.forEach(t => box.add_child(t));
            grid.add_child(box);
        };
        this._tiles = {
            cpu: new Tile('CPU', 'graph'), ram: new Tile('RAM', 'graph'),
            swap: new Tile('Swap', 'bar'), disk: new Tile('Disk', 'bar'),
        };
        line(this._tiles.cpu, this._tiles.ram);
        line(this._tiles.swap, this._tiles.disk);
        this._net = new St.Label({style_class: 'puls-dim puls-net', opacity: DIM});
        grid.add_child(this._net);
        stats.add_child(grid);
        // Faqat bosilmaydi, lekin o'chirilgandek xira ko'rinmasligi kerak.
        stats.remove_style_pseudo_class('insensitive');
        this.menu.addMenuItem(stats);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());

        // ---- Bo'limlar (Ilovalar | Portlar) ----
        const tabItem = new PopupMenu.PopupBaseMenuItem({
            activate: false, reactive: false, can_focus: false,
        });
        const tabRow = new St.BoxLayout({x_expand: true, style_class: 'puls-tabs'});
        tabRow.layout_manager.homogeneous = true;
        this._tabAppsBtn = new St.Button({
            label: 'Ilovalar', style_class: 'puls-mode', can_focus: true, x_expand: true,
        });
        this._tabPortsBtn = new St.Button({
            label: 'Portlar', style_class: 'puls-mode', can_focus: true, x_expand: true,
        });
        this._tabAppsBtn.connect('clicked', () => this._setTab('apps'));
        this._tabPortsBtn.connect('clicked', () => this._setTab('ports'));
        tabRow.add_child(this._tabAppsBtn);
        tabRow.add_child(this._tabPortsBtn);
        tabItem.add_child(tabRow);
        tabItem.remove_style_pseudo_class('insensitive');
        this.menu.addMenuItem(tabItem);

        // ---- 1-bo'lim: Ilovalar ----
        this._appsTab = new PopupMenu.PopupMenuSection();
        this.menu.addMenuItem(this._appsTab);

        this._appSection = new PopupMenu.PopupMenuSection();
        this._appsTab.addMenuItem(this._appSection);
        this._empty = new PopupMenu.PopupMenuItem("Hisoblanmoqda…", {reactive: false});
        this._appsTab.addMenuItem(this._empty);
        this._closeAll = new PopupMenu.PopupMenuItem('');
        this._closeAll.connect('activate', () => {
            const list = this._closeList ?? [];
            if (list.length)
                this._guard.close(list).catch(e => console.error(`Puls: ${e.message}`));
        });
        this._appsTab.addMenuItem(this._closeAll);

        this._appsTab.addMenuItem(new PopupMenu.PopupSeparatorMenuItem("RAM to'lganda"));
        const modeItem = new PopupMenu.PopupBaseMenuItem({
            activate: false, reactive: false, can_focus: false,
        });
        const modeBox = new St.BoxLayout({orientation: VERTICAL, x_expand: true, style_class: 'puls-modes'});
        const buttons = new St.BoxLayout({x_expand: true, style_class: 'puls-mode-row'});
        buttons.layout_manager.homogeneous = true;
        this._modeButtons = new Map(MODES.map(([mode, label]) => {
            const b = new St.Button({
                label, style_class: 'puls-mode', can_focus: true, x_expand: true,
            });
            b.connect('clicked', () => this._settings.set_string('mode', mode));
            buttons.add_child(b);
            return [mode, b];
        }));
        this._modeHint = new St.Label({style_class: 'puls-dim', opacity: DIM});
        modeBox.add_child(buttons);
        modeBox.add_child(this._modeHint);
        modeItem.add_child(modeBox);
        modeItem.remove_style_pseudo_class('insensitive');
        this._appsTab.addMenuItem(modeItem);
        this._syncMode();

        // ---- 2-bo'lim: Portlar ----
        this._portsTab = new PopupMenu.PopupMenuSection();
        this.menu.addMenuItem(this._portsTab);

        const toolbarItem = new PopupMenu.PopupBaseMenuItem({
            activate: false, reactive: false, can_focus: false,
        });
        const toolbar = new St.BoxLayout({x_expand: true, style_class: 'puls-port-toolbar'});
        this._portSearch = new St.Entry({
            hint_text: 'Port yoki nom (3000, node)…',
            style_class: 'puls-search',
            can_focus: true,
            reactive: true,
            x_expand: true,
        });
        const searchText = this._portSearch.get_clutter_text();
        searchText.connect('text-changed', () => this.refreshPorts());
        searchText.connect('key-press-event', (_actor, event) => {
            if (event.get_key_symbol() === Clutter.KEY_Escape && this._portSearch.text) {
                this._portSearch.text = '';
                return Clutter.EVENT_STOP;
            }
            return Clutter.EVENT_PROPAGATE;
        });

        this._portAllBtn = new St.Button({
            label: 'Barchasi',
            style_class: 'puls-mode puls-filter-btn',
            can_focus: true,
            y_align: CENTER,
        });
        this._portAllBtn.connect('clicked', () => {
            this._showAllPorts = !this._showAllPorts;
            this._showAllPorts
                ? this._portAllBtn.add_style_pseudo_class('checked')
                : this._portAllBtn.remove_style_pseudo_class('checked');
            this.refreshPorts();
        });
        toolbar.add_child(this._portSearch);
        toolbar.add_child(this._portAllBtn);
        toolbarItem.add_child(toolbar);
        toolbarItem.remove_style_pseudo_class('insensitive');
        this._portsTab.addMenuItem(toolbarItem);

        this._portListItem = new PopupMenu.PopupBaseMenuItem({
            activate: false, reactive: false, can_focus: false,
        });
        this._portBox = new St.BoxLayout({
            orientation: VERTICAL, x_expand: true, style_class: 'puls-port-list',
        });
        this._portScroll = new St.ScrollView({
            style_class: 'puls-port-scroll',
            hscrollbar_policy: St.PolicyType.NEVER,
            vscrollbar_policy: St.PolicyType.AUTOMATIC,
            overlay_scrollbars: true,
            x_expand: true,
            child: this._portBox,
        });
        this._portListItem.add_child(this._portScroll);
        this._portListItem.remove_style_pseudo_class('insensitive');
        this._portsTab.addMenuItem(this._portListItem);

        this._portEmpty = new PopupMenu.PopupMenuItem('Hisoblanmoqda…', {reactive: false});
        this._portsTab.addMenuItem(this._portEmpty);

        this._setTab('apps');

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this.menu.addAction('Sozlamalar', openPreferences);
    }

    _setTab(tab) {
        this._tab = tab;
        const isApps = tab === 'apps';
        isApps
            ? this._tabAppsBtn.add_style_pseudo_class('checked')
            : this._tabAppsBtn.remove_style_pseudo_class('checked');
        !isApps
            ? this._tabPortsBtn.add_style_pseudo_class('checked')
            : this._tabPortsBtn.remove_style_pseudo_class('checked');
        this._appsTab.actor.visible = isApps;
        this._portsTab.actor.visible = !isApps;
        if (!isApps)
            this.refreshPorts();
    }

    _syncMode() {
        const mode = this._settings.get_string('mode');
        for (const [key, b] of this._modeButtons) {
            key === mode
                ? b.add_style_pseudo_class('checked') : b.remove_style_pseudo_class('checked');
        }
        this._modeHint.text = MODE_HINTS[mode];
    }

    _levels(m) {
        const limit = this._settings.get_int('ram-threshold');
        const disk = this._settings.get_int('disk-warn');
        return {
            cpu: level(m.cpu, 80, 95),
            temp: level(m.temp ?? 0, 80, 92),
            ram: level(m.memPct, limit - 10, limit),
            disk: level(m.disk?.pct ?? 0, disk - 5, disk),
        };
    }

    _updatePanel(m) {
        const text = {
            net: `↑ ${fmtRate(m.tx)}  ↓ ${fmtRate(m.rx)}`,
            cpu: `${Math.round(m.cpu)}%`,
            temp: m.temp ? `${Math.round(m.temp)}°` : '–',
            ram: fmtPair(m.mem.used, m.mem.total),
            swap: fmtPair(m.mem.swapUsed, m.mem.swapTotal),
            disk: m.disk ? fmtPair(m.disk.used, m.disk.size) : '…',
        };
        const levels = this._levels(m);
        for (const [key, label] of Object.entries(this._cells)) {
            label.text = text[key];
            setLevel(label, levels[key] ?? '');
        }
    }

    setMetrics(m) {
        this._metrics = m;
        this._updatePanel(m);
        const levels = this._levels(m);
        const temp = m.temp ? `  ${Math.round(m.temp)}°C` : '';
        this._tiles.cpu.set(`${Math.round(m.cpu)}%${temp}`, m.cpu, levels.cpu || levels.temp);
        this._tiles.ram.set(fmtPair(m.mem.used, m.mem.total), m.memPct, levels.ram);
        this._tiles.swap.set(
            m.mem.swapTotal ? fmtPair(m.mem.swapUsed, m.mem.swapTotal) : "yo'q",
            m.mem.swapTotal ? 100 * m.mem.swapUsed / m.mem.swapTotal : 0);
        if (m.disk)
            this._tiles.disk.set(fmtPair(m.disk.used, m.disk.size), m.disk.pct, levels.disk);
        this._net.text = `Tarmoq   ↑ ${fmtRate(m.tx)}   ↓ ${fmtRate(m.rx)}`;
    }

    _clearRows() {
        this._rows.forEach(r => r.destroy());
        this._rows.clear();
    }

    refreshApps() {
        if (!this.menu.isOpen)
            return;
        const groups = this._tracker.groups;
        const byId = new Map(groups.map(g => [g.id, g]));
        for (const [id, row] of this._rows) {
            const g = byId.get(id);
            if (g) {
                row.update(g);
            } else {
                row.destroy();
                this._rows.delete(id);
            }
        }
        for (const g of groups) {
            if (this._rows.size >= MAX_ROWS)
                break;
            if (this._rows.has(g.id))
                continue;
            const row = new AppRow(g, this._guard, () => this.refreshApps());
            this._appSection.addMenuItem(row);
            this._rows.set(g.id, row);
        }
        this._empty.visible = !groups.length;

        const list = this._guard.candidates();
        this._closeList = list;
        this._closeAll.setSensitive(list.length > 0);
        this._closeAll.label.text = list.length
            ? `Ishlatilmayotgan ${list.length} ta ilovani yopish (≈${fmtBytes(list.reduce((a, g) => a + g.anon, 0))})`
            : "Hozir yopsa bo'ladigan ilova yo'q";
    }

    refreshPorts() {
        if (!this.menu.isOpen || !this._ports)
            return;

        const all = this._ports.ports;
        const primaryCount = all.filter(p => p.primary).length;
        this._tabPortsBtn.label = primaryCount > 0 ? `Portlar (${primaryCount})` : 'Portlar';
        this._portAllBtn.label = all.length > primaryCount ? `Barchasi (${all.length})` : 'Barchasi';

        const query = this._portSearch.text ?? '';
        const filtered = filterPorts(all, query, this._showAllPorts);
        const wanted = new Set(filtered.map(p => p.port));

        for (const [port, row] of this._portRows) {
            if (!wanted.has(port)) {
                row.destroy();
                this._portRows.delete(port);
            }
        }

        filtered.forEach((item, idx) => {
            const stopping = this._stoppingPorts.has(item.port);
            let row = this._portRows.get(item.port);
            if (!row) {
                row = new PortRow(item, target => this._stopPort(target));
                this._portBox.add_child(row);
                this._portRows.set(item.port, row);
            } else {
                row.update(item, stopping);
            }
            this._portBox.set_child_at_index(row, idx);
        });

        const hasRows = filtered.length > 0;
        this._portListItem.visible = hasRows;
        this._portEmpty.visible = !hasRows;
        if (!hasRows) {
            this._portEmpty.label.text = !this._ports.sampled
                ? 'Hisoblanmoqda…'
                : query.trim()
                    ? 'Mos port topilmadi'
                    : "Hozir ochiq dev/Docker portlar yo'q";
        }
    }

    _stopPort(item) {
        this._stoppingPorts.add(item.port);
        this.refreshPorts();
        this._ports.stop(item)
            .catch(e => console.error(`Puls: ${e.message}`))
            .finally(() => {
                this._stoppingPorts.delete(item.port);
                this.refreshPorts();
            });
    }
});
