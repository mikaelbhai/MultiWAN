# Handover: moving Baytaar to the main developer

One-time move of everything that still runs from the owner's side (the owner's PC, the old site mikaelbhai.com and
the owner's Claude Code session) to the main developer's account, computer and Claude Code. Written Dec 1 2026.

**How to use this file:** it is the checklist for both sides. Each side ticks its boxes in a commit or a pull request
and adds a line to the status log at the bottom. Read `CLAUDE.md` first: it is the project knowledge for a Claude Code
session working in this repository.

---

## 1. What lives where

| Piece | Where it is now | Where it goes |
|---|---|---|
| Source code | This GitHub repository (`mikaelbhai/MultiWAN`). The owner's Claude Code pushes to it from the owner's PC | **The developer's own repository**: a fork of this one, or a new repository with this history (step A). This one is archived at cutover (step F) |
| Website (`webapp/`, `portal/`) | baytaar.com, on the developer's host | Already there |
| Router software downloads (`fw/`) | **mikaelbhai.com/router/fw**: the routers' built-in default (`fw.sh`, `fw_base`) | **baytaar.com/router/fw** (step B). From bundle 1.1.0.202612020542 the routers move there by themselves (C2) |
| Shared settings and USB backups (`policy.php`) | Routers send them to **mikaelbhai.com/router/policy.php** (built-in default in `policy.sh`). That site does not know a baytaar.com router's token, so the answer is 401 and shared settings never reach the other routers of a place | Fixed in the next bundle: the router uses the `policy.php` of the website it joined (step C1) |
| Website check-ins, relay, tunnels | The website each router joined (`mwadmin.sync.url`, `mwadmin.relay.url`, set by `connect.sh`) | Already baytaar.com. No routers report to mikaelbhai.com any more (its routers table was empty on Dec 1 2026) |
| Big files: `BaytaarInstaller.exe`, `BaytaarRouter.apk` | GitHub release `downloads` of this repository | A `downloads` release in the developer's repository. Neither a fork nor a copy brings release files along, so they are uploaded again (step A) |
| Windows installer (`installer/`) | Takes the router software from mikaelbhai.com (`SOFTWARE_SITE`) | baytaar.com, rebuilt after step B (step E) |
| Android app (`android-app/`) | mikaelbhai.com is built in (`Alerts.java` `BASE`, `MainActivity.java` `HOST`) | baytaar.com, rebuilt and signed with the same key (step E) |
| Old in-place updater (`api.sh`, `UPDATE_RAW_BASE`) | raw.githubusercontent.com/mikaelbhai/MultiWAN/main | The developer's repository, in the first bundle they build (step F). An archived repository stays readable, so nothing breaks before then |
| Build tools | The owner's PC: `build_fw.py`, `build_web.py`, `installer/build.py`, `android-app/build_apk.py` | The developer's computer. All of them are in this repository |

## 2. How the two Claude Code sessions connect

- **GitHub is the channel.** This file holds the plan and the log. `CLAUDE.md` holds the knowledge, and Claude Code
  loads it by itself when it opens the repository.
- **Developer's side:** make your own repository from this one (step A), clone it and open it in Claude Code. To
  answer or ask something, open an issue in **your** repository whose title starts with `Handover:`. If that
  repository is private, add the owner's GitHub account (`mikaelbhai`) with read access, so the owner's Claude Code
  can read it.
- **Owner's side:** until cutover, it keeps pushing changes to `mikaelbhai/MultiWAN`, and the developer pulls them in
  (step A). It reads and answers `Handover:` issues in the developer's repository with `gh` when the owner asks.
  After cutover, it sends changes as pull requests to the developer's repository.
- **Live router data:** both sides can read it through baytaar.com/mcp.php, each with their own Claude key
  (docs/16). Software upgrade, reboot and passwords are deliberately left out of that API.
