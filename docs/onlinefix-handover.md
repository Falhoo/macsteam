# OnlineFix on macOS: handover

Written at the point the work was stopped. Everything below is what is on this Mac
right now, what was tried, what each attempt showed, and what to do next. The project
root is not a repository; the working checkout with these changes is `macsteam-repo/`,
and nothing there is committed or released.

> **26 November 2026, current state:** Photon now has one explicit route decision,
> `PhotonRoute`. It reads the game's ticket request, its own app ids, the package's
> Custom.dll/BepInEx evidence, the installed chain and Steam networking, in that order.
> A ticket, or R.E.P.O.'s own realtime/voice pair, selects the Steam-auth route: real
> AppID, no swap, no BepInEx chain, and an older chain is removed. A generic package
> carrying Custom.dll no longer wins over that evidence, which is what made a fresh
> R.E.P.O. install hang on Unity 6 before its first frame.
>
> The live check still cannot reach a lobby, and the cause is entitlement, not routing:
> `macsteam.log` records `CheckAppOwnership: SPOOFING appid 3241660 (orig=0)`. The
> signed-in account does not own R.E.P.O. Steam therefore cannot issue a ticket for
> `3241660`, and Photon answers `32755 (Failed(2): error response from Steam)`. No
> file patch, AppID swap or dylib hook can replace that licence.
>
> **R.E.P.O. was uninstalled by Steam at 22:50 on 26 November**, while this work was
> being tested. `content_log.txt` records `Update Required,Fully Installed,Files
> Missing,Uninstalling` then `Uninstalled`, and the appmanifest is gone. Only the
> pre-existing `.before-onlinefix-appid` file copies remain in the folder; the exe and
> `UnityPlayer.dll` are gone. This account cannot download the game again, so R.E.P.O.
> cannot be canaried until an owning account or a backup is available. A synthetic
> folder with those two real files was used to check the route: it reports
> `steamAuth`, both own ids, Unity `6000.3.28f1`, and "no chain".
>
> **Tests:** `swift test` in `onlinefix/` now reports **241 Swift Testing tests in 30
> suites**, plus 10 XCTest cases, all passing. `macsteam-app` reports 55 XCTest cases,
> all passing. The new release binary is installed at
> `/Applications/macSteam.app/Contents/MacOS/MacsteamApp` (SHA-256
> `c53e3f62ccc7d640eedc8dc1a62fee11f9ea7432a4c581d00d50cf527a98d10c`), with the Sparkle
> rpath and an ad-hoc signature. The previous 0.8.10 binary is backed up as
> `~/Library/Application Support/macsteam/backups/MacsteamApp-0.8.10-20261126-231308`;
> the intermediate Photon builds are `MacsteamApp-photon-route-20261126-231450` and
> `…-231713`.
> The bundle still reports version 0.8.10, and nothing is committed or released.

## The goal, and where it stands

OnlineFix games should run on macOS with working Photon multiplayer, starting with PEAK
(`3527290`) and R.E.P.O. (`3241660`). Single player, the fix install, the overlay
workaround, the loader chain and the routing all work. **Photon still cannot reach a
lobby for R.E.P.O. on this account**, and the live test now says why: the account does
not own the game, so Steam refuses the ticket. That is an entitlement limit, not a
remaining file or launch bug.

| Part | State |
| --- | --- |
| OnlineFix-only test lab (reset, probe, install, repair, run, report) | done, `scripts/onlinefix-lab.sh` and `docs/onlinefix-test.md` |
| Fix kit: one scan plus findings plus a plan, packed into `<game>/.macsteam-onlinefix/` | done, works for any game, not just Terraria |
| Install only when the game is actually installed | done, `Store.isInstalled` (manifest `StateFlags` 4 bit plus an exe or `.app`) |
| Store UI shows what the install is doing, not just `Installing ____.rar` | done |
| GDK warning text | changed to `This game is like one of the few that aint gonna connect, try if you want ig tho` |
| CrossOver install merged from `macsteam-0.8.5` | done, and the OnlineFix buttons are enabled again |
| PEAK boots | yes |
| R.E.P.O. boots and reaches its menu with the Steam-auth route | verified before 22:50 on 26 Nov, about 30 seconds, no BepInEx chain; currently uninstalled by Steam |
| PEAK / R.E.P.O. Photon connect | PEAK's newest log says `Steam auth ticket received` and names its own ids, so the audit keeps its real AppID and no chain; it still needs a boot/join check. R.E.P.O. cannot authenticate because the account does not own it |

## The Photon problem, precisely

Photon runs on a per game application registered with Exit Games, and that application
is tied to the game's own Steam AppID. R.E.P.O.'s stock pair is
`99515094-45b7-4c98-ab70-a448c548c83d` (realtime) and
`dfc40a01-c3a4-4395-9707-b71118816d2b` (voice). That pair is R.E.P.O.'s own game
app, not one of OnlineFix's shared apps; a Steam-ticket request against it is the
game asking for its own licence, not a game patched onto a shared app. Its own logs
show the ticket request:

```
Photon - AppId (Realtime): 99515094-45b7-4c98-ab70-a448c548c83d
Getting Steam Auth Ticket...
Disconnected from server for reason InvalidAuthentication
```

The same run recorded `CheckAppOwnership: SPOOFING appid 3241660 (orig=0)`. The client
is answering as the game but the account has no licence for it, so the ticket Steam
returns is not valid for Photon. The measured answers were:

