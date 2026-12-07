# Tailscale on a Baytaar router

Since Dec 7 2026 Tailscale is part of the Baytaar software: the panel's **Tailscale** page installs it, signs in,
shares the home network, offers this router as an exit node, or sends the home's internet through another device's
exit node. It is an option in **Mode 1 (main router) only**. In the other modes the page says so, the router refuses to
install or connect it, and the service does not start.

| In the software | What it does |
|---|---|
| `package/lib/tailscale.sh` | the panel API (`/tailscale...`), install, remove, refresh after an update, the exit-node guard |
| `package/tailscale/tailscale.init` | start-up file, installed as `/etc/init.d/tailscale` |
| `package/tailscale/tailscale.cli` | the `tailscale` command, installed as `/usr/sbin/tailscale` |
| `package/tailscale/99-tailscale.hotplug` | starts it when the USB drive is mounted after boot |

The three start-up files ship as templates in `/usr/lib/mwadmin/tailscale/`. Install copies them into place, and each
software update refreshes them (`tailscale.sh refresh`, run by `setup.sh`).

## Where it runs from

Tailscale needs 33 MB, and OpenWrt has only 17 MB free on the EA8100. It runs from the first place in this order:

1. **The router's extra flash (`/mnt/flash`).** On 67.1 the unused 45 MB Linksys area (`syscfg`, mtd10) became UBIFS volume `flash` on Dec 7 2026, with the owner's OK. It gives 35 MB, and Tailscale takes 13 MB there, compressed.
   - **Backup:** the old contents are on the USB drive in `.baytaar-system/flash-backup/`, with a README holding the sha256 and the restore commands.
   - **Mounting:** `init.d/mwflash` mounts it at boot, but only where `/etc/mwadmin/flash` names the partition.
   - **Unlocking:** the area needs `kmod-mtd-rw` (`i_want_a_brick=1`), which unlocks every partition while it is loaded. Nothing writes anywhere but `/mnt/flash`.
   - **Do not touch:** `alt_kernel` and `alt_rootfs` hold the stock Linksys firmware. U-boot falls back to them after 3 failed starts.
2. **A USB drive.**
3. **Memory.**

- **Where the programs live:** in `<drive>/.baytaar-system/tailscale/`, a folder the drive share hides and refuses (`veto files` in `lib/drive.sh`).
- **Fingerprint check:** before every start, the programs are checked against fingerprints kept on the router (`/etc/tailscale/bin.sha256`). A changed or missing file is never run: a fresh copy comes from the OpenWrt package server (`apk fetch`, checked against the signed index).
- **No drive:** that copy runs from memory (`/tmp`).
- **The sign-in:** stays in `/etc/tailscale`, kept across updates (`/etc/sysupgrade.conf`).

## Firewall: Tailscale never writes its own rules

Tailscale runs with `--netfilter-mode=off`. On Dec 7 2026 its own rules in mwan3's `ip mangle` table made that table
unreadable to iptables-nft. The dashboard then showed "Active uplink: NONE", and mwan3 could no longer change its
rules on a failover. Our fw4 config does the job instead:

- **No network interface:** `tailscale0` is deliberately not a netifd interface. On Dec 7 2026 any `ifup` of the old `network.tailscale` (a network restart, a mode switch, a line set up again) wiped Tailscale's address and routes. Tailscale never put them back, so no Tailscale device could reach the router. An update removes the old interface and restarts Tailscale; the exit-node guard also restarts Tailscale (at most once in 5 minutes) if it is signed in but its address is gone.
- **Firewall zone:** `tailscale` (device `tailscale0`; input, output, forward allowed, masquerade), with forwardings tailscale to lan, tailscale to wan, lan to tailscale.
- **Translation into the home:** `ts_snat` masquerades 100.64.0.0/10 into the home network, so devices that trust only the home network accept Tailscale traffic.
- **Open port:** `ts_udp` opens UDP 41641 on the WAN for direct connections.

## Using another device's exit node: no loops, no cut-offs

While an exit node is in use, the whole home's internet goes through it. So:

1. **Loop check:** a device that reaches Tailscale from inside this router's own networks, or from this router's own public address, is refused. Its internet comes through this router, so using it would go round in a loop. A PC behind the Google Wifi is one of these.
2. **Try-out:** the router tries the exit node for up to about 12 seconds. If no internet comes through, it goes straight back to its own lines.
3. **Guard:** a second process of the Tailscale service checks the internet every 5 seconds. After 3 misses in a row it goes back to its own lines and leaves an event.
4. **Never again:** a device that failed any of these is listed in `/etc/tailscale/bad-exit` and never used by this router again. The list is cleared only by removing Tailscale.

Every rule above has a check in `tests/test_regress.sh`.