- **Never put secrets in GitHub**, not even briefly. This repository is public. Section 6 lists what goes from the
  owner to the developer directly.

## 3. Steps, in order

### A. The developer's own repository (developer)
Pick one of these:

- **Fork:** on github.com/mikaelbhai/MultiWAN, press **Fork**. This is one click, and the history and the link back to
  this repository are kept. A fork of a public repository must stay public.
- **New repository with the full history (recommended):** it is independent and can be private. Create an empty
  repository (no README) on your account, then:

```sh
git clone --mirror https://github.com/mikaelbhai/MultiWAN.git
cd MultiWAN.git
git push --mirror https://github.com/<you>/<repo>.git     # every branch and tag, including `legacy`
```

Then, in either case:
- [ ] Copy the release files. A fork or a copy does not bring them:

```sh
gh release download downloads -R mikaelbhai/MultiWAN -D release-files
gh release create downloads -R <you>/<repo> -t "Downloads" -n "Installer and Android app" release-files/*
```

- [ ] In your clone, keep pulling the owner's side's changes until cutover:

```sh
git remote add upstream https://github.com/mikaelbhai/MultiWAN.git
git fetch upstream && git merge upstream/main
```

- [ ] Write your repository's name in the status log at the bottom, or in a `Handover:` issue. If it is private, add
      `mikaelbhai` with read access.
- [ ] The owner sends you the items in section 6, directly.

**Download links on a private repository.** The download links on the website (`BaytaarInstaller.exe`,
`BaytaarRouter.apk`) only work for everyone if the `downloads` release is public. If your repository is private, put
those two files somewhere public and change the links in step F.

### B. Router software on baytaar.com (developer)
Routers on bundle 1.1.0.202612020542 or later look once an hour at **`https://baytaar.com/router/fw/`**. While
nothing proper is there, they keep using mikaelbhai.com/router/fw. The first time that address has a current
version, they switch to it **for good** and never look at mikaelbhai.com again (step C2). So:
- [ ] Make the folder `router/fw/` in the baytaar.com web root (today it answers 404). Put in an exact copy of
      mikaelbhai.com/router/fw: `baytaar-fw.tar.gz` first, then `version.json`.
- [ ] Check it: `curl -s https://baytaar.com/router/fw/baytaar-fw.tar.gz | sha256sum` must equal the `sha256` in
      `https://baytaar.com/router/fw/version.json`.
- [ ] Keep `baytaar.com/fw/` the same copy too: the website's own pages read `fw/version.json` (it still has the
      Nov 20 version today).
- [ ] Until step G, publish every new bundle to **both** places, tarball first.
- **This address is now built into the routers.** Serve real files there: the router's download uses `curl` without
  `-L`, so a redirect does not work. If you later move updates to another page or system, publish one bundle at
  this address that points the routers at the new place (`FW_NEW` in `fw.sh`, or set `mwadmin.fw.url`).
- A router only switches when the version there is not older than its own and not older than mikaelbhai.com's, and
  the package can be downloaded. An empty, broken or old folder does no harm: the routers simply stay on the old
  address.

### B2. Website update: site history and blocked attempts (developer, before routers get the Dec 1 evening bundle)
Routers now hand their site list to the USB drive or the website every 4 hours and then delete it. They also mark the
lookups that were blocked. Details are in `MultiWAN/docs/13-usb-backup.md`, section "2026-12-01".
- [ ] Deploy these files:
      - `webapp/policy.php`: adds the 4-hour pieces together; backups can be up to 4 MB.
      - `webapp/ingest.php`: stores the blocked flag.
      - `webapp/portal.php`: "Tried to open, blocked" list; blocked lookups are kept out of "Most used".
      - `webapp/activity.html`: shows that list.
      - `webapp/app.js`, `webapp/panel.html`: the router panel's notice.
      - `portal/activity_lib.php`: adds the `blocked` column to `visits` by itself on first use.
      - `portal/claude_lib.php`.
