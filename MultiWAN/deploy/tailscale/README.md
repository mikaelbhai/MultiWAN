# Tailscale on a Baytaar router, run from the USB drive

Installed by hand on the home router (MultiWAN, Linksys EA8100, 192.168.67.1) on Dec 7 2026. It is not part of the
Baytaar software bundle yet.

## Why from the USB drive

Tailscale needs 31 MB once installed. The EA8100 gives OpenWrt 36 MB of its 128 MB flash, and only about 17 MB of that
is free. Linksys keeps the rest: 45 MB for its own settings and 36 MB for a spare copy of the firmware.

## How it works

| On the router (flash) | What it is |
|---|---|
| `/etc/init.d/tailscale` (`tailscale.init`) | starts it |
| `/usr/sbin/tailscale` (`tailscale.cli`) | the `tailscale` command |
| `/etc/hotplug.d/block/99-tailscale` (`99-tailscale.hotplug`) | starts it when the drive is mounted after boot |
| `/etc/tailscale/tailscaled.state` | the login |
| `/etc/tailscale/bin.sha256` | fingerprints of the programs |
| `kmod-tun` | the network driver Tailscale needs (apk) |

- **Where the programs live:** in `<drive>/.baytaar-system/tailscale/`. The drive share hides this folder and refuses access to it (`veto files` in `lib/drive.sh`).
- **Fingerprint check:** before every start, the programs are checked against the fingerprints kept on the router's own storage.
- **Changed or missing programs:** a changed or missing file is never run. Instead a fresh copy comes from the OpenWrt package server (`apk fetch`, checked against the signed index) and goes back on the drive.
- **No drive:** the same fresh copy runs from memory (`/tmp`).
- **The login:** stays on the router's own storage, so a missing drive does not lose it.
- **Updates:** the files on flash are listed in `/etc/sysupgrade.conf`.

## Network

- **Network interface:** `tailscale` (device `tailscale0`, proto none).
- **Firewall zone:** `tailscale` (input, output and forward allowed), with forwardings tailscale to lan, tailscale to wan, and lan to tailscale.
- **Start command:** `tailscale up --hostname=multiwan --advertise-routes=192.168.67.0/24 --advertise-exit-node --accept-dns=false`
- **Approval:** the advertised route and the exit node take effect only once approved in the Tailscale admin console.

## Install on another router

1. `apk add kmod-tun`
2. Copy the three files to the router, then run `chmod 755` on the init script and the command.
3. Make sure a USB drive is mounted under `/mnt/mw/`.
4. Run `/etc/init.d/tailscale enable` and then `/etc/init.d/tailscale start`.
5. Add the network interface and the firewall zone above.
6. Run `tailscale up ...` and open the sign-in link it prints.
