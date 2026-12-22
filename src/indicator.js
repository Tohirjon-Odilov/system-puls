// Paneldagi yozuv va ochiladigan menyu.
import Clutter from 'gi://Clutter';
import GObject from 'gi://GObject';
import Pango from 'gi://Pango';
import St from 'gi://St';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {fmtBytes, fmtPair, fmtRate, fmtIdle, keepReason} from './core.js';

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
        const swap = group.swap > 50 * 1024 * 1024 ? `, swapda ${fmtBytes(group.swap)}` : '';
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

export const Indicator = GObject.registerClass(
class PulsIndicator extends PanelMenu.Button {
    _init({settings, tracker, guard, openPreferences, onOpen}) {
        super._init(0.5, 'Puls');
        this._settings = settings;
        this._tracker = tracker;
        this._guard = guard;
        this._rows = new Map();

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
                else
                    this.refreshApps();
            }, this);
        this.menu.connect('open-state-changed', (_m, open) => {
            if (!open)
                return;
            // Tartib faqat ochilganda belgilanadi: ro'yxat sakrab, noto'g'ri ilova
            // bosilib ketmasligi uchun.
            this._clearRows();
            this.refreshApps();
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

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem('Ochiq ilovalar'));
        this._appSection = new PopupMenu.PopupMenuSection();
        this.menu.addMenuItem(this._appSection);
        this._empty = new PopupMenu.PopupMenuItem("Hisoblanmoqda…", {reactive: false});
        this.menu.addMenuItem(this._empty);
        this._closeAll = new PopupMenu.PopupMenuItem('');
        this._closeAll.connect('activate', () => {
            const list = this._closeList ?? [];
            if (list.length)
                this._guard.close(list).catch(e => console.error(`Puls: ${e.message}`));
        });
        this.menu.addMenuItem(this._closeAll);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem("RAM to'lganda"));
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
        this.menu.addMenuItem(modeItem);
        this._syncMode();

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this.menu.addAction('Sozlamalar', openPreferences);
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
});
