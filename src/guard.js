// RAM himoyachisi: to'lib qolganda taklif qiladi yoki o'zi yopadi.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as MessageTray from 'resource:///org/gnome/shell/ui/messageTray.js';
import {Trigger, candidates, pickToFree, fmtBytes, fmtIdle, parseProcs, MIB} from './core.js';
import {now} from './apps.js';
import {read} from './metrics.js';

const MINUTE = 60000;
const CLOSE_CHECKS = 5;
const CLOSE_CHECK_SEC = 3;

const names = list => list.map(g => g.name).join(', ');
const sum = list => list.reduce((a, g) => a + g.anon, 0);

export class Guard {
    constructor(settings, tracker, metrics, openMenu) {
        this._settings = settings;
        this._tracker = tracker;
        this._metrics = metrics;
        this._openMenu = openMenu;
        this._trigger = new Trigger();
        this._sources = new Set();
        this._source = null;
        this._note = null;
        this._busy = false;
        this._diskWarned = false;
        this._dead = false;

        // Rejim o'zgarsa, kutilayotgan avtomatik yopish bekor bo'ladi.
        settings.connectObject('changed::mode', () => {
            this._cancelCountdown();
            this._trigger.quiet(0);
        }, this);
    }

    destroy() {
        this._dead = true;
        this._settings.disconnectObject(this);
        this._sources.forEach(id => GLib.Source.remove(id));
        this._sources.clear();
        this._source?.destroy();
        this._source = null;
    }

    options() {
        return {
            idleMs: this._settings.get_int('idle-minutes') * MINUTE,
            cpuLimit: this._settings.get_int('cpu-limit'),
            minBytes: this._settings.get_int('min-app-mb') * MIB,
        };
    }

    candidates() {
        return candidates(this._tracker.groups, this.options());
    }

    _isHigh(m) {
        return Trigger.isHigh(m.memPct, m.psi, this._settings.get_int('ram-threshold'));
    }

    /** Har bir o'lchovdan keyin chaqiriladi. */
    update(m) {
        this._checkDisk(m);
        this._last = m;
        const mode = this._settings.get_string('mode');
        if (mode === 'off' || this._busy || this._pending)
            return;
        if (!this._trigger.update(this._isHigh(m), now()))
            return;
        this._busy = true;
        this._act(mode, m)
            .catch(e => this._logError(e))
            .finally(() => (this._busy = false));
    }

    async _act(mode, m) {
        await this._tracker.sample();
        if (this._settings.get_string('mode') !== mode)
            return; // o'lchov davomida rejim almashtirildi
        const found = this.candidates();
        const cooldown = this._settings.get_int('cooldown-minutes') * MINUTE;
        this._trigger.quiet(now() + cooldown);

        if (!found.length) {
            const top = this._tracker.groups.slice(0, 3)
                .map(g => `${g.name} (${fmtBytes(g.anon)})`).join(', ');
            this._notify(`RAM ${Math.round(m.memPct)}% to'ldi`,
                `Yopsa bo'ladigan bo'sh turgan ilova topilmadi. Eng ko'p joy olganlari: ${top}`,
                {actions: [["Ro'yxatni ochish", this._openMenu]]});
            return;
        }

        // Ovoz holatini bilmasak, qo'ng'iroq yoki musiqani uzib qo'yishimiz mumkin.
        if (mode === 'auto' && this._tracker.audioKnown)
            this._countdown(found[0], m);
        else
            this._suggest(found, m, cooldown);
    }

    _suggest(found, m, cooldown) {
        const target = this._settings.get_int('ram-threshold') - 10;
        const need = m.mem.total * Math.max(0, m.memPct - target) / 100;
        const picked = pickToFree(found, need).slice(0, 5);
        const list = picked.map(g => `${g.name} (${fmtBytes(g.anon)})`).join(', ');
        this._notify(`RAM ${Math.round(m.memPct)}% to'ldi`, `Ishlatilmayapti: ${list}`, {
            urgency: MessageTray.Urgency.HIGH,
            actions: [
                [`Yopish (≈${fmtBytes(sum(picked))})`,
                    () => this.close(picked).catch(e => this._logError(e))],
                ["Ro'yxatni ochish", this._openMenu],
                ['Keyinroq', () => this._trigger.quiet(now() + 3 * cooldown)],
            ],
        });
    }

    _countdown(g, m) {
        const sec = this._settings.get_int('countdown-seconds');
        this._pending = this._after(sec, () => {
            this._pending = null;
            this._autoClose(g.id).catch(e => this._logError(e));
        });
        const cancel = () => {
            if (!this._pending)
                return;
            this._cancelCountdown();
            this._tracker.snooze(g, 60 * MINUTE);
        };
        const protect = () => {
            this._cancelCountdown();
            this.setProtected(g, true);
        };
        // CRITICAL: "Bezovta qilinmasin" rejimida ham ko'rinishi shart.
        this._notify(`${g.name} ${sec} soniyadan keyin yopiladi`,
            `RAM ${Math.round(m.memPct)}% to'ldi. Bu ilova ${fmtBytes(g.anon)} olgan, ${fmtIdle(g.idleMs)}.`, {
                urgency: MessageTray.Urgency.CRITICAL,
                actions: [['Bekor qilish', cancel], ['Hech qachon yopma', protect]],
                onDismiss: cancel,
            });
    }

    _cancelCountdown() {
        if (!this._pending)
            return;
        GLib.Source.remove(this._pending);
        this._sources.delete(this._pending);
        this._pending = null;
        this._clearNote();
    }

