// Ishga tushirish: gjs -m tests/core.test.js
import GLib from 'gi://GLib';
import System from 'system';
import * as C from '../src/core.js';

let failed = 0;
function eq(name, got, want) {
    const a = JSON.stringify(got), b = JSON.stringify(want);
    if (a !== b) {
        failed++;
        print(`XATO  ${name}\n   chiqdi: ${a}\n   kerak:  ${b}`);
    } else {
        print(`ok    ${name}`);
    }
}
const readFile = p => new TextDecoder().decode(GLib.file_get_contents(p)[1]);

const mem = C.parseMeminfo('MemTotal: 1000 kB\nMemFree: 1 kB\nMemAvailable: 400 kB\nSwapTotal: 10 kB\nSwapFree: 4 kB\n');
eq('meminfo', [mem.used, mem.swapUsed], [600 * 1024, 6 * 1024]);
eq('haqiqiy meminfo', C.parseMeminfo(readFile('/proc/meminfo')).total > 1e9, true);
eq('cpu', C.cpuPercent(C.parseCpu('cpu 0 0 0 100 0 0 0 0 0 0\n'), C.parseCpu('cpu 25 0 0 175 0 0 0 0 0 0\n')), 25);
eq('psi', C.parsePsi('some avg10=9.00 avg60=0\nfull avg10=6.50 avg60=0'), 6.5);
eq('net faqat haqiqiy qurilma', C.parseNetDev(
    'h|\neth0: 100 1 0 0 0 0 0 0 50 1\ndocker0: 9 0 0 0 0 0 0 0 9 0', n => n === 'eth0'), {rx: 100, tx: 50});

const stat = (pid, comm, ppid, ticks, start) =>
    `${pid} (${comm}) S ${ppid} 0 0 0 0 0 0 0 0 0 ${ticks} 0 0 0 0 0 0 0 ${start} 0`;
const status = (pid, anon, swap = 0) => `Pid:\t${pid}\nVmSwap:\t${swap} kB\nRssAnon:\t${anon} kB`;
const text = [
    stat(10, 'shell', 1, 0, 1), stat(20, 'term) x', 10, 0, 2), stat(21, 'bash', 20, 0, 3),
    stat(30, 'browser', 21, 0, 4), stat(31, 'tab', 30, 500, 5),
    status(10, 9), status(20, 1), status(21, 2), status(30, 4, 7), status(31, 8), 'Pid:\t99', 'RssAnon:\t999 kB',
].join('\n');
const procs = C.parseProcs(text);
eq('qavsli nom', procs.get(20).ppid, 10);
eq('noma\'lum pid boshqasiga yozilmaydi', procs.get(31).anon, 8 * 1024);
const owner = C.assignOwners(procs, new Map([[20, 'term'], [30, 'browser']]));
eq('egalik', [10, 20, 21, 30, 31].map(p => owner.get(p)), [null, 'term', 'term', 'browser', 'browser']);
const prev = C.parseProcs(text.replace(stat(31, 'tab', 30, 500, 5), stat(31, 'tab', 30, 0, 5)));
const use = C.sumUsage(procs, owner, prev, 10000);
eq('yig\'indi', [use.get('browser').anon, use.get('browser').swap, use.get('browser').cpu], [12 * 1024, 7 * 1024, 50]);
eq('birinchi o\'lchovda CPU noma\'lum', C.sumUsage(procs, owner, null, 0).get('browser').cpu, null);

const node = (id, state, cls, p) => ({id, type: 'PipeWire:Interface:Node', info: {state, props: {'media.class': cls, ...p}}});
eq('ovoz oqimlari', C.parseStreams(JSON.stringify([
    {id: 5, type: 'PipeWire:Interface:Client', info: {props: {'application.process.id': 77, 'application.name': 'Meet'}}},
    {id: 6, type: 'x', info: null},
    node(1, 'running', 'Stream/Output/Audio', {'application.process.id': 42, 'application.name': 'A'}),
    node(2, 'running', 'Stream/Input/Audio', {'client.id': 5}),
    node(3, 'idle', 'Stream/Output/Audio', {'application.process.id': 43}),
    node(4, 'running', 'Audio/Sink', {}),
])), [{pid: 42, name: 'A'}, {pid: 77, name: 'Meet'}]);

const opts = {idleMs: 1000, cpuLimit: 5, minBytes: 100};
const app = o => ({id: 'x', idleMs: 5000, cpu: 0, anon: 500, ...o});
eq('sabablar', [
    {}, {protected: true}, {visible: true}, {focused: true}, {audio: true}, {idleMs: 10},
    {cpu: 9}, {cpu: null}, {anon: 5}, {snoozed: true},
].map(o => C.keepReason(app(o), opts)),
[null, 'protected', 'visible', 'visible', 'audio', 'recent', 'busy', 'busy', 'small', 'snoozed']);
const list = C.candidates([app({id: 'a', anon: 200}), app({id: 'b', anon: 900}), app({id: 'c', audio: true})], opts);
eq('tartib', list.map(g => g.id), ['b', 'a']);
eq('keraklisicha', [0, 900, 901].map(n => C.pickToFree(list, n).length), [1, 1, 2]);

const t = new C.Trigger(10000);
eq('trigger', [t.update(true, 0), t.update(true, 9000), t.update(true, 10000)], [false, false, true]);
t.quiet(50000);
eq('tanaffus', [t.update(true, 20000), t.update(true, 50000)], [false, true]);
t.update(false, 51000);
eq('qisqa sakrash', t.update(true, 52000), false);
eq('isHigh', [C.Trigger.isHigh(85, 0, 85), C.Trigger.isHigh(75, 6, 85), C.Trigger.isHigh(50, 9, 85)], [true, true, false]);
eq('format', [C.fmtPair(22.84 * C.GIB, 30.5 * C.GIB), C.fmtPair(169 * C.GIB, 233 * C.GIB), C.fmtBytes(1.25 * C.GIB), C.fmtRate(7.3 * 1024), C.fmtRate(16.8 * 1024), C.fmtRate(1010 * 1024), C.fmtRate(12.5 * C.MIB)],
    ['22.8/30.5G', '169/233G', '1.3 GB', '7.3 KB/s', '16.8 KB/s', '1.0 MB/s', '12.5 MB/s']);
print(failed ? `${failed} ta xato` : 'Hammasi o\'tdi');
System.exit(failed ? 1 : 0);