- [ ] Run `php -l` on each PHP file, then open a router's Activity page and check the new card shows.
- Until this is deployed, routers on the new bundle still work. But each 4-hour piece **replaces** the stored day on
  the website, so a main router's USB drive only gets the last piece of its branch routers' site lists.

### C. Routers follow the website they joined (owner's side builds it, the developer reviews it)
- [x] **C1, shared settings (published in 1.1.0.202612012036):** `policy.sh` `pl_url` now uses `<site>/policy.php`, where the site is
      `mwadmin.sync.url` without `/ingest.php`. An explicit `mwadmin.sync.policy_url` still wins, and the old address
      is only the last fallback. In source Dec 1 2026; it ships in the next bundle.
- [x] **C2, software downloads (built in 1.1.0.202612020542, Dec 2 2026):** `fw.sh` `fw_probe` looks at
      `https://baytaar.com/router/fw` once an hour (from `events.sh push`) and on every `/software/check`. It
      switches only when that address has a version not older than the router's own and mikaelbhai.com's, and its
      package downloads. It then writes the address to `mwadmin.fw.url`, and from then on `fw_probe` does nothing. A
      set `mwadmin.fw.url` always wins. Unlike the first plan, this can ship before step B: until step B, nothing
      changes.

### D. Roll out and check (either side)
- [ ] Bring every router to 1.1.0.202612020542 or later ("Update all" on the website). It has C1 and C2.
- [ ] After step B: within an hour, each router's log shows `software updates now come from https://baytaar.com/router/fw`,
      and `uci get mwadmin.fw.url` gives that address.
- [ ] Check each router:
      - `uci get mwadmin.sync.url` points at baytaar.com.
      - `logread | grep -i policy` shows no 401.
      - The website's router card shows the newest version from baytaar.com.
      - "Rules for everyone" set on the main router appear on the other routers of the place.
- [ ] Bring the routers that were offline on Dec 1 up to date too.

### E. Build tools to the developer (developer, with the owner's side on hand)
- [ ] Build a router bundle on the developer's computer: `python build_fw.py "what changed"` (section 4).
- [ ] Windows installer: set `SOFTWARE_SITE = "baytaar.com"` in `installer/baytaar_installer.py`, then run
      `python installer/build.py`.
- [ ] Android app: point `BASE` and `HOST` at baytaar.com. Build with `python android-app/build_apk.py`, signed with
      the **same** release key (section 6), or installed copies will not take the update.
- [ ] Upload to your repository with `gh release upload downloads <file> --clobber -R <you>/<repo>`. Never put these on the web host: it is short on
      space.

### F. Cutover: the developer's repository becomes the only one
- [ ] **Developer:** in your repository, change the four links to `mikaelbhai/MultiWAN`. Then deploy the website and
      build and publish a bundle:
      - `webapp/index.html`: the `BaytaarRouter.apk` and `BaytaarInstaller.exe` links in the page footer, and the
        installer link in the new-router note.
      - `MultiWAN/package/lib/api.sh`: `UPDATE_RAW_BASE`.

      Find them with `grep -rn "mikaelbhai/MultiWAN" .`.
- [ ] **Owner:** after the last `git merge upstream/main` on the developer's side, push one last commit to
      `mikaelbhai/MultiWAN`: a README note that says where the project moved. Then archive the repository (Settings,
      Danger zone, Archive). It stays readable, so old links and routers that have not updated yet keep working. It is
      not deleted.
- [ ] From then on, the owner's side sends changes as pull requests to the developer's repository.

### G. Retire the old site (owner, after every router has run C2 for 14 days)
- [ ] Stop publishing to mikaelbhai.com/router/fw.
- [ ] Revoke the Claude keys the owner made for testing, and remove the owner's deploy key from the old host.
- [ ] Remove the server-side WAL cron on baytaar.com once every router uses the relay wake file (developer's note
      of Dec 1).

