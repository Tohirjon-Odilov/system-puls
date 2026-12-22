// Sof mantiq: GNOME Shell'ga bog'liq emas, shuning uchun alohida sinaladi.

export const KIB = 1024;
export const MIB = KIB * 1024;
export const GIB = MIB * 1024;
const CLK_TCK = 100; // Linux'da USER_HZ doim 100

export function parseMeminfo(text) {
    const get = key => {
        const m = text.match(new RegExp(`^${key}:\\s+(\\d+)`, 'm'));
        return m ? Number(m[1]) * KIB : 0;
    };
    const total = get('MemTotal');
    const available = get('MemAvailable');
    const swapTotal = get('SwapTotal');
    return {
        total,
        available,
        used: total - available,
        swapTotal,
        swapUsed: swapTotal - get('SwapFree'),
    };
}

export function parseCpu(text) {
    const f = text.slice(0, text.indexOf('\n')).trim().split(/\s+/).slice(1, 9).map(Number);
    return {idle: (f[3] ?? 0) + (f[4] ?? 0), total: f.reduce((a, b) => a + b, 0)};
}

export function cpuPercent(prev, now) {
    const total = now.total - prev.total;
    if (total <= 0)
        return 0;
    return Math.min(100, Math.max(0, 100 * (1 - (now.idle - prev.idle) / total)));
}

/** /proc/pressure/memory: oxirgi 10 soniyada xotira kutib to'xtab qolgan vaqt, %. */
export function parsePsi(text) {
    const m = text.match(/^full avg10=([\d.]+)/m);
    return m ? Number(m[1]) : 0;
}

export function parseNetDev(text, accept) {
    let rx = 0, tx = 0;
    for (const line of text.split('\n')) {
        const i = line.indexOf(':');
        if (i < 0 || !accept(line.slice(0, i).trim()))
            continue;
        const f = line.slice(i + 1).trim().split(/\s+/).map(Number);
        rx += f[0];
        tx += f[8];
    }
    return {rx, tx};
}