    async _autoClose(id) {
        // Kutish davomida hammasi o'zgargan bo'lishi mumkin: qaytadan tekshiramiz.
        await this._tracker.sample();
        this._clearNote();
        const g = this.candidates().find(x => x.id === id);
        if (!g || !this._tracker.audioKnown || !this._isHigh(this._last)) {
            this._trigger.quiet(now() + MINUTE);
            return;
        }
        await this.close([g]);
        this._trigger.quiet(now() + MINUTE); // yetmasa, bir daqiqadan keyin navbatdagisi
    }

    setProtected(g, on) {
        const set = new Set(this._settings.get_strv('protected-apps'));
        for (const app of g.apps)
            on ? set.add(app.get_id()) : set.delete(app.get_id());
        this._settings.set_strv('protected-apps', [...set]);
        g.protected = on;
    }

    /** Odatdagi "Chiqish" so'rovi; SIGKILL hech qachon ishlatilmaydi. */
    async close(list) {
        const before = this._metrics.sample().mem.used;
        const results = await Promise.all(list.map(g => this._closeOne(g)));
        const closed = list.filter((_, i) => results[i] === 'closed');
        const waiting = list.filter((_, i) => results[i] === 'waiting');
        const tray = list.filter((_, i) => results[i] === 'background');

        const body = [];
        if (closed.length) {
            const after = this._metrics.sample().mem.used;
            body.push(`Yopildi: ${names(closed)}. RAM: ${fmtBytes(before)} → ${fmtBytes(after)}.`);
        }
        if (waiting.length) {
            waiting.forEach(g => this._tracker.snooze(g, 60 * MINUTE));
            body.push(`${names(waiting)} yopilmadi, ehtimol saqlanmagan ish bor. Oynasini tekshiring.`);
        }
        if (tray.length)
            body.push(`${names(tray)} oynasi yopildi, lekin fonda ishlayapti.`);
        this._notify(closed.length ? "RAM bo'shatildi" : 'Ilova yopilmadi', body.join(' '));
        await this._tracker.sample();
    }

    async _closeOne(g) {
        // Jarayonning istalgan oynasi, hatto boshqa ilova nomidan ochilgani ham hisobga olinadi.
        const hasWindow = pids => global.get_window_actors()
            .some(a => pids.includes(a.meta_window?.get_pid()));
        g.apps.forEach(a => a.request_quit());

        let terminated = false;
        for (let i = 0; i < CLOSE_CHECKS; i++) {
            await this._sleep(CLOSE_CHECK_SEC);
            const alive = g.pids.filter(p => this._sameProcess(g, p));
            if (!alive.length)
                return 'closed';
            if (hasWindow(alive))
                continue; // saqlash oynasi ochiq bo'lishi mumkin
            if (terminated)
                continue;
            if (!this._settings.get_boolean('quit-tray-apps'))
                return 'background';
            // Hamma oyna yopildi, ammo jarayon trayda qoldi. Ikkinchi tekshiruvda ham
            // shunday bo'lsa, SIGTERM bilan odatdagidek yakunlashni so'raymiz.
            if (i >= 1) {
                Gio.Subprocess.new(['kill', '-TERM', ...alive.map(String)],
                    Gio.SubprocessFlags.STDERR_SILENCE);
                terminated = true;
            }
        }
        return hasWindow(g.pids) ? 'waiting' : 'background';
    }

    _sameProcess(g, pid) {
        const start = parseProcs(read(`/proc/${pid}/stat`)).get(pid)?.start;
        return start !== undefined && start === g.starts.get(pid);
    }

    _checkDisk(m) {
        if (!m.disk)
            return;
        const limit = this._settings.get_int('disk-warn');
        if (m.disk.pct < limit - 1) {
            this._diskWarned = false;
        } else if (m.disk.pct >= limit && !this._diskWarned) {
            this._diskWarned = true;
            this._notify(`Disk ${Math.round(m.disk.pct)}% to'ldi`,
                `Bo'sh joy: ${fmtBytes(m.disk.free)}`);
        }
    }

    notify(title, body) {
        if (!this._pending)
            this._notify(title, body);
    }

    _notify(title, body, {urgency = MessageTray.Urgency.NORMAL, actions = [], onDismiss = null} = {}) {
        this._clearNote();
        if (!this._source) {
            this._source = new MessageTray.Source({
                title: 'Puls',
                iconName: 'utilities-system-monitor-symbolic',
            });
            this._source.connect('destroy', () => (this._source = null));
            Main.messageTray.add(this._source);
        }
        const note = new MessageTray.Notification({source: this._source, title, body, urgency});
        actions.forEach(([label, fn]) => note.addAction(label, fn));
        note.connect('destroy', (_n, reason) => {
            if (this._note === note)
                this._note = null;
            if (reason === MessageTray.NotificationDestroyedReason.DISMISSED)
                onDismiss?.();
        });
        this._note = note;
        this._source.addNotification(note);
    }

    _clearNote() {
        this._note?.destroy(MessageTray.NotificationDestroyedReason.EXPIRED);
        this._note = null;
    }

    _after(sec, fn) {
        const id = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, sec, () => {
            this._sources.delete(id);
            fn();
            return GLib.SOURCE_REMOVE;
        });
        this._sources.add(id);
        return id;
    }

    _sleep(sec) {
        return new Promise(resolve => this._after(sec, resolve));
    }

    _logError(e) {
        if (!this._dead && !e.matches?.(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED))
            console.error(`Puls: ${e.message}\n${e.stack}`);
    }
}