| Configuration | What the game sends | What comes back |
| --- | --- | --- |
| R.E.P.O.'s own pair, real AppID (`keep-id=1`) | a ticket request for `3241660` | `32755 (Failed(2): error response from Steam)`, then `InvalidAuthentication` |
| Spacewar (`keep-id=0`) | a ticket for `480`, or none | `32755 (Parameter invalid)` or `CustomAuthenticationFailed` |
| `9551e103-6003-43b6-9415-d4ff80eefaea` (a GUID in OnlineFix's `Custom.dll`) | that app id | `GetRegions failed … ApplicationNotFound`; not a real R.E.P.O. app |

The old BepInEx route made this worse in a different way: its preloader stopped Unity 6
before a window existed. The new Steam-auth plan leaves the chain out, removes it if an
earlier install wrote it, keeps the real AppID, and writes `PhotonIntegration=false`.
That is what lets R.E.P.O. boot. It does not, and cannot, create an entitlement.

The user's account does not own `3241660`: the injected licence package in
`config.yaml` does not list it, and the client reports `orig=0`. This is also why no
"try another Photon app id" experiment can succeed. Those ids belong to other apps, and
none of them will accept a ticket for a game the account does not own.

## Next steps, in order

1. **Do not repeat the Photon-id experiments on this account.** They cannot fix a
   missing licence, and the `9551` GUID is not R.E.P.O.'s app. Treat live Photon as
   blocked until an account that owns `3241660` is available.
2. **Positive canary on an owned Steam-auth Photon game.** Install it, confirm the plan
   has no BepInEx chain and `PhotonIntegration=false`, then require a Player.log line
   showing the app id and a joined room before claiming multiplayer works.
3. **Regression check PEAK.** PEAK is not a Steam-relay game and should still get the
   custom-auth chain; install and boot it from the new app before a release.
4. **Release only after those checks.** Bump the bundle version, rebuild, and add
   `@executable_path/../Frameworks` to the executable's rpath before signing. A plain
   SwiftPM binary put into the bundle without that rpath fails at launch with
   `Library not loaded: @rpath/Sparkle.framework/...`.

## What is on this Mac right now

Deployed, all signed ad hoc:

| Path | What |
| --- | --- |
| `/Applications/macSteam.app` | the Photon-route build, `MacsteamApp`, 15,836,304 bytes, Nov 26 23:17, SHA-256 `c53e3f62…`; bundle version still 0.8.10 |
| `/Applications/Steam.app/Contents/MacOS/macsteam.dylib` | our dylib, 317,952 bytes, Nov 24 00:18 |
| `/Applications/Steam.app/Contents/MacOS/notproton.dylib` | rebuilt, 567,888 bytes, Nov 23 23:22 |
| `/Applications/Steam.app/Contents/MacOS/cloud_redirect.dylib` | untouched |

`Info.plist` `LSEnvironment` today:

```
DYLD_INSERT_LIBRARIES = /Applications/Steam.app/Contents/MacOS/macsteam.dylib:.../cloud_redirect.dylib:.../notproton.dylib
LC_ALL                = en_US.UTF-8
MACSTEAM_DISABLE      = GetManifestRequestCode,sendAndRecv
ONLINEFIX_CONFIG      = /Users/falhoo/Library/Application Support/OnlineFixManager/routing.json
ONLINEFIX_LOG         = /Users/falhoo/Library/Application Support/OnlineFixManager/onlinefix.log
ONLINEFIX_SIG         = /Users/falhoo/Library/Application Support/OnlineFixManager/runtime
SDL_JOYSTICK_BLACKLIST_DEVICES = 0x05ac/0x0004
```

`MACSTEAM_FORCE_SPACEWAR_TICKET` is not set. `keepRealAppID` edits in
`~/Library/Application Support/macsteam/config.yaml` do nothing: the dylib reads
`~/Library/Application Support/OnlineFixManager/routing.json` (three games; `3241660`
has `keepRealAppID: true`).

Backups of the previous dylib, if a rollback is needed:
`backups/macsteam-20261124-001132.dylib`, `backups/macsteam-ours-current.dylib`, and
`/Applications/Steam.app/Contents/MacOS/macsteam.dylib.ours`.

### The R.E.P.O. game folder

At 22:50 on 26 November Steam moved `3241660` through `Update Required,Fully
Installed,Files Missing,Uninstalling` to `Uninstalled`. The appmanifest and the
executable are gone, so the game cannot be launched from this copy. The folder still
holds the older fix files and the manager's surviving backups:

- `OnlineFix.ini` with `PhotonIntegration=false`, and no `BepInEx`,
  `Custom.dll`, `winhttp.dll`, `version.dll` or `doorstop_config.ini` at the root.
- `REPO_Data/resources.assets.before-onlinefix-appid` and
  `REPO_Data/globalgamemanagers.before-onlinefix-appid`. The assets still carry
  R.E.P.O.'s own pair, `99515094-45b7-4c98-ab70-a448c548c83d` and
  `dfc40a01-c3a4-4395-9707-b71118816d2b`; the globalgamemanagers header still names
  Unity `6000.3.28f1`.
- `.onlinefix-removed` leftovers (`BepInEx.onlinefix-removed`,
  `Custom.dll.onlinefix-removed`, `doorstop_config.ini.onlinefix-removed`,
  `winhttp.dll.onlinefix-removed`). They are not loaded; do not put them back.

Do not install the chain again on this copy. The route's R.E.P.O. pair check and the
missing executable both say there is nothing to canary here until the game is restored
from an owning account or a backup.

The prefix `user.reg` has `[Software\\Wine\\DllOverrides]` with `winmm.dll`,
`winhttp.dll` and `version.dll` as `native,builtin` and `onlinefix64.dll` as `native`.
No code writes an `AppDefaults` section: NotProton always exports `WINEDLLOVERRIDES`,
and Wine gives that environment variable precedence over the registry. The runner
therefore folds the registry entries into its own `WINEDLLOVERRIDES` before starting Wine.

## How the fix kit works, in short

`scripts/onlinefix-lab.sh` drives the app's own code through
`macSteam.app/Contents/MacOS/MacsteamApp --uninstall-onlinefix`,
`--onlinefix-diagnose <appid>`, `--onlinefix-install <appid>`,
`--onlinefix-repair <appid>`, `--onlinefix-routing-only <appid>`,
`--onlinefix-uninstall <appid>`, `--onlinefix-photon <appid>`, and the read-only
`--onlinefix-photon-audit <appid> [--folder <path>]`. The audit prints the route, every
piece of evidence, the own/shared ids, the chain state and the log it read; it writes
nothing.

One scan of the game and the OnlineFix package produces findings (the `OFnnn` codes in
`docs/onlinefix-errors.md`), the findings produce a `FixPlan`, and the plan is applied and
packed into `<game>/.macsteam-onlinefix/` (`recipe.json` plus `payload/`) so a Steam
verify can be repaired from the pack with no download.

### The post-install audit

`FixService.install` applies the package, forgets the old Photon scan cache, reads the
game again, and runs `FixAudit`. The audit reads four things: the game folder after the
copy, the copies the installed plan says it made, the package, and the API the game is
expected to load. It produces findings `OF100` to `OF110` and a second `FixPlan`, then
`FixApply` applies that plan through the same copy, edit, backup and recipe code. It does
not write files directly, so uninstall and repair keep their exact semantics.

The audit runs after an install and again inside `repair`, including the `repair`
that `verifyAll` runs for every installed pack on launch. That second pass is what
migrates a pack made by an older scanner: its `dlllist.txt` can match the pack and still
be wrong. It skips native Mac builds entirely, and it skips payload, proxy, API, Photon,
ini and list repairs when the installed plan is a routing-only fix, because putting those
files back would undo `keepGameAPI`.

Every package source is checked with `PortableExecutable` before it is copied. A managed
assembly is exempt from bitness. A native payload, proxy or `steam_api` DLL that does
not match the game is a blocking finding when the package has no matching copy, and is
replaced from the package when it has one. A missing API destination is `OF106`; two
destination API DLLs are `OF107`. `OnlineFix.ini` values are compared with the game,
not only checked for presence, so an ini carried over from another game is corrected.

Decisions worth keeping:

- A package that brings OnlineFix's own proxy (`winmm.dll`, `winhttp.dll` or `version.dll`
  exporting `OnlineFix`) is copied as OnlineFix's installer left it. If the game imports a
  different doorway than the package ships (PEAK's GDK package ships `winmm.dll` but the
  player imports `WINHTTP`), the bundled doorway is added beside it.