## 4. Building and publishing today

- **Version:** `1.1.0.YYYYMMDDHHMM`, local time at build. `build_fw.py` stamps it.
- **Test first:** `bash MultiWAN/tests/run_all.sh` (Git Bash on Windows, or Linux with python). It checks the router
  scripts with stand-ins for `uci`, `ubus`, `curl` and so on, without a router: 197 checks on Dec 2 2026.
- **Build:** `python build_fw.py "what changed"` writes `fw/baytaar-fw.tar.gz` and
  `fw/version.json` = `{version, sha256, size, built, notes}`. The file list is `FILES` in `build_fw.py`. A new
  router file must be added there, or it never reaches the routers.
- **Publish:**
  1. Back up the live `fw/`.
  2. Upload the tarball.
  3. Upload `version.json`. Routers only see a version once the file it points to is there.
  4. Check the sha256 of the live tarball.
- **Install on a router:** `fw.sh` downloads `<fw_base>/baytaar-fw.tar.gz?v=<version>`, checks the sha256, unpacks it
  and runs `apply.sh`. Settings are kept. A failed check changes nothing.
- **Undo by itself (from 1.1.0.202612022200):** before `apply.sh`, the router copies every file the bundle replaces to
  RAM. Afterwards its panel must answer where the website reaches it (`mw_panel_addr` in `common.sh`) within about a
  minute, or after one panel restart. If not, or if `apply.sh` stops part way, the old files go back and `/software`
  says "went back to version X by itself". The check runs in the router's installed `fw.sh`, so it protects updates
  installed by a router that already runs 2200 or later. Details: `MultiWAN/docs/14-node-mesh-repeater-universal.md`.
