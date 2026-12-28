# The `--json` contract

`wallspan` is driven by other programs — the menu bar app, and anything else you point at
it — by spawning subcommands with `--json`. This is that interface.

The contract exists so the CLI and the app can be released on different schedules. The app
bundles a copy of the CLI but prefers whichever `wallspan` is on `PATH`, so **the parser is
routinely older than the binary it is parsing**. Every rule below follows from that.

## Envelope

Success is one object on stdout, exit 0:

```json
{ "schema": 1, "layout": { … } }
```

Failure is one object on stdout, exit non-zero:

```json
{
  "schema": 1,
  "error": { "code": "playlist_unreadable", "message": "permission denied: /Users/x/wp" }
}
```

stdout in both cases — one stream to read, with the exit status carrying success. Nothing
else is ever written to stdout under `--json`: prose commentary is suppressed, and a
subcommand with no defined payload rejects the flag rather than fall back to prose.

## Versioning

`schema` is a single integer.

- **Adding** a field, or a new `code`, does **not** bump it.
- **Removing** or **re-typing** a field does.

So a caller must:

- accept a range — from the lowest `schema` it was written against up to the highest it
  has been updated for — never a single value, and pass over a binary outside it (see
  [When the integer moves](#when-the-integer-moves));
- ignore keys it does not recognise;
- ignore `code` values it does not recognise, falling back to showing `message`.

`wallspan version --json` reports `commands`, the subcommands this binary accepts. Use it
to feature-detect rather than to compare version strings — that is what keeps additive
growth from needing a bump.

`channel` and `commit` say how the binary was built (`release`, `beta` for a signed
`-beta.N` or `-rc.N` prerelease, `unsigned` for an ad-hoc `-unsigned.N` one, `snapshot`,
`dev`, or `local` for an unstamped working tree) and which commit it came from. They exist
so a bug report names a tree rather than a version, and are for display only — a caller that
gates on `channel` strands anyone running a snapshot, which is exactly the audience most
worth hearing from. `commit` is empty for a local build.

Dates are ISO-8601 strings, not Foundation reference-date numbers.

`status`, `config` and `agent` carry every key they document, with `null` for no value; a
front-end can rely on key presence. A CLI older than this left the nullable keys out, so a
caller that must also read one of those treats a missing key and `null` alike.

### When the integer moves

A bump is rare and deliberate, and both sides have a job.

**The CLI side.** The bump, the app's mirror types and the app's `Contract.maximumSchema`
all change together, in one commit whose subject says so — commit subjects are the release
notes. On-disk state whose meaning changes with the bump must be versioned or migrated,
and an older reader must refuse it rather than misread it: the app's bundled CLI and a
newer one on `PATH` can share the same files.

**The caller side.** Gate on the **envelope's** `schema`, the one this contract defines.
The copy inside `version`'s payload is for display: a bump may re-type that payload, and a
caller that reads the schema from it would mistake a newer CLI for a broken one. A binary
above the range is passed over, not failed on. The app falls through to the next
candidate, which ends at the copy it bundles, and says so in About.

Widening the range is never routine. Additive features are detected through `commands`,
so a raised maximum means the app's mirrors were checked against the new shape, not that
a feature arrived.

## Commands

| command | payload key | notes |
|---|---|---|
| `version --json` | `version` | `{version, channel, commit, schema, commands[]}`. Also the probe. |
| `info --json` | `layout` | Same payload as `layout show --json`. |
| `layout show --json` | `layout` | Displays, union, gaps, coverage, fingerprint, anchor. |
| `layout list --json` | `sets` | Calibrated display combinations. `[]` when none — not an error. |
| `layout nudge\|set\|size\|reset --json` | `layout` | The state the edit produced. |
| `calibrate --json` | `layout` | Applies the test pattern, returns the layout it was drawn for. |
| `layout arrange --json` | `arrange` | Add `--dry-run` to preview, `--revert` to undo. |
| `config show --json` | `config` | |
| `config set … --json` | `config` | The state after the write. |
| `select show --json` | `selection` | The chosen list and what each entry resolves to. See below. |
| `select set <entry>… [--with-folder\|--without-folder] --json` | `selection` | Replaces the list and switches it on; `--with-folder` also rotates every image in the folder. |
| `select folder --json` | `selection` | Switches the list off; the entries are kept. |
| `show <entry> --json` / `show --clear --json` | `selection` | Puts one wallpaper up now without touching the rotation. See below. |
| `status --json` | `status` | Everything a status display needs. See below. |
| `pause --json` / `resume --json` | `config` | |
| `next --json` | `next` | `{pid, signal}`. The effect is async — poll `status` for it. |
| `apply <img> [--dry-run] --json` | `applied` | Per-display PNG paths and cache hits. A dynamic wallpaper gets HEIC paths; see below. |
| `apply --system <name> [--dry-run] --json` | `applied` | The same, for a macOS wallpaper looked up by name. |
| `system list --json` | `systemWallpapers` | The macOS wallpapers on this Mac. See below. |
| `folder list --json` | `folder` | The images in the configured folder. See below. |
| `storage --json` | `storage` | What the drawn wallpapers and Wallspan's downloads use. See below. |
| `storage clear-cache --json` | `storage` | Deletes drawn wallpapers nothing is using; the report plus what it freed. |
| `storage remove-download <name> --json` | `storage` | Deletes one download Wallspan made; the report plus what was removed. |
| `restore --json` | `restored` | Plus `skipped`, for saved displays not attached now. |
| `agent status\|install\|uninstall --json` | `agent` | `program` is the binary the plist launches; `program` and `pid` are `null` with no plist or no running process. |

`cycle`, `preview`, `selftest` and `verify-mapping` reject `--json`: either they are a
foreground log, or their result is a human judgement rather than an object worth pinning
down.

### `status`

Composed from three sources rather than read from one file: `status.json` says what the
cycler last did, `config.json` says what it is meant to do, and the cycle lock says whether
anything is actually doing it. A front-end reading only the file would show a confident
countdown for a cycler that died an hour ago.

- `running` — something holds the cycle lock. Covers a foreground `wallspan cycle` as well
  as the LaunchAgent, which `launchctl print` alone does not. The lock is probed, not
  inferred from a pid, so a stale lock file reads as "nobody" and a recycled pid cannot
  masquerade as a live cycler.
- `nextAt` — when the next change is due, already computed. `null` exactly when a countdown
  would be a lie: nothing running, paused, nothing applied yet, or a single chosen wallpaper
  is being held. It counts from the later of `appliedAt` and the last interval restart, so it
  is right after a hold ends, a `next` or a resume.
- `intervalSeconds` — a running cycler's *effective* interval, which is not always the
  config's: `cycle --interval 10m` overrides the file for that run.
- `lastError` — why the last tick failed, cleared by the next one that succeeds. This is how
  an unreadable playlist directory reaches a UI at all: the agent runs under launchd and
  cannot raise a TCC prompt, so without this the folder just appears to do nothing.

- `source` — `folder` or `selection`: what the cycler draws from. A running cycler's own
  answer, because `cycle <dir>` and an unreadable `selection.json` make it differ from what
  the files say. `config` carries the same field, computed from the files.
- `selectionCount` — entries stored in `selection.json`, counted while `source` is `folder`
  too, because `select folder` keeps them.
- `selectionError` — `null`, or why `selection.json` cannot be read.
- `showing` — `null`, or the key (`system:<name>` or `file:<path>`) of a wallpaper put up by
  `show` that is still on screen. The rotation taking over clears it. `null` while nothing runs.
- `drawing` — `null`, or the key (`system:<name>` or `file:<path>`) of the render the cycler
  is working on or will draw next, cleared when that render's result is recorded. A key that
  differs from `showing` is normal: a rotation render may be ahead of a requested show. A
  front-end that sees it set should wait rather than restart the agent. `null` while nothing
  runs. Added without a schema change: `schema` stays 1, and a client reads a missing key as `null`.
- `includeFolder` — whether the rotation also takes every image in the folder.
- `skipped` — `[{entry, problem}]` the last advance or hold check could not use, empty when
  nothing was skipped. `entry` is `system:<name>` or `file:<path>`; `problem` is a `selection`
  problem below, or `folder:<path>` when the folder of a mixed rotation cannot be read (its
  problem is `no_such_file`; the chosen entries keep rotating). A skipped entry is still in
  the list. An entry the cycler refused as over the render-memory or frame limit is reported
  as `unsupported_wallpaper` and skipped until its file or the display layout changes.
- `currentEntry` — additive, `schema` stays 1. `system:<name>` or `file:<path>` (the form of
  `skipped[].entry`) when a chosen wallpaper is on screen, else `null`: the folder supplied
  it, nothing is applied, or the writer predates the key, so `null` means "unknown, use the
  basename of `currentImage`". The cycler writes it with `currentImage`: a chosen-list pick
  or a `show` sets it, and the next folder image clears it, also inside a rotation that
  includes the folder. `wallspan apply` writes it from the canonical built-in name
  (`apply --system sonoma` records `system:Sonoma`; a plain path records `null`), whether or
  not a cycler runs, and a dry run writes nothing. With a cycler up it also asks the cycler
  to show the image, so the cycler keeps it. `wallspan restore` sets `currentImage` to the
  restored path with `currentEntry` `null` when every attached display got the same one, and
  clears both (and `appliedAt`) otherwise. It survives an app or agent restart, and is
  reported whether or not a cycler runs.

### The chosen list

`wallspan select set` points the cycler at a list instead of the folder. An entry is
`system:<name>`, or anything else, which is read as a path (a file named `system:…` is passed
as `./system:…`). A `.madesktop` path is stored as the built-in it names. Duplicates are
dropped, keeping the first; order is kept. Nothing is written when any entry is refused:
`bad_argument` (no entries, or a name matching more than one wallpaper),
`system_wallpaper_not_found`, `unsupported_wallpaper` (a video, or a file that is not an
image), or `no_such_file`. A built-in that is not downloaded yet is accepted, because the app
may be downloading it.

`selection` is `{active, selectionPath, entries[], includeFolder, folderPath, showing,
showingSince}`, every key always present. `includeFolder` is a boolean; `folderPath` is the
configured folder or `null`; `showing` is `null` or shaped like an entry; `showingSince` is
`null` or an ISO-8601 time with fractional seconds. Each entry is
`{kind, name, path, resolvedPath, wallpaperKind, problem}`:

- `kind` is `system` (with `name`, and `path` null) or `file` (with `path`, and `name` null);
  null for an entry this wallspan does not understand, which is kept as it is.
- `resolvedPath` is the file that would be rendered now, or null. `wallpaperKind` is `dynamic`,
  `static` or null.
- `problem` is null when the entry is usable, else `system_wallpaper_not_downloaded`,
  `system_wallpaper_not_found`, `no_such_file`, `unsupported_wallpaper` or
  `unrecognised_entry`. A missing entry stays in the list and says why.

One entry is held: the cycler keeps it up, applies it to a Space that does not have it when
you switch there and after a display change, and an interval tick renders nothing. `next`
applies it only if it is not already on screen. Two or more rotate on the interval, in the
given order or shuffled, and a running cycler picks up a changed list within about five
seconds. If every entry is missing the desktop is left as it is, `lastError` says so, and
the cycler retries; a built-in that finishes downloading is picked up within about five
seconds.

`select folder` returns to the folder and keeps the entries; with no folder configured it
fails with `no_playlist_directory`. `config` and `status` report `source` and
`selectionCount`. `cycle <dir>` forces the folder for that run.

The list lives in `selection.json` beside `config.json`, never in `config.json`: a wallspan
that predates it (1.0.1) re-encodes only the keys it knows on every config write, which would
drop a new one. That version ignores `selection.json`: its cycler cycles the folder (or
refuses to start with none), and its rewrites of `state.json` restart the list's pass. A file
that cannot be parsed is never rewritten by `select folder`, which fails with
`selection_unreadable`; `select set` replaces it. A running cycler keeps what it was running
and sets `lastError`. A front-end feature-detects `select` in `version`'s `commands`.

### The folder in the rotation

`select set --with-folder` makes the rotation the chosen entries plus every image in the
configured folder, including images added later: the cycler lists the folder again on each
interval tick, and when the configuration changes. A chosen file that is also in the folder is
listed once. `select set --with-folder` with no entries is the whole folder; `--without-folder`
turns it off; with neither flag, `set` keeps the stored `includeFolder`. With no folder
configured, `--with-folder` fails with `no_playlist_directory` and writes nothing. A folder that
cannot be read adds no images and is reported in `status.skipped` as `folder:<path>`; the
chosen entries keep rotating. One chosen entry beside an empty folder is held, and rotates once
an image arrives; a held mixed rotation picks up the new image on the next interval tick.
`source` is `selection` for a mixed rotation and `folder` for a list that is on but has no
entries. A `selection.json` with `includeFolder` that a build without it reads rotates only
the chosen entries, and keeps the key.

### Show now

`wallspan show <entry>` writes `showing` and `showingSince` to `selection.json` and nothing
else: the entries, `active` and `includeFolder` stay as they are, and `paused` is never
touched. An entry is `system:<name>` or a path, checked the same way as in `select set`.
`show --clear` removes the request and leaves the screen as it is. The running cycler puts the
wallpaper up within about five seconds whether it is rotating or paused, and it follows to
every desktop and display like any other. A request is new when its entry or its
`showingSince` differs from the last one applied; `show` never reuses a stamp, so two shows
in a second are two requests. An unusable one (deleted, or a built-in not downloaded yet)
leaves the desktop as it is, sets `lastError` and `skipped`, and applies once it can.

While a show is up the rotation can be edited freely: the screen keeps the shown wallpaper
unless the edit removes it from the rotation or switches between the folder and a list. While
rotating, the interval restarts at the show and the rotation carries on from there. While
paused the shown wallpaper stays, and a restart puts it back. A feature-detecting front-end
checks for `show` in `version`'s `commands`, which also means `--with-folder` and the new
`selection` fields exist; a CLI without it must get an upgrade message, because it accepts the
flags and ignores them. A running agent keeps the code it started with, so an upgraded CLI
needs the agent restarted before `show` works.

### Dynamic wallpapers

`applied` carries three fields for them, all additive:

- `dynamic` — the source was a macOS dynamic wallpaper, so each `screens[].file` is a HEIC
  holding `frameCount` frames instead of a PNG. `false` and a `frameCount` of 1 for a
  still. Read the extension of `file` only for display; branch on `dynamic`.
- `frameCount` — frames in each output file.
- `tags` — the `apple_desktop` tags kept: any of `apr` (Light/Dark), `h24` (time of day) and
  `solar` (sun position). Empty for a still.

`systemWallpapers` is an array of
`{name, kind, local, path, source, downloadPath, thumbnailPath, follows}`. `kind` is
`dynamic`, `static` or `video`; only the first two can be applied. `local` is false when the
wallpaper has not been downloaded, and `path` and `source` are then `null`; every key is
always present. `source` is `bundled` (under `/System`), `macos` or `wallspan`. `downloadPath`
is the file the app writes to download the wallpaper, or `null` when it has none (bundled
and video wallpapers). A caller that ignores `kind` and `source` values it does not know
stays correct. `apply --system` takes `name`.

`thumbnailPath` is a small preview of the wallpaper, or `null` when macOS has none (the video
wallpapers, for one). It is always a file whose real path is inside
`/System/Library/Desktop Pictures/`, and a link leading out of it counts as no preview. The
CLI takes the first that exists of the descriptor's own `thumbnailPath`,
`.thumbnails/<name>.heic`, and `<name> Thumbnail.png` beside a `.wallpapers/` entry. It is
there for a wallpaper that has not been downloaded too. `follows` is `time` when a dynamic
wallpaper changes with the time of day, `appearance` when it changes with Light and Dark
mode, and `null` for a still or a video. A `.madesktop` descriptor with `isSolar` is `time`
and any other dynamic one is `appearance`; a bundled dynamic HEIC without a descriptor is
read from its own `apple_desktop` tags, where `h24` or `solar` is `time` and `apr` alone is
`appearance`.

### The folder

`folder list --json` is `{"folder": {directory, recursive, images[]}}`, where `images` is what
the cycler would walk: the playlist scan of the configured folder, with the configured
`recursive` setting, in path order. Each image is `{path, wallpaperKind, follows}` with
`wallpaperKind` `dynamic` or `static` and `follows` as above, every key always present.
Only metadata is read. With no folder configured it fails with `no_playlist_directory`; a
folder that cannot be read fails with `playlist_unreadable`. An empty folder is an empty
`images`, not an error. A caller feature-detects `folder` in `version`'s `commands`.

A downloaded wallpaper is `<mobileAssetID>.heic` in one of two folders. The app writes
`~/Library/Application Support/wallspan/system-wallpapers/`; the CLI only reads it and never
creates it. macOS writes `~/Library/Application Support/com.apple.mobileAssetDesktop/`. When
both hold a usable file, `wallspan` wins (`source` says which). A partial, unreadable or
non-HEIC file, or a link leading out of its folder, does not count, and the other folder is
tried. The CLI makes no network request.

`apply <path>.madesktop` resolves the descriptor by its file stem, exactly like
`apply --system <stem>`, and never reads the file. `applied.image` is the resolved wallpaper,
not the descriptor. A descriptor that cannot be applied fails with the same code as `--system`
and its `message` names the wallpaper and points to `--system`: `system_wallpaper_not_downloaded`,
`system_wallpaper_not_found`, `bad_argument` (the name matches more than one wallpaper) or
`unsupported_wallpaper` (a video).

These additions leave `schema` at 1. A caller feature-detects `system` in
`version`'s `commands`.

### Storage

`storage` is offline and returns `{cache, downloads}`, plus fields for the command that ran:

- `cache.bytes` — everything under `rendered/`, `calibrationBytes` included; `sets` counts the
  drawn wallpapers, which the calibration folder is not one of.
- `downloads.bytes` and `downloads.items[]` (`name`, `path`, `bytes`) — only the built-in
  wallpapers Wallspan downloaded itself. macOS's own downloads are never counted or touched.
- `clear-cache` adds `freedBytes`, `removedSets` and `keptSets`. It keeps any set macOS's
  wallpaper store names for a display or a Space, the set of `status.currentImage`, and any set
  touched in the last ten minutes. It never touches `rendered/calibration`, downloads, the
  user's pictures or settings, and deletes nothing when it cannot read that store
  (`wallpaper_store_unreadable`).
- `remove-download` adds `removed` (`name`, `bytes`). It takes the entry out of the chosen
  list, and clears a show request for it, in the same write. It refuses a wallpaper that is up
  now (`wallpaper_in_use`), the last one of an active rotation (`last_in_rotation`) and one
  Wallspan did not download (`not_wallspan_download`).

A render, a show or a reassert holds a shared lock on `.cache.lock` until the desktop and
`status.json` are written; both mutating commands take it exclusive and fail with `cache_busy`
after ten seconds. A running cycler that predates the lock never takes it, so `clear-cache`
refuses it (`cycler_outdated`) until the agent is restarted; a cycler that has it records its
pid as `cacheLockPid` in `status.json`. These additions leave `schema` at 1. A caller
feature-detects `storage` in `version`'s `commands`.

### Pause and next

`pause` is durable state in `config.json`, not a signal — `KeepAlive` respawns the agent, and
a signalled pause would not survive a crash or a logout. The running cycler notices within
five seconds; resuming changes the wallpaper immediately rather than waiting out the interval.

`next` is a signal (`SIGUSR1`), because "change now" has no durable meaning worth persisting.
It works while paused and leaves the pause in place: pause governs the schedule, not manual
control, so a front-end with both a pause switch and a Next button does not end up with a
Next that silently does nothing.

### Fields worth knowing

- `config.imageCount` — `null` means the directory could not be scanned at all
  (permissions, unmounted volume); `0` means it was read and held nothing. A front-end has
  to tell those apart before blaming an empty folder.
- `config.configPath` — where the settings live, for a "reveal in Finder" affordance.
- `layout.calibrated` — false while every gap is still zero, i.e. seeded from EDID but
  never measured.
- `layout.anchorUUID` — the panel the calibration lattice is pinned to, whose picture holds
  still whichever panel is nudged. A front-end drawing the lattice itself derives the anchor
  point from this panel's current placement, so a nudge to it moves the lattice with it.
- `layout.displays[].reportedSizeMM` — what the panel itself claims, beside `sizeMM`,
  which holds the corrected figure. They differ when a panel reported non-square
  pixels; showing both is what makes the correction overrulable.
- `layout.displays[].densitySuspect` — the size in use still implies non-square pixels,
  which after correction means it was set by hand.
- `gaps[].leftUUID` / `.rightUUID` — the names beside them are for display only. Two
  identical monitors report the same `localizedName`, so a caller mapping a gap back to a
  panel it can nudge must use the UUID. `layout nudge` accepts a UUID as well as an index
  or a name substring, and the UUID is the only form that cannot be ambiguous.
- `arrange.targets[].residualTopPt` / `.residualBottomPt` — panels of differing density
  cannot agree at every height, so some misalignment is irreducible and only movable. A
  caller should show it rather than imply the arrangement is exact.
- `arrange.applied` — false for `--dry-run` *and* when nothing needed changing. With one
  display attached, `targets` is empty and this is false; that is a normal answer, not an
  error.
- `agent.program` / `agent.programExists` — what the installed plist actually launches, and
  whether it is still there. Readable even when the agent is not loaded. Together they let a
  front-end tell "pointing at a different binary" from "pointing at nothing", which is the
  difference between offering to switch and having to repair. Point the agent somewhere
  specific with `agent install --binary <path>`, which stages no copy.

## Error codes

Codes are stable; `message` is not — never parse it.

| code | meaning |
|---|---|
| `bad_argument` | malformed or missing argument |
| `no_such_file` | a named path does not exist |
| `no_playlist_directory` | no cycling directory configured |
| `playlist_unreadable` | the directory could not be read — missing, not a directory, or denied |
| `playlist_empty` | read fine, no decodable images |
| `no_displays` | no displays attached |
| `no_calibration` | nothing calibrated for the displays attached now |
| `display_not_found` | a display query matched nothing, or was ambiguous |
| `no_saved_wallpaper` | nothing to restore |
| `agent_not_running` | the LaunchAgent is not loaded |
| `already_running` | another `cycle` holds the lock |
| `render_failed` | decode or render failed |
| `binary_replaced` | the wallspan binary was replaced while a dynamic render ran, so the render was refused rather than mixing two builds; run the command again |
| `unsupported_wallpaper` | a video wallpaper, or a dynamic one over the 32-frame limit or the 2 GiB render-memory limit |
| `system_wallpaper_not_downloaded` | a macOS wallpaper that is not on disk yet, from `apply --system` or `apply <path>.madesktop`; the user picks it once in System Settings > Wallpaper |
| `system_wallpaper_not_found` | no macOS wallpaper has that name, from `apply --system` or `apply <path>.madesktop` |
| `selection_unreadable` | `selection.json` exists but is not a chosen list; `select set` replaces it |
| `cache_busy` | a render, a show or another `storage` command holds the cache; try again shortly |
| `cycler_outdated` | the running agent predates the cache lock, so `storage clear-cache` cannot tell what it is using; restart it |
| `wallpaper_store_unreadable` | macOS's wallpaper store could not be read, so `storage clear-cache` deleted nothing |
| `wallpaper_in_use` | `storage remove-download` for the wallpaper that is up now |
| `last_in_rotation` | `storage remove-download` for the only wallpaper left in an active rotation |
| `not_wallspan_download` | `storage remove-download` for a bundled or macOS-downloaded wallpaper, or one not downloaded |
| `internal_error` | anything else — show `message`, do not branch on it |

## Checking it

`Scripts/check-json-contract.sh [binary]` asserts every supported command emits one
parseable envelope and every unsupported one refuses the flag. It accepts an `error`
envelope as a pass, because a machine with no attached display legitimately fails
`layout show` — the shape is what is being checked. It also asserts that `version`'s
payload repeats the envelope's `schema`, since one is gated on and the other displayed.

The mutating commands run only after it has *confirmed* the support directory redirected
into a scratch dir, by reading `config.configPath` back. `HOME` alone does not redirect it:
`NSSearchPathForDirectoriesInDomains` reads the passwd entry, so `CFFIXED_USER_HOME` is
what Foundation honours. Getting that wrong rewrites the invoking user's real settings and
wallpaper, which is why the check verifies rather than assumes.

`Scripts/make-app.sh` refuses to produce a bundle whose own CLI is outside the app's range:
it compares the helper's envelope `schema` with `Wallspan --supported-schemas` and deletes
the bundle on a mismatch. A bump that forgets `Contract.maximumSchema` fails the build
rather than shipping an app that would pass over its own fallback.

## Example

```console
$ wallspan version --json
{
  "schema" : 1,
  "version" : {
    "channel" : "release",
    "commands" : [ "info", "apply", "preview", "cycle", … ],
    "commit" : "1a2b3c4",
    "schema" : 1,
    "version" : "0.1.0"
  }
}

$ wallspan apply /nope.jpg --json; echo "exit=$?"
{
  "schema" : 1,
  "error" : {
    "code" : "no_such_file",
    "message" : "no such file: /nope.jpg"
  }
}
exit=1
```
