# Versailles

> 日本語と oMLX のローカルサーバー用の fork。送信や購入の前に確認しないなど、本家と動作が違う: [docs/fork.md](docs/fork.md)。
> 以下は本家の説明。Releases にあるのは本家の版で、この fork は `scripts/package-app.sh --install` でビルドする。

Versailles is a free, open-source voice assistant that uses your Mac, Windows PC
or Ubuntu computer for you. You speak or type, it looks at the screen, clicks,
types and scrolls, and you can stop it at any moment.

It is bring-your-own-key (BYOK): you choose the models and use your own API
keys or subscriptions. Nothing that exists today will be locked behind a paid
plan. It is written in Swift 6.

**Pre-alpha.** Things change quickly and some of them will break.

## Download and install

Get the installer and its `.sha256` file from
[Releases](https://github.com/Grasel-Labs/Versailles/releases).

### Mac

You need a Mac with Apple Silicon (M1 or later) and macOS 14 or later. The app
is signed by the developer and notarized by Apple.

1. Download `Versailles-<version>.dmg` and `Versailles-<version>.dmg.sha256`.
2. To check the download (optional), run this in the folder with both files:
   `shasum -a 256 -c Versailles-<version>.dmg.sha256`
3. Open the `.dmg`, drag Versailles to Applications, and open it from there. It
   lives in the menu bar and walks you through the setup.

From 0.2.1 on, Versailles updates itself: it downloads new versions in the
background and installs them when you restart from the menu or quit. You can
turn this off in Settings › General. To update an older version, quit it and
replace the copy in Applications.

### Windows

You need Windows 10 version 1709 or later, or Windows 11, on a 64-bit Intel or
AMD processor, or an ARM PC with Windows 11.

The installer has no paid digital certificate. Your browser or Windows may
warn you before you open it. Download it only from the Releases page.

1. Download `Versailles-Setup-<version>.exe` and
   `Versailles-Setup-<version>.exe.sha256`.
2. To check the file (optional), open PowerShell or Terminal in that folder, run
   `Get-FileHash .\Versailles-Setup-<version>.exe -Algorithm SHA256`, and
   compare the `Hash` with the code inside the `.sha256` file.
3. Open `Versailles-Setup-<version>.exe`. If you see **Windows protected your
   PC**, click **More info**. Check the file before choosing **Run anyway**.
   If Windows does not offer that option, stop here. Leave its protections on.
4. Click **Install**, leave **Launch Versailles** checked and click **Finish**.
   The installer runs under your account. The icon appears near the clock,
   sometimes behind the `^` arrow. On first launch, Versailles takes you
   through setup.

Step-by-step guide with screenshots (including browser warnings and Windows 11
Smart App Control): [docs/windows/install.md](docs/windows/install.md) (in
Portuguese: [docs/windows/instalar.md](docs/windows/instalar.md)).

Versailles checks the update signature and SHA-256 before installing an
update when you quit or click **Restart and Update**. If the new version
fails to start, the updater tries to restore the previous version. You can
turn off automatic updates in Settings › General.

What is different from the Mac:

- **Shortcut:** `Ctrl+Alt+Space` by default.
- **Voice:** download a local speech model during setup or in Settings › Voice.
  The app checks whether you have enough memory for it.
- **Permissions:** only the microphone. Windows does not ask before an app reads
  the screen, clicks or types.
- **Out of reach:** programs opened as administrator, and the password and
  permission windows of Windows.
- **Open tabs:** Edge and Chrome support the tab-search shortcut.

See [Not there yet](#not-there-yet) for what has not been proven on Windows.

### Linux

You need Ubuntu 26.04 with its own desktop (GNOME 50, on Wayland), on a 64-bit
Intel or AMD computer. Other distributions, other versions of GNOME, KDE and X11
are not supported.

1. Download `versailles_<version>_amd64.deb` and
   `versailles_<version>_amd64.deb.sha256`.
2. To check the download (optional), run this in the folder with both files:
   `sha256sum -c versailles_<version>_amd64.deb.sha256`
3. In that folder, run `sudo apt install ./versailles_<version>_amd64.deb`. It
   asks for the administrator password and also installs what the app needs from
   Ubuntu.
4. Open Versailles from the list of apps, then **log out and in again, once**.
   It brings a small GNOME extension, which GNOME loads only at login. The setup
   walks you through the rest.

- **Updates.** With automatic updates on, Versailles checks for new versions
  about once a day. It downloads the package and verifies the signature,
  filename, version and SHA-256. Click **Install** in Settings › General and
  enter the administrator password in the system prompt. Log out and back in
  to use the new version.
- **If the update fails.** If the installed app fails the installer's startup
  check, the installer tries to restore the previous version automatically.
  If the app passes that check but fails to open three times in a row, the
  GNOME extension offers to restore the saved copy. It can also offer this
  after an interrupted installation.
- **Go back.** Use the notification or right-click the Versailles app icon and
  choose **Go back to the previous version**. This requires a saved copy and
  administrator approval. Log out and back in after restoring the app. Your
  settings, keys and downloaded voices stay in place.
- **Remove:** `sudo apt remove versailles`. It also removes the saved previous
  version. Your settings, memory and downloaded voices stay in your home folder,
  and the keys stay in the system keyring.

This is the first Linux release. We tested it on virtual machines running
Ubuntu 26.04 with GNOME 50 on Wayland. The GNOME extension handles windows,
clicks and keystrokes. Locking the screen or suspending the computer stops
the current request and closes the microphone.

## What it does today

- **Voice or text.** Hold the shortcut to talk or tap it to type. The default
  is `⌥Space` on Mac and `Ctrl+Alt+Space` on Windows and Linux. If that
  combination is taken, Windows and Linux also try `Ctrl+Shift+Space`.
  Change it or try the keys in Settings › Shortcut.
- **Voice settings.** In Settings › Voice, you can test calling Versailles by
  name, lower playback volume while you speak and add names under
  **Words you use**. On Linux, this list helps with local transcription too.
  With local speech recognition, Versailles can start a clear first step
  while you finish speaking. If several app names match, it can wait for
  more words.
- **Open at login.** In Settings › General, turn on **Open with the computer**
  to start Versailles without opening a window when you sign in.
- **Acts on the screen.** Opens and closes apps, clicks, types, scrolls and
  works through requests with several steps. Say "click" and what a button or a
  link says.
- **Posts.** Likes, saves, reposts, comments, follows and unfollows for you, on
  X and other sites: "like Debora's post", "comment on this post: nice day",
  "stop following Ana Luz". When more than one post fits, it asks which one, and
  you answer "Caio's" or "the second one".
- **Writes and corrects.** With a note or a document open, "write a poem" goes
  straight into it. With another app in front, "create a note" (or document, or
  spreadsheet) opens Notes, Pages or Numbers on Mac, or Notepad (or an open
  notes app), Word, Excel or LibreOffice on Windows, and makes it there. Then
  say "go on", "make it shorter", "change the title to Tide" or "delete the last
  line". On Linux, naming a supported editor as the destination can start a
  new document. For text longer than 800 characters, Versailles tries to
  insert it all at once. If the app declines the insertion without taking
  any text, Versailles can fall back to typing.
- **Conversation.** With **Wake by voice** and **Keep listening after a
  request** enabled, you can follow up without repeating the name. Try
  "a bit more" or "now in English". On Windows and Linux this requires local
  speech recognition. Versailles remembers up to three recent exchanges for
  up to two minutes.
- **Browser.** Opens sites by name (including sites your browser history knows),
  switches tabs, searches open tabs (on Windows, Edge and Chrome support the
  tab-search shortcut), and searches YouTube, Google, Wikipedia, GitHub, Amazon
  and Mercado Livre (plus YouTube Music on Windows). In Firefox on Linux,
  ask for a tab in the current window by title or position. Versailles can
  find tabs outside the visible strip if Firefox reports them.
- **Music and video.** Play, pause, skip, volume and full screen.
- **Questions and sums.** Answers appear in the pill, the small panel where you
  talk to it, and can be read aloud. The app answers simple sums, the time and
  date (here or in another city), "good morning" and "who are you?" locally.
- **Confirmations.** A fresh install shows four categories in Settings ›
  Confirmations. **Buy or pay**, **Delete permanently** and **Passwords and
  installers** are on by default. **Send or publish** asks by default when
  you speak without the shortcut. After an update, older options you had
  enabled can still appear. The choices apply to actions you requested.
  For a simple form, a single attachment or an item shared with one person,
  **Send or publish** can apply if the request matches the screen.
  **Delete permanently** can apply when you clear a history. Password,
  card and tax ID fields remain blocked.
- **Purchases.** With **Buy or pay** on, Versailles asks when it identifies
  a step that could charge you. An unclear button on a payment page can
  trigger another question. Other checks still apply if you turn it off.
- **Answering.** Wait for the question to appear. Click an answer or, with
  local speech recognition, say "yes" or "no". A spoken "yes" can authorize
  a payment or permanent deletion without the app's name. During playback
  or a call, Versailles checks whether the voice seems to come from the room.
  If it doesn't accept your answer, repeat it or click. This also applies
  on Linux. On macOS before 14.2, hold the shortcut to say "yes" when the
  computer is quiet.
- **Stopping a request.** Press Escape twice or use the shortcut. With local
  speech recognition, you can also say "Versailles, stop". One Escape
  closes the bar or an open conversation. By default, moving the mouse,
  clicking or pressing a key also stops a request on all three systems.
  Linux ignores small pointer movements. You can turn off **Stop when I use
  the mouse or keyboard** in Settings › Confirmations. Escape, voice and the
  shortcut still work.

Simple commands such as opening an app or doing a sum can run locally
without a key. More complex requests may need a decision or text service.

The app follows your system's language: Portuguese if that is the first one,
English otherwise. Commands work in both.

## Model providers

You add them in Settings. Keys are stored in the macOS Keychain on Mac, in
Windows Credential Manager on Windows and in the system keyring on Linux.

| Used for | Options |
|---|---|
| Decisions (what to do next) | TypeSafe Jev, Google Gemini Decisions, OpenCode, QuebraGalho, or none (local commands only) |
| Text (multi-step requests, writing, answers) | OpenAI, Anthropic, Google Gemini, OpenRouter, Ollama, LM Studio, OpenCode, QuebraGalho, any OpenAI- or Anthropic-compatible endpoint, your ChatGPT plan, or your Claude subscription through an installed Claude Code (after a risk notice) |
| Speech to text (Mac) | Apple (on the Mac, macOS 26+), Apple + Parakeet (both on the Mac, checking each other; Apple Silicon; Parakeet Ultra, with 25 languages including English and Portuguese, is downloaded on request and works alone before macOS 26), or OpenAI-compatible (cloud) |
| Speech to text (Windows) | Download Parakeet v3 or Fluid Speech Pro in Settings › Voice. Local recognition needs no key. With both installed, a second model can check unclear phrases. An OpenAI-compatible online service can act as a backup. |
| Speech to text (Linux) | Download Parakeet v3 or Fluid Speech Pro in Settings › Voice. Local recognition needs no key. You can also configure an OpenAI-compatible service for spoken requests. |
| Spoken replies | Off by default. Use macOS voices on Mac, Windows voices on Windows, or eSpeak NG on Linux. On Linux you can download Piper voices in Portuguese and English. If a voice is unavailable, eSpeak NG reads the reply. You can also choose an OpenAI-compatible online service. |

For local Parakeet, the app lists a minimum of 8 GB of memory on Mac and
6 GB on Windows and Linux.

## Permissions

Only you can grant them. The app shows what is missing and opens the right page
in your system settings.

### Mac

| Permission | Why | Required |
|---|---|---|
| Accessibility | Read what is on screen and act on it | Yes |
| Screen & System Audio Recording | See images on the screen, and take the sound your Mac plays out of the microphone | No. Without it, the app only knows the text and buttons that apps report, and music on the speakers can cover your voice, so the app turns it down while you speak. For the music alone, macOS 14.2 or later can allow just the sound: click **Allow** on this line |
| Input Monitoring | Notice when you take over | Yes |
| Microphone, Speech Recognition | Voice | Only for voice |

### Windows

Windows does not ask for permissions to read the screen, click, type, or capture
system output for music filtering. Only **Microphone** access needs to be turned
on in Windows Settings › Privacy & security › Microphone (including desktop
apps) if you want to use voice.

Windows does not let Versailles act on programs opened as administrator, nor on
Windows password or UAC prompts.

### Linux

Open Versailles once, then log out and back in. If the GNOME extension
stays off, turn it on in the Extensions app. Versailles needs it to see
windows, click and type.

## Privacy

- **No telemetry.** The app sends no usage data or error reports on its own.
  The local error log is off until you turn it on. A problem report only leaves
  when you choose to copy, save or send it.
- **Speech recognition.** Local transcription runs on your computer on all
  three systems. If you use online transcription, that service receives the
  audio of the request. Compatible services may also receive your list of
  personal words. Listening for the name runs locally. On Linux, local mode
  also turns off online speech services.
- **Requests and screen content.** Your decision and text providers can
  receive your request, text from the screen and screenshots. A follow-up
  can include up to three recent exchanges from the last two minutes. If
  you ask Versailles to edit or continue a document, the text provider can
  receive that text too. Versailles keeps the recent conversation in memory.
- **Listening for the name is off by default.** When on, the microphone stays
  open while your screen is unlocked. macOS shows an orange dot, Windows
  shows a microphone on the taskbar and GNOME shows one at the top of the
  screen. During playback, Versailles uses recent audio in memory to tell
  your voice apart from sound coming from the computer. This audio buffer
  is never written to a file, error log or problem report.
- **Follow-up requests.** With **Keep listening after a request** on, words
  meant for someone else can reach your text service. On Mac and Windows,
  for up to 25 seconds after an exchange, Versailles may ask the service
  whether a phrase was meant for it. The service can receive short phrases,
  requests or lists of up to 25 words, with text from the front window and
  no picture.
  On Linux, Versailles makes that choice locally. A phrase it treats as a
  request may then go to the text service with screen content. Click the
  microphone to end the conversation early.
- **Your computer's sound cleans the microphone.** With the microphone open
  (also while it waits for its name) and another app playing through speakers,
  Versailles can use system audio to filter playback out of the microphone.
  On Mac this needs permission to capture system audio. Windows and Linux
  can read the output directly. The audio used for this comparison stays
  in memory.
- **Updates.** About once a day the app checks GitHub for a new version and
  defers downloads on metered networks or low battery. GitHub sees your IP
  address, as with any site. On Mac, Versailles checks the developer
  signature and Apple notarization. On Windows and Linux, it checks the
  signature against the author's key and verifies the SHA-256. On Linux,
  the system asks for the administrator password in its own window.
  Turn automatic updates off in Settings › General and the app only checks
  when you ask.
- **Browser history** is read locally (only after initial setup) to open sites
  by name. You can turn this off in Settings › Privacy.

## Not there yet

- On Linux: any system other than Ubuntu 26.04 with GNOME 50 on Wayland, and ARM
  computers.
- A TV, another device or people talking nearby can still confuse it. It only
  removes sound that comes from the same computer.
- Not proven on Windows yet: calling it by name, "stop" in the middle of a
  request, reminders and calendar, hearing you over music, and use for days on
  end. With AI models, it was tested on requests given as text, not by voice.
  It has not been tested on an ordinary Intel or AMD PC, or on Windows 10.
- On Windows, wait for a request to finish before holding the shortcut to
  speak again. Otherwise, the next request may be lost.
- On Windows, holding the shortcut without speaking sometimes becomes a short
  word, such as "Yeah", and is taken as a request.
- The MCP server (`versailles-mcp`) is only a placeholder.

## Build from source

### Mac

You need macOS 14 or later and Xcode 27 / Swift 6.4 or newer. Swift 6.3
(Xcode 26) crashes while compiling
`Sources/VersaillesMac/AppShell/ShellWindow.swift`.

```sh
git clone https://github.com/Grasel-Labs/Versailles
cd Versailles
scripts/package-app.sh --install
open ~/Applications/Versailles.app
```

The script signs the app with a stable local identity, so macOS permissions
survive rebuilds. The build stays outside the repository, in
`~/.versailles-build/`. Do not run the bare SwiftPM executable: macOS would give
the permissions to your terminal instead.

### Windows

Prerequisites, building `VersaillesWinApp`, packaging the installer, the
`versailles-win` CLI, and Windows platform internals are documented in
[docs/windows/build.md](docs/windows/build.md).

### Linux

Ubuntu 26.04 with its GNOME desktop (GNOME Shell 50, on Wayland). The Linux
build in CI uses Swift 6.4. Install these dependencies before packaging.

```sh
sudo apt install libglib2.0-dev libsecret-1-dev libgcrypt20-dev libpng-dev \
  libturbojpeg0-dev libpulse-dev libsqlite3-dev dpkg-dev openssl
scripts/package-linux.sh                        # a .deb in ~/.versailles-build/
sudo apt install ~/.versailles-build/versailles_*.deb
```

Open Versailles, then **log out and back in** to load the GNOME extension.
The extension draws the panel, questions and icon near the clock. The app
stores keys in the system keyring. In Settings › Voice, you can download a
local speech model and optional Piper voices for replies.

`versailles-linux` does from a terminal what is useful to diagnose: `probe`,
`windows`, `screenshot`, `run "…"`, `open`, `say`, `listen`, `permissions`,
`hardware` and `secrets`. The package leaves it out; `scripts/package-linux.sh
--diagnostics` puts it in one for a test machine. The ones that need the screen
work only with `Resources/linux/development.js` copied beside the extension,
which no package has. More in
[`docs/arquitetura/linux.md`](docs/arquitetura/linux.md) (Portuguese).

## Documentation

Design notes, measurements and the security model are in [`docs/`](docs/), in
Portuguese. Start with [`docs/PLANO.md`](docs/PLANO.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md), in Portuguese and English, before you
open an issue or a pull request.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
