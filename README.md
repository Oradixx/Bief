# Bief

**Your AI quotas at a glance.**

[![Download for macOS](https://img.shields.io/badge/Download_for_macOS-2ea44f?style=for-the-badge)][archive-macos]

Free · ZIP that builds on your Mac · macOS 13 or later · or [install with Homebrew](#with-homebrew)

[Install](#install) · [Providers](#connect-a-provider) · [Privacy](#budget-and-privacy) · [Build](#build-and-test) · [License](#license-and-credits)

Bief shows the quotas of your AI assistants in the macOS menu bar. Pick a main provider and the icon shows its most used limit. Seven segments mean a weekly quota. Other periods, including the five-hour window, use a continuous arc. You can switch the icon to a full ring with the period, or to the logo with the percentage, from the **⋯** menu of the panel (**Style de la barre**). Click the icon to see the exact period, the percentage and the next reset when the provider reports it.

The app’s interface is currently in French. This page quotes its buttons as they appear, followed by their meaning.

<img src="docs/apercu-bief.png" alt="Bief gauge and panel with demo data: Claude at 24% of its five-hour window and 63% of its week." width="380">

<a id="installer-bief"></a>

## Install

Choose one of the two methods below. Both are free and compile the same app on your Mac. Bief targets macOS 13 or later (Apple Silicon and Intel) and needs Apple’s developer tools with Swift 5.9 or later. The first build can take a few minutes.

### From the Finder

**[Download Bief 0.2.2 for macOS (ZIP to build)][archive-macos]**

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

The initial search only checks which clients are present. **Suivre le quota** then allows Bief to query the client you chose. If you need to sign in, **Se connecter…** (sign in) starts the official flow in Terminal. An existing session is used when it is still valid. For a client installed in an unusual location, pick **Choisir l’exécutable…** (choose the executable) from its menu.

Each account must have access to the service concerned. Plan type and quotas depend on what the client can report. Some quota formats, Claude’s and Copilot’s in particular, may change with an update. The panel tells you when a reading fails.

## Budget and privacy

Expand the tracking section under a provider to see its history and enter the amount you pay. Numeric readings and the amounts you enter stay on your Mac. Neither the search nor the readings analyze your conversations or browser cookies. The clients you enable communicate with their own services. Bief has no account to create and no telemetry service.

## Build and test

To compile just the app into a working folder:

~~~sh
bash scripts/build.sh "$PWD/dist/Bief.app"
~~~

`bash scripts/package.sh dist` builds a local test DMG. The distribution command, `bash scripts/package.sh --release dist`, expects a **Developer ID Application** identity in `BIEF_SIGN_IDENTITY` and a notarytool profile name in `BIEF_NOTARY_PROFILE`. It signs the package, then submits it to Apple’s notary service. See [notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

The provider, budget and first-launch checks use fake data:

~~~sh
bash Tests/check.sh
~~~

To publish a new version, upload its installation ZIP first. Then put its URL and SHA-256 in [the Homebrew formula](Formula/bief.rb) and update the download link in this README. Before publishing the formula, check versions, links and checksum against the ZIP from the release with `bash Tests/check-homebrew.sh path/to/Bief-VERSION-installation.zip`. Keep every published archive unchanged.

The [first-run review](docs/premier-lancement.md) (in French) records the friction points this onboarding addresses.

## License and credits

Bief’s code is available under the [MIT License](LICENSE), including the code in release 0.2.1. Third-party material keeps its own terms.

Provider icons come from [OpenUsage](https://github.com/robinebers/openusage) and the [Mistral Vibe repository](https://github.com/mistralai/mistral-vibe). See [icon sources and notices](Notices/README.md). Bief is an independent app, not affiliated with or endorsed by these projects or providers. Names and logos belong to their owners.

[archive-macos]: https://github.com/Oradixx/Bief/releases/download/v0.2.2/Bief-0.2.2-installation.zip
