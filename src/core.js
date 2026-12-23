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

export const EPHEMERAL_PORT = 32768;

export function normalizeHost(raw) {
    const h = (raw ?? '').trim().replace(/^\[|\]$/g, '').split('%')[0];
    if (!h || h === '0.0.0.0' || h === '::' || h === '*' || h === '::ffff:0.0.0.0')
        return '0.0.0.0';
    if (h === '::1' || h.startsWith('127.') || h.startsWith('::ffff:127.'))
        return '127.0.0.1';
    return h;
}

export function projectFromCwd(cwd, home = '') {
    if (!cwd)
        return '';
    const clean = cwd.replace(/\/+$/, '');
    const cleanHome = home.replace(/\/+$/, '');
    if (!clean || clean === cleanHome || clean === '/tmp' || clean === '/var' || clean === '/usr')
        return '';
    const idx = clean.lastIndexOf('/');
    return idx >= 0 ? clean.slice(idx + 1) : clean;
}

/** `docker ps --format '{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Ports}}'` natijasini ajratadi. */
export function parseDockerPorts(text) {
    const out = new Map();
    for (const line of text.split('\n')) {
        if (!line.trim())
            continue;
        const [containerId = '', name = '', image = '', portsStr = ''] = line.split('\t');
        if (!containerId || !portsStr)
            continue;
        for (const part of portsStr.split(',')) {
            const m = part.trim().match(/^(?:(\[[^\]]+\]|[^:]+):)?(\d+)(?:-(\d+))?->(\d+)(?:-\d+)?\/tcp$/);
            if (!m)
                continue;
            const host = normalizeHost(m[1] ?? '0.0.0.0');
            const startPort = Number(m[2]);
            const endPort = m[3] ? Number(m[3]) : startPort;
            const baseTarget = Number(m[4]);
            for (let p = startPort; p <= endPort && p - startPort < 64; p++) {
                const prev = out.get(p);
                out.set(p, {
                    port: p,
                    host: prev?.host === '0.0.0.0' ? '0.0.0.0' : host,
                    containerId,
                    name,
                    image,
                    targetPort: baseTarget + (p - startPort),
                });
            }
        }
    }
    return out;
}

/** `ss -tlnpH` natijasidan tinglanayotgan TCP portlar va ularning asl egasi. */
export function parseListeningSockets(text, procs = null) {
    const list = [];
    for (const line of text.split('\n')) {
        const trimmed = line.trim();
        if (!trimmed.startsWith('LISTEN'))
            continue;
        const cols = trimmed.split(/\s+/);
        const local = cols[3] ?? '';
        const colon = local.lastIndexOf(':');
        if (colon < 0)
            continue;
        const port = Number(local.slice(colon + 1));
        if (!Number.isInteger(port) || port <= 0 || port > 65535)
            continue;
        const host = normalizeHost(local.slice(0, colon));

        const owners = [];
        const rest = cols.slice(5).join(' ');
        for (const m of rest.matchAll(/\("([^"]+)",pid=(\d+),fd=\d+\)/g))
            owners.push({comm: m[1], pid: Number(m[2])});

        let chosen = {comm: '', pid: 0};
        if (owners.length === 1) {
            chosen = owners[0];
        } else if (owners.length > 1) {
            const pidSet = new Set(owners.map(o => o.pid));
            if (procs) {
                const roots = owners.filter(o => !pidSet.has(procs.get(o.pid)?.ppid ?? -1));
                chosen = roots[roots.length - 1] ?? owners[owners.length - 1];
            } else {
                chosen = owners[owners.length - 1];
            }
        }
        list.push({port, host, pid: chosen.pid, comm: chosen.comm});
    }
    return list;
}

/** Lokal soketlar va Docker konteyner portlarini birlashtiradi va saralaydi. */
export function mergePorts(sockets, dockerMap, metaByPid = new Map()) {
    const byPort = new Map();

    for (const [port, d] of dockerMap) {
        byPort.set(port, {
            port,
            host: d.host,
            kind: 'docker',
            name: d.name,
            project: '',
            image: d.image,
            targetPort: d.targetPort,
            pid: 0,
            start: 0,
            containerId: d.containerId,
            ram: 0,
            protected: false,
            primary: true,
            canStop: true,
        });
    }

    for (const s of sockets) {
        if (dockerMap.has(s.port))
            continue;
        const prev = byPort.get(s.port);
        const host = prev?.host === '0.0.0.0' || s.host === '0.0.0.0' ? '0.0.0.0' : s.host;
        if (prev && (prev.pid > 0 || s.pid === 0)) {
            prev.host = host;
            continue;
        }
        const meta = s.pid > 0 ? metaByPid.get(s.pid) : null;
        const hasPid = s.pid > 0;
        const isInternal = Boolean(meta?.internal);
        const isProtected = Boolean(meta?.protected);
        const name = meta?.name || s.comm || (hasPid ? `PID ${s.pid}` : 'Tizim xizmati');
        byPort.set(s.port, {
            port: s.port,
            host,
            kind: hasPid ? 'process' : 'system',
            name,
            project: meta?.project ?? '',
            image: '',
            targetPort: 0,
            pid: s.pid,
            start: meta?.start ?? 0,
            containerId: '',
            ram: meta?.ram ?? 0,
            protected: isProtected,
            primary: hasPid && s.port < EPHEMERAL_PORT && !isInternal,
            canStop: s.pid > 1 && !isProtected && !isInternal,
        });
    }

    return [...byPort.values()].sort((a, b) => a.port - b.port);
}

export function filterPorts(ports, query = '', showAll = false) {
    const q = query.trim().toLowerCase().replace(/^:/, '');
    if (!q)
        return showAll ? ports : ports.filter(p => p.primary);
    return ports.filter(p =>
        String(p.port).includes(q) ||
        p.name.toLowerCase().includes(q) ||
        p.project.toLowerCase().includes(q) ||
        p.image.toLowerCase().includes(q) ||
        p.host.toLowerCase().includes(q) ||
        (p.pid > 0 && String(p.pid).includes(q)));
}

