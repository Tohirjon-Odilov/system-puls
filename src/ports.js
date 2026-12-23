// Ochiq TCP portlar va Docker konteyner portlarini kuzatish hamda to'xtatish.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {
    parseProcs, parseDockerPorts, parseListeningSockets,
    projectFromCwd, mergePorts,
} from './core.js';
import {read, run} from './metrics.js';

const DOCKER_FMT = '{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Ports}}';
const INTERNAL_DAEMONS = new Set([
    'gnome-shell', 'Xwayland', 'pipewire', 'wireplumber',
    'pulseaudio', 'systemd', 'dbus-daemon', 'dockerd', 'containerd',
]);

function readLink(path) {
    try {
        return GLib.file_read_link(path);
    } catch {
        return '';
    }
}

export class PortTracker {
    constructor(tracker, notify) {
        this._tracker = tracker;
        this._notify = notify;
        this._cancellable = new Gio.Cancellable();
        this._sources = new Set();
        this._ss = GLib.find_program_in_path('ss');
        this._docker = GLib.find_program_in_path('docker');
        this._timeout = GLib.find_program_in_path('timeout');
        this._home = GLib.get_home_dir() ?? '';
        this._running = null;
        this.ports = [];
        this.sampled = false;
    }

    destroy() {
        this._cancellable.cancel();
        this._sources.forEach(id => GLib.Source.remove(id));
        this._sources.clear();
    }

    sample() {
        this._running ??= this._sample().finally(() => (this._running = null));
        return this._running;
    }

    async _sample() {
        const [ssText, dockerText] = await Promise.all([
            this._readSockets(),
            this._readDocker(),
        ]);
        this._cancellable.set_error_if_cancelled();

        const sockets = parseListeningSockets(ssText, this._tracker.procs ?? null);
        const dockerMap = parseDockerPorts(dockerText);
        const meta = this._collectPidMeta(sockets);

        this.ports = mergePorts(sockets, dockerMap, meta);
        this.sampled = true;
        return this.ports;
    }

    async _readSockets() {
        if (!this._ss)
            return '';
        try {
            return await run([this._ss, '-tlnpH'], this._cancellable);
        } catch {
            return '';
        }
    }

    async _readDocker() {
        if (!this._docker)
            return '';
        const argv = this._timeout
            ? [this._timeout, '2', this._docker, 'ps', '--format', DOCKER_FMT]
            : [this._docker, 'ps', '--format', DOCKER_FMT];
        try {
            return await run(argv, this._cancellable);
        } catch {
            return '';
        }
    }

    _collectPidMeta(sockets) {
        const meta = new Map();
        const protectedPids = new Set();
        for (const g of this._tracker.groups) {
            if (g.protected)
                g.pids.forEach(p => protectedPids.add(p));
        }

        const uniquePids = new Set(sockets.map(s => s.pid).filter(p => p > 0));
        for (const pid of uniquePids) {
            const raw = `${read(`/proc/${pid}/stat`)}\n${read(`/proc/${pid}/status`)}`;
            const p = parseProcs(raw).get(pid);
            const cwd = readLink(`/proc/${pid}/cwd`);
            const comm = sockets.find(s => s.pid === pid)?.comm ?? '';
            const isProtected = protectedPids.has(pid) || comm.toLowerCase().includes('e-imzo');
            meta.set(pid, {
                project: projectFromCwd(cwd, this._home),
                ram: p?.anon ?? 0,
                start: p?.start ?? 0,
                protected: isProtected,
                internal: INTERNAL_DAEMONS.has(comm),
            });
        }
        return meta;
    }

    _sameProcess(pid, expectedStart) {
        if (!expectedStart || pid <= 1)
            return false;
        const start = parseProcs(read(`/proc/${pid}/stat`)).get(pid)?.start;
        return start !== undefined && start === expectedStart;
    }

    async stop(item) {
        if (!item.canStop)
            return;

        if (item.kind === 'docker' && item.containerId && this._docker) {
            try {
                const proc = Gio.Subprocess.new(
                    [this._docker, 'stop', '-t', '3', item.containerId],
                    Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE);
                await proc.communicate_async(null, this._cancellable);
            } catch {
                // Xatolik pastdagi qayta tekshiruvda aniqlanadi
            }
            await this.sample();
            const stillOpen = this.ports.some(p => p.port === item.port && p.containerId === item.containerId);
            this._notify(
                stillOpen ? `Port :${item.port} bo'shamadi` : `Port :${item.port} bo'shatildi`,
                stillOpen
                    ? `${item.name} konteynerini to'xtatib bo'lmadi.`
                    : `Docker konteyner to'xtatildi: ${item.name}`);
            return;
        }

        if (item.kind === 'process' && item.pid > 1) {
            if (this._sameProcess(item.pid, item.start)) {
                Gio.Subprocess.new(['kill', '-TERM', String(item.pid)],
                    Gio.SubprocessFlags.STDERR_SILENCE);
                for (let i = 0; i < 5; i++) {
                    await this._sleepMs(400);
                    if (!this._sameProcess(item.pid, item.start))
                        break;
                }
                // 2 soniyada ham yopilmagan qotib qolgan dev-serverni majburan bo'shatamiz.
                if (this._sameProcess(item.pid, item.start)) {
                    Gio.Subprocess.new(['kill', '-KILL', String(item.pid)],
                        Gio.SubprocessFlags.STDERR_SILENCE);
                    await this._sleepMs(300);
                }
            }
            await this.sample();
            const label = item.project ? `${item.name} · ${item.project}` : item.name;
            const alive = this._sameProcess(item.pid, item.start);
            this._notify(
                alive ? `Port :${item.port} bo'shamadi` : `Port :${item.port} bo'shatildi`,
                alive
                    ? `${label} (PID ${item.pid}) jarayonini to'xtatib bo'lmadi.`
                    : `To'xtatildi: ${label} (PID ${item.pid})`);
        }
    }

    _sleepMs(ms) {
        return new Promise(resolve => {
            const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
                this._sources.delete(id);
                resolve();
                return GLib.SOURCE_REMOVE;
            });
            this._sources.add(id);
        });
    }
}