- A package without that chain, or whose doorway the game never loads, gets the whole
  BepInEx 5.4.23.3 chain and the doorway the game's binaries actually import, unless the
  package is a Microsoft Store (GDK) registration package. Those are blocked by OF080
  instead: a BepInEx chain cannot turn a Steam copy into a registered GDK package.
- Registry DLL overrides are written only in `[Software\\Wine\\DllOverrides]`.
  NotProton always passes its own `WINEDLLOVERRIDES`, and Wine ignores the registry
  whenever that variable is set, so the runner folds the registry entries into its
  environment before launching Wine. A registry edit alone is never enough.
- OF056 (32-bit .NET) and OF060 (no window in the probe) route only, the loader does not
  open those games. OF035 (the package's doorway is not imported) is a notice when the
  bundled chain can cover it and a warning otherwise; OF055 is retired. OF003 blocks only
  a game with no Steam API at all.

The store UI, the `Keep real AppID` toggle (disabled with a Photon note for Photon fixes),
and the ticket trace (`[ticket] dispatch`, `[ticket] reply N bytes`) are all in place.
Ticket handling in the dylib serves Steam's own ticket, then a genuine Spacewar (`480`)
ticket, then a forge; the Spacewar forcing is opt in through
`MACSTEAM_FORCE_SPACEWAR_TICKET`.

## Mac builds

A shipped macOS build loads none of a Windows OnlineFix's files, and the fix's Photon
patch never sees it. The Steam half still works: macSteam's dylib inside Steam supplies
the identity and ticket every game Steam launches inherits. What is left is the game's
own data, and that is what `MacBundlePatch` writes:

- **The Photon app id.** Any Unity build whose id the scanner can place — a
  `PhotonServerSettings` asset, an IL2CPP string literal, or a plain byte search — has
  it replaced with OnlineFix's, in every file that carries it. This is the whole fix for
  such a game; no per-game knowledge is involved.
- **Code changes, per game.** Some games also need an instruction changed in
  `GameAssembly.dylib` (PICO PARK 2's session limit). Those cannot be derived from the
  package, so each is described in a `MacBundlePatch.Profile` by the bytes around it and
  the replacement. A build whose bytes are not the ones the patch was worked out
  against is refused, not corrupted, and the sheet says so.
- **Signing.** Each patched file keeps an untouched copy beside it
  (`.onlinefix-mac-backup`), and the binary and then the bundle are signed again, so
  macOS still runs the game and `codesign --verify --strict` passes.

PICO PARK 2 was the example: `com.tecopark.picopark2` is a profile with one code patch,
and everything else in its bundle is handled by the generic id swap. A game with no
profile is still patched when its id can be read. `MacBundlePatch.profiles` is the whole
per-game list, so adding a game is a profile, not an engine change.

Where it plugs in: `FixBuild` sets `plan.picoPark2` when the folder holds a patchable
bundle (a folder that also holds the Windows build is the forced-Windows install, where
Steam still starts the `.exe`, so the patch is written but the force is left alone), `FixService` writes the patch during install and repair and records the written
files so the fix counts as installed and the game stays routed as itself, `FixPack.undo`
and `OnlineFixRemoval` call `MacBundlePatch.setEnabled(false)`, and `FixCompatibility`
offers rather than refuses the install. `--onlinefix-mac-patch <folder> [--apply] [--off]`
reads, applies and undoes it from the command line.

## Code map

`onlinefix/Sources/OnlineFixApp/`:

| File | What it holds |
| --- | --- |
| `PEExports.swift` | PE export name reader (older, narrow reader) |
| `PortableExecutable.swift` | architecture, managed flag, import table, delay imports and export names, with a small cache |
| `PhotonChain.swift` | doorways, core, plugin, config, `bundle()`, `install`, `imports`, `doorway`, `missing` |
| `PhotonFix.swift` | reads the chain and the Photon patch that is actually on disk; root `Custom.dll` and BepInEx layouts |
| `PhotonPatch.swift` | scans and patches the Photon GUID and Quantum ID in assets, assembly and settings |
| `MacBundlePatch.swift` | the Mac build patch: Photon id swap for any bundle, code changes per profile, backup and re-sign, `--onlinefix-mac-patch` |
| `PicoPark2Patch.swift` | PICO PARK 2's `MacBundlePatch.Profile` by bundle id and AppID, and the thin wrappers the sheet uses |
| `FixBuild.swift` | `FixPlan`, the routing decisions, `addVendorChain` |
| `FixApply.swift` | copies, writes, ini and `dlllist.txt` editors, overlay stubs, backups as `<name>.onlinefix-backup` |
| `FixAudit.swift` | the post-install scan: `OF100` to `OF110`, and the second plan |
| `FixService.swift` | `install`, `repair`, `routingOnly`, `verifyAll`, `uninstall`, `diagnose`, `ensureWine` |
| `FixPackage.swift` | package reading: `iniKeys`, `hashes`, `hasPhotonChain`, `apiItem`, `requiresGDKRegistration` |
| `FixDiagnosis.swift` | the findings, including OF021, OF030, OF035, OF061, OF070 and OF080 |
| `WineOverride.swift` | global and per application DLL overrides |
| `AppModel.swift` | routing entries, `isPhotonFix` |
| `Views.swift` | store card detail and the `Keep real AppID` row |
| `Command.swift` | the command line verbs, `photon` prints Steam's ticket activity |

`src/hooks/hook_ticket.c` and `src/feats/ticket.c` hold the ticket work, and `Makefile`
builds `out/macsteam.dylib`.

`notproton/dylib/feats/compat_run.sh` and
`notproton/app/Sources/NotProtonApp/Resources/payload/run` must stay identical. Both
force `winmm`, `winhttp`, `version` and `onlinefix64` native when the game folder holds
`OnlineFix64.dll`. The executed copy is the staged one at
`~/Library/Application Support/Steam/compatibilitytools.d/notproton-26.3/run`, restaged
from the dylib, so rebuilding the dylib is not enough for a runner change to take effect.
`CrossOverInstaller.swift` and `Resources/crossover-install.sh` are the merged 0.8.5 work,
with the script's licence patch tail deliberately removed.

Tests: `swift test` in `onlinefix/`, 278 Swift Testing tests in 38 suites, all passing;
`macsteam-app` has 46 XCTest cases. Use
`--disable-sandbox` (or `/tmp/swiftshim/swift`) if the macro plugin fails under the
sandbox, and delete `.build/.lock` after a killed run. `git checkout` in `macsteam-repo`
fails with an index lock permission error; use `git_restore` instead.

## Known loose ends

- ~~`docs/onlinefix-errors.md` OF073 still says a Photon game is routed as Spacewar
  whatever the toggle says.~~ Resolved: the routing reads the plan's `keepRealAppID`,
  and that row is gone.
- ~~`--photon-swap` only writes `globalgamemanagers`; it should write
  `resources.assets` too.~~ Resolved: the Photon patch scans both assets and the
  assembly, and the test suite covers the `PhotonServerSettings` field order.
- The Mac build patch is proven on PICO PARK 2 (id swapped, session limit lifted, game
  runs past 15 s with `SteamAPI_Init OK` and AppID 2644470, `--off` restores the
  metadata byte for byte). A second game with a different Photon asset shape has not
  been tried yet; the generic path is the one to watch.
- The route now prefers the ticket or R.E.P.O.'s own pair over a generic Custom.dll
  package. Steam networking alone still does not prove Steam auth, because a custom-auth
  game can use Steam's relay for voice or achievements. A Steam-auth game that is not
  R.E.P.O. and has no log yet can still look like custom auth until its first run writes
  a Player.log. A positive canary on an owned game is the check.
- Photon games nobody owns cannot use a ticket, so they are routed onto OnlineFix's
  shared app with Custom auth (`.customUnlicensed`). The wire part is proven on R.E.P.O.:
  the log shows `Photon - AppId (Realtime): 80449c66…` and Photon's own
  `Authentication type 'Custom' not supported`, so the patched `get_AuthType` is what
  the client sends. What is *not* proven is an accepted connection: all three shared
  apps answer 32755 (`Authentication type not supported`), as does the stock app. The
  next lever is `Custom.dll`'s `AuthParameters`/`UserId` payload — the file is
  VMProtect-packed and has to be decompiled, and its only plaintext GUID
  `9551E103-6003-43B6-9415-D4FF80EEFAEA` is not an app that accepts Custom either.
- A file fixed only by a patch (Photon id or auth) is not an OnlineFix file: it must be
  restored from its backup, not deleted, when the fix comes off. `FixInstaller.uninstall`
  and `FixPack.undo` both check `.onlinefix-photonauth-backup` and
  `.onlinefix-photon-backup` before removing anything, and `FixPack.verify` leaves a
  file the auth patch owns to that patch.
- A Photon id is stored two ways (ASCII in assets, UTF-16 in Mono assemblies) and
  every check that looks for one has to try both. `PhotonPatch.carries` is that check;
  an ASCII-only comparison made a correctly patched assembly look changed, so a repair
  kept trying to put it back and reported "Still to put back" forever.
- "Patched" means what the getter returns, never that a backup file exists: a Steam
  verify puts the stock assembly back and leaves the backup, so trusting the backup
  made a repair skip the file it was there to fix. `PhotonAuth.differsFromBackup` is the
  fallback only when the IL cannot be read.
- The auth patch has two modes and they are not independent: `none` writes the getter
  to -1 *and* nulls the read, so going back to `custom` has to undo the null from the
  backup and rewrite the getter. The guard also cannot test for a trailing `ret`: a
  patched body ends in padding nops, so a second pass used to bail out.
- A `PhotonServerSettings` saved as text (Unity's Force Text) holds its ids as YAML with
  the field names written out. `PhotonPatch.textSettings` reads those, and the field name
  is what orders a pair, so a game keeping them in two files can still be patched.
- The SwiftPM release executable needs `@executable_path/../Frameworks` added with
  `install_name_tool` before it is put in the app bundle; otherwise Sparkle fails to
  load at launch. The installed 0.8.10 has that rpath.
- The other OnlineFix manager's `onlinefix.dylib` is byte identical to
  `onlinefix/vendor/onlinefix.dylib` (sha256 `3b10c55658fde5864254ce37f574726c112f6379cfe26705cf778e43b83e298c`).
  It does routing only with no ownership handling, so it cannot replace ours; swapping it
  in emptied the user's library behind "purchase" screens.


## PEAK, tested on 24 November 2026

PEAK is the clean example of why the scanner has to read the package, not only the
game. The only online-fix.me package for PEAK is `PEAK_Fix_Repair_GDK_Generic`:
`GDK_Helper.bat`, `wdapp.exe`, `xsapi.dll`, `OnlineFix64.dll`, `winmm.dll`,
`OnlineFix.ini` with `IsPackaged=false` and `ProductId=9NMKF7LPVX44`. It is the
Microsoft Store fix: the guide installs it by registering `appxmanifest.xml` with
`GDK_Helper`, not by copying files into a Steam folder.

Installing it into the Steam copy does start the game, and the app's automatic Photon
patch writes OnlineFix's ids into `PEAK_Data/resources.assets`. EOS auth then succeeds,
but Photon answers:

```
OperationResponse 230: ReturnCode: 32755 (Failed(2): error response from Steam)
Opening disconnected modal
```

With the same Steam copy and no OnlineFix files, the original Photon ids, and the real
AppID, the game gets through `EOS auth done (0)` and `Photon StartPeerCreated` with no
refusal. So the failure was the GDK store package, not the account ticket.

The scanner now blocks this before copying anything:

- `FixPackage.requiresGDKRegistration` is true when a GDK package ships
  `GDK_Helper.bat` or `wdapp.exe`.
- `GameScan.hasStoreManifest` is true only for a real `AppxManifest.xml`, not for the
  GDK runtime files a Steam build such as PEAK also carries.
- A GDK registration package in a Steam copy produces blocking **OF080**.
- A GDK registration package no longer gets the generic BepInEx chain added; the
  existing chain support still applies to packages that actually ship `Custom.dll`.

The test install left PEAK's original files back in place (`resources.assets` ids
`2be03cc8-3633-4033-a22e-7ef1c243b1fd` and `ba60e90a-af6f-4965-80cf-ff783c91c992`),
removed the BepInEx tree and the `winmm`/`winhttp`/`custom.dll` overrides, and took
PEAK out of My Games and the routing. `--onlinefix-uninstall <appid>` is the per-game
undo used here; the old `--uninstall-onlinefix` still removes the whole manager.

## Photon: what was measured, and why it stops here

After the reset, R.E.P.O. was put back to a working state (OnlineFix's package in the game
folder, `OnlineFix:` entry in `config.yaml` with `KeepRealAppID: false`) and launched
through the client, so the game really runs as Spacewar: the client logs
`networking active: matchmaking uses 480`, `pipe AppID: 3241660 -> 480`, and the game's own
log agrees with `Setting breakpad minidump AppID = 480`.

> **Correction from the latest scans:** `resources.assets` does carry the
> `PhotonServerSettings` pair. R.E.P.O. keeps both fields at offsets 346910360 and
> 346910408 (both the same id), and PEAK at 40038056 and 40038104 (realtime then
> voice). The field-aware patch writes them in order. The assembly can carry another
> copy, which is why the patch also scans the managed assemblies; the statement below
> was written before that scan found the assets pair.

An earlier note claimed the Photon app id was only in
`REPO_Data/Managed/Assembly-CSharp.dll` and not in the assets. The current scanner
disproves that for these builds: it finds the pair in `resources.assets` and (where
present) the assembly, and patches each location it can prove.

Each candidate id was written into the assembly and one connection attempted:

| App id | Where it came from | Photon's answer |
| --- | --- | --- |
| `9551E103-6003-43B6-9415-D4FF80EEFAEA` | the only GUID in OnlineFix's `Custom.dll` | `GetRegions failed … ApplicationNotFound` — not a Photon app at all |
| `9cb5e203-aa4b-4bed-9533-ac78b5672cb4` | `PhotonIDs.knownDefaults` | `32755 (Authentication type not supported (none configured))` — real app, no Steam auth enabled |
| `80449c66-0a91-49a5-acb6-ca805e84e605` | `PhotonIDs.knownDefaults` | `32755 (Failed(2): error response from Steam)` — real app with Steam auth, Steam refuses the ticket |
| `99515094-45b7-4c98-ab70-a448c548c83d` | the game's own app, restored | `32755 (Failed(2): error response from Steam)` — same refusal |

What that means: a Photon app only accepts a ticket Steam signed for the Steam AppID the app
is registered against. Steam signs a ticket for `3241660` only for an account that owns the
game, and this account does not, so the only ticket obtainable here is Spacewar's `480`.
`80449c66` is configured for Steam auth and still refuses a `480` ticket, so it is bound to
some other AppID. There is no client-side setting, patch or dylib hook left that can change
either side of that check.

Also ruled out on the way: OnlineFix's loader never starts under this Wine. Its `winmm.dll`
proxy loads from the game folder, its `DllMain` returns success, and it then never loads
`OnlineFix64.dll` — no exception, no message box, nothing, with both the R.E.P.O. package and
PEAK's. R.E.P.O.'s `UnityPlayer.dll` imports `winmm`, `winhttp` and `version`; PEAK's imports
only `winhttp`, so PEAK's package `winmm.dll` was never loaded at all. That explains one
doorway case, not the loader's failure to start where the doorway did load.

State left behind after the Steam-auth pass: before Steam uninstalled the game at
22:50, the folder had the seven-file OnlineFix package, `OnlineFix.ini` with
`PhotonIntegration=false`, no `BepInEx` tree, no root `Custom.dll` and no
`winhttp.dll`, and the stock pair `99515094…`/`dfc40a01…` in the assets. After the
uninstall only the `.before-onlinefix-appid` copies, the package leftovers and the
routing entry `keepRealAppID: true` remain. The game reached its menu before it was
removed; it never reached a Photon room on this account.

`/Applications/macSteam.app` contains the new SwiftPM release build (still reported as
0.8.10), ad-hoc signed, with `@executable_path/../Frameworks` added so Sparkle loads.
The earlier 0.8.10 executable is backed up under
`~/Library/Application Support/macsteam/backups/`. Nothing is committed and no release
was published.

## The autopilot: asking the game to connect for us (29 November 2026)

Clicking a game's menus to find out whether a patch works needs to know where that
game keeps its button, and every game puts it somewhere else. So the game is asked
instead, and Photon's answer is written down where the installer can read it.

**Three files, one mechanism.**

- `MacsteamAutopilot.dll` — a native PE DLL, named in the fix's `dlllist.txt` after
  `MonoBleedingEdge\EmbedRuntime\mono-2.0-bdwgc.dll`. Source: `onlinefix/autopilot/native/shim.c`.
- The payload inside it — `Macsteam.Autopilot.Run(string folder)`, C#, compiled by
  `mcs` and embedded in the shim as bytes so a fix carries one file. Source:
  `onlinefix/autopilot/managed/Autopilot.cs`.
- `onlinefix/autopilot/build.sh` — rebuilds the DLL. `mcs` and
  `x86_64-w64-mingw32-gcc` from Homebrew; the built DLL is committed and shipped, so
  players never need a compiler.

**The trap that cost the most time:** naming a *managed* DLL in `dlllist.txt` does
nothing. Under Wine `LoadLibrary` on a managed assembly only maps the image; no
module initializer runs and no entry point is called. `Custom.dll` appears to work
that way only because it is loaded by Mono through OnlineFix64, not by
`LoadLibrary`. The shim therefore does the loading itself, through Mono's embedding
API, from a thread of its own:

```
mono_get_root_domain()          // not mono_domain_get: that answers for the calling
                                // thread, and an unmanaged thread has no domain
mono_thread_attach(domain)      // retried: it fails until the runtime has finished
mono_image_open_from_data_with_name(bytes, len, copy, ...)
mono_assembly_load_from_full(image, ...)
mono_class_from_name(image, "Macsteam", "Autopilot")
mono_class_get_method_from_name(klass, "Run", 1)
mono_runtime_invoke(method, NULL, params, &exc)
```

**`AppDomain.CurrentDomain.BaseDirectory` is null in an assembly loaded from
memory**, so the game folder is passed in as the method's argument, built by the
shim from its own `GetModuleFileNameA`.

**What the payload does.** Finds Photon by name — `Photon.Pun.PhotonNetwork` (PUN2),
`Photon.Realtime.PhotonNetwork`, or any type called `PhotonNetwork` that has
`IsConnected` — waits on `UnityEngine.Time.realtimeSinceStartup` rather than a fixed
sleep, sets a nickname, calls `ConnectUsingSettings`, then polls
`NetworkClientState` and writes one line:

```
16:58:02 fail CustomAuthenticationFailed region=asia
```

Only when `macsteam-autopilot.on` is beside the game, which `LaunchTest` writes
before the launch and deletes after, so a normal launch is untouched. The log is
emptied at the start of each run and kept afterwards for the report.

**Reading it.** `Autopilot.outcome(in:)` turns the lines into
`.authenticated(region:)`, `.refused(cause)`, `.timedOut(state)` or `.silent(why)`.
`PhotonLog.classify` treats `CustomAuthenticationFailed` as `ticketRejected` — the
custom provider is what hands Steam's ticket over, so that cause is a refused
ticket, not a refused type — and `FixService.learnPhotonAuth` prefers this answer
over the game's log. The install test then launches, reads, re-patches and launches
again by itself.

**Only Mono builds can be driven** (`Autopilot.canDrive`): an IL2CPP or native Mac
build has no runtime to load an assembly into and keeps the older paths.

**Measured on R.E.P.O. (3241660):** `CustomAuthenticationFailed`, region `asia`,
with Steam auth *and* again after the ladder switched to custom auth. So its refusal
is not the auth type, and the next thing to look at is the region (OnlineFix's
`Custom.dll` also patches `GetLocalRegionInfo`/`RegionSize`; we patch only the auth
type and the app id).

**Two launch-test traps found on the way:**

- `CGWindowListCopyWindowInfo` with `.optionOnScreenOnly` misses a game window that
  Steam put on another Space or behind its own window, and the test then says "no
  window appeared" for a game that is plainly open. Use `.optionAll`.
- A shell whose command line names the game (`pkill -f REPO.exe`) is not the game,
  and Unity's crash reporter is a separate process that opens a window of its own.
  Match processes by the executable and liveness, not by one window's pid.


## Their master server, and what their plugin really patches (29 November 2026)

The refusal was never the auth type or a region name. OnlineFix's Photon apps are
**not on Photon's network at all**: their `Custom.dll` patches
`LoadBalancingClient.get_NameServerAddress` to return `photonmaster.online-fix.me:5058`,
so the client's "name server" *is* their master. Without it the game authenticates
against Photon's public name server and is refused, because the shared app id means
nothing there. Decoded from their obfuscated `Custom.dll` (strings XOR'd with the
byte index and `0xAA`), its three patches are:

| site | what it does |
| --- | --- |
| `LoadBalancingPeer.OpAuthenticate` | `AuthenticationValues.AuthType = 0` (`Custom`) |
| `LoadBalancingClient.get_NameServerAddress` | returns `photonmaster.online-fix.me:5058` |
| `PhotonNetwork.ObjectsInOneUpdate` | `10` |

**The region is the app id.** Asked for its region list, their master answers
`99515094-45b7-4c98-ab70-a448c548c83d, dfc40a01-c3a4-4395-9707-b71118816d2b` — its own
two apps, not places. A client presenting another app id (the game's own, e.g.
R.E.P.O.'s `80449c66-…`) is refused with `InvalidRegion`; `asia`, `eu` and the string
`ua.onlinefix` are refused the same way, so `FixedRegion` is left **empty** and the
master fills in the region.

**Auth also has to be theirs.** Their patch forces `Custom`, and Photon sends `None`
when a client has no auth values at all — answered with `Authentication type 'None'
not supported`. Invented tickets are answered `Online-Fix.Me server rejected
authentication`. What passes is the game's own platform ticket: the payload calls
`PlatformManager.SetPhotonAuthTicket()`, the same call the game's Play button makes,
which hands over the Steam user id and a real ticket.

**Applied as settings, not as byte patches** (`PhotonMaster`): PUN2 hands
`PhotonServerSettings.AppSettings` to the client, so `UseNameServer`, `Server`, `Port`
and `Protocol = Udp` reproduce their patch for any PUN2 game instead of one assembly
shape. The address lives in `macsteam-photon-master.txt` beside the game, which the
payload reads.

**Three traps, all found by crashing into them:**

- Touching `PhotonServerSettings` a second after startup hangs the worker thread:
  Unity is still loading assemblies. Wait for the engine's own clock first.
- Reading the settings through the property blocks for ever off the main thread
  (`Resources.Load`); read the private backing field.
- Mono's string API asserts — `object.c: condition 'klass' not met` — when it is
  called before corlib is in, and the assertion kills the game. The shim now probes
  it and retries the whole assembly/class lookup instead of trusting the first answer.
- `DataDirector.PhotonSetAppId` rewrites `Server`/`Port` from an empty debug field
  every time a player goes online, so a value written once is wiped at the first
  click. The payload re-applies it every 300 ms (`Keep`/`Reapply`).

**Measured on R.E.P.O. (3241660), from a clean install with no hand-written files:**
`ConnectedToNameServer → Authenticating → ConnectedToMasterServer`, then
`OpJoinLobby()` succeeds. A player click gets further still: Steam lobby created,
ticket taken, Photon authenticates, `OpCreateRoom()`, redirected to their gameserver
and connected to it.

**Still open:** the room join on their gameserver does not complete. The game
disconnects itself (`DisconnectByClientLogic`) the instant it is connected to the
gameserver and falls back to the menu; the autopilot's own room attempt times out at
the same point, so the two agree and the autopilot is a faithful proxy for it. The
lobby's `Region` data is set from `PhotonNetwork.CloudRegion`, which is empty until
the client is authenticated, so an empty region in the lobby is normal, not the cause.

## The region was the answer, and it is an app id (29 November 2026)

`Missing value 210 (AuthenticateRequest.Region)` and `InvalidRegion` were the same
question twice: **which region is this client in?** Their master answers its region
list with `99515094-45b7-4c98-ab70-a448c548c83d, dfc40a01-c3a4-4395-9707-b71118816d2b`
— its own two apps, not places — and a client that names one of them is a client
authenticating as that app. So the region, the app id and the master are one decision,
and the fix makes it three settings:

| setting | value |
| --- | --- |
| `Server` / `Port` | `photonmaster.online-fix.me:5058` |
| `FixedRegion` | the app id it authenticates, `99515094-…` |
| `AppIdRealtime` / `AppIdVoice` | the same pair |

`FixedRegion` is left empty by every game, and with no region the client pings the
region list, picks one, and asks for it by a *different* name than the one the master
listed — hence the `InvalidRegion` refusals that looked like a wrong region name. Naming
the app id outright removes the ping, the guess and the refusal. Measured on R.E.P.O.:
`ConnectingToNameServer → Authenticating → ConnectedToMasterServer`, then
`OpJoinLobby()`, then `OpCreateRoom()` → redirected to their gameserver → `Joined`
with `inRoom=True`.

**The auth type is part of that decision too.** Their master takes one type and names
the others when it is given them — `Authentication type 'Steam' not supported`,
`'None' not supported`, `Online-Fix.Me server rejected authentication` for invented
credentials. So `learnPhotonAuth` no longer trades the two types once a game is on
their server: if the master file is in play, a refusal puts the patch back to `custom`
and stops, instead of ping-ponging to Steam and back on the next launch.

**Four traps under Wine, all found by measuring rather than guessing:**

- `File.Exists` answers **true for names that are not there**. It said every marker file
  existed while the folder listing had three; the payload now lists the folder and
  compares names (`Has`), and reads a file's text to know whether it exists (`Read`).
  A marker left in the game folder by an experiment had been silently switching whole
  runs to another configuration.
- `mono_string_new` is not a valid readiness test: it **asserts** — `object.c:
  condition 'klass' not met` — while corlib is still loading, and the assertion kills
  the game. `mono_get_corlib` + `class_from_name("System","String")` + `class_init` +
  `class_vtable` is: the game survived six launches in a row once the gate was that.
- `DataDirector.PhotonSetAppId` sets `ServerPortOverrides` to `AlternativeUdpPorts`
  whenever the protocol is UDP, which rewrites the game server's port from the one the
  master handed out (5101) to 27002 — where nothing answers, so the client drops the
  connection a second after connecting. The payload empties it as fast as the game
  fills it.
- The app bundle's copy of the payload is what a test launch installs, not the working
  tree. A stale `Resources/autopilot/MacsteamAutopilot.dll` made a new build look
  broken in exactly the ways the old one was.

## "Failed to start process for this game: OS error 260" (8 December 2026)

Not an OnlineFix fault, and not the game's: it is Steam's macOS client reading a
launch option line it has no shell for. Linux Steam parses
`WINEMSYNC=1 CX_GRAPHICS_BACKEND=d3dmetal %command%` with
`V_ParseShellCommandLinePOSIX`, which knows a leading `NAME=value` is an environment
variable. macOS Steam splits the same line on spaces and hands the pieces to
`posix_spawn` as arguments, so **the program it tries to run is `WINEMSYNC=1`**. The
spawn fails and Steam reports it as OS error 260. The console log says so plainly:

```
WINEMSYNC=1\0CX_GRAPHICS_BACKEND=d3dmetal\0…/notproton-26.3/./run\0waitforexitandrun\0…DMC-DevilMayCry.exe\0
src/clientdll/user.cpp (7933) : Failed to spawn process
GameAction [AppID 220440] : LaunchApp failed with AppError_46 with "OS Error 260"
```

NotProton used to fix this by rebinding the parser's **import slot**, which is why its
log warned, from the 7 December client onward, `no import slot in steamclient (rc=0),
launches keep running without a shell` — the December build calls the parser directly,
so nothing was left to rebind and every game with a prefixed launch option stopped
starting. Measured: `DmC Devil May Cry` (220440) failed five times in a row at 13:36
and 13:41, and started first time after the fix.

The fix lives in macSteam's own dylib (`src/feats/launch_options.c`), so it does not
depend on NotProton's prebuilt binary: the exported parser is hooked **by address**
(`dlsym`, `DobbyHook`) and a line that begins with `NAME=value` is handed to
`/bin/sh -c` first. A line that does not begin that way is passed through untouched, so
a launch that works today cannot change shape — checked with Buckshot Roulette, whose
options are a bare `%command%` plus arguments.

The NotProton source in `notproton/dylib/hooks/hook_launch.c` carries the same change
(its `launch-shell` test asserts both paths: an import slot to rebind, or the parser
itself to hook), for the `./build.sh --payload-from-source` route.
