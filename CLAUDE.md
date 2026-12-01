# Baytaar / MultiWAN: notes for Claude Code

This is the project knowledge for a Claude Code session in this repository. If a handover is in progress, read
`HANDOVER.md` too: it is the live checklist between the owner's side and the developer's side.

## What this is

- **Routers:** OpenWrt routers that combine several internet lines (failover or mixing with mwan3) and are run from
  a website. One place, such as a home or a campus, has a main router and routers that follow it (Mode 2), plus
  optional nodes, mesh points and repeaters (Mode 3).
- **Website:** baytaar.com, PHP with SQLite. People sign in there to see and change their routers, and routers
  check in to it.

## Layout

| Path | What |
|---|---|
| `MultiWAN/package/` | Everything that runs **on the router**: `lib/*.sh` (ash), `cgi-bin/mwadmin` (the router API), `init.d/`, `hotplug/`, `www/` (the router's own control panel) |
| `MultiWAN/package/lib/api.sh` | The router API's route table: `case "$path:$method"` with `/route:GET)` entries |
| `MultiWAN/docs/` | Design notes. 06 relay, 10 accounts / keys / capabilities, 11 Router 2 mode, 12 shared settings, 13 USB backup, 14 node / mesh / repeater, 16 Claude access |
| `webapp/` | The public website: `index.html` (the whole signed-in page in one file), `api.php` (passes calls through to a router), `ingest.php` (router check-ins), `relay.php` (HTTPS channel), `policy.php` (shared settings and backups), `mcp.php` (Claude), `portal.php` |
| `portal/` | PHP libraries and the SQLite database (WAL mode). They sit outside the web root |
| `build_fw.py` | Builds the router software bundle `fw/baytaar-fw.tar.gz` and `fw/version.json` (see HANDOVER.md section 4) |
| `installer/` | Windows installer (`BaytaarInstaller.exe`): puts OpenWrt and the Baytaar software on a new router |
| `android-app/` | Android app: the website in an app, plus alerts |
| `openwrt/` | An OpenWrt package build of the same files (`.ipk`). The bundle from `build_fw.py` is what routers actually install |

## Router side: rules that bite

- **Shell:** the shell is **ash (BusyBox)**, not bash. No arrays and no `[[ ]]`; `local` is fine.
  - Check every changed script with `sh -n`.
  - Files must have LF line endings. A Windows CRLF file breaks on the router.
- **Settings:** they live in **uci** (`uget` / `uget_d` in `common.sh`).
  - When a router joins a website, `connect.sh` sets `mwadmin.sync.url` (`<site>/ingest.php`) and
    `mwadmin.relay.url`.
  - Anything else that talks to "the website" should derive from `sync.url`, not hard-code a site.
- **Flash:** it is small and wears out.
  - Working files go in RAM (`$MW_RUN`, `/tmp`).
  - Write to flash (`$MW_STATE`) only when something actually changed.
- **Mode 2 (a router that follows the main router):** it does not run mwan3. `mwan3_router2_text` in `common.sh`
  stands in for mwan3's status.
- **Talking to the website:** routers use the SSH tunnel (`mwremote`, dbclient, not OpenSSH) or the HTTPS relay
  (`relay.sh`).
  - Updated routers poll a static wake file every 2 s and call `relay.php` only when it changes, or every ~50 s.
  - Older routers hold a 20 s long poll. That kept SQLite readers open, the WAL grew past 300 MB and the site
    slowed down.
- **curl on the router:**
  - `fw.sh` downloads with `-k` and checks the sha256 instead of the certificate.
  - It does not follow redirects.
  - For other HTTPS calls, routers need `le-intermediates.pem` to trust some certificate chains.
- **Testing line failover:** use `ifup` / `ifdown`. A forced line in mwan3 (`use`) pins traffic to it.
- **Provider and public IP:**
  - `portdetect.sh` looks them up per line (ip-api.com), once an hour.
  - It retries every 5 min after a failure, and the speed test is retried up to 3 times.

## Website side

- Every call from the page to a router goes through `call('api.php/r/<id>/<route>')`.
- Which features a router supports is negotiated, not assumed (`caps.sh` on the router, `caps_lib.php` on the
  website). A new feature goes behind a capability, so older routers keep working.
- The Claude API (`mcp.php`) has allow-lists in `portal/claude_lib.php`:
  - `RT_GET` is what can be read.
  - `RT_SET` is what can be changed.
  - Upgrade, reboot, passwords, WAN/LAN addresses and firewall are deliberately not on them.
- Run `php -l` on every PHP file before deploying. There is no admin page, by design.

## Publishing

- **Order:** publish the router bundle tarball first, then `version.json`, and back up the live `fw/` first.
- **No downgrades:** never publish an older bundle under a newer `version.json`.
- **Big files:** `.exe`, `.apk` and firmware images go on the GitHub release `downloads`
  (`gh release upload downloads <file> --clobber`), not on the web host.
- **The repository is public:**
  - Never commit keys, tokens, keystores, `mwan.env`, the SQLite database, personal names, e-mail addresses or phone
    numbers.
  - Router and Wi-Fi passwords stay on the routers.
- **Approval:** a change that restarts routers, reboots them or changes their lines needs the owner's OK first.
  Reading is always fine.
