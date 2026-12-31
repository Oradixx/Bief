# Bief

**Your AI quotas at a glance.**

[![Download for macOS](https://img.shields.io/badge/Download_for_macOS-2ea44f?style=for-the-badge)][archive-macos]

Free · ZIP that builds on your Mac · macOS 13 or later · or [install with Homebrew](#with-homebrew)

[Install](#install) · [Providers](#connect-a-provider) · [Privacy](#budget-and-privacy) · [Build](#build-and-test) · [License](#license-and-credits)

Bief shows the quotas of your AI assistants in the macOS menu bar. Pick a main provider and the icon shows its most used limit. You can show up to three gauges instead, or let **Automatique** pick the limits most at risk. Seven segments mean a weekly quota. Other periods, including the five-hour window, use a continuous arc. You can switch the icon to a full ring with the period, or to the logo with the percentage, from the **⋯** menu of the panel (**Style de la barre**). Click the icon to see the exact period, the percentage and the next reset when the provider reports it.

The app’s interface is available in **English** and **French** (follows your macOS language by default, or switch in **Settings → Display**).

<img src="docs/apercu-bief.png" alt="Bief gauge and panel with demo data: Claude Pro at 24% of its five-hour window and 63% of its week, Codex Plus at 18%, Ollama local model status, and a seven-day model token breakdown." width="380">

## What you get

**In the panel.** The **Essential** tab offers three clear modes in **Settings → Display**: **My choices** (custom order), **By usage** (highest limits first), or **Priority** (only limits at risk of running out or with unused quota before reset, including a compact single-card view). Checked providers show their subscription plan badge next to their name, alongside optional **Local models** controls and Mac memory/thermal status. The **Subscriptions** tab shows your budget, the remaining providers, and groups those still at 0%. A **Compact** mode (`320 pt`), configurable **Quick launchers** for installed AI apps that are closed, and **Copy panel image** (without buttons, amounts or local servers; check before sharing) are built in.

**Project tasks.** **Project tasks…** opens a window with a to-do list per project, sorted by open tasks. Everything lives in one `tasks.json` file in Bief’s Application Support folder, so your agents can read and update it too. **Scan** imports project folders from T3 Code, Codex and Claude Code (read-only). A task added by another program while the window is open is kept, and Bief writes nothing while `tasks.json` cannot be read. If your own script writes it, take an exclusive `flock` on `tasks.json.lock` while you read and replace the file. To [add tasks from your phone](#tasks-from-your-phone), turn on the inbox.

**Refresh cadence.** Background checks default to every 15 minutes (pick **5 min**, **15 min**, **30 min**, **1 h** or **Manuel** in **Réglages → Affichage**), and opening the panel triggers an automatic refresh with a one-minute debounce.

**Pace, forecasts and arbitrage.** When the length of a quota window is known, a mark on the bar shows where steady use would be by now. Hover for the gap in points and the projected level at the next reset. A warning appears when, at the current pace, you would reach the limit before the reset, and a blue hint highlights windows that will leave a large share unused at reset (e.g. `70% left · resets in 3 h`). Under **My budget**, paid plans can also show a 30-day Claude API equivalent estimate and flag subscriptions unused for several days. Optional **resume notifications** can alert you when a saturated window (≥ 90%) resets. These are straight-line estimates, not promises.

**Weekly history.** Under **Budget et historique**, weekly quotas show this week against the previous one and steady use, and the highest reading of each week Bief has kept (eight weeks).

**Local models (optional).** Add local Ollama (`/api/ps`), LM Studio 0.4+ (`/api/v1/models`), `llama-server` router (`/models`) or OpenAI-compatible (`/v1/models`) servers in **Settings → Local models** (one-click presets or a custom URL) to track loaded models, load or unload them with a per-model switch (restricted to `127.0.0.1` / `localhost`), open Ollama or LM Studio when offline, and monitor Mac memory/thermal pressure in **Essential**.

**Model breakdown (optional, off by default).** Turn on **Répartition des modèles** in **Réglages → Affichage** to see tokens per model over 1, 7 or 30 rolling days, counted from local logs and SQLite history written by **Claude Code**, **Codex**, **Mistral Vibe**, **Antigravity** and **OpenCode**, with an estimate of the Claude part at public API prices. Cache reads are excluded. Codex and Vibe sessions are counted event by event, each difference going to the model active at that moment, so a session that started before the period only counts what happened inside it. Vibe logs the model once when the session starts.

**Plans and budget.** Enter what you really pay, with an optional renewal date and end of offer. Bief compares it with the public plans it ships for Claude, ChatGPT, GitHub Copilot, Kiro, Google AI and Mistral, including student offers if you ask for them, and you can add other subscriptions by name. Totals are kept per currency, without conversion. Prices carry the date they were checked and may be out of date.

**Settings.** **Settings…** opens one window for providers, display (cadence, Essential mode, launchers), the menu bar, local models and subscriptions. For the menu bar, tick up to three of: the most used limit of your main provider, the most used limit overall, or any specific limit. **Automatic** shows up to 1, 2 or 3 priority limits (exhaustion risk first, then unused quotas to finish before reset or expiring credits), falling back to the earliest-resetting limits if all are exhausted.

<a id="installer-bief"></a>

## Install

Choose one of the two methods below. Both are free and compile the same app on your Mac. Bief targets macOS 13 or later (Apple Silicon and Intel) and needs Apple’s developer tools with Swift 5.9 or later. The first build can take a few minutes.

### From the Finder

**[Download Bief 0.4.6 for macOS (ZIP to build)][archive-macos]**

1. Unzip the archive and open **Install.command**. If Apple’s tools are missing, accept their installation (**Install.command** asks in French; press **Return** to say yes), then run **Install.command** again. Apple may ask for an administrator account.
2. The script installs **Bief.app** in your personal Applications folder and opens it.

macOS may block double-clicking a downloaded script. In that case, you can read **Install.command** in a text editor first. Then open Terminal, type `bash` followed by a space, drag **Install.command** into the window and press **Return**.

To update, quit Bief and run the installer from the new version. To uninstall, quit it and delete `~/Applications/Bief.app`.

<a id="avec-homebrew"></a>

### With Homebrew

If you already use [Homebrew](https://brew.sh/) on a [supported version of macOS](https://docs.brew.sh/Support-Tiers), add Bief’s repository and install its formula:

~~~sh
brew tap oradixx/bief https://github.com/Oradixx/Bief.git
brew install oradixx/bief/bief
bief
~~~

You only need the first command once. The `bief` command opens the app from the folder Homebrew manages. After a restart, launch it with the same command. If Apple’s tools are missing, run `xcode-select --install`, wait for the installation to finish, then run `brew install` again.

To update, quit Bief, run `brew update` then `brew upgrade oradixx/bief/bief`, and reopen it with `bief`. To uninstall, quit Bief and run `brew uninstall oradixx/bief/bief`. If Homebrew reports that an older version is still installed, `brew uninstall --force oradixx/bief/bief` removes every version of Bief installed by Homebrew.

### Switching methods or upgrading from M5Bar Public

Both methods share the same settings, payments and readings. Use only one copy at a time so that two processes never write to the same history. If you change methods, quit and uninstall the old copy before launching the new one. This also applies to `~/Applications/M5Bar Public.app` if you move straight from that earlier public edition to Homebrew.

If you used **M5Bar Public**, quit it before running the installer. Bief keeps that edition’s settings, budget and history. Its local files are in `~/Library/Application Support/io.github.oradixx.M5Bar/`, and your provider choices are stored in `~/Library/Preferences/io.github.oradixx.M5Bar.plist`. Uninstalling the app keeps this data for a reinstall.

### First launch

Under **Tes fournisseurs** (your providers), click **Suivre le quota** (track quota) next to a detected client. The icon appears in the menu bar. [See the setup screen](docs/premier-lancement.png).

The same window links to [AI Library](https://oradixx.github.io/AI-library/) and its [Skills section](https://oradixx.github.io/AI-library/#rayon=Skills).

## Connect a provider

| Provider | Client used |
| --- | --- |
| Claude | [Claude Code](https://code.claude.com/docs/en/setup) |
| Codex | [Codex CLI](https://developers.openai.com/codex/cli) |
| GitHub Copilot | [GitHub CLI](https://cli.github.com/) |
| Kiro | [Kiro CLI](https://kiro.dev/cli/) 3.4 or later |
| Antigravity | [Antigravity CLI](https://antigravity.google/product/antigravity-cli) 1.5.22 or later |
| Mistral Vibe | [Vibe](https://docs.mistral.ai/vibe/code/cli) and its app-server |
| OpenCode | [OpenCode](https://opencode.ai/) (`opencode stats`) |
| OpenRouter | [OpenRouter](https://openrouter.ai/) API key (stored in macOS Keychain) |

You can also click **Ajouter…** in **Tes fournisseurs** to track custom providers from a local JSON quota file or an executable script, using the built-in schema reference and **Tester** button.

The initial search only checks which clients are present. **Suivre le quota** then allows Bief to query the client you chose. If you need to sign in, **Se connecter…** (sign in) starts the official flow in Terminal. An existing session is used when it is still valid. For a client installed in an unusual location, pick **Choisir l’exécutable…** (choose the executable) from its menu.

Each account must have access to the service concerned. Plan type and quotas depend on what the client can report. Some quota formats, Claude’s and Copilot’s in particular, may change with an update. The panel tells you when a reading fails.

## Budget and privacy

Expand **Budget et historique** under a provider to see its history; **Ajouter…** opens its subscription, where you enter what you pay. Numeric readings and what you enter stay on your Mac. Neither the search nor the quota readings look at your conversations or browser cookies. The clients you enable communicate with their own services. Bief has no account to create and no telemetry service.

Two features go further, and you should know what they do:

- **Model breakdown**, only if you turn it on: Bief reads local session logs and conversation databases in `~/.claude/projects`, `~/.codex`, `~/.vibe`, `~/.gemini/antigravity*/conversations` and `~/.local/share/opencode/opencode.db`. Those files also contain your conversations. Bief keeps only token counts and model names in memory, and sends nothing.
- **Local models**, only if you configure servers: Bief queries the local server endpoints you explicitly add (without cookies or redirects) and only allows load/unload `POST` requests to `http://127.0.0.1` or `http://localhost`.
- **OpenRouter**, only if you save an API key: the key is stored exclusively in the macOS Keychain and sent only over HTTPS to `openrouter.ai` (no cookies, no redirects).
- **Price check**, off by default: turn on **Vérifier les prix en ligne** in **Réglages → Abonnements et budget**, and, only if you follow Kiro or GitHub Copilot or entered a payment for them, about once a week Bief downloads the public pricing pages of that service (`kiro.dev`, `docs.github.com`), without account, cookie or redirect. Those servers see your IP address and the fixed name `Bief`. While it is off, no request is made and the prices shipped with the app are used. A downloaded amount is kept only if it stays between half and three times the shipped price of the same plan. Only the amounts and the check date are stored; if a page changes shape, the shipped prices stay.

Everything Bief writes is in `~/Library/Application Support/io.github.oradixx.M5Bar/`: `usage-history.json`, `payments.json`, `plan-prices.json`, `custom-providers.json` and `status.json` (see below). The folder is named after the app's bundle identifier, so a differently packaged edition writes to its own folder.

## Tasks from your phone

Off by default. In **Project tasks…**, click the tray button at the bottom of the sidebar and choose a folder that your Mac and phone both sync, for example a new folder in iCloud Drive, or one shared with Syncthing. Use an empty folder dedicated to this.

- Each `.txt` file in that folder (not in subfolders) becomes one task in a project called **Inbox** (**Boîte de réception** in French). Line breaks become spaces.
- Bief looks every 30 seconds while it is running, and when you open the tasks window. It waits until a file has been untouched for a few seconds and, with iCloud Drive, until it is downloaded.
- The file is deleted only after the task is saved. The same file seen twice is not added twice.
- Empty files, files over 8 KB and files that are not readable UTF-8 text stay in the folder, and the tasks window says how many.
- Point only one Mac at a given folder, or both may import the same file.

### iOS Shortcut (iCloud Drive)

These steps describe Apple’s Shortcuts app; labels may differ between iOS versions, and the shortcut has not been tested on an iPhone by this project.

1. On the Mac, create a folder such as `Bief Inbox` in iCloud Drive and select it in Bief. On the iPhone, check that it shows up in **Files → iCloud Drive**.
2. In **Shortcuts**, tap **+** and name the shortcut **New task**.
3. Add **Ask for Input**: type **Text**, prompt `Task?`.
4. Add **Format Date**: date **Current Date**, format **Custom**, `yyyyMMdd-HHmmss`.
5. Add **Save File** and set its input to **Provided Input**. Turn **Ask Where to Save** off, pick the `Bief Inbox` folder, and set **Subpath** to `task-`, the **Formatted Date** variable, then `.txt`.
6. Run it once and allow the access it asks for. The file should appear in the folder, then turn into a task on the Mac.
7. Optionally, add it to the Home Screen, a widget, the Action button, or say its name to Siri.

With Syncthing, share the folder with a Syncthing client on the phone and save into that folder from the same shortcut.

## Scripts and agents

After each reading, Bief writes `status.json` in that folder (atomically, mode `0600`, no server and no daemon). It holds, per provider, its id and name, state (`ready`, `signedOut`, `failed`, `loading`, `idle`), plan, reading date and quota windows (`usedPercent`, `resetsAt`). It never contains a key, token, path, server address or error message. **Réglages → Affichage** can turn the file off, and adds, only if you tick them, your monthly budget amounts (`budget`) and local model status (`localModels`). Unknown values are omitted, never `null`. The `version` field changes when the schema breaks.

~~~json
{
  "version": 1,
  "app": "Bief",
  "generatedAt": "2027-01-15T08:00:00Z",
  "providers": [
    { "id": "claude", "name": "Claude", "state": "ready", "plan": "Pro", "readAt": "2027-01-15T07:59:00Z",
      "windows": [{ "id": "5h", "title": "Session", "usedPercent": 42, "resetsAt": "2027-01-15T09:00:00Z", "weekly": false }] }
  ]
}
~~~

`Bief.app/Contents/MacOS/Bief --json` prints the latest `status.json` on standard output and exits, without opening the interface (exit code 1 if there is none yet). Add `--refresh` to read the followed providers first (up to 90 s). A symbolic link makes it handy:

~~~sh
ln -s /Applications/Bief.app/Contents/MacOS/Bief ~/.local/bin/bief
bief --json | jq -r '.providers[] | "\(.name): \(.windows | map(.usedPercent // 0) | max)%"'
# Terminal bar (e.g. tmux status-right): the most used window across providers
bief --json | jq -r '[.providers[].windows[].usedPercent // 0] | max | "AI \(.)%"'
~~~

## Build and test

To compile just the app into a working folder:

~~~sh
bash scripts/build.sh "$PWD/dist/Bief.app"
~~~

`bash scripts/package.sh dist` builds a local test DMG. The distribution command, `bash scripts/package.sh --release dist`, expects a **Developer ID Application** identity in `BIEF_SIGN_IDENTITY` and a notarytool profile name in `BIEF_NOTARY_PROFILE`. It signs the package, then submits it to Apple’s notary service. See [notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

The checks use fake data and never touch the network:

~~~sh
bash Tests/check.sh
~~~

To publish a new version, upload its installation ZIP first. Then put its URL and SHA-256 in [the Homebrew formula](Formula/bief.rb) and update the download link in this README. Before publishing the formula, check versions, links and checksum against the ZIP from the release with `bash Tests/check-homebrew.sh path/to/Bief-VERSION-installation.zip`. Keep every published archive unchanged.

The [first-run review](docs/premier-lancement.md) (in French) records the friction points this onboarding addresses.

## License and credits

Bief’s code is available under the [MIT License](LICENSE), including the code in release 0.2.1. Third-party material keeps its own terms.

Provider icons come from [OpenUsage](https://github.com/robinebers/openusage) and the [Mistral Vibe repository](https://github.com/mistralai/mistral-vibe). See [icon sources and notices](Notices/README.md). Bief is an independent app, not affiliated with or endorsed by these projects or providers. Names and logos belong to their owners.

[archive-macos]: https://github.com/Oradixx/Bief/releases/download/v0.4.6/Bief-0.4.6-installation.zip
