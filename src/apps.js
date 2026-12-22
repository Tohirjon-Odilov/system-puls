// Ochiq ilovalar: qancha RAM olgani, oxirgi marta qachon ishlatilgani, bandligi.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import {parseProcs, assignOwners, sumUsage, parseStreams} from './core.js';

Gio._promisify(Gio.Subprocess.prototype, 'communicate_async');

const decoder = new TextDecoder();
const PROC_CMD = 'cat /proc/[0-9]*/stat 2>/dev/null; ' +
    'exec grep -shE "^(Pid|RssAnon|VmSwap):" /proc/[0-9]*/status';

const MIN_CPU_WINDOW_MS = 3000;

const WINDOW_TYPES = [
    Meta.WindowType.NORMAL, Meta.WindowType.DIALOG,
    Meta.WindowType.MODAL_DIALOG, Meta.WindowType.UTILITY,
];

export const now = () => GLib.get_monotonic_time() / 1000;

async function run(argv, cancellable) {
    const proc = Gio.Subprocess.new(argv,
        Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
    const [out] = await proc.communicate_async(null, cancellable);
    return decoder.decode(out.toArray());
}

/** Joriy ish stolida ko'rinib turgan (to'liq yopilib qolmagan) ilovalar. */
function visibleApps(tracker) {
    const ws = global.workspace_manager.get_active_workspace();
    const above = [];
    const out = new Set();
    for (const actor of global.get_window_actors().reverse()) {
        const win = actor.meta_window;
        if (!win || win.minimized || !win.located_on_workspace(ws) ||
            !WINDOW_TYPES.includes(win.get_window_type()))
            continue;
        const rect = win.get_frame_rect();
        if (!above.some(r => r.contains_rect(rect))) {
            const app = tracker.get_window_app(win);
            if (app)
                out.add(app.get_id());
        }
        above.push(rect);
    }
    return out;
}

export class AppTracker {
    /**
     * @param {Gio.Settings} settings sozlamalar
     * @param {Map<string, number>} lastUsed ekran qulflanganda ham saqlanadigan xotira
     */
    constructor(settings, lastUsed) {
        this._settings = settings;
        this._lastUsed = lastUsed;
        this._snoozed = new Map();
        this._cancellable = new Gio.Cancellable();
        this._windows = Shell.WindowTracker.get_default();
        this._pwDump = GLib.find_program_in_path('pw-dump');
        this._base = null;
        this._running = null;
        this.audioKnown = false;
        this.groups = [];

        this._focusId = null;
        this._windows.connectObject('notify::focus-app', () => this._onFocus(), this);
        this._onFocus();
    }

    destroy() {
        this._cancellable.cancel();
        this._windows.disconnectObject(this);
    }

    _onFocus() {
        const t = now();
        if (this._focusId) // oldingi ilova shu paytgacha ishlatilgan edi
            this._lastUsed.set(this._focusId, t);
        this._focusId = this._windows.focus_app?.get_id() ?? null;
        if (this._focusId)
            this._lastUsed.set(this._focusId, t);
    }

    snooze(group, ms) {
        for (const app of group.apps)
            this._snoozed.set(app.get_id(), now() + ms);
        group.snoozed = true;
    }

    /** Bir vaqtda faqat bitta o'lchov ketadi; qolganlar o'sha natijani kutadi. */
    sample() {
        this._running ??= this._sample().finally(() => (this._running = null));
        return this._running;
    }

    async _sample() {
        const [procText, audio] = await Promise.all([
            run(['sh', '-c', PROC_CMD], this._cancellable),
            this._readAudio(),
        ]);
        this._cancellable.set_error_if_cancelled();

        const t = now();
        const procs = parseProcs(procText);
        const {groups, windowPids} = this._collect(t);
        const owner = assignOwners(procs, windowPids);
        // Yadro CPU vaqtini 10 ms birlikda sanaydi, juda qisqa oraliqda natija aldaydi.
        const elapsed = t - (this._base?.time ?? t);
        const enough = elapsed >= MIN_CPU_WINDOW_MS;
        const usage = sumUsage(procs, owner, enough ? this._base.procs : null, elapsed);
        const oldCpu = new Map(this.groups.map(g => [g.id, g.cpu]));
        if (enough || !this._base)
            this._base = {procs, time: t};

        this.audioKnown = audio !== null;
        for (const s of audio ?? []) {
            const g = owner.get(s.pid) ?? groups.find(
                x => s.name && x.name.toLowerCase() === s.name.toLowerCase());
            if (g)
                g.audio = true;
        }

        for (const g of groups) {
            const u = usage.get(g);
            g.anon = u?.anon ?? 0;
            g.swap = u?.swap ?? 0;
            g.cpu = enough ? u?.cpu ?? null : oldCpu.get(g.id) ?? null;
            // Jarayon PID qayta ishlatilganini aniqlash uchun boshlanish vaqti ham kerak.
            g.starts = new Map(g.pids.map(p => [p, procs.get(p)?.start]));
        }
        this.groups = groups.sort((a, b) => b.anon - a.anon);
        return this.groups;
    }

    async _readAudio() {
        if (!this._pwDump)
            return null;
        try {
            return parseStreams(await run([this._pwDump], this._cancellable));
        } catch {
            return null;
        }
    }

    _collect(t) {
        const visible = visibleApps(this._windows);
        const locked = new Set(this._settings.get_strv('protected-apps'));
        const running = Shell.AppSystem.get_default().get_running();
        const windowPids = new Map();
        const groups = [];

        for (const app of running) {
            const pids = app.get_pids().filter(p => p > 1);
            if (!pids.length)
                continue;
            const id = app.get_id();
            const focused = id === this._focusId;
            if (focused || visible.has(id) || !this._lastUsed.has(id))
                this._lastUsed.set(id, t);

            // Bitta jarayonni bo'lishadigan ilovalar (masalan Chrome va uning PWA'lari)
            // faqat birga yopiladi, shuning uchun bitta guruh bo'ladi.
            let g = windowPids.get(pids.find(p => windowPids.has(p)));
            if (!g) {
                g = {
                    id, name: app.get_name(), apps: [], pids: [], idleMs: Infinity,
                    focused: false, visible: false, protected: false, snoozed: false,
                    audio: false, anon: 0, swap: 0, cpu: null,
                };
                groups.push(g);
            }
            g.apps.push(app);
            for (const p of pids) {
                if (!windowPids.has(p)) {
                    windowPids.set(p, g);
                    g.pids.push(p);
                }
            }
            g.idleMs = Math.min(g.idleMs, t - this._lastUsed.get(id));
            g.focused ||= focused;
            g.visible ||= visible.has(id);
            g.protected ||= locked.has(id);
            g.snoozed ||= (this._snoozed.get(id) ?? 0) > t;
        }

        const alive = new Set(running.map(a => a.get_id()));
        for (const id of this._lastUsed.keys()) {
            if (!alive.has(id))
                this._lastUsed.delete(id);
        }
        return {groups, windowPids};
    }
}