/** `cat /proc/PID/stat` va `grep /proc/PID/status` natijalarini birlashtiradi. */
export function parseProcs(text) {
    const procs = new Map();
    let cur = null;
    for (const line of text.split('\n')) {
        const close = line.lastIndexOf(')');
        if (close > 0 && /^\d+ \(/.test(line)) {
            const f = line.slice(close + 2).split(' ');
            procs.set(parseInt(line), {
                ppid: Number(f[1]),
                ticks: Number(f[11]) + Number(f[12]),
                start: Number(f[19]),
                anon: 0,
                swap: 0,
            });
            continue;
        }
        const m = line.match(/^(Pid|RssAnon|VmSwap):\s+(\d+)/);
        if (!m)
            continue;
        if (m[1] === 'Pid')
            cur = procs.get(Number(m[2])) ?? null;
        else if (cur)
            cur[m[1] === 'RssAnon' ? 'anon' : 'swap'] = Number(m[2]) * KIB;
    }
    return procs;
}

/**
 * Har bir jarayonni oynasi bor eng yaqin ajdodiga biriktiradi. Shu sababli
 * terminaldan ochilgan dastur terminalga emas, o'ziga yoziladi.
 */
export function assignOwners(procs, windowPids) {
    const owner = new Map();
    const find = pid => {
        const path = [];
        let result = null;
        while (pid > 1 && path.length < 200) {
            if (owner.has(pid)) {
                result = owner.get(pid);
                break;
            }
            path.push(pid);
            if (windowPids.has(pid)) {
                result = windowPids.get(pid);
                break;
            }
            pid = procs.get(pid)?.ppid ?? 0;
        }
        path.forEach(p => owner.set(p, result));
        return result;
    };
    for (const pid of procs.keys())
        find(pid);
    return owner;
}

/** Guruhlar bo'yicha RAM, swap va CPU (bitta yadroga nisbatan %) yig'indisi. */
export function sumUsage(procs, owner, prev, elapsedMs) {
    const out = new Map();
    for (const [pid, p] of procs) {
        const key = owner.get(pid);
        if (key === null || key === undefined)
            continue;
        const s = out.get(key) ?? {anon: 0, swap: 0, ticks: 0};
        s.anon += p.anon;
        s.swap += p.swap;
        const before = prev?.get(pid);
        if (before && before.start === p.start)
            s.ticks += p.ticks - before.ticks;
        else if (prev)
            s.ticks += p.ticks; // o'lchovlar orasida paydo bo'lgan jarayon
        out.set(key, s);
    }
    for (const s of out.values())
        s.cpu = prev && elapsedMs > 0 ? 100 * s.ticks / CLK_TCK / (elapsedMs / 1000) : null;
    return out;
}

/** `pw-dump` natijasidan hozir ovoz chiqarayotgan yoki mikrofonni ishlatayotgan oqimlar. */
export function parseStreams(json) {
    const objects = JSON.parse(json);
    const props = o => o.info?.props ?? {};
    const clients = new Map(objects
        .filter(o => o.type?.endsWith(':Client'))
        .map(o => [o.id, props(o)]));
    return objects
        .filter(o => o.info?.state === 'running' &&
            /^Stream\/.*Audio/.test(props(o)['media.class'] ?? ''))
        .map(o => {
            const client = clients.get(props(o)['client.id']) ?? {};
            return {
                pid: Number(props(o)['application.process.id'] ??
                    client['application.process.id'] ?? 0),
                name: props(o)['application.name'] ?? client['application.name'] ?? '',
            };
        });
}

/** Ilova nega yopilmasligi kerakligi; `null` — yopsa bo'ladi. */
export function keepReason(g, opts) {
    if (g.protected)
        return 'protected';
    if (g.focused || g.visible)
        return 'visible';
    if (g.audio)
        return 'audio';
    if (g.idleMs < opts.idleMs)
        return 'recent';
    if (g.cpu === null || g.cpu >= opts.cpuLimit)
        return 'busy';
    if (g.anon < opts.minBytes)
        return 'small';
    if (g.snoozed)
        return 'snoozed';
    return null;
}

export function candidates(groups, opts) {
    return groups.filter(g => keepReason(g, opts) === null).sort((a, b) => b.anon - a.anon);
}

/** Kerakli hajmni bo'shatadigan eng kam sonli ilovalar. */
export function pickToFree(list, bytes) {
    const out = [];
    let sum = 0;
    for (const g of list) {
        if (out.length && sum >= bytes)
            break;
        out.push(g);
        sum += g.anon;
    }
    return out;
}

/** RAM haqiqatan to'lganini aniqlaydi: qisqa sakrashlarga e'tibor bermaydi. */
export class Trigger {
    constructor(sustainMs = 10000) {
        this._sustain = sustainMs;
        this._since = null;
        this._quietUntil = 0;
    }

    static isHigh(usedPct, psi, threshold) {
        return usedPct >= threshold || (psi >= 5 && usedPct >= 70);
    }

    update(high, now) {
        if (!high) {
            this._since = null;
            return false;
        }
        this._since ??= now;
        return now - this._since >= this._sustain && now >= this._quietUntil;
    }

    quiet(untilMs) {
        this._quietUntil = untilMs;
    }
}

export function fmtBytes(b) {
    if (b >= GIB)
        return `${(b / GIB).toFixed(1)} GB`;
    return `${Math.round(b / MIB)} MB`;
}

export function fmtPair(used, total) {
    const n = v => (v / GIB >= 100 ? Math.round(v / GIB) : (v / GIB).toFixed(1));
    return `${n(used)}/${n(total)}G`;
}

export function fmtRate(bps) {
    // 1000 KB/s o'rniga 1.0 MB/s: yozuv eni barqaror turadi.
    if (bps >= 1000 * MIB)
        return `${(bps / GIB).toFixed(1)} GB/s`;
    if (bps >= 1000 * KIB)
        return `${(bps / MIB).toFixed(1)} MB/s`;
    return `${(bps / KIB).toFixed(1)} KB/s`;
}

export function fmtIdle(ms) {
    const min = Math.floor(ms / 60000);
    if (min < 1)
        return 'hozirgina ishlatilgan';
    if (min < 60)
        return `${min} daqiqa oldin ishlatilgan`;
    const h = Math.floor(min / 60);
    if (h < 24)
        return `${h} soat oldin ishlatilgan`;
    return `${Math.floor(h / 24)} kun oldin ishlatilgan`;
}
