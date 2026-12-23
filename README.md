<div align="center">

<img src="assets/icon.png" width="120" alt="PortKiller">

# PortKiller

**Kill the dev servers you forgot about.**

A macOS menu bar app that lists what's still running, which port it holds
and what it costs you — then kills it in one click.

<img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14+-1c1c1e?style=flat-square">
<img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-f05138?style=flat-square&logo=swift&logoColor=white">
<img alt="Menu bar app" src="https://img.shields.io/badge/menu%20bar-native-fc5b52?style=flat-square">
<img alt="MIT licence" src="https://img.shields.io/badge/licence-MIT-6f7681?style=flat-square">

<img src="assets/screenshot.png" width="430" alt="The PortKiller menu">

</div>

---

## Install

**Download** the `.dmg` from [Releases](https://github.com/javimogan/PortKiller/releases),
open it, drag PortKiller onto Applications. That's it — the app is signed with a Developer ID
and notarised by Apple, so it opens with no warnings and no Gatekeeper detour.

**Or build it yourself:**

```bash
git clone https://github.com/javimogan/PortKiller.git
cd PortKiller && ./install.sh
```

Either way, enable **Launch at login** in the ⚙️ menu and forget it's there.
Building needs macOS 14+ and a Swift 6 toolchain (Xcode).

To **uninstall**, use ⚙️ ▸ *Uninstall PortKiller*: it quits, removes the login item, forgets
its preferences and puts the app in the Trash. Nothing is left behind and nothing is deleted
outright, so you can still change your mind from the Trash.

## What it shows

Only what's yours: dev tools, Docker, and programs of your own that hold a port. macOS, other
apps and your editor stay out until you tick **Show all**, which says how many it is hiding.

Three tabs over the same scan, a fourth for [disk space](#freeing-disk-space), plus a search box that filters by name, project, port or PID.
The search box has focus as soon as the menu opens: type `3000` and you see who holds it — or
that the port is free.

- **Processes** — one row per running thing, grouped by tool, in an order that doesn't shuffle
  while you aim at it
- **Apps** — every copy of a tool together: three Vite projects are one row with three
  instances, which you can kill together or one at a time
- **Ports** — your ports, sorted by number, with who owns each. This is the one for "address
  already in use", so searching here also finds what **Show all** would hide

Each row is a **process tree**, not a process: `pnpm dev` and the `next-server` it spawned
are one "Next.js" entry, and killing it takes the children with it.

- **Name** — Next.js, Vite, Astro, Storybook, Postgres, Docker… read off the command line
- **Project** — the process's working directory
- **Ports** — click one to open `http://localhost:PORT` (for databases, which don't speak HTTP,
  it copies `localhost:PORT` instead). Orange with a globe means it's open to your network;
  blue means only this Mac can connect
- **Uptime** — an orange 🕘 `3d` next to anything running for more than a day: the one you forgot
- **CPU and memory** — summed across the tree; the header shows the whole machine
- **Details** — the chevron shows the PID, how many child processes go down with it, how long
  it has been running, the folder and the full command

Apps that live in a `.app` show their real macOS icon; dev tools, which the system has no
icon for, get their brand colour instead.

Only processes owned by your user are listed — root daemons can't be killed anyway. Your
editor, Claude and MCP servers are marked 🔒 and left out of **Kill all**, though you can
still kill them one at a time from **Processes** with **Show all** on. The **Ports** tab
has no **Kill all** and no `×` on those rows.

## Freeing disk space

The **Disk** tab finds what development leaves behind and says what each thing would give back.
Tick whole categories, or open one and choose.

| Category | What's in it |
|---|---|
| node_modules | Every project's, including forgotten ones and agent worktrees |
| Build output | `.next`, `Pods`, `target`, `.build`, Android intermediates… |
| Xcode | Derived data per project, device support, archives |
| iOS simulators | Contents of each simulator, and the iOS versions installed |
| Android and Gradle | Gradle caches, emulators, system images |
| Package caches | npm, npx, pnpm, CocoaPods, Homebrew, pip, Cargo… |
| Docker | Build cache and unused images, while Docker is running. Never volumes |
| App caches | `~/Library/Caches` and `~/.cache`, except Apple's |

- **Already ticked** is what comes back by itself, plus the dependencies and builds of projects
  untouched for 30 days. Dependencies without a lockfile are left for you to decide
- **⚠️ is never ticked for you**: simulators, emulators, archives and Docker images can hold
  things that don't come back
- **🔒 is in use**: the project is running, Xcode is open, the simulator is on. It is checked
  again right before deleting
- Deleting is **permanent**: going through the Trash would free nothing. The button asks twice

Sizes are blocks on disk, and files hard-linked from elsewhere don't count. Copies that APFS
shares between folders do, so pnpm and Bun projects may give back less than shown.

## Interacting

| Action | What it does |
|---|---|
| Click a row | Selects it. Click again to deselect, click more rows for several. In **Apps**, selects every instance |
| The red button | `Kill All` with nothing selected — click again on `Kill 5 Processes?` to confirm — and `Kill Next.js · 1.0 GB` once something is selected. Acts only on what the current tab and search are showing |
| Chevron on the left | Expands the details, or an app's instances |
| `×` on the right | Kills that entry without selecting it |
| Right-click a row | Open or copy `localhost:PORT`, copy the PID or command, show the folder in Finder or open it in Terminal, **Kill** or **Force Kill** |
| Port badge | Opens `http://localhost:PORT`, or copies the address for a database |
| Folder in the details | Shows it in Finder |

After a kill the row stays, dimmed with a spinner, until the process is really gone. The footer
then says what happened — `Stopped Next.js · freed 1.2 GB`, or why it couldn't.

| Key | What it does |
|---|---|
| Type | Filters the list; a bare port number tells you whether it's free |
| `↑` `↓` | Moves through the rows |
| `Return` | Selects or deselects the row you're on |
| `⌘⌫` | Kills the selection, or the row you're on. In **Disk**, press twice to delete what's ticked |
| `⌘A` | Selects everything listed (with an empty search) |
| `⌘1` `⌘2` `⌘3` `⌘4` | Processes, Apps, Ports, Disk |
| `⌘R` | Refreshes now |
| `Esc` | Clears the search, then the selection, then closes the menu |

## How it works

**Finding things** — `lsof` for listening ports, `ps` for the process tree, then every
interesting process is rolled up to its topmost dev ancestor so a dev server and its wrappers
collapse into one row, and each process counts towards one row only. Shells and compilers are
never anchors: they repeat the whole command line or the project's paths in their own arguments
and would swallow the tree. Tools are recognised by their executable and package names, not by
the folders on the command line, so a Vite server inside `~/Code/astro-site` is Vite.

**Killing** — `SIGTERM` to the whole tree, deepest child first. Anything still alive 2.5s
later gets `SIGKILL` — but only if it is still the same process, checked by its start time, so
a pid the system has handed to something else in the meantime is left alone. **Force Kill**
sends `SIGKILL` straight away.

**Battery** — the list refreshes every 3s **only while the panel is open**. Closed, the app
does nothing; a background poller would be exactly the drain it exists to remove.

## Development

```bash
./dev.sh           # rebuild on save (~1s) and relaunch, with a floating window
./dev.sh --demo    # same, with fake processes — for screenshots
```

The window keeps its position across reloads, so you watch changes land without reopening
the menu. `PORTKILLER_BACKGROUND=1` opens that window without taking keyboard focus, for
scripted screenshots. For layout only, open `Package.swift` in Xcode and use the `#Preview` at the end
of `MenuView.swift`.

```bash
swift test                          # parsing, classification and grouping against fixed ps/lsof output
.build/release/PortKiller --list    # prints what the menu would show
.build/release/PortKiller --disk    # prints what the Disk tab would list; never deletes
./release.sh 1.4                    # drag-to-Applications DMG in dist/
```

`release.sh` signs with the **Developer ID Application** certificate, notarises the app,
staples the ticket, then repeats it for the disk image. It needs `notarytool` credentials in
the keychain under the profile `portkiller` — see the header of the script. Without a
Developer ID it still builds a working DMG, just one that warns on first launch.

If a tool is mislabelled or missing, add a pattern to `rules` in
[`Scanner.swift`](Sources/PortKiller/Scanner.swift) — ordered by specificity, first match wins,
matched against the command line with every path cut down to its tool or package name. Add the
command line that went wrong to
[`ScannerTests.swift`](Tests/PortKillerTests/ScannerTests.swift) so it stays fixed. Scan and
kill errors go to the unified log: `log stream --predicate 'subsystem == "com.javimogan.portkiller"'`.
