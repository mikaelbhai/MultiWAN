# Baytaar Router Installer (Windows)

`BaytaarInstaller.exe` puts OpenWrt and the Baytaar software (MultiWAN) on a new router and joins it to a website account.
Download: `https://github.com/mikaelbhai/MultiWAN/releases/download/downloads/BaytaarInstaller.exe` (GitHub Releases; the old website address redirects there) (also linked on the website, in **Add a router** and at the
bottom of the page). It is not code-signed: Windows shows "unknown publisher" (More info, Run anyway).

## What it does, step by step

1. **Website account:** website address and API key (from **Add a router**). The key is checked on the website
   (`enroll.php` with `check: true`; nothing is created, a wrong key counts against the same 8-per-15-minutes limit).
   Can be skipped (the router then joins later from its panel).
2. **Router model:** Linksys EA8100 v1 (tested: Router 1 and Router 2), EA8100 v2 (untested), TP-Link Archer C6 v3
   (the project's first router; this OpenWrt version untested on it). Anything else is refused.
3. **OpenWrt:** the version the website recommends for the model (`router/fw/openwrt.json`, else 25.12.6), downloaded from
   downloads.openwrt.org and refused unless it matches OpenWrt's own sha256 (from `profiles.json`, which also confirms the
   image is for that board). Factory image for a router with its original software, sysupgrade image for one with OpenWrt.
   Saved in `Downloads\Baytaar Installer`.
4. **Put OpenWrt on the router:** written steps for the Linksys, TP-Link or LuCI page, buttons to open the page and show the file.
5. **Settings:** only the Wi-Fi name and password, and the mode: **Mode 2** (behind another router, the default) or
   **Mode 1** (main router; only then the second line on LAN 1 and third on LAN 2). The internet port is automatic
   (DHCP). The router name and a strong router password are made for you (shown on the last page to keep); Wi-Fi
   country US. "More options" opens the name, password, internet type (fixed address, PPPoE) and router address.
6. **Install:** waits for OpenWrt at 192.168.1.1 and logs in over **SSH** (root, no password on a fresh OpenWrt; the
   web JSON-RPC `/ubus` cannot run commands or write files on a fresh OpenWrt, "ubus status 6"), checks the board name
   and the OpenWrt version (25.x), downloads the Baytaar software from mikaelbhai.com (the tested bundle) and checks its
   sha256, uploads the stage scripts (`MultiWAN/config`), a generated `mwan.env`, the software and `router_runner.sh`,
   and starts the runner detached. The runner: internet on the main line, packages, Baytaar software, join the website
   with the key, network / firewall / DHCP / Wi-Fi / lines, **Mode 2 when chosen** (the panel's own switch; confirmed
   only when the internet works, else it undoes itself back to Mode 1), router password, reboot. Progress is read over
   SSH, then from `install-status.txt` on the panel at the old and the new address.
7. **Done:** the mode it runs in, the panel address, the router password (Copy), whether it joined the website.

Secrets (router password, Wi-Fi password, PPPoE password, API key) only go to the router, in `/tmp` (RAM), and the
runner deletes `install.env` when it finishes or fails.

Build: `python installer/build.py` (PyInstaller, one file, no console) -> `installer/dist/BaytaarInstaller.exe`.

## Tested, and not tested (2026-11-27)

Tested: every page builds; the generated `mwan.env` read back by a real shell (passwords with quotes, `$` and backticks
come through intact; port layout for 2 lines); a wrong checksum is refused and the file deleted; the website refuses a
wrong key in check mode; the download links work.

First real router (Nov 30 2026, EA8100 v1 from Linksys firmware), installed end to end as Mode 2 at 192.168.3.1:
the flash from the Linksys page worked; then four fixes, all in this version: a fresh OpenWrt allows no commands over
`/ubus` ("ubus status 6"), so the installer uses SSH; OpenWrt 25.12 has no `nohup`, so the runner starts with
`start-stop-daemon -b -m -p run.pid` (the pid file matters: without it, it refuses when any other `/bin/sh` runs); the
Wi-Fi stage ended with a false `[ ] &&` when guest Wi-Fi is off and was taken as a failure; the router name was
overwritten by `50-system-dhcp.sh`, so it is set again at the end. A stopped install can go on from a stage:
`RESUME=<stage>` in `install.env` (internet, packages, software, website, network, firewall, dhcp, wifi, lines, mode).
The account website defaults to baytaar.com; its pages may sit at `/router/` or at the root, both are tried.
