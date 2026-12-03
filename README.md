<div align="center">

<img src="assets/icon.png" width="128" height="128" alt="Sandglass app icon">

# Sandglass

**A calm app and website blocker for the Mac: friction you chose, not a warden.**

[![CI](https://github.com/moritzthln/sandglass/actions/workflows/ci.yml/badge.svg)](https://github.com/moritzthln/sandglass/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Apple Silicon & Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-black)
![Swift 5.10](https://img.shields.io/badge/Swift-5.10-F05138)
[![License: PolyForm Noncommercial](https://img.shields.io/badge/License-PolyForm%20Noncommercial-blue)](LICENSE)

<img alt="The Sandglass window in dark mode: four groups in the sidebar, the Video group open with its three websites, two strict time windows drawn across the week, and its pause and budget settings." src="assets/hero.png" width="880">

</div>

Sandglass lives in the menu bar. You put apps and websites into groups, give each group a
budget and the hours it is off-limits, and Sandglass puts a short, deliberate pause between you
and the thing you reach for out of habit. Everything stays on your Mac.

## Why Sandglass

- **Friction you chose, not a warden.** A pause, a daily budget of opens, a block during the
  hours you picked. Nothing scolds you, nothing keeps score in red.
- **A screen only when there is a button on it.** If there is a way through, you get a countdown
  and an Open button. If there isn't, the app simply goes away. No notice to dismiss.
- **Apps are hidden, never quit.** Your unsaved work is safe. A blocked app is sent to the
  background, out of fullscreen if it has to be, and stays there.
- **Websites go to a local block page.** Only the tab is redirected, to a page that ships inside
  the app. No proxy, no browser extension, no network traffic.
- **Locks hold loosening; tightening is always allowed.** A settings lock or passcode stops you
  from weakening your rules at 23:40. Adding a site or a longer pause always goes through.
- **Everything on-device.** No account, no analytics, no server.
- **An optional DNS filter.** Off by default. Switched on, it blocks adult sites and other whole
  categories for every app and browser, with SafeSearch, and the settings lock holds it like
  everything else.

## How it compares

Most Mac blockers pick one of two extremes. Either they are a wall with no door — a fixed timer
you cannot leave, enforced by a root daemon that rewrites your network settings — or they are a
subscription service that routes your traffic through a proxy and wants an account. Sandglass sits
between them: real enforcement, a way through that costs something, and nothing installed outside
the app.

|  | **Sandglass** | SelfControl | Cold Turkey | Freedom |
|---|:---:|:---:|:---:|:---:|
| Price | **Free** | Free | Free tier, Pro $45 once | $39.99 / year |
| Source code public | ✅ | ✅ | ❌ | ❌ |
| Blocks apps, not just websites | ✅ | ❌ | ✅ | ✅ |
| No account | ✅ | ✅ | ✅ | ❌ |
| No admin password, no root helper | ✅ | ❌ | ❌ | ❌ |
| Leaves your network alone (no hosts file, firewall rules or proxy) | ✅ | ❌ | ✅ | ❌ |
| Unaffected by a VPN | ✅ | ❌ | ✅ | — |
| Activity Monitor always stays reachable | ✅ | ✅ | ❌ | — |

<sub>— means not documented. Based on each product's public documentation and source code as of August 2026. Something out
of date? [Open an issue](https://github.com/moritzthln/sandglass/issues) and it gets fixed.</sub>

What you get that the table can't show:

- **A pause, not a wall.** Opening a blocked site or app shows a countdown, then an Open button —
  and spends one of the day's opens. Most blockers only know *blocked* and *not blocked*.
- **Budgets that fit how people actually slip.** Opens per day, a length per open, a daily time
  limit, a cooldown between opens, waits that grow with every open, and half an open earned back
  for staying away.
- **Rules that read like sentences.** Block `youtube.com` but allow `music.youtube.com`. Block
  `reddit.com/r/` but not the rest of Reddit. Exceptions carve out a place, so a URL with the
  allowed name in its path can't sneak through.
- **Strict when you ask for it.** Weekly time windows, *block until a day*, a settings lock and a
  passcode — per group or for everything — and groups that open only with a password. A lock holds loosening only, so you can always make a
  rule stricter, even mid-block.
- **Hard to wriggle out of, impossible to get trapped in.** Quitting is undone within seconds,
  the system clock can't be wound forward to end a block, and revoking a permission during a hard
  block hides the whole browser instead of quietly letting it through. Finder, System Settings and
  Activity Monitor are never touched, and there is always a way out you chose in advance.
- **Every major browser, no extension.** Safari, Chrome, Arc, Brave, Edge and Firefox are read
  through macOS's own interfaces. Nothing to install in the browser, and nothing to quietly disable.

## A tour

### Groups and time windows

A group is a set of apps and websites that share one budget: how long the pause is, how many
opens a day, how long a session lasts before it locks again. Time windows mark the hours a group
is blocked outright (strict block) or completely free (break), drawn across the week so you can
see it at a glance.

### The pause screen

<img alt="The pause screen: the group name, '3 of 5 opens left today', a disabled 'Open in 29s…' button and 'Back to work'." src="assets/pause-screen.png" width="600">

Opening a blocked app shows a dark, still screen with a countdown. When it runs out you may open
the app, which spends one of the day's opens. "Back to work" is always there and never moves.

### The block page

<img alt="The block page in a browser tab: a large 0:11 countdown above 'Video', 'youtube.com/watch' and '3 of 5 opens left today'." src="assets/block-page.png" width="600">

A blocked website gets the same countdown in the tab itself. When the wait is over, the Open
button is an ordinary link back to the page you wanted. Other tabs are untouched.

### Block until a day

<img alt="The 'Block until a day' sheet with a calendar and the button 'Blocked until Friday, 2 October'." src="assets/dated-block.png" width="400">

Shut a group until a date, for a week of exams or a holiday. The block ends when that day begins.

### Open only with a password

Give a group a password and everything in it stays blocked until the password is typed: no
pause, no opens, no cooldown. The password is either the settings passcode (change it in Settings
and it changes here) or one you set for the group alone. A correct password opens the group for
its open length (30 minutes if it has none), and then it locks again. On a website the block page
offers an **Enter password** button, and Sandglass asks in a small window of its own, so the
password never lands in the address bar or the browser's history; for an app the pause screen has
the field. Five wrong tries in a row at the same password mean a one-minute wait, and quitting
does not reset it. Strict windows, a date you set and "Block everything" still win.

With **Only during strict windows**, the password is the way through the group's strict windows
instead: it opens the group for its open length but never past the end of that window, and
outside every window the group spends its budget like any other.

The same password guards the ways around it: the group's settings sit behind it, "Unblock
everything", the emergency pass and the forgotten-passcode hour do not open the group while the
password holds it, and turning
off "Start at login and keep running" asks for it. It is a household lock, not a security
boundary: anyone with an administrator account can still remove the app.

#### Open without the password, for money

A password group can also be given a price in euros. The block then offers **Open without the
password · 10 €** beside the field; after a second press to confirm, the price is written to the
debt ledger and the group opens for the same time the password would. Nothing is charged
anywhere: the ledger in Settings shows what is owed to whoever holds the password, they are paid by
hand, and only the settings passcode marks money as paid. Nothing in the app removes a line. The
entry is written to disk before the group opens, so a bypass that could not be written opens
nothing. Groups have no price until one is set, and setting or lowering it is held by the lock
like the password itself; raising it or switching it off is not. A price never opens what the
password could not: strict windows, a date you set and "Block everything" still win.

### Settings and locks

<img alt="The Settings page: protection status, start at login, Accessibility granted, block or unblock everything, and the settings lock." src="assets/settings.png" width="880">

Block everything for a while, take an unblock that waits first, use the weekly emergency pass,
or lock the settings behind a timer or a passcode. An unlocked settings window locks again after
ten minutes without activity. The passcode screen itself offers "Block everything for…", so you
can lock everything down without the passcode.

### Uninstall protection (optional)

Off until you turn it on in Settings, with a wait you choose: an hour, six hours, a day, three
days, a week, or any number of hours up to 30 days. Turning it on asks once for your Mac
password and puts a small root service in place that keeps Sandglass on the Mac: a deleted copy
comes back within a minute, and a Sandglass that stopped is started again. To remove Sandglass,
ask in Settings first; when the wait has passed, the service takes itself away and Sandglass
goes like any other app. A request can be taken back at any time, a longer wait applies at
once, a shorter one only after the current wait, and moving the clock forward does not shorten
it. Updates keep working; with a build signed by your own certificate the kept copy follows
them, while a downloaded (ad-hoc signed) release keeps the version it was turned on with. It is friction for the weak minute: whoever knows the Mac's
administrator password can still remove the service in Terminal.

### DNS filter (optional)

Off until you switch it on in Settings. Then Sandglass answers the Mac's DNS itself and blocks
whole categories of sites in every app and browser, private windows included:

- **Lists.** Adult content (OISD NSFW and HaGeZi NSFW) and the encrypted-DNS, VPN and proxy
  services that would route around the filter are on by default; gambling, ads and threats are a
  tick away, and any blocklist address of your own can be added. Lists are downloaded straight
  from their authors once a day.
- **SafeSearch** for Google, Bing, DuckDuckGo and others, and YouTube's Restricted Mode if you
  want it, enforced at the network so the engines' own switches cannot undo them.
- **Where lookups go.** What is not blocked is looked up over encrypted DNS: Cloudflare for
  Families by default, or Cloudflare, Quad9, your own NextDNS profile or any DNS-over-HTTPS
  address. Answers are kept for at least five minutes, so a NextDNS profile sees a fraction of
  the queries it would otherwise.
- **Holding.** Switching it on asks once for your Mac password, to point the Mac's DNS at
  Sandglass. Switching it off, unticking a list, allowing a domain or changing where lookups go
  is held by the settings lock. If the Mac's DNS is pointed somewhere else while the filter is
  on, every group is held until it is put back — and so it is when lookups stop reaching the
  filter although the settings still point at it (an encrypted DNS profile, a VPN or a DNS app
  taking them first), which Sandglass checks every 30 seconds with a test name only it answers.
  A VPN can still be used: set its custom DNS to `127.0.0.1` (NordVPN: Settings → DNS). Its own
  resolver then forwards to Sandglass, and once the test name comes back through it nothing is
  held; until then, and as soon as a check misses, every group is. A small profile switches off the browsers' own
  encrypted DNS (Chrome, Edge, Brave, Firefox); removing it holds every group too. "Lock with a
  password…" installs it so macOS asks for a password before it can be removed — let somebody
  else type it. Sandglass keeps it nowhere and deletes the profile file two minutes later.

- **Allowing without the passcode, for work.** `mac/scripts/sandglass-allow <domain>` allows a
  domain at once, without the passcode, while Sandglass is running. Refused whatever is asked:
  anything the adult or gambling lists block (or a parent that would let such a name through),
  encrypted-DNS and Private Relay names, the hosts SafeSearch looks after, your own blocked
  domains, your app groups' domains, and names as broad as `com` or `co.uk`. Domains allowed this
  way are listed apart under "Always allowed" in Settings.

If you ever remove Sandglass while the filter is on, give the Mac its DNS back with
`networksetup -setdnsservers Wi-Fi Empty` (and the same for any other network service).

## Install

1. **Download** `Sandglass-<version>.zip` from the
   [latest release](https://github.com/moritzthln/sandglass/releases/latest) and unzip it.
2. **Drag `Sandglass.app` to `/Applications`.**
3. **Open it the first time.** Sandglass is ad-hoc signed, not notarized (there is no paid
   Apple Developer ID behind it), so Gatekeeper stops the first launch:
   - **macOS 14 Sonoma:** right-click (or Control-click) `Sandglass.app` in Finder, choose
     **Open**, then **Open** again in the dialog.
   - **macOS 15 Sequoia and later:** double-click it once and dismiss the warning. Then open
     **System Settings → Privacy & Security**, scroll to the message about Sandglass and click
     **Open Anyway**, then confirm.
   - **Either version, from Terminal:** remove the quarantine flag instead:
     ```sh
     xattr -dr com.apple.quarantine /Applications/Sandglass.app
     ```
4. **Grant Accessibility.** Sandglass asks for it when you open its window; the switch is in
   **System Settings → Privacy & Security → Accessibility**. It is needed to take a blocked app
   out of fullscreen (a plain hide does nothing to an app in its own Space) and to read the
   address bar in Firefox.
5. **Allow Automation once per browser.** The first time Sandglass reads a browser's address,
   macOS asks whether Sandglass may control that browser. Allow it: that is how Sandglass knows
   which page is in front and how it sends a blocked tab to the block page.

Sandglass starts at login and comes back within seconds if it is quit; you can turn that off in
Settings → Protection.

## Updating

Download the new release, unzip it and replace `/Applications/Sandglass.app` with it, then
choose **Quit** on Sandglass's Settings page. The start-at-login agent brings the new version up
within seconds.

Because Sandglass is ad-hoc signed, macOS treats every new version as a new app: after each
update, open **System Settings → Privacy & Security → Accessibility**, remove the old Sandglass
entry with **−** and add the new one with **+**.

To hear about new versions, use **Watch → Custom → Releases** on the GitHub repository.

## Supported browsers

| Browser | Reads the page | Blocked tab goes to |
|---|---|---|
| Safari | AppleScript | the block page |
| Chrome | AppleScript | the block page |
| Arc | AppleScript | the block page |
| Brave | AppleScript | the block page |
| Edge | AppleScript | the block page |
| Firefox | Accessibility | the pause screen over the window (Firefox cannot be steered) |

Other browsers are not read; block them as apps if you need to.

## Build from source

Requirements: macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`).
A full Xcode works too.

```sh
git clone https://github.com/moritzthln/sandglass.git
cd sandglass/mac
swift run SandglassTests          # the test suite, a few seconds
scripts/build-app.sh              # universal mac/build/Sandglass.app, ad-hoc signed
scripts/install.sh                # build, then replace /Applications/Sandglass.app and start it
```

`build-app.sh` pins the toolchain to the Command Line Tools when they are present
(`DEVELOPER_DIR` overrides it) and produces one binary for both Apple Silicon and Intel.
`scripts/release.sh` builds the release zip and prints its SHA-256.

## How it works

- **Apps.** Sandglass watches which app becomes active and, once a second, which blocked apps
  are still on screen. A blocked app is hidden through a ladder of increasingly firm steps:
  hide, then leave fullscreen via Accessibility, then the fullscreen shortcut, but only for an
  app that is in front and demonstrably stuck. Nothing is ever terminated.
- **Websites.** Once a second it asks the frontmost browser for the address of its active tab.
  A blocked page is replaced by `block.html` from inside the app bundle, with the target, the
  wait and the way back in the query string.
- **Staying alive.** A launchd agent in `~/Library/LaunchAgents` with `KeepAlive` starts
  Sandglass at login and restarts it within seconds of a quit. Quitting from Settings offers to
  turn it off.

## Privacy

Nothing leaves your Mac. With the DNS filter off — the default — there is no network traffic
from Sandglass at all. Switched on, it downloads the lists you ticked from their authors and sends
the DNS lookups it does not block, encrypted, to the service you chose; nothing goes to a server
of Sandglass's, because there is none.

Your data is a few local files in `~/Library/Application Support/Sandglass/`:

- `config.json`: your groups, time windows and settings
- `state.json`: today's counters, running sessions and breaks
- `events.jsonl`: a local history of opens, used for the Stats page
- `debts.jsonl`: the debt ledger, only when a group has a price for opening without its password
- `dns-filter.json` and `DNS/lists/`: the DNS filter's own state and downloaded lists, once it
  has been switched on

When you add a website, Sandglass can suggest sites from your browsers' local history. It reads
the history files on your Mac and nothing more. Safari's history is behind
**Full Disk Access**, which Sandglass never asks for; without it, Safari simply contributes no
suggestions.

## Uninstall

If the uninstall protection is on, ask to uninstall in Settings → Uninstall protection and wait
until it has removed itself; until then a deleted copy comes back. Then remove the agent,
otherwise launchd starts the app again within seconds:

```sh
launchctl bootout gui/$(id -u)/io.github.moritzthln.sandglass.agent
rm -f ~/Library/LaunchAgents/io.github.moritzthln.sandglass.agent.plist
rm -rf /Applications/Sandglass.app
networksetup -setdnsservers Wi-Fi Empty               # only if the DNS filter was on
rm -rf ~/Library/Application\ Support/Sandglass    # your settings and history
```

Then remove Sandglass from **System Settings → Privacy & Security → Accessibility** and
**Automation**.

## FAQ

**Why hide apps instead of quitting them?**
Quitting throws away unsaved work and teaches you to fight the blocker. Hiding is reversible,
safe, and enough: the point is the pause, not punishment.

**Can I get around it?**
Yes, with effort, and that is by design. You can quit it from the menu, turn off the agent,
revoke Accessibility, or run `launchctl bootout`. A plain `kill` (SIGTERM) from Terminal also
ends the app at once, without the quit dialog, its passcode or a group's password (the
keep-alive agent starts it again unless it was booted out first); the install script relies on
that. Sandglass adds friction to the impulsive
route; it does not try to win against a determined administrator of their own Mac. (Revoking
Accessibility during a hard block makes things stricter, not looser: the affected apps and
browsers are hidden whole until the permission is back.)

**Why does it need Accessibility?**
To get blocked apps out of fullscreen Spaces, where a normal hide has no effect, and to read the
address bar in Firefox. Sandglass does not record keystrokes or read window contents.

**Does it run on Intel Macs?**
Yes. Every build is universal (`arm64` and `x86_64`) and needs macOS 14 or later.

**Why doesn't Safari suggest any websites?**
Safari keeps its history behind Full Disk Access. Grant it in System Settings if you want
Safari's history in the suggestions; blocking Safari works without it.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how the code is
organised and how changes are tested.

## Versioning

Sandglass follows [Semantic Versioning](https://semver.org). Changes are listed in
[CHANGELOG.md](CHANGELOG.md).

## License

Sandglass is **source available** under the [PolyForm Noncommercial License 1.0.0](LICENSE).
You may use, study, modify and share it for any **noncommercial** purpose — personal use,
research, education, charities and public institutions included. Selling it, bundling it into a
paid product or offering it as a commercial service is not permitted.

© 2026 Moritz Thelen