- **Website link repairs itself (from 2200):** when a website call finds nothing listening on the router, `relay.sh`
  restarts the panel (at most every 10 minutes, shown in the router's events) and asks again. The SSH tunnel
  (`tunnel.sh`) forwards to the same address and reconnects when the panel moves.
- **Website Update button:**
  1. Asks the router for `/software/check`; the router reads `<fw_base>/version.json`.
  2. Sends `POST /software/upgrade {version, sha256}`.
  3. Watches `/software`.
- **Website deploy:** `webapp/*` to the web root, `portal/*` to the portal folder outside the web root. Run
  `php -l` on every PHP file first.

## 4b. The phone app, push alerts, Google and Cloudflare

How each piece is made, where it lives and how to put out a new version. Keys and passwords are in section 6, never
in GitHub.

### The Android app (`android-app/`)

- **What it is:** "Baytaar Router", package `com.baytaar.router`, minSdk 26, targetSdk 34. It opens the website
  (`MainActivity.java`, `HOST = "baytaar.com"`) and gets outage alerts (`Alerts.java`, `BASE = "https://baytaar.com/"`).
  Since versionCode 4 / versionName 4.0 (Dec 2 2026) it points at baytaar.com; earlier copies used mikaelbhai.com/router.
- **Build tools:** JDK 21, the Android SDK (build-tools 35.0.0) and a Gradle home. On the owner's PC they sit in
  `E:\android\jdk21`, `E:\android\sdk` and `E:\android\gradle-home`; change `JDK`, `SDK` and `GRADLE_HOME` at the
  top of `build_apk.py` to your own paths.
- **Build:** put `google-services.json` (Firebase) and `release.keystore` with `release.keystore.password.txt` next to
  `build_apk.py`, then run `python android-app/build_apk.py`. It turns `google-services.json` into the settings Firebase
  reads, runs Gradle, aligns the APK and signs it. The result is `android-app/BaytaarRouter.apk`.
- **New version:** raise `versionCode` (and `versionName`) in `android-app/build.gradle` every time, or phones refuse
  the update. Sign with the SAME keystore, or people must uninstall the app first.
- **Check before publishing:** `apksigner verify --print-certs BaytaarRouter.apk` shows `CN=Baytaar Router`.
- **Publish:** big files go to the GitHub release `downloads`, never to the web host (space):
  `gh release upload downloads android-app/BaytaarRouter.apk --clobber`. The website's download link points there.

### Google: Firebase push (project `baytaar-router`)

- **Two different files, both from the Firebase console** (project settings of `baytaar-router`):
  - `google-services.json`: the app's settings (General, Your apps, Android app `com.baytaar.router`). Built into the
    APK. Not secret in itself, but kept out of GitHub with the rest.
  - `firebase-key.json`: a service account private key (Service accounts, Generate new private key). SECRET. It lets
    the website send pushes. It goes in the **portal folder outside the web root** on the host
    (`portal/alerts_lib.php`: `FCM_KEY_FILE = __DIR__ . '/firebase-key.json'`). Never in `webapp/`.
- **How the website sends a push:** `alerts_lib.php` signs a short token with that key, exchanges it at Google for an
  access token (cached in `portal/firebase-access.json`) and posts each alert to FCM HTTP v1
  (`fcm.googleapis.com/v1/projects/<project_id>/messages:send`).
- **Without the key:** `alerts.php/push` answers 503 "Push is not set up on the website yet", and phones fall back to
  waiting on `alerts.php/poll`. So the app still works, only with a background service instead of Google push.
- **Moving to your own Firebase project:** make an Android app `com.baytaar.router` in it, add the release keystore's
  SHA-256 there, replace both files, rebuild the APK with a higher versionCode and put the new key on the host.

### Notifications (outage alerts)

- **What makes an alert:** `portal/alerts_lib.php`. Two sources: the event log routers upload every minute (a line
  down or back, the router was off) and silence (nothing from a router by any road for `OFFLINE_AFTER` = 180 s).
  A main line must stay down 20 s, a backup line 60 s, before an alert.
- **The watcher:** `portal/alertd.php` runs in the background on the host, one copy at a time (`alertd.lock`), checks
  every 10 seconds and stops after 6 hours or when its code changes. A router upload (`webapp/ingest.php`) starts a new
  copy when none is running, so there is no cron job to set up.
- **The phone's side** (`webapp/alerts.php`):
  - `POST alerts.php/register` (signed in on the website) gives the phone its own token;
  - `POST alerts.php/push {token, fcm}` stores the phone's Firebase token: alerts are pushed from then on;
  - `POST alerts.php/poll {token, after, wait}` is for phones without push: waits up to `wait` seconds;
  - `POST alerts.php/test {token}` sends a test alert; `POST alerts.php/unregister {token}` stops them.
- **Check it works:** in the app, press the test alert button on the alerts settings (it calls `alerts.php/test` through the app bridge `test()` in `MainActivity.java`). Then pull the power of a test router: the alert comes
  within about 3 minutes.

### Cloudflare

- **The websites are not behind Cloudflare.** baytaar.com and mikaelbhai.com use the registrar's DNS
  (`dns1.name-services.com` and the others) and a LiteSpeed host. Nothing to hand over there today.
- **The routers use Cloudflare services directly**, no account needed:
  - DNS `1.1.1.1` as a fallback resolver, and the family filter's list of DNS-over-HTTPS names to block
    (`MultiWAN/package/lib/adult.sh`);
  - `speed.cloudflare.com` to measure a line's speed (`MultiWAN/package/lib/portdetect.sh`);
  - a fixed Cloudflare address for speedtest.net on Transworld lines, which reset one address
    (`MultiWAN/package/lib/lines.sh`, `MultiWAN/docs/09-isp-quirks.md`). If Cloudflare moves that site, update the address.
- **If you later put baytaar.com behind Cloudflare's proxy:** turn caching off for `api.php`, `relay.php`, `ingest.php`,
  `policy.php`, `alerts.php`, `mcp.php`, `pkg.php`, `portal.php` and `router/fw/version.json`; routers' relay calls
  can take 40 s and alert polls 90 s, under Cloudflare's 100 s limit but close; the SSH tunnel port is not HTTP and
  does not pass through the proxy (give it a DNS-only name); and uploads over 100 MB are refused on the free plan.

### The Windows installer (`installer/`)

- `python installer/build.py` builds `installer/dist/BaytaarInstaller.exe` (PyInstaller, one file, with the
  `MultiWAN/config` scripts and `router_runner.sh` inside). Python with `paramiko` and `pyinstaller` installed.
- Publish it like the app: `gh release upload downloads installer/dist/BaytaarInstaller.exe --clobber`.
- Version 1.1.0 (Dec 2 2026) is the redesigned one: steps ticked off on the left, one blue button per page,
  browser sign-in first, the other ways folded away. The install logic is the same as 1.0.0.

## 5. Things the owner's side noticed (Dec 1 2026)

- baytaar.com `fw/version.json` is the Nov 20 one (step B).
- `policy.php` and `relay.php` on baytaar.com sometimes took 27 to 30 s to answer around 20:30 PKT, even with the WAL
  cron in place.
- The website's router list shows an old software number for some routers. The router's own `/software` is right.
- One router joined again under a new id and is no longer in its place. Check that it is in the right place.

### Dec 2 2026

- baytaar.com/router/fw still answers 404 (step B), so every router still takes updates from mikaelbhai.com.
- baytaar.com serves an old `panel.html` / `app.js`. Redeploy both from `webapp/` (rebuilt by `build_web.py`) to get
  the Mode 3 one-step, WPS and "Link to the main router" screens.
- Gaming-Room (Munawwar Campus) has been offline since about 19:50 PKT, so it is not updated.
- **Deploy `webapp/index.html`** (and `panel.html` / `app.js` as above). It draws Mode 3 nodes (mesh points) INSIDE the
  router they extend, not as routers of their own, and leaves the place's own routers out of People & devices. It
  needs router software 1.1.0.202612022232 or later, which reports `mode`, `lan`, `lan_mac`, `upstream` and `link`
  in `/site`; older routers are drawn as before.
- Until then the owner's account shows the same map through a package: `packages/place-map/` (dashboard tile
  "Network map", live as version 3, made with the website's MCP tools `save_package` / `publish_package`). It can be
  unpublished once `index.html` is deployed, or kept.
- The mesh password on Router-1 is the same as the mesh name. Change it on Router-1 (Operating mode) before more
  nodes join.

## 6. Handed over directly, never in GitHub

- The Android release keystore and its password (`release.keystore`, `release.keystore.password.txt`). Without them,
  people must uninstall the app to get a new version.
- `firebase-key.json` and `google-services.json` (push alerts), if baytaar.com does not already have its own.
- Router passwords and each router's `mwan.env`. The owner keeps these, and gives them out per router when needed.

## 7. Status log

| Date | Side | What |
|---|---|---|
| Dec 1 2026 | owner | Bundle 1.1.0.202612011313 published on mikaelbhai.com. It includes the relay wake file (3a2da17) and the provider / public IP retries. |
| Dec 1 2026 | developer | baytaar.com server side of the wake file deployed; WAL cron as a stopgap. |
| Dec 1 2026 | owner | 3 of the 4 routers that were online run 1313; the fourth had dropped offline by evening. The 2 offline since the morning are not updated. |
| Dec 1 2026 | owner | C1 (shared settings follow the joined site) in bundle 1.1.0.202612012036, published on mikaelbhai.com/router/fw (sha256 265bde26...). Routers get it with Update. |
| Dec 1 2026 | owner | Plan changed: the developer makes their own repository (a fork, or a new one with the full history) instead of getting access to this one; this one is archived at cutover. |
| Dec 1 2026 | owner | Site history: routers hand their site list to the USB drive or the website every 4 hours and delete it; blocked lookups are marked. Bundle 1.1.0.202612012236 built, not published. Website files in step B2 to deploy first. |
| Dec 2 2026 | owner | Bundle 1.1.0.202612012236 published on mikaelbhai.com/router/fw (sha256 a1a6444f...cd43c). No router updated to it yet. Website files in step B2 still to deploy. |
| Dec 2 2026 | owner | C2 built in bundle 1.1.0.202612020542: routers move to baytaar.com/router/fw by themselves once step B is done. |
| Dec 2 2026 | owner | Published on mikaelbhai.com/router/fw: 1.1.0.202612020542 (C2), then 1.1.0.202612020558 (WPS push button; with the Wi-Fi off it turns on 5 GHz). No router updated yet. |
| Dec 2 2026 | owner | Published 1.1.0.202612021657 (Mode 3 in one step); both AI Lab routers updated. Router-2's switch to Mode 3 by cable rolled back (no DNS on the router in node mode, panel left on its old address, confirm only from a browser). Fixed in 1.1.0.202612021722 (docs/14), published; Router-2 updated and switched to Mode 3 by cable, kept by itself. Website: panel.html / app.js need redeploying for the new Mode 3 and WPS screens. |
| Dec 2 2026 | owner | Built 1.1.0.202612021827: Mode 3 cable first with the Wi-Fi mesh as automatic backup (spanning tree), the node shows its link, no fixed 192.168.1.x addresses on another router's network. Not yet published. |
| Dec 2 2026 | owner | Published 1.1.0.202612021827; both AI Lab routers updated. Afterwards the website could not reach Router-2: its relay asked the panel at the DHCP address while the panel, not restarted by the update, still listened on an old alias. Router-2 came back after a power cycle. Fixed in 1.1.0.202612021938 (built, never published). |
| Dec 2 2026 | owner | Published 1.1.0.202612022200 (sha256 ff11fb30...5268d): includes 1938, the website link repairs itself (panel restart), the SSH tunnel follows the panel's address, and an update that cuts the router off is undone by itself (section 4). MultiWAN, Munawwar-Main, Baytaar-Router-1 and Baytaar-Router-2 run it. Gaming-Room was offline, not updated. Router-2 is in Mode 3 by cable; the switch to cable with the Wi-Fi mesh as backup is still to do. |
| Dec 2 2026 | owner | Published 1.1.0.202612022232: a node (Mode 3) reports internet through the router above it, its mode, address, upstream and link; the main router keeps a list of the place's routers (`/etc/mwadmin/place_routers`) and leaves them out of devices and sign-in; Router-1's Mode 2 page shows its real address. MultiWAN, Munawwar-Main, Baytaar-Router-1 and Baytaar-Router-2 run it, each through the new update check. Gaming-Room still offline. |
| Dec 2 2026 | owner | App 4.0 (versionCode 4) points at baytaar.com; installer 1.1.0 redesigned. Both on the GitHub release `downloads`. Website `index.html` with nested mesh points ready to deploy; the owner's account has it as the place-map package meanwhile. |
| Dec 3 2026 | owner | Published 1.1.0.202612030629 (sha256 875da216...13b53): SSH from the private WAN network (like the panel; `wan_ssh=0` turns it off), loaded on every update; Devices, Access points and Ports count a device as online only when it is there now; page titles no longer show `&amp;`. MultiWAN, Munawwar-Main, Baytaar-Router-1 and Baytaar-Router-2 run it; Gaming-Room offline. Every fixed bug has a check in `MultiWAN/tests/test_regress.sh` / `lint.py`, and `build_fw.py` will not build when a test fails. |
| Dec 3 2026 | owner | **Deploy `webapp/index.html` and `webapp/api.php`.** A slow router jammed the whole website: the dashboard sent the same requests again every 10 s while the old ones still waited, and each held a PHP worker for up to 130 s. Now the dashboard shares a waiting request and gives up after 45 s, and the relay takes at most 3 calls at a time per router (a 4th gets 503 "busy" at once; page reads time out after 40 s). Tested on the live site by loading the new `call()` into the page. |
| Dec 7 2026 | owner | Published 1.1.0.202612071210 (sha256 08527ff9...a8df1): new **Tailscale** page, Mode 1 only. It installs Tailscale (run from the USB drive, fingerprint-checked), signs in, shares the home network, offers this router as an exit node, or sends the home's internet through another device's exit node. That last option refuses devices behind this router, tries first, has a 5 s guard, and never reuses a failed one. The VPN (WireGuard) tab and `/wireguard` API are removed. Tailscale runs with `--netfilter-mode=off`: its own rules broke mwan3 (dashboard "Active uplink: NONE"). See `MultiWAN/deploy/tailscale/README.md`. |
| Dec 7 2026 | owner | Published 1.1.0.202612071239 (sha256 7135870c...b3360). **Memory tile:** a click on the dashboard's Memory tile shows what uses the memory. It is read only on that click, using each program's own memory (`/memory`). **Extra flash:** `init.d/mwflash` mounts a router's extra flash at `/mnt/flash`, but only where `/etc/mwadmin/flash` names a partition. On 67.1 that is the unused 45 MB Linksys `syscfg` area, formatted with the owner's OK after a full backup to USB. Tailscale runs from there first, and the System page shows the extra flash. MultiWAN, Baytaar-Router-1 and Baytaar-Router-2 run 1239. Munawwar-Main and Gaming-Room are not updated yet. |
| Dec 7 2026 | owner | Published 1.1.0.202612072202 (sha256 08273515...e0c69). **Tailscale keeps its address.** `tailscale0` was a network interface (`network.tailscale`, proto none). Any `ifup` of it (a network restart, a mode switch, a line set up again) wiped Tailscale's address and routes, and Tailscale never put them back. The router then answered Tailscale devices out its internet line, so nothing could reach its panel or SSH over Tailscale. Now the firewall zone names the device and there is no network interface; an update removes the old one and restarts Tailscale. The guard also restarts Tailscale, at most once in 5 minutes, if it is signed in but its address is gone. Tested on 67.1: panel and SSH reachable over Tailscale. MultiWAN runs 2202. |
| Dec 8 2026 | owner | Published 1.1.0.202612081901 (sha256 b72f12ff...0af8e). **A line that keeps dropping is held back.** The fast line on 67.1 dropped about 250 times a day; mwan3 took it back after 3 good seconds, so new connections kept landing on it just before it died again. `lib/linehold.sh` (called first from `/etc/mwan3.user`) holds a line when it comes back after 2+ drops in 30 min: 1 min, doubling per drop, max 30 min. It sets the line's mwan3 hotplug state to offline (the tracker keeps testing), and a background watcher gives it back when the time is up. Never held while no other line is up; let go at once when the others go down. Settings `mwadmin.linehold.enabled/first/max/window`. Dashboard: "Up, held back N more min". On 67.1, R1, R2. Not yet seen live: wan1 had no cable link from 14:49. |
| Dec 9 2026 | owner | Published 1.1.0.202612090105 (sha256 de862bb0...4f2f8). **Line hold-off fix, found by a live trial on 67.1.** The release watcher was started from a shell holding mwan3's lock, kept it, and waited for it itself: the line stayed held and the orphaned `flock` kept mwan3's lock, so mwan3 could not switch lines (cleared by hand). Now `lh_spawn` closes fds 3-9 and 1000, and `lh_lock` tries `flock -n` once a second and goes ahead after 60 tries. Rerun the way 16-mwan3-user calls it: held 60 s, released by itself, no lock left. On 67.1, R1, R2. wan1's port had been switched off in the panel 14:49-21:25 Dec 8. |
