# <picture><source media="(prefers-color-scheme: dark)" srcset="assets/icons/dux-software-depot-dark.svg"><img src="assets/icons/dux-software-depot-light.svg" alt="" width="42"></picture> Dux Software Depot

[![Release](https://img.shields.io/github/v/release/vinceecniv/DuxSoftwareDepot?label=release&color=6750A4)](https://github.com/vinceecniv/DuxSoftwareDepot/releases)
[![Checks](https://github.com/vinceecniv/DuxSoftwareDepot/actions/workflows/checks.yml/badge.svg)](https://github.com/vinceecniv/DuxSoftwareDepot/actions/workflows/checks.yml)
[![License](https://img.shields.io/badge/license-MIT-informational)](LICENSE)
![Status](https://img.shields.io/badge/status-beta-orange)
![DMS](https://img.shields.io/badge/DMS-%E2%89%A5%202.0-6750A4)
[![Languages](https://img.shields.io/badge/languages-16-6750A4)](#languages)

**Manages** ![System packages](https://img.shields.io/badge/system%20packages-dnf%20%C2%B7%20apt%20%C2%B7%20pacman%20%C2%B7%20rpm--ostree-4A4458)
![Flatpak](https://img.shields.io/badge/Flatpak-4A4458)
![AppImage](https://img.shields.io/badge/AppImage-4A4458)
![Firmware](https://img.shields.io/badge/firmware-fwupd%20%C2%B7%20LVFS-4A4458)
![DMS plugins](https://img.shields.io/badge/DMS%20plugins-4A4458)
![Homebrew](https://img.shields.io/badge/Homebrew-4A4458)
![Snap](https://img.shields.io/badge/Snap-new%20%C2%B7%20beta-orange)

A software and updates center for
[Dux Shell](https://github.com/duxlabs-dev/dux-shell) (DMS, formerly
DankMaterialShell). It does what the built-in updater does, and adds a live
update dashboard, release notes, an app store with reviews, [AppImage
management](#appimages), app lists to share, firmware and a log of everything it
did. No terminal needed.

![The update dashboard: how urgent the updates are, what they touch, and a tile
for every project](screenshot.png)

> [!NOTE]
> **Unofficial.** A community plugin by an independent developer, not a Dux Labs
> product; the name is used with their permission. Please report problems [in
> this repository](https://github.com/vinceecniv/DuxSoftwareDepot/issues), not
> to them.

Until October 2026 it was called **Dank Software Depot**. Existing installs keep
working, and the plugin id is still `dankSoftwareDepot`.

## Quick start

```bash
dms plugins install dankSoftwareDepot
dms restart
```

Then enable **Dux Software Depot** in DMS Settings → Plugins. See
[Requirements](#requirements) and [Installation](#installation) for the details.

## What works where

The plugin is in **beta**: actively developed, and things may move around.

| System | State |
|---|---|
| Fedora, Nobara | Supported |
| RHEL, CentOS Stream, AlmaLinux, Rocky | Supported through dnf 4, without package changelogs |
| Debian, Ubuntu | Supported |
| Arch | Supported, tested in containers. An update run is always the full upgrade (`pacman -Su`) |
| Atomic Fedora | Experimental. Changes go through `rpm-ostree` and land in the next boot |
| openSUSE Leap 16.1 | Experimental. Zypper changes the running system |
| openSUSE Leap 16.1 Micro (transactional) | Experimental. `transactional-update` stages changes in a Btrfs snapshot for the next boot |
| Flatpak, AppImage, firmware | The same everywhere |
| Snap | Beta, and not yet in daily use |

**AUR** updates open a terminal with the PKGBUILD review by default. *Update AUR
packages without a terminal* runs paru or yay in the background instead, without
that review. `-git` packages are included once devel is on in your helper
(`yay -Y --devel --save`, or `Devel` in `paru.conf`).

**openSUSE Leap 16.1** supports browsing, installation, removal, selected
updates and full system updates. On transactional Leap, a full update uses
`UPDATE_METHOD` from the system configuration. For every package change,
Dux runs `transactional-update --continue`. This creates a new snapshot from
the system default, even if an automatic update or rollback selected it. The
new snapshot becomes the default for the next boot. Dux does not reboot for you.

Zypper can refuse a preview without root access. In that case Dux cannot list
which additional packages a removal would affect. Repository changes and
package downgrades are not available. Other openSUSE versions and systems
where Dux cannot confirm the update mode are browse-only for native packages.
Flatpak works independently.

[PROTOCOL.md](docs/PROTOCOL.md) has the differences per backend.

## Updates

- **Is it urgent?** One line says so, with the vulnerabilities to close, what the
  updates touch and whether a restart follows
- **Every project a tile**, marked for security, your desktop, favorites and apps
  you use. Click one for its release notes and CVEs
- **Live while it runs**: tiles fill up, and you see the download speed, each
  phase and the time left
- **Afterwards**: what still runs the old version, and whether to restart. Every
  run stays in the log
- **Held packages** are left alone: your own holds and those of the package
  manager. You are told when a hold blocks a security fix
- **Failures are explained** on the package itself, with the tool's own output
- **Automatic updates**: off, notify only, or install Flatpaks
- **Fedora release upgrades**: what one involves before anything is downloaded
- **Arch news**, when there is something unread

Prefer a plain list? Switch off *Update dashboard* in the settings.

| ![A run in progress: time left, download graph, phases, and tiles filling up](screenshots/update-in-progress.png) | ![The dashboard when up to date: the last run, its projects and the system](screenshots/updates-dashboard.png) |
|---|---|
| **A run in progress**, every tile filling as its packages install. | **Up to date**, with what the last run changed. |

### In the bar

The pill shows the number of updates, counts along during a run, and turns into
a restart icon when one is recommended. Its popout is the dashboard in small. You
can also have a click open the window, or hide the pill when everything is up to
date. On DMS 2.2+, a run also shows in the island.

| ![The bar popout: how urgent the updates are, a tile per project, and Update All](screenshots/popout.png) | ![The details of an update, with what is new and the vulnerabilities it fixes](screenshots/security-changelog.png) |
|---|---|
| **The popout**, opened from the bar. | **An update in detail**: what is new, and what it fixes. |

## Installed software

- **Everything in one list**: Flatpaks, system packages, AppImages, snaps,
  Homebrew and DMS plugins, with search, filters and sorting
- **Details** with screenshots, ratings and reviews, release notes and sandbox
  permissions. You can write a review too
- **Actions**: open, uninstall, hold, or go back to a previous version

| ![The Installed tab: search, source filters, and applications before other packages](screenshots/installed-library.png) | ![The details of VLC: screenshots, description and where it comes from](screenshots/app-details.png) |
|---|---|
| **Everything installed**, applications first. | **App details**, shared with the Install tab. |

## Finding and installing apps

- **A storefront** by category, most-downloaded first
- **One search** across your repositories, Flathub, AppImages and command-line
  tools. Copr, Homebrew and the Snap Store are one press away
- **Compare sources** when an app has several: version, size, sandboxing and who
  built it
- **Software sources**: switch repositories and Flatpak remotes on or off, and add
  RPM Fusion, Flathub or a Copr in one click (apt and pacman: view only)

| ![The Install tab: popular apps by category, with ratings and a source button](screenshots/install-storefront.png) | ![Software sources: Flatpak remotes and well-known sources to add](screenshots/software-sources.png) |
|---|---|
| **The storefront**, before you type anything. | **Software sources**, in one place. |

### Lists of apps

- **Install several at once**: press + on every app you want, from any source.
  One that fails does not stop the rest
- **Share your apps** as a file or as text, with a name, a description and a note
  per app. Search and filter by source to pick what goes in. A list holds no
  computer name, folders or commands
- **Open a list** from a file, a link or pasted text. You first see what you
  already have, what is ready and what is not available here, also when it was
  made on another distribution
- **You decide on the extras**: a Copr or start options are shown separately and
  are off until you switch them on

### AppImages

- **Install** from the catalogue, GitHub, a URL or a file. The app gets an icon and
  a menu entry, and lands in `~/AppImages`, the folder
  Gearlever uses, or one you choose
- **Or just run it**: *Run* starts the file where it is and installs nothing
- **Double-click** a `.appimage` to open it here, once you switch that on in the
  settings. Nothing in the file runs until you say so
- **Updates** come from the project named in the AppImage, or the one you link it
  to: GitHub, GitLab, Codeberg, Forgejo or a fixed download link
- **Start options** go into the menu entry and stay after an update
- **Uninstall** moves the file to the trash and removes its menu entry and icon.
  AppImages you already had are picked up too, with the update source you set in
  Gear Lever

<img src="screenshots/appimage-install.png" alt="Opening an AppImage: run it, or replace the version already installed" width="480">

## Firmware and log

- **Firmware** lists your devices, their versions and which can be updated through
  fwupd. Pending firmware updates join Update All
- **Log** keeps two years of updates, installs, removals and holds, and names the
  packages that changed outside the app

| ![The Firmware tab: devices with their version and whether they can be updated](screenshots/firmware-devices.png) | ![The Log tab: a chart of runs above a timeline of what happened](screenshots/log-history.png) |
|---|---|
| **Firmware**, per device. | **The log**, with every run. |

## Settings and shortcuts

The gear holds all settings, and **Ctrl+K** finds every tab and action. The check
interval and ignored packages stay in DMS.

*Window* opens the app floating or tiled without a window rule, on niri, Hyprland,
Sway, Scroll, Miracle and Mango.

*Authorise with sudo* is for machines with a `NOPASSWD` sudoers rule: commands run
through `sudo -n`, with the usual password prompt as the fallback.

| ![The plugin settings](screenshots/plugin-settings.png) | ![The command palette with tabs and actions](screenshots/command-palette.png) |
|---|---|
| **Settings.** | **Ctrl+K.** |

## Languages

English, Dutch, German, French, Spanish, Portuguese, Italian, Polish, Swedish,
Ukrainian, Russian, Hungarian, Japanese, Korean, Vietnamese and Simplified
Chinese. The plugin follows the language of DMS. To add one, put a file next to
the others in `translations/`.

## Requirements

- A distribution from [What works where](#what-works-where)
- DMS ≥ 2.0 with the `sysupdate` daemon capability
- `python3` and `flatpak`, optionally `fwupd`, optionally Homebrew, optionally
  `snapd` (with its socket enabled; on Fedora and Arch, snaps with classic
  confinement also need `sudo ln -s /var/lib/snapd/snap /snap`)
- Package-manager tools or bindings for your distro:
  - Fedora: `python3-libdnf5` (**not** part of a default install)
  - RHEL, CentOS Stream, AlmaLinux, Rocky: `python3-dnf` (always installed)
  - Atomic Fedora: nothing extra — `rpm-ostree` is the image's own tool
  - Debian/Ubuntu: `python3-apt` (usually preinstalled)
  - Arch: `pyalpm`
  - Leap 16.1: `zypper` and `rpm`. The transactional variant uses its existing
    `transactional-update`, `tukit`, `findmnt` and `btrfs` tools. Neither variant
    needs PackageKit, a transactional wrapper or Python bindings for Zypper.
- Flatpak bindings — PyGObject *and* the Flatpak typelib, which are two
  packages:
  - Fedora: `python3-gobject-base` (the typelib comes with `flatpak-libs`)
  - Debian/Ubuntu: `python3-gi` **and** `gir1.2-flatpak-1.0`, which `flatpak`
    does not pull in
  - Arch: `python-gobject`
  - Leap 16.1: `python3-gobject` and `typelib-1_0-Flatpak-1_0`

The plugin checks system and Flatpak requirements separately at startup.
It offers to install missing packages where supported. On openSUSE, install
missing requirements with the system tools.

Optional, for AppImage icons on Python older than 3.14: `python3-zstandard`
(`python-zstandard` on Arch). Most AppImages are zstd-compressed, and the
plugin reads their icon and name without running them; without a zstd module
those show a generic icon. Python 3.14 has one built in.

Optional, for richer app information: the AppStream catalog for your distro —
`appstream-data` on Fedora, `appstream` on Debian/Ubuntu,
`archlinux-appstream-data` on Arch. Without it the plugin falls back to package
summaries and the icons in your desktop entries, so apps still look like apps.

## Installation

```bash
dms plugins install dankSoftwareDepot
dms restart
```

Or by hand (before Dux Shell 2.0 the folder was `~/.config/DankMaterialShell`):

```bash
git clone https://github.com/vinceecniv/DuxSoftwareDepot ~/.config/dms/plugins/dankSoftwareDepot
dms restart
```

Enable **Dux Software Depot** in DMS Settings → Plugins; its settings page puts
the widget on the bar. For an entry in your app launcher, use **Settings → Show
in app launcher**. It needs no root, and switching it off removes it again.

<details>
<summary>The same by hand</summary>

```bash
sed "s|@OPEN@|$PWD/scripts/open.sh|" io.github.vinceecniv.DuxSoftwareDepot.desktop \
  > ~/.local/share/applications/io.github.vinceecniv.DuxSoftwareDepot.desktop
chmod +x scripts/open.sh
install -Dm644 assets/icons/dux-software-depot-dark.svg \
  ~/.local/share/icons/hicolor/scalable/apps/dux-software-depot.svg
install -Dm644 assets/icons/dux-software-depot-symbolic.svg \
  ~/.local/share/icons/hicolor/symbolic/apps/dux-software-depot-symbolic.svg
update-desktop-database ~/.local/share/applications
```

Do not skip the icons: without them the launcher shows a blank one. An entry
from an older version is rewritten automatically.

</details>

### IPC

```bash
dms ipc call dankSoftwareDepot open      # open the window
dms ipc call dankSoftwareDepot toggle
dms ipc call dankSoftwareDepot tab 2     # a specific tab (0-4)
dms ipc call dankSoftwareDepot check     # trigger an update check
dms ipc call dankSoftwareDepot updateAll
dms ipc call dankSoftwareDepot updateFlatpakOne org.example.App
dms ipc call dankSoftwareDepot openAppimage /path/to/App.AppImage
```

## Network and privacy

**No tracking of any kind**: no analytics, telemetry or crash reports, and
nothing is ever sent to the author.

Most requests happen because you opened, checked or pressed something. The
exceptions are the daily check for a new version of the plugin and what comes
with the update checks; the table lists them all.

<details>
<summary>Every address it contacts, and why</summary>

| Where | What for | When |
|---|---|---|
| your configured repositories, Flatpak remotes, LVFS | the package work itself: metadata, downloads, firmware | checking and updating |
| `raw.githubusercontent.com` | this plugin's own `plugin.json` and `CHANGELOG.md`, to offer its update | 30 seconds after the shell starts, then daily; never on a symlinked install |
| `odrs.gnome.org` | star ratings and review texts (Open Desktop Ratings Service) | opening an app's details |
| `flathub.org/api/v2` | install counts, download size, sandbox permissions, verified status | opening a Flatpak app's details |
| `flathub.org/api/v2` | installs over the last month for the thousand most-installed apps, which is what orders the storefront | once a day, when the Install tab is loaded |
| the screenshot URLs in AppStream data | the screenshots themselves, cached locally for 30 days | opening an app's details |
| `appimage.github.io`, `api.github.com`, or the site you linked (GitLab, Codeberg, …) | the AppImage catalogue and the releases of an AppImage's linked project | the Install tab and AppImage updates |
| `api.github.com` | for a package built from git, the notes of the release being installed or the commits between two snapshots | opening the details of such an update; cached a day, and a package not built from git never asks |
| `api.github.com` | release notes for the dashboard: what a project published for that version, or the commits between two git builds | when updates are found and when a run starts or ends: at most eight requests each, forty with a GitHub login. *Release notes from the projects* in the settings switches it off |
| `bodhi.fedoraproject.org` | which Fedora releases are current, for the release-upgrade notice | the upgrade check |
| `formulae.brew.sh`, `github.com`, `ghcr.io` | Homebrew's own traffic, run by brew rather than by this plugin | only where brew is installed — the index at most every six hours, bottles only during an update you started |
| `api.snapcraft.io` and the Snap Store's CDN | snapd's own traffic, asked for by this plugin through snapd | only where snapd is installed — which snaps have a newer revision at every check, searches when you press Search the Snap Store, downloads only during an update or install you started |
| `archlinux.org` | the Arch news feed | on Arch only, at most every six hours while the window is open |
| `copr.fedorainfracloud.org` | which Coprs build a package matching your search, and for which Fedora | only when you press Search Copr; cached six hours |
| `mirrors.rpmfusion.org`, `dl.flathub.org`, `nightly.gnome.org`, `cdn.kde.org`, `registry.fedoraproject.org` | fetching a source you asked to add | only when you press Add in Software sources |

When the `gh` tool is logged in to GitHub (or `GH_TOKEN`/`GITHUB_TOKEN` is set),
requests to `api.github.com` carry that login, so GitHub allows 5000 an hour
instead of 60. It is sent nowhere else; `DSD_NO_GITHUB_LOGIN=1` leaves it out.

</details>

**Reviews** are the one place where something about you can leave the machine:

- **Reading** them sends a `user_hash` that is the same for every installation,
  because ODRS requires the field.
- **Writing** one sends a hash of your username and `/etc/machine-id`, and the
  display name you type. Leave the name empty and your login name is published
  instead. Nothing is sent until you press the button.

**On this machine only:** the dashboard reads DMS's launcher history
(`~/.local/state/dms/appusage.json`) to know which apps you use, and keeps each
run in `~/.local/share/dankSoftwareDepot/editions`.

## Support the project

- **[Upvote it in the DMS plugin
  directory](https://github.com/duxlabs-dev/dux-plugin-registry/issues/720)**
  with a 👍 on the issue
- **[Star the repository](https://github.com/vinceecniv/DuxSoftwareDepot)**
- **[Report a bug or request a feature](https://github.com/vinceecniv/DuxSoftwareDepot/issues)**

## Development

[DEVELOPMENT.md](docs/DEVELOPMENT.md) covers the architecture, the checks, and how to
record an update run and play it back.

## License

MIT, see [LICENSE](LICENSE).
