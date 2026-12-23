// Tizim ko'rsatkichlarini /proc va /sys'dan o'qish.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {parseMeminfo, parseCpu, cpuPercent, parsePsi, parseNetDev} from './core.js';

Gio._promisify(Gio.File.prototype, 'query_filesystem_info_async');
Gio._promisify(Gio.Subprocess.prototype, 'communicate_async');

const decoder = new TextDecoder();

export function read(path) {
    try {
        return decoder.decode(GLib.file_get_contents(path)[1]);
    } catch {
        return '';
    }
}

export async function run(argv, cancellable) {
    const proc = Gio.Subprocess.new(argv,
        Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
    const [out] = await proc.communicate_async(null, cancellable);
    return decoder.decode(out.toArray());
}

function findTempSensor() {
    const found = {};
    for (let i = 0; i < 32; i++) {
        const dir = `/sys/class/hwmon/hwmon${i}`;
        const name = read(`${dir}/name`).trim();
        if (name && GLib.file_test(`${dir}/temp1_input`, GLib.FileTest.EXISTS))
            found[name] ??= `${dir}/temp1_input`;
    }
    return found.coretemp ?? found.k10temp ?? found.zenpower ??
        found.cpu_thermal ?? found.acpitz ?? null;
}

export class Metrics {
    constructor() {
        this._sensor = findTempSensor();
        this._physical = new Map();
        this._prev = null;
        this._disk = null;
    }

    // Docker/VPN interfeyslari bir trafikni qayta sanamasligi uchun faqat haqiqiy qurilmalar.
    _isPhysical(name) {
        if (!this._physical.has(name)) {
            this._physical.set(name,
                GLib.file_test(`/sys/class/net/${name}/device`, GLib.FileTest.EXISTS));
        }
        return this._physical.get(name);
    }

    sample() {
        const now = {
            time: GLib.get_monotonic_time() / 1000,
            cpu: parseCpu(read('/proc/stat')),
            net: parseNetDev(read('/proc/net/dev'), n => this._isPhysical(n)),
        };
        const prev = this._prev;
        this._prev = now;
        const sec = prev ? (now.time - prev.time) / 1000 : 0;
        const rate = k => (sec > 0 ? Math.max(0, (now.net[k] - prev.net[k]) / sec) : 0);
        const temp = this._sensor ? Number(read(this._sensor)) / 1000 : 0;
        const mem = parseMeminfo(read('/proc/meminfo'));
        return {
            cpu: prev ? cpuPercent(prev.cpu, now.cpu) : 0,
            temp: temp > 0 ? temp : null,
            mem,
            memPct: mem.total ? 100 * mem.used / mem.total : 0,
            psi: parsePsi(read('/proc/pressure/memory')),
            rx: rate('rx'),
            tx: rate('tx'),
            disk: this._disk,
        };
    }

    async refreshDisk(mount, cancellable) {
        const info = await Gio.File.new_for_path(mount).query_filesystem_info_async(
            'filesystem::*', GLib.PRIORITY_LOW, cancellable);
        const size = info.get_attribute_uint64('filesystem::size');
        const free = info.get_attribute_uint64('filesystem::free');
        const used = info.get_attribute_uint64('filesystem::used');
        this._disk = {size, used, free, pct: 100 * used / Math.max(1, used + free)};
    }
}
