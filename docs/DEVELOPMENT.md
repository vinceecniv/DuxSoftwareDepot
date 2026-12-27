# Development

This plugin is developed with [Claude Code](https://claude.com/claude-code)
and built with [Vito](https://vito.talk) — voice-driven development
([GitHub](https://github.com/vinceecniv/Vito)).

The transaction helpers speak a documented NDJSON event protocol — see
[PROTOCOL.md](PROTOCOL.md), which also carries the porting inventory for
non-dnf backends.

## Architecture

Update detection, check interval and ignored packages stay with DMS itself
(Settings → System Updater); this plugin consumes that state.

All release-note and HTML content from external sources is reduced to an
escaped minimal markup subset before rendering.

**Text worth copying can be selected**: release notes and the CVE numbers in
them, changelogs, descriptions, announcements, and the verbatim tool output
behind a failure; in an app's details popup also its name, the `old → new`
version step, the licence and a plugin's directory. Not every label — a
selectable element takes the mouse with it, and a card whose title was
selectable would stop being a card you can click.

### QML

| Piece | Role |
|---|---|
| `UpdaterWidget.qml` | Bar pill, popout, IPC, reboot logic, settings |
| `UpdaterWindow.qml` | Tabbed window (Updates / Installed / Install / Firmware / Log) |
| `UpdateEngine.qml` | Run orchestration (system packages → Flatpak → AppImages → fwupd → snaps → Homebrew → plugins → AUR → DMS packages) and per-package progress |
| `Backend.qml` | The package-backend seam: every entry point specific to the system package manager, plus how a privileged command is authorised |
| `RunDashboard.qml` | The run dashboard: an update run live and afterwards — throughput, timeline, security, relevance, what is new, what is left to do. Window only |
| `UpdateCard.qml` | Rich per-update card |
| `InstalledView.qml` | Installed software browser + actions |
| `InstallView.qml` | Storefront + cross-source search & install |
| `AppListDialog.qml` | Lists of apps: the selection, sharing and opening one |
| `AppListInstaller.qml` | Installs a list one source at a time, system packages together |
| `WindowPlacement.qml` | Asks the compositor to float or tile the window |
| `FirmwareView.qml` | fwupd device inventory |
| `LogView.qml` | Action history browser |
| `AppDetailsDialog.qml` | Shared app-details popup (info, reviews, actions) |
| `SourcePickerDialog.qml` | Which source to install from, when an app has more than one |
| `OriginComparison.qml` | The sources side by side — version, size, sandbox, who stands behind it, which one is installed. Used by both the picker and the details popup, so the two cannot disagree |
| `AppimageFolderRow.qml` | The setting for the AppImages folder, on both settings pages |
| `AppimageOfferDialog.qml` | Installing from a file or URL: an AppImage, or a `.flatpak`/`.flatpakref` handed to the Flatpak helper |
| `FedoraUpgradeDialog.qml` (+ `FedoraUpgradeJob` in `UpdaterWidget.qml`) | Upgrading to the next Fedora release: the state (plan, background download, ready to restart) kept in the widget as an inline component, and the dialog that shows what the upgrade involves before anything is downloaded |
| `NewsDialog.qml` | Arch Linux announcements: unread, plus the archive |
| `RetrospectCard.qml` | The year the action log remembers, on the Updates dashboard |
| `MetadataStore.qml` | Async enrichment cache + held-state persistence |
| `ActionLog.qml` | Persistent action history (two-year retention) |
| `FirmwareService.qml` | fwupd update detection |
| `TintedIconEffect.qml` | Themed app icons, in one place because six views draw icons |
| `SelectableText.qml` | StyledText you can select and copy |
| `FieldPlaceholder.qml` | A hint that stays while a field is empty |
| `SearchField.qml` | The search bar of a tab: fully rounded, and highlighted only once something is typed |
| `PhaseIndicator.qml` · `PulseRings.qml` | Material phase stepper; the shell's System Check pulse |
| `Tr.qml` | Plugin-local translation singleton |

### Python helpers

| Piece | Role |
|---|---|
| `scripts/enrich.py` | AppStream parsing, dnf fallbacks, holds, the search index (which is also the storefront), per-source versions, ODRS ratings, Flathub figures, upstream notes for git builds, caching, sanitizing |
| `scripts/rpm_helper.py` | libdnf5 transactions with exact byte progress |
| `scripts/dnf4_helper.py` | The same protocol on dnf 4, for RHEL and its rebuilds; `rpm_helper.py` hands over to it when libdnf5 will not import |
| `scripts/ostree_helper.py` | rpm-ostree counterpart — atomic Fedora (layering, staged until reboot) |
| `scripts/zypper_backend.py` · `scripts/zypper_helper.py` · `scripts/transactional_update.py` | Leap 16.1: shared Zypper queries and helper, with separate snapshot checks for transactional systems. See [the helper protocol](PROTOCOL.md#opensuse-leap-161). |
| `scripts/apt_helper.py` · `scripts/pacman_helper.py` | python-apt and pyalpm counterparts (Arch: official repos, no AUR; `sysupgrade` for the full upgrade, `--via-sudo` to run only pacman through sudo) |
| `scripts/aur_helper.py` · `scripts/aur_sudo.sh` | AUR without a terminal (opt-in): paru or yay with no tty and their menus answered, sudo replaced by polkit — or by sudo where it would not ask, with *Authorise with sudo* on |
| `scripts/edition.py` | Editions: a run kept as stories grouped by source package, ranked by rules (advisory, launcher use, running services, version jump, routine git builds), with notes from AppStream, the changelog and the project (GitHub releases or commits), and the checks after the run (reboot, services, replaced programs still running, apps never opened). `list` is the archive, backfilled from the action log |
| `scripts/pkg_backend.py` | Per-distro metadata backend (search, sizes, inventory, holds, changelogs); also which packages own a launchable desktop entry |
| `scripts/flatpak_helper.py` | libflatpak transactions with exact byte progress, end-of-life detection, and installing a `.flatpak` bundle or `.flatpakref` |
| `scripts/fedora_upgrade.py` | The next Fedora release: what upgrading involves (libdnf5, no root), `dnf5 system-upgrade download` as events, and whether an upgrade waits for its reboot |
| `scripts/app_list.py` | App list format: reads, checks, compares with this system, writes |
| `scripts/appimage.py` | AppImage catalog, run/install/replace/update/uninstall, update sources, start options, folder scanning, the `.appimage` association |
| `scripts/appimage_folder.py` | Which folder AppImages go to, earlier ones that are still looked through, and whether installing moves the file |
| `scripts/appimage_source.py` | Where an AppImage's updates come from: the info in the image, GitHub, GitLab, Forgejo, a fixed link or zsync file, and what was set in Gear Lever (only read) |
| `scripts/appimage_desktop.py` | Builds an installed AppImage's menu entry from the one in its image; an entry the user edited is never rewritten |
| `scripts/appimage_squashfs.py` | Reads the desktop entry and icon out of an AppImage's squashfs without running the image |
| `scripts/repo_backend.py` | Software sources: repositories and Flatpak remotes, Copr, RPM Fusion, Flathub (dnf family only) |
| `scripts/brew_helper.py` | Homebrew: installed, outdated, upgrade — per-formula events read out of brew's own prose |
| `scripts/snap_helper.py` | Snaps through snapd's REST API on `/run/snapd.socket`: installed, pending refreshes, refresh, remove, search and install. snapd authorises changes itself against polkit (`X-Allow-Interaction`), and the helper follows each change's tasks for per-snap progress |
| `scripts/plugin_notes.py` | What a DMS plugin update changes: its GitHub release, else its CHANGELOG.md section, else the commits in its own directory — read from the compare link the daemon reports |
| `scripts/arch_news.py` | The Arch news feed: fetch, reduce, archive, track what has been read |
| `scripts/action_log.py` · `scripts/reconcile.py` | Log append/prune; comparing install times against the log to find what changed outside this app |
| `scripts/interp.py` | Re-exec under an interpreter that can see the distro's bindings — a pyenv or virtualenv python3 cannot |
| `scripts/simulate.py` | Record an update run and play it back (below) |
| `scripts/open.sh` | What the desktop entry runs: finds `dms` on a launcher's narrower PATH, and turns a failed call into a notification instead of silence |

### Checks

Everything in CI runs on any distribution, with the network and the package
managers stubbed: `check_translations.py` (the 15 catalogs against the QML),
`test_dep11.py`, `test_gitnotes.py`, `test_plugin_notes.py`, `test_reconcile.py`, `test_ostree_helper.py`,
`test_zypper_backend.py`, `test_zypper_helper.py`,
`test_arch_news.py`, `test_brew_helper.py`, `test_snap_helper.py` (against a
stand-in snapd on a unix socket), `test_pacman_helper.py`, `test_pacman_command.py`, `test_aur_helper.py`, `test_edition.py`,
`test_flatpak_helper.py`, `test_fedora_upgrade.py`, `test_simulate.py`,
`test_app_list.py`, `test_appimage_manage.py`, `test_appimage_squashfs.py`, `test_appimage_run.py`, `test_shell_portability.py` —
which reads every `sh -c` snippet in the QML for bash-only syntax, because
`/bin/sh` is dash on Debian and Ubuntu and a bashism there produces no error,
only wrong output — and `test_hot_update.py`, which holds the entry files to
the rule below about updates in place.

`test_flatpak_files.py` is the exception: installing a `.flatpak` or
`.flatpakref` is tested against the real libflatpak, in throwaway
installations and from a repository it builds itself, so it needs `flatpak`
and its typelib (CI installs them in an Ubuntu container). Without them it
skips.

`scripts/release_check.py` runs the same checks locally — the one-line
`python3` steps of the workflow's python job, read from
`.github/workflows/checks.yml` so there is one list — plus the release
metadata (a changelog section for plugin.json's version, and a tag that
names it). `.githooks/pre-push` runs it on the commit being pushed whenever
`main` or a `v*` tag goes out, and refuses the push when something fails:
2.3.0 was tagged with 209 strings missing from fourteen catalogs, and CI only
said so once the release was public. Enable it once per clone with
`git config core.hooksPath .githooks`; `git push --no-verify` overrides it.
The push waits on its connection to GitHub while the hook runs, so run
`python3 scripts/release_check.py --tag vX.Y.Z` on the release commit
before tagging: a commit that passed is remembered (in
`.git/release-checked`), and the push then checks only the tag's version.
On a feature branch only `nl.json` needs the new strings while they still
change; the other fourteen are filled in before the branch reaches `main`.

None of that reads the QML as QML, which is most of this plugin.
`scripts/qmllint.sh` does, and it is a local tool rather than a CI step for a
reason worth knowing: the `qs.*` imports are not modules on disk — Quickshell
synthesises them from the running shell's root under `$XDG_RUNTIME_DIR`, which
no runner has. Without them qmllint cannot resolve `DToggle`, `Theme` or
`PluginService` and answers with 2586 warnings about code that is fine; the
script mirrors that root into a scratch tree with a generated `qmldir` per
directory first, and the same run comes back with a couple of hundred, nearly
all of them the same handful of unprovable shapes (`Loader.item`, a `view`
property typed as `Item` that callers hand a `DListView`).

So: run it against a running DMS, and read it as a diff against that floor
rather than as a list to empty. What it is good at is the declarative
mistake — a property assigned that the type does not have, a required
property left unset, two interceptors on one property. What it does not see
is the same mistake made in JavaScript: `someProcess.arguments = [...]` on a
`Process`, which has no such property, passes without a word.

## Recording a run, and playing it back

Nothing the updater window draws comes from the system directly: every phase,
row, byte counter and error arrives as NDJSON on some helper's stdout. So a
recording of those streams is a recording of everything the window can show,
and playing one back puts the whole interface through a real run — same rows,
same order, same pauses — without root, without a network, and without waiting
for a distribution to ship thirty updates. Otherwise the visual side of a run
can only be worked on when there happens to be something to install, and then
only once, because installing it is what makes it stop being pending.

The seam is one function: every process a run starts asks
`Backend.instrument()` for its command and gets back the real one, the real one
wrapped in a recorder, or `scripts/simulate.py` reading a recording. The engine
above it cannot tell which — a simulation taking a different path through the
engine would be a simulation of a different program.

Under the gear, on a working copy only, there is a **Developer** section: arm
*Record the next update run*, update as usual, and the run lands in
`recordings/`. Each recording is then a row with a **Play** button and a
playback speed. The same without the mouse:

```sh
dms ipc call dankSoftwareDepotDev record on          # arm the recorder
dms ipc call dankSoftwareDepotDev recordings         # what is on disk
dms ipc call dankSoftwareDepotDev simulate run-20260905-101500
dms ipc call dankSoftwareDepotDev simstatus          # where a replay stalled
dms ipc call dankSoftwareDepotDev simulate off
```

A working copy means the plugin directory is a symlink — the same test the
self-update makes before refusing to update a checkout. The dev IPC target is
`enabled:` on it, and a handler that is not enabled registers nothing, so a
normal install neither lists it in `dms ipc show` nor can call it.

A recording is a directory: `meta.json` holds what was pending when it was
taken (the daemon cannot be asked afterwards — the packages are installed), and
one `<pass>.jsonl` per stream, each line carrying its own timestamp. They are
gitignored, being one machine's package inventory at one moment; `git add -f`
one worth sharing.

Two things a replay leaves out, both for want of a stream of ours to record:
the shell's own packages, which go through the DMS daemon, and anything a
simulated run would otherwise write down — the action log, the reboot notice,
the "last updated" time and the duration estimate all sit out a replay, because
none of it happened.

Recording is deliberately hard to fail with: it sits between the shell and a
transaction that is really installing packages, so anything that goes wrong
setting up the recording falls through to running the command untouched.

The updater (`UpdaterCore`: engine, window, checks, IPC) does not belong to a
pill. The bar can destroy a pill at any moment, and DMS's island rebuilds all
its widgets whenever an icon in it comes or goes (issue #71). So
`Backend.createCoreHost` builds one hidden copy of `UpdaterWidget.qml` that
carries the updater, and the pills only show it. It has to be created there:
an object stops working when the QML context that created it is gone, whatever
its parent. The hidden copy goes when the plugin is unloaded, or half a minute
after the last pill has, unless the window is open or a run is going.

One thing to know when working on `Backend.qml`: it is a QML singleton, and
`dms ipc call plugins reload` rebuilds the widget while keeping the singleton.
Changes to it need the shell itself restarted. The same goes, less visibly,
for the other files the widget instantiates — `MetadataStore.qml`, say: the
reload builds the new `UpdaterWidget.qml` on the type compiled earlier, so a
function added to the store does not exist yet, and a binding that calls it
evaluates to `undefined` without a word in the log.

That also holds for users, whenever the shell updates the plugin in place:
until the shell restarts, only `UpdaterWidget.qml` is built anew, and the
folder is the one the shell listed at startup. A QML file that is new in the
update cannot be found, by type name or by path — so if the widget
instantiates it, the whole widget fails to load ("… is not a type", issue
#42). Anything new the widget itself instantiates therefore goes in
`UpdaterWidget.qml` as an inline component (`component Name: Item { … }`),
as `FedoraUpgradeJob` does. New files used only by other files are fine:
those files are still the old build until the restart, and do not ask for
them. `scripts/test_hot_update.py` checks this for the widget and the
settings page (the two files the shell rebuilds) against the folder as 1.0.0
shipped it, and so does CI. A type name counts even inside a Loader that is
not active, since names are resolved when the file is compiled: a newer
file that only a development install loads goes in by path, as
`ScreenshotDirector.qml` does.

The mixed session that leaves — a new widget on the old window, stores and
singletons, with the helper scripts already new — is not checked by
anything; the widget says so instead. `Backend.sessionVersion` is the
version the session started with (a singleton is kept until the restart),
and when it differs from `plugin.json` on disk the popout and a notification
ask for a shell restart. In that session the singletons are the old ones,
so the widget code doing the asking must not lean on anything they gained
since.

Reloads also explain why the widget's `IpcHandler`s are enabled one tick
late: a reload builds the new widget before the old one is gone, and
Quickshell keeps the first handler registered for a target.

## Screenshots

The README's pictures are made by the plugin itself, so they can be brought
up to date in one command instead of fourteen sessions with a screenshot
tool:

```sh
python3 scripts/screenshots.py          # light mode; --dark for dark
```

It needs a working copy (the same symlink test as above), a running shell
with the plugin enabled, and Pillow. What it does:

- **English, whatever the machine speaks.** `Tr.forcedLang` overrides the
  catalog, the fallback to DMS's own catalog and the date formats, and a
  file in the runtime dir (`dsd-lang`) tells `enrich.py` to pick English
  AppStream text. Both are undone at the end, also when a step fails.
- **Pending updates from the action log.** `simulate.py from-log` turns the
  newest updates the log records into `recordings/screenshots-demo`, played
  as a replay so the Updates tab and its details popup have something to
  show; `screenshots-empty` gives the up-to-date dashboard. The run in
  progress plays a real recording: the one with the most packages up to 50,
  or `--run NAME`; without one, a run staged from the demo list.
- **Light mode and a fixed size.** The shell is switched to light mode and,
  on niri, the window floats at 883 × 938 for the duration; both go back
  afterwards. Elsewhere the window is shot at the size it has.
- **The shots themselves** are taken in QML by `ScreenshotDirector.qml`,
  one scene after another (`dms ipc call dankSoftwareDepotDev shots …`,
  `shotstatus` for progress). Each scene waits until it has settled — data
  loaded, popup filled — and a step that never settles is shot anyway and
  named in the status. The window's own root item cannot be grabbed from
  QML (Quickshell creates it in C++, without a QML engine), so
  `UpdaterWindow.grabWindow` hangs every child under a stage item for the
  length of one grab.
- **The popout** is opened from the bar and its content grabbed by itself;
  the script paints the popout's surface under it.
- **The frame** — the gradient the hand-made screenshots had, measured from
  them, rounded corners with transparency, a soft shadow — is added by the
  script, into `screenshots/` and `screenshot.png`.

Everything else in the pictures is the machine as it is: the installed
software, the firmware, the log. Look them over before committing.
