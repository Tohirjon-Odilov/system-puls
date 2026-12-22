import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk';
import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

const MODES = ['off', 'suggest', 'auto'];
const POSITIONS = ['left', 'center', 'right'];

export default class PulsPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        window._settings = settings;

        const guard = new Adw.PreferencesPage({title: 'Himoyachi', icon_name: 'security-high-symbolic'});
        window.add(guard);
        const when = this._group(guard, "RAM to'lganda");
        this._combo(settings, when, 'mode', 'Nima qilinsin', MODES,
            ["Hech narsa", 'Yopishni taklif qilsin', "Ogohlantirib, o'zi yopsin"]);
        this._spin(settings, when, 'ram-threshold', "RAM to'ldi deb hisoblansin (%)", '');
        this._spin(settings, when, 'countdown-seconds', 'Avtomatik yopishdan oldin kutish (soniya)',
            "Shu vaqt ichida bekor qilish mumkin");
        this._spin(settings, when, 'cooldown-minutes', "Takliflar orasidagi tanaffus (daqiqa)", '');

        const unused = this._group(guard, 'Qaysi ilova ishlatilmayotgan hisoblanadi');
        this._spin(settings, unused, 'idle-minutes', 'Necha daqiqadan beri ochilmagan', '', 5);
        this._spin(settings, unused, 'cpu-limit', 'CPU sarfi shundan kam (%)',
            "Bitta yadroga nisbatan. Ko'proq sarflasa, band hisoblanadi");
        this._spin(settings, unused, 'min-app-mb', 'Kamida shuncha RAM olgan (MB)', '', 50);
        this._switch(settings, unused, 'quit-tray-apps', "Fonda qolganini ham to'xtatish",
            'Oynasi yopilgach trayda qoladigan ilovalar uchun, masalan Telegram');

        this._protected(settings, guard);

        const panel = new Adw.PreferencesPage({title: 'Panel', icon_name: 'utilities-system-monitor-symbolic'});
        window.add(panel);
        const shown = this._group(panel, "Panelda ko'rsatish");
        for (const [key, title] of [
            ['net', 'Tarmoq tezligi'], ['cpu', 'CPU'], ['temp', 'CPU harorati'],
            ['ram', 'RAM'], ['swap', 'Swap'], ['disk', 'Disk'],
        ])
            this._switch(settings, shown, `show-${key}`, title, '');
        const other = this._group(panel, 'Boshqa');
        this._combo(settings, other, 'position', 'Joylashuvi', POSITIONS, ['Chapda', "O'rtada", "O'ngda"]);
        this._spin(settings, other, 'interval', 'Yangilanish oralig\'i (soniya)', '');
        this._spin(settings, other, 'disk-warn', "Disk to'lganda ogohlantirish (%)", '');
        const mount = new Adw.EntryRow({title: 'Kuzatiladigan disk (papka yo\'li)', show_apply_button: true});
        mount.text = settings.get_string('disk-mount');
        mount.connect('apply', () => settings.set_string('disk-mount', mount.text.trim() || '/'));
        other.add(mount);
    }

    _group(page, title) {
        const group = new Adw.PreferencesGroup({title});
        page.add(group);
        return group;
    }

    _spin(settings, group, key, title, subtitle, step = 1) {
        const [, range] = settings.settings_schema.get_key(key).get_range().recursiveUnpack();
        const row = new Adw.SpinRow({
            title, subtitle,
            adjustment: new Gtk.Adjustment({
                lower: range[0], upper: range[1], step_increment: step, page_increment: step * 5,
            }),
        });
        settings.bind(key, row, 'value', Gio.SettingsBindFlags.DEFAULT);
        group.add(row);
    }

    _switch(settings, group, key, title, subtitle) {
        const row = new Adw.SwitchRow({title, subtitle});
        settings.bind(key, row, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(row);
    }

    _combo(settings, group, key, title, values, labels) {
        const row = new Adw.ComboRow({title, model: Gtk.StringList.new(labels)});
        const sync = () => (row.selected = values.indexOf(settings.get_string(key)));
        sync();
        settings.connect(`changed::${key}`, sync);
        row.connect('notify::selected', () => {
            if (values[row.selected] !== settings.get_string(key))
                settings.set_string(key, values[row.selected]);
        });
        group.add(row);
    }

    _protected(settings, page) {
        const group = this._group(page, 'Hech qachon yopilmaydigan ilovalar');
        group.description = "Ilova qo'shish uchun paneldagi menyuda uning yonidagi qulfni bosing";
        let rows = [];
        const sync = () => {
            rows.forEach(r => group.remove(r));
            rows = [];
            const ids = settings.get_strv('protected-apps');
            for (const id of ids) {
                const info = this._appInfo(id);
                if (!info)
                    continue; // o'rnatilmagan standart ilovalar chalg'itmasin
                const row = new Adw.ActionRow({title: info.get_display_name(), use_markup: false});
                const icon = info.get_icon();
                if (icon)
                    row.add_prefix(new Gtk.Image({gicon: icon, pixel_size: 32}));
                const remove = new Gtk.Button({
                    icon_name: 'user-trash-symbolic', valign: Gtk.Align.CENTER,
                    css_classes: ['flat'], tooltip_text: 'Himoyadan chiqarish',
                });
                remove.connect('clicked', () =>
                    settings.set_strv('protected-apps', settings.get_strv('protected-apps').filter(x => x !== id)));
                row.add_suffix(remove);
                group.add(row);
                rows.push(row);
            }
        };
        settings.connect('changed::protected-apps', sync);
        sync();
    }

    _appInfo(id) {
        return Gio.AppInfo.get_all().find(a => a.get_id() === id) ?? null;
    }
}
