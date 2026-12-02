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
