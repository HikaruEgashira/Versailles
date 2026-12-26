import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';

import {Settings, installStyle} from './settings-view.js';

const app = new Adw.Application({application_id: 'dev.versailles.Versailles', flags: Gio.ApplicationFlags.NON_UNIQUE});
app.connect('activate', () => {
    installStyle();
    const settings = new Settings(app);
    const input = new Gio.DataInputStream({base_stream: new GioUnix.InputStream({fd: 0, close_fd: false})});
    const next = () => input.read_line_async(GLib.PRIORITY_DEFAULT, null, (_s, result) => {
        const [line] = input.read_line_finish_utf8(result);
        // The program ended, and its window with it.
        if (line === null) {
            app.quit();
            return;
        }
        const {open, section, update, ask, copy, save, level, close} = JSON.parse(line);
        if (open) {
            settings.show(open, section);
            settings.window.present();
        }
        if (update) settings.show(update);
        if (ask) settings.ask(ask);
        if (level !== undefined) settings.showLevel(level);
        if (copy !== undefined) settings.window.get_clipboard().set(copy);
        if (save) settings.save(save);
        if (close) settings.window.close();
        next();
    });
    next();
});
app.run([]);
