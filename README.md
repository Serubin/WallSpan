<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/wallspan-banner-dark.svg">
    <img src="brand/wallspan-banner-light.svg" alt="Wallspan — one wallpaper, across every display" width="820">
  </picture>
</p>

# wallspan

A replacement for aging paid alternatives for applying multi monitor spanning wallpapers.

A menu bar app, and the command line tool underneath it. macOS 14 or later. No
dependencies, no subscription. The CLI never touches the network. The app only does so in
three cases: to [check for updates](#checking-for-updates) when you ask or turn that on; to
send a [daily usage ping](#daily-usage-ping), which is on by default and has an off switch;
and, when you click a not-downloaded built-in wallpaper and confirm, an https GET to
`updates.cdn-apple.com` for that wallpaper, plus any redirect that stays on that host
([details](#downloading-built-in-wallpapers)). The app adds the headers `User-Agent: Wallspan`,
`Accept-Language: en` and `Accept-Encoding: identity`, and no identifiers or cookies; the
system's networking adds its own standard headers, such as `Host`.

## What it does

- **Spans one wallpaper across all your displays** as a single continuous image.
- **Compensates for bezels**, so the picture lines up to your eye.
- **Corrects for differing pixel density**, so an image is the same real-world size on
  each screen.
- **Helps you align your monitors**, so the cursor crosses each seam where the picture
  does.
- **Spans macOS dynamic wallpapers**, so each display keeps changing with the time of day
  or Light/Dark.
- **Cycles a folder** on an interval, in the background and across logins.

## Install

**Stable:**

```sh
brew install --cask serubin/tap/wallspan

# or
brew tap serubin/tap
brew install --cask wallspan
```

**Beta:**

```sh
brew install --cask serubin/tap/wallspan@beta

# or
brew tap serubin/tap
brew install wallspan@beta
```

Upgrading or switching casks turns Wallspan off, so choose **Enable Wallspan** again after.

Without Homebrew, grab `Wallspan-<version>.zip` from the latest prerelease on the
[releases page](../../releases).

## Getting started

Wallspan lives in the menu bar.

1. **Choose Wallpapers…** - in the window, **Choose Folder…** picks a folder of images.
   Avoid Desktop, Documents and Downloads: the background agent can't ask for permission
   there, so it fails quietly.
2. **Enable Wallspan**.
3. **Rotate** and **Change Every** (5 minutes to a day) are in the menu and in the window.

**Next Wallpaper** changes it now. **Rotate** off stops the schedule, and stays off across
reboots; one wallpaper stays up and still follows you to every desktop.

**Enable Wallspan** installs a LaunchAgent that keeps running after you quit the app
and across logins. **Open Wallspan at login** is separate and only brings the menu bar item
back. It is in **Settings**, the last entry in the window's side list, along with the
folder, updates, the usage ping, the command line tool, displays, **Storage** and
**About Wallspan**. **Calibrate…**, the entry directly above it, opens calibration.

### Wallpapers window

**Choose Wallpapers…** opens a window with your displays on top, drawn as they sit on your desk
with the current wallpaper across them, and the controls beside them: **Enable Wallspan** and
**Rotate** switches, the **Change every** interval and **Next Wallpaper**. Below them the
rotation strip lists what the cycler walks, in order, with the one up now ringed. Below that,
one scrolling page holds **Your Folder**, **Dynamic** and **Still**, with a list on the side
that jumps to a category and follows the one in view.

- **Enable Wallspan** keeps the wallpaper on every desktop (Space) and display. It is the background
  agent, so it keeps running after you quit the app and across logins. **Rotate** is
  separate: with it off, one wallpaper stays up and still follows you everywhere.
- **Clicking a wallpaper shows it now**, with no Apply button, and turns Wallspan on if it was
  off. Its picture says **Applying…** until the wallpaper is really on screen, and the
  **Up now** mark moves only then. With Rotate on it also joins the rotation. The tick on a
  tile adds or removes it, and the × on a strip item takes it out. The rotation keeps the
  order you added things in, and never goes empty.
- **Your Folder** comes first. **Change Folder…** is in its header, and **Rotate the whole
  folder** rotates every image in it, including ones added later, together with anything
  else you have ticked.
- A dynamic wallpaper is labelled **Time of day** (it follows the sun, as Big Sur does) or
  **Light and Dark** (it follows the appearance setting, as Iridescence does).
- A built-in that is not downloaded and that Apple's catalogue lists has a **Download · N MB**
  button on its preview. It asks first ("About N MB from Apple"), then the same preview shows
  progress and a **Cancel** button. Cancelling or failing offers it again and leaves no
  partial file. One download runs at a time, and closing the window does not stop it; the
  menu reads **Choose Wallpapers — Downloading 42%** meanwhile. See [Downloading built-in
  wallpapers](#downloading-built-in-wallpapers).
- **Remove Download…** is in the context menu of a built-in that Wallspan downloaded (and
  VoiceOver has the same action). It says how much it frees, asks first, and says you can
  download it again from Apple at any time; the tile then offers **Download** again. It is
  never on offer for a picture in your own folder, a bundled wallpaper or a file macOS
  downloaded. If the wallpaper is in the rotation it is taken out; if it is up now Wallspan
  moves on to the next one first, and with nothing to move on to the item is off with
  "It's up now. Show another wallpaper first." The last wallpaper of the rotation cannot
  be removed. If macOS also holds a copy, the tile shows that copy as downloaded and offers
  no Remove. Needs a `wallspan` with `storage`.
- Built-ins that are not downloaded and cannot be offered, because Apple's catalogue is
  missing on this Mac or does not list them, cannot be shown. Pick each one once in System
  Settings > Wallpaper (the window links to it) and it becomes available.
- If a `wallspan cycle` is running in a terminal, the Enable Wallspan switch is off-limits, because
  that terminal is doing the job; stop it there first.
- The menu header names the wallpaper on screen, and the window's picture of it uses the same
  name: a built-in by its name (not the downloaded file's ID), a file by its filename. It
  keeps the name across restarts, and goes back to the folder's image names when the rotation
  returns to a folder image.
- Previews are decoded at the size they are drawn, off the main thread, so a large folder
  stays responsive. Everything is reachable by keyboard and VoiceOver: arrow keys move
  between tiles, Return or Space shows one, T ticks it, and a context menu offers the same.
- The window needs a `wallspan` with `show`. With an older one on your PATH it opens with a
  banner saying so, offers the upgrade commands, and leaves everything switched off. After
  upgrading in place, an agent started before the upgrade is restarted on your next click.

### Storage and Clear Cache

**Settings > Storage** shows two figures: **Drawn wallpapers**, the cache of pictures Wallspan
renders for your displays, and **Downloads**, the built-ins Wallspan downloaded. **Clear
Cache** deletes drawn wallpapers that nothing is showing and then updates the first figure.
The next wallpaper change simply draws again. It never touches your downloads, your pictures,
your settings or the calibration images, and it keeps every drawn wallpaper macOS has on any
display or Space, including Spaces that are not in front, and anything drawn in the last ten
minutes. If it cannot read macOS's wallpaper store it deletes nothing. It waits for a render
that is running, up to ten seconds. After an upgrade, an agent started before it is refused
(**Restart Wallspan to clear the cache**, with a button that restarts it); so is an agent
whose `status.json` was last written by an older `wallspan`.

## Calibrating your displays

macOS places displays edge to edge, with no way to describe the bezels between them, so a
spanned image breaks across each seam. wallspan models each panel in millimetres, so the
part of the image behind a bezel is hidden, not squeezed into view.

**Calibrate…** in Settings draws a test pattern over every screen without touching your
wallpaper. The window shows your displays to scale with the current wallpaper; click one to
select it. Line up the long diagonals across each bezel:

- **Position** - arrow keys, the arrow pad, or drag a screen, by the **Move by** step.
  Diagonals stepping **down-right** across a seam mean the gap is too small, **up-right**
  too large. Your main display stays put.
- **Size** - **Slightly smaller** and **Slightly larger**, the PPI field, or **⌥↑ / ⌥↓**.
  Use it when circles break across a seam but the diagonals line up.

With one display there is no seam to line up, so the window shows only **Size**, to correct
a wrong panel size before you attach a second display.

**Align in System Settings…** then lines up the macOS display arrangement vertically to
match, which decides where the cursor crosses between screens. It shows the change first.
**Revert to Saved** or `wallspan layout arrange --revert` restores the arrangement you had
before wallspan.

### Panel sizes

macOS reads each panel's size from EDID, and monitors often get it wrong. One LG here
claims 109 PPI across but 111 PPI down, which no real panel has. wallspan keeps the
reported diagonal, which EDID rounding barely moves, and forces square pixels. That
removes the non-square error without asking.

A size wrong by the same proportion on both axes looks consistent, so only your eye can
catch it - that's what Size is for. A ⚠︎ beside a display in Settings means a stored
size still implies non-square pixels. Set both axes with `wallspan layout size`.

## The command line

The app changes your wallpaper and layout by running `wallspan`, and the CLI covers what
the app doesn't.

```sh
wallspan info                                  # your displays, and how they're mapped
wallspan preview img.jpg -o out.png            # see the crop without touching anything
wallspan apply img.jpg                         # span it across every display
wallspan system list                           # macOS's own wallpapers on this Mac
wallspan folder list                           # the images in your folder
wallspan apply --system "Sonoma"               # span one of them
wallspan cycle ~/Pictures/Backgrounds --interval 15m
wallspan select set system:Sonoma ~/Pictures/a.jpg  # cycle a chosen list instead of the folder
wallspan select folder                         # back to the whole folder
wallspan restore                               # back to your wallpaper from before wallspan

wallspan status                                # what is on screen, and what is next
wallspan next
wallspan pause
wallspan resume
```

### A chosen list

`wallspan select set <entry>...` makes the cycler run exactly the wallpapers you name. An
entry is `system:<name>` for a macOS wallpaper (`wallspan system list` has the names) or a
path to an image, and the two mix. A file whose name starts with `system:` is written
`./system:...`. Video wallpapers are refused.

- One entry stays up. It is applied to a desktop (Space) that does not have it yet when you
  switch there, and again after a display change; the interval tick renders and sets nothing.
- Two or more rotate on the interval, in your order, or shuffled with `config set --shuffle`.
  Dynamic built-ins stay dynamic.
- A running cycler notices a changed list within about five seconds. An entry that is missing,
  or a built-in not downloaded yet, is skipped and reported by `status`, and stays in the list.
- `wallspan select folder` returns to cycling the folder, with its directory, interval and
  shuffle as you left them. The list is kept for next time.

`wallspan folder list` prints the images in your configured folder that `cycle` would walk,
which are the ones a chosen list can take from it.

`wallspan select set <entry>... --with-folder` rotates the whole folder together with the
entries you name, including images added to the folder later; `--without-folder` turns it off.

`wallspan show <entry>` puts one wallpaper up now, within about five seconds, whether the
cycler is rotating or paused, and it follows you to every desktop. The list and the pause are
left alone. `wallspan show --clear` drops the request.

The list is stored in `selection.json`, beside `config.json`. A wallspan older than this
ignores it and cycles the folder, so the app's own Rotate switch cannot wipe your choice.

### Dynamic wallpapers

A multi-frame HEIC that carries Apple's `apple_desktop` metadata (time of day, sun position
or Light/Dark) is spanned as a dynamic wallpaper. `apply` and `cycle` both do this, with
nothing to turn on. Each display gets its own HEIC with every frame cropped for that
display, and the metadata is copied across, so macOS keeps switching frames by itself.
`--dry-run` writes those files and prints their paths and the frame count.
`cycle` renders in the background, so it keeps following Spaces and config or display
changes meanwhile, and drops a render that a newer change replaces. Stopping and upgrading
are covered under [Stopping and upgrading](#stopping-and-upgrading).

`wallspan apply "<name>.madesktop"` is the same as `apply --system "<name>"`: the descriptor
is only a name, so it never needs decoding as an image.

With a cycler running or paused, `wallspan apply` hands the image to the cycler as a `show`,
so the menu and window name it and it stays up on every Space. `wallspan restore` makes
status name the restored wallpaper, or nothing when the displays got different ones or one
had none saved.

Anything else takes the usual PNG path, including a single-frame HEIC and a multi-frame one
without that metadata. `preview` shows frame 0 only. Sources over 32 frames are refused.

Memory is bounded. Frames are rendered at no more than each panel's native pixels, so a
scaled mode's larger backing store costs nothing visible. Each display renders in its own
short-lived `wallspan` process, one after another, so memory does not add up across displays
and the encoder's leftovers go away with the process. Frames after the first are held
compressed until the file is written.

Every render process is held to 2048 MiB (2 GiB). Before decoding anything, wallspan
estimates the process's peak from the frame count, the largest display's render size, the
decode size and the source file size, and refuses a source whose estimate is over the limit
with `unsupported_wallpaper`. The limit is checked against that estimate before rendering;
it is not enforced while rendering. The estimate is deliberately conservative: measured
peaks are 20 to 37 percent below it.

A 16-frame wallpaper such as Apple's fits on a native 6K panel (6016x3384), where it
measured about 1 GiB against an estimate of 1.2 GiB. Longer sources, panels above 6K, very
large source files and very large frames are accepted or refused by the estimate; a
32-frame wallpaper of about 560 MiB on a 6K panel is refused. The first render is slower
than a plain encode, roughly 5 to 15 seconds per 6K display depending on how busy the Mac
is; later ones come from the cache.

While cycling, an image refused this way is logged once and skipped for the next one, in the
folder, in a chosen list and in a list of one. It is tried again when the file is edited or
replaced, or when the display layout changes. If every image is refused, `cycle` renders
nothing, says so once and keeps running.

`wallspan system list` shows the wallpapers macOS ships, and `wallspan apply --system NAME`
spans one by name (case-insensitive). Most are not on disk until they are downloaded. wallspan
looks for `<name>.heic` (the `mobileAssetID` in the wallpaper's `.madesktop`) in two folders:

- `~/Library/Application Support/wallspan/system-wallpapers/`, where the Wallspan app saves
  the wallpapers it downloads. The CLI only reads it.
- `~/Library/Application Support/com.apple.mobileAssetDesktop/`, where macOS puts a wallpaper
  after you pick it once in System Settings > Wallpaper. It does not exist until then, and
  macOS may clear it.

When both hold a usable copy, the wallspan folder wins: the app checked that copy, and macOS
may remove or rewrite its own. A file that is partial, unreadable, not a HEIC, or a link
leading out of its folder never counts; the other folder is tried, and with neither the
wallpaper is "not downloaded", which `apply --system` says. The CLI never touches the
network. Video wallpapers, such as Sonoma Graphic, are not supported.

#### Downloading built-in wallpapers

Only the menu bar app downloads; the CLI stays offline, and for a terminal the way to get
a wallpaper is still System Settings > Wallpaper.

- **When it uses the network.** Only after you click **Download** on a
  not-downloaded wallpaper in the **Wallpapers** window and confirm. An https GET goes to
  `updates.cdn-apple.com`, for the URL in Apple's own catalogue. A redirect that stays on that host over https is
  followed, and so makes a further GET; a redirect anywhere else, or to http, is refused.
  The app sets `User-Agent: Wallspan`, `Accept-Language: en` and `Accept-Encoding:
  identity`, sends no identifiers or cookies, and the system's networking adds its own
  standard headers, such as `Host`. Apple's CDN sees your IP address and which wallpaper
  you fetched.
- **The catalogue.** `/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture/com_apple_MobileAsset_DesktopPicture.xml`
  lists each wallpaper's URL, size and SHA-1. Some Macs do not have it. Without it, or for
  a wallpaper it does not list, the app offers no download and points to System Settings.
- **Where it goes.** `~/Library/Application Support/wallspan/system-wallpapers/<name>.heic`.
  macOS never clears this folder, so a download stays when macOS clears its own. The app
  writes a hidden temporary file there and renames it into place only once every check
  has passed; a cancelled or failed download leaves nothing behind, and leftovers from a
  crash are removed at the next launch.
- **Removing downloads.** `rm "$HOME/Library/Application Support/wallspan/system-wallpapers/<name>.heic"`
  removes one, or remove the whole `system-wallpapers` folder. wallspan then uses macOS's
  own copy if there is one.
- **What is checked.** The size and SHA-1 must match the catalogue, which sits in a
  system-protected folder that a process running as you cannot change. The zip must hold
  exactly Apple's five entries; only the one HEIC is unpacked, by a name the app chose and
  never one from the archive, and it must be the size and CRC the zip declares. The result
  must be a complete HEIC that ImageIO reads as one.
- **What this protects against.** Someone on the network without a trusted certificate;
  someone with one, or a CDN or cache serving a wrong, stale or truncated file; a hostile
  archive trying to write elsewhere or to expand without limit; and a non-image or partial
  file reaching the CLI.
- **What it does not protect against.** Apple publishing a bad file and catalogue entry;
  root, or a Mac with SIP off, rewriting the catalogue; SHA-1 being weaker than SHA-256 (a
  forgery would need a second preimage of a hash Apple already published, which is not
  practical today, so the host, size, layout and HEIC checks matter too); a malicious HEIC
  that matches Apple's hash and exploits the image decoder; and a process running as you
  replacing files in the folder after the install, which is true of any file of yours.

The wallpaper store is not edited: wallspan sets the per-display HEIC through the same
call it uses for a PNG.

### Running unattended

```sh
wallspan config set --dir ~/Pictures/Backgrounds --interval 15m
wallspan agent install
wallspan agent uninstall
```

Turning Wallspan on runs `agent install --binary` with the `wallspan` the app is using, while
plain `agent install` copies the CLI into `~/.local/bin`.

Settings live in `~/Library/Application Support/wallspan/config.json`, and a running agent
picks up changes within seconds:

```json
{
  "idleDeferSeconds" : 5,
  "intervalSeconds" : 900,
  "playlistDirectory" : "/Users/you/Pictures/Backgrounds",
  "recursive" : false,
  "shuffle" : true
}
```

`idleDeferSeconds` holds a scheduled change until there's been no keyboard or mouse input
for that many seconds, waiting at most half an interval or five minutes, whichever is
shorter. `--idle-defer off` turns it off. Logs go to
`~/Library/Logs/wallspan.log`.

#### Stopping and upgrading

SIGTERM, SIGINT and SIGHUP stop `cycle` and any render process within 3 seconds, so
launchd stopping the agent leaves nothing rendering. A render process also exits when its
parent dies, whatever the cause.

When the `wallspan` binary is replaced while `cycle` runs, the next dynamic render is refused
(`binary_replaced`) rather than rendered by the other build. `cycle` then exits with status
75 so launchd restarts it on the new binary, which can take up to a minute; run `cycle`
again if you started it by hand. The wallpaper on screen is left as it was. `apply` fails the
same way, and nothing is applied.

An agent started before this release is not covered: its dynamic renders fail with that
message until it is restarted.

### Calibrating from the command line

```sh
wallspan calibrate                                  # set the test pattern as wallpaper
wallspan layout nudge dell --dx 20px --dy -4px
wallspan layout size lg --ppi 109.6                 # or --width 797.22mm from the spec
wallspan layout show
wallspan layout reset                               # back to edge to edge
wallspan layout arrange [--dry-run | --revert]
wallspan verify-mapping <image|directory>           # check the rendered output
wallspan restore                                    # when you are done
```

Turn Rotate off first, or the next change replaces the pattern.

### Storage from the command line

```sh
wallspan storage                                    # drawn wallpapers and downloads, in bytes
wallspan storage clear-cache                        # delete drawn wallpapers nothing shows
wallspan storage remove-download "Sonoma"           # delete one download Wallspan made
```

`remove-download` takes the wallpaper out of the chosen list and drops a pending show of it
in the same write. It refuses one that is up now (`wallpaper_in_use`), the last one of an
active rotation (`last_in_rotation`), and anything not downloaded by Wallspan
(`not_wallspan_download`). Both mutating commands refuse a path that is a symlink or leaves
`~/Library/Application Support/wallspan`. The output and error codes are in the
[JSON contract](docs/cli-json-contract.md).

## How the app finds the CLI

The app has no wallpaper logic of its own. It runs whichever `wallspan` is on your `PATH`,
and falls back to the copy in its bundle if that one is missing or speaks a contract
version the app doesn't understand. The [JSON contract](docs/cli-json-contract.md)
between them is versioned.

**About Wallspan** in Settings shows which copy is in use and why.
`defaults write net.serubin.wallspan.app PreferBundledCLI -bool true` pins it to the
bundled one. **Install CLI…** in Settings symlinks the bundled CLI into `~/.local/bin` when no other
`wallspan` is installed.

## Checking for updates

Off until you turn on **Check for updates automatically** in Settings, or choose **Check for
Updates…** there. A check is one unauthenticated request, and automatic ones run at most once a
day:

```
https://api.github.com/repos/Serubin/WallSpan/releases/latest
```

Beta installs ask for `releases?per_page=10` instead, since `latest` skips prereleases.
That does tell GitHub the install follows betas. Only `tag_name`, `draft` and
`prerelease` are read. The request carries no identifier, no cookies, and a bare
`User-Agent: Wallspan` and `Accept-Language: en`, so it doesn't leak your app version,
macOS build or languages.

Nothing downloads or updates itself. You get a menu entry pointing at the release page,
or at `brew upgrade` if Homebrew installed it. A failed automatic check stays silent.

## Daily usage ping

The menu bar app tells the project's own Plausible server that it was running today. It
exists to answer whether anyone uses this, and it is the only thing sent without you asking.
Turn off **Send a daily usage ping** in Settings to stop it. The first launch sends nothing, so
you have until the next day to do that.

It is one `POST` a local day to `https://analytics.serubin.net/api/event`, with the same
body from every install of a version. A failed one retries hourly, so a response lost on its
way back can count you twice:

```json
{"name":"pageview","url":"app://wallspan/1.0.0","domain":"wallspan.serubin.net"}
```

The app version is the only thing that varies, and following a beta or rc does put you in a
smaller group. There is no identifier and no cookies, and `User-Agent` and `Accept-Language`
are pinned to `Wallspan` and `en`. The date of the last ping stays on your Mac. As with any
web request, the server sees your IP address. Plausible uses it to derive a country and a
visitor hash salted with a key it deletes daily, and doesn't store the address itself.

The CLI sends nothing, so only people running the app are counted. Only release, beta and
rc builds signed with the project's Developer ID send it, so unsigned releases, hand builds
and forks send nothing.

## Known limits

- **Per-Space wallpaper.** macOS keeps a wallpaper per Space. Cycling applies the image to
  each Space as you arrive, but a one-shot `wallspan apply` only reaches the current one.
  Setting a wallpaper costs macOS about 2.4s of CPU whatever the image, so cycling skips
  Spaces that already have it.
- **Video wallpapers.** macOS's `.mov` wallpapers are reported as unsupported. Only still
  images and dynamic HEICs are spanned.
- **One `cycle` at a time.** A second one exits and names the pid holding the lock.
- **The render cache keeps about 50 sets.** It lives in
  `~/Library/Application Support/wallspan/rendered`. Past that, the least recently used
  are removed, but never one a desktop or Space still shows, nor one touched in the last
  ten minutes. `wallspan storage clear-cache` removes every set nothing uses.
- **Some of the image is discarded.** Anything behind a bezel, or above and below a shorter
  screen, isn't shown - roughly a third of the source with an ultrawide beside a portrait
  panel. `wallspan layout show` prints the figure.
- An image that already matches one display exactly still gets scaled and cropped, since
  it's mapped across the whole arrangement.

## Build

```sh
swift build -c release
Scripts/make-app.sh            # builds dist/Wallspan.app
swift test
```

Needs only the Command Line Tools Swift toolchain and no signing certificate. `swift test`
needs Xcode.

## Releases

`wallspan version` prints which channel a build came from:

| channel | example | from | signed |
|---|---|---|---|
| `release` | `0.2.0` | the [releases page](../../releases) | Developer ID, notarised |
| `beta` | `0.2.0-beta.3`, `0.2.0-rc.1` | a prerelease, and `wallspan@beta` | Developer ID, notarised |
| `unsigned` | `0.2.0-unsigned.1` | a test of the release workflow | ad-hoc |
| `snapshot` | `0.2.1-snapshot.7+g1a2b3c4` | each merge to `main`, as a CI artifact | ad-hoc |
| `dev` | `0.2.1-dev.pr42+g1a2b3c4` | a pull request, as a CI artifact | ad-hoc |

Each release ships the app, the CLI as a tarball and a bare binary, and `SHA256SUMS.txt`.
The first run of a downloaded CLI needs a network connection, so macOS can check its
notarisation. Ad-hoc builds are blocked by Gatekeeper once downloaded.

Cutting a release is covered in [docs/releasing.md](docs/releasing.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

GPL so it can't become a closed paid product like the tools it replaces: anyone who
distributes it must share the full source under the same terms. It's written
from scratch against public AppKit APIs, with no code taken from any existing product.

## Acknowledgement

Made and maintained by a 15-year software veteran with the help of AI.
