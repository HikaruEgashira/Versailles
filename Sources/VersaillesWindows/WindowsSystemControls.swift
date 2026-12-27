import CWinNative
import VersaillesPlatform

extension SystemControls {
    /// The settings of this computer. None of them asks for an administrator.
    static func windows(volume: ListeningVolume) -> SystemControls {
        var controls = volume.controls
        controls.setBrightness = { change in
            var levels = [Float](repeating: 0, count: 256)
            let count = versailles_win_brightness_levels(&levels, 256)
            return await SystemControls.brightness(change, levels: Array(levels.prefix(Int(count))), read: {
                let level = versailles_win_brightness()
                return level >= 0 ? level : nil
            }, write: { versailles_win_set_brightness($0) != 0 })
        }
        controls.setDarkMode = { on in
            await SystemControls.settle({ $0 == (on ? 1 : 0) }, read: { versailles_win_dark_mode() },
                                        write: { versailles_win_set_dark_mode(on ? 1 : 0) != 0 })
        }
        controls.isWiFiOn = { SystemControls.wifiRadio() }
        controls.setWiFi = { on in
            await SystemControls.settle({ $0 == on }, read: { SystemControls.wifiRadio() }, write: { versailles_win_set_wifi(on ? 1 : 0) != 0 })
        }
        controls.showWiFiSettings = { versailles_win_show_wifi_settings() != 0 }
        return controls
    }

    private static func wifiRadio() -> Bool? {
        let radio = versailles_win_wifi_on()
        return radio < 0 ? nil : radio != 0
    }
}
