import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {AppTracker, now} from './apps.js';
import {Guard} from './guard.js';
import {Metrics} from './metrics.js';
import {PortTracker} from './ports.js';
import {Indicator} from './indicator.js';

const DISK_REFRESH_MS = 60000;

export default class PulsExtension extends Extension {
    // Ekran qulflanganda kengaytma o'chib-yonadi. Ilovalar qachon ishlatilgani
    // yo'qolmasligi uchun bu ma'lumot disable()'dan keyin ham saqlanadi.
    _lastUsed = new Map();

    enable() {
        this._settings = this.getSettings();
        this._cancellable = new Gio.Cancellable();
        this._metrics = new Metrics();
        this._tracker = new AppTracker(this._settings, this._lastUsed);
        this._guard = new Guard(this._settings, this._tracker, this._metrics,
            () => this._indicator.menu.open());
        this._ports = new PortTracker(this._tracker,
            (title, body) => this._guard?.notify(title, body));
        this._lastSample = -Infinity;
        this._lastPortSample = -Infinity;
        this._lastDisk = -Infinity;

        this._addIndicator();
        this._settings.connectObject(
            'changed::position', () => this._addIndicator(),
            'changed::interval', () => this._schedule(),
            'changed::disk-mount', () => (this._lastDisk = -Infinity),
            this);
        this._schedule();
        this._tick();
    }

    disable() {
        GLib.Source.remove(this._timer);
        this._timer = null;
        this._cancellable.cancel();
        this._settings.disconnectObject(this);
        this._ports.destroy();
        this._guard.destroy();
        this._tracker.destroy();
        this._indicator.destroy();
        this._ports = this._guard = this._tracker = this._indicator = this._metrics = this._settings = null;
    }

    _addIndicator() {
        this._indicator?.destroy();
        this._indicator = new Indicator({
            settings: this._settings,
            tracker: this._tracker,
            ports: this._ports,
            guard: this._guard,
            openPreferences: () => this.openPreferences(),
            onOpen: () => {
                this._sampleApps();
                this._samplePorts();
            },
        });
        const side = this._settings.get_string('position');
        Main.panel.addToStatusArea(this.uuid, this._indicator, side === 'right' ? 0 : -1, side);
        if (this._state)
            this._indicator.setMetrics(this._state);
    }

    _schedule() {
        if (this._timer)
            GLib.Source.remove(this._timer);
        this._timer = GLib.timeout_add_seconds(
            GLib.PRIORITY_DEFAULT, this._settings.get_int('interval'), () => {
                this._tick();
                return GLib.SOURCE_CONTINUE;
            });
    }

    _tick() {
        const t = now();
        if (t - this._lastDisk >= DISK_REFRESH_MS) {
            this._lastDisk = t;
            this._metrics.refreshDisk(this._settings.get_string('disk-mount'), this._cancellable)
                .catch(() => {});
        }

        this._state = this._metrics.sample();
        this._indicator.setMetrics(this._state);
        this._guard.update(this._state);

        // Jarayonlarni sanash qimmatroq, shuning uchun faqat kerak paytda tezlashadi.
        const near = this._state.memPct >= this._settings.get_int('ram-threshold') - 10;
        const period = this._indicator.menu.isOpen ? 4000 : near ? 10000 : 60000;
        if (t - this._lastSample >= period)
            this._sampleApps();

        // Portlar faqat menyu ochiq turganda yangilanadi: fonda 0% ortiqcha yuklama.
        if (this._indicator.menu.isOpen && t - this._lastPortSample >= 4000)
            this._samplePorts();
    }

    _sampleApps() {
        this._lastSample = now();
        this._tracker.sample()
            .then(() => this._indicator?.refreshApps())
            .catch(e => {
                if (!e.matches?.(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED))
                    console.error(`Puls: ${e.message}\n${e.stack}`);
            });
    }

    _samplePorts() {
        this._lastPortSample = now();
        this._ports.sample()
            .then(() => this._indicator?.refreshPorts())
            .catch(e => {
                if (!e.matches?.(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED))
                    console.error(`Puls: ${e.message}\n${e.stack}`);
            });
    }
}
