# LANTern Bridge: a shared drive on an OpenWrt router

A small package that turns an OpenWrt router with a USB drive into a **meeting point and storage box** for
LANTern devices (and any browser) that sit behind different routers.

- Devices on the router's LAN **and on routers below it** (double NAT) can all reach it, because they only
  ever connect *out* to it.
- A device can **back files up** to the USB drive (a film, a folder) and anyone can **watch or download** them
  from a web page the router serves.
- **The router owner decides** which devices may store anything, how much each may store, and how much all of
  them together may store.
- **The router does almost nothing.** No daemon of ours, no database, no transcoding, no scanning, no relaying.
  Thumbnails, lengths, titles and resumable uploading are all done by the *client* (the browser page, later the
  LANTern app). The router stores bytes, counts them, and says yes or no.

```
        internet
           |
   [ this router: OpenWrt + USB drive ]   <- LANTern Bridge lives here   (http://<router>:7991/)
        |                 |
  devices on its LAN   [ router X ]      [ router Y ]      <- NATs below it; their devices cannot
                          |                 |                be reached from outside, but they can
                     devices of X      devices of Y          all reach the bridge
```

## 1. What it costs the router

| | |
|---|---|
| Flash | about **25 KB** (`/usr/lib/lantern-bridge`, `/etc/lantern-bridge`). Everything else is on the USB drive |
| Extra packages | a media server: `darkhttpd` (about 30 KB) where the release packages it, otherwise `lighttpd` (about 660 KB with its one library; OpenWrt 25.12 has no `darkhttpd`). `uhttpd` ships with OpenWrt. Plus the usual USB storage kernel modules |
| Processes | 2 (the media server, a second `uhttpd` instance), both idle when nobody is using them |
| RAM | a few hundred KB each; nothing grows with the number of files or devices |
| CPU | serving a file is `sendfile`. An API call is one short shell script; `uhttpd -n 4` caps it at 4 at once |
| Flash writes | only when the owner changes a setting. Per-device "last seen" is in RAM; uploads go to the drive |
| Network | nothing outbound, no timers, no polling by the router. It never connects to anything |

Why these two programs: `uhttpd` gives CGI for free but (to our knowledge) does not serve HTTP byte ranges, which
a video player needs to seek (confirmed on a real router: the stock `uhttpd` cannot seek); `darkhttpd`, or
`lighttpd` with the small config `init.d` writes to RAM, serves ranges with `sendfile`. See section 8.

## 2. Setup

Needs: OpenWrt 23.05 or newer (opkg) or 25.x (apk); a USB drive; root SSH to the router; the router online once
(to fetch the media server).

**a. Get the drive mounted** (skip if `df -h` already shows it under `/mnt/...`):

```sh
opkg update
opkg install kmod-usb-storage kmod-usb3 block-mount kmod-fs-ext4 e2fsprogs   # apk add ... on 25.x
# Plug the drive in. Then ONCE, and this ERASES it:
mkfs.ext4 -L bridge /dev/sda1
block detect | uci import fstab
uci set fstab.@mount[0].enabled=1; uci set fstab.@mount[0].target=/mnt/usb; uci commit fstab
/etc/init.d/fstab restart
df -h /mnt/usb
```

Use **ext4**. FAT32 cannot hold a file over 4 GB, so most films would be refused.
On EA8100/MT7621 routers `kmod-usb3` is needed for the blue USB 3 port.

**b. Copy this folder to the router and install** (from a PC; the router's SSH has no sftp, so use tar):

```sh
tar czf - lantern-bridge | ssh root@192.168.1.1 "cd /tmp && tar xzf - && cd lantern-bridge && sh install.sh"
```

Options: `--usb /mnt/sda1` (choose the drive), `--dns-name` (make `lantern-bridge` resolve to this router, so
devices below can find it by name), `--uninstall [--purge]`. Re-running the installer is safe: it keeps the
settings and the owner key.

It prints the panel address and the **owner key**. `lbctl key` shows the key again.

**c. First use**

1. Open `http://<router-ip>:7991/` from any device on or below this router.
2. *Back up* tab: the device says hello and shows **waiting for approval**.
3. On the router: `lbctl devices` then `lbctl approve <id> 50G` (or use the **Owner** tab with the key).
4. Drop files in. They appear in the *Library* tab, playable (media is served with byte ranges).

## 3. Rules the owner controls

| Setting (`lbctl set KEY VALUE`) | Default | Meaning |
|---|---|---|
| `DEFAULT_QUOTA` | 20G | per device, unless that device has its own (`lbctl quota ID 100G`) |
| `TOTAL_CAP` | 0 | all devices together; 0 = limited only by the drive |
| `RESERVE_MB` | 512 | the drive is never filled past this much free |
| `AUTO_APPROVE` | 0 | 1 = new devices may store at once (use only on a network you trust) |
| `MAX_DEVICES` | 64 | stops enrolment spam |
| `NAME` | LANTern Bridge | shown in the page |

An upload is refused **before a single byte of it is stored** when it would break the device quota, the shared
cap or the reserve. Starting a file again replaces the old copy and gives its space back.

`lbctl` commands: `status`, `devices`, `approve ID [QUOTA]`, `block ID`, `quota ID SIZE`,
`forget ID [files]`, `set KEY VALUE`, `recount`, `doctor`, `key`, `newkey`.

## 4. Where everything is on the router (for troubleshooting)

| What | Path on the router |
|---|---|
| API (the one CGI script) | `/usr/lib/lantern-bridge/www/cgi-bin/lb` |
| Panel page (static) | `/usr/lib/lantern-bridge/www/index.html` |
| All the logic, shared by the CGI and `lbctl` | `/usr/lib/lantern-bridge/lb.sh` |
| Admin command | `/usr/bin/lbctl` |
| Service (procd) | `/etc/init.d/lantern-bridge`  (`enable`, `start`, `stop`, `restart`) |
| Settings | `/etc/lantern-bridge/conf` (key='value' lines; `ROOT=` is where the drive data is) |
| Owner key | `/etc/lantern-bridge/admin.key` (mode 600) |
| Ports | `/etc/lantern-bridge/ports`: media **7990** (darkhttpd or lighttpd), panel and API **7991** (uhttpd) |
| lighttpd's config (when used) | `/tmp/lantern-bridge/lighttpd.conf`, written by the service at every start |
| Mime types for the media port | `/etc/lantern-bridge/mime.types` |
| Stored files | `<drive>/lantern-bridge/pub/f/<device-id>/<path>` |
| Thumbnails | `<drive>/lantern-bridge/pub/f/<device-id>/_t/<file>.jpg` |
| Devices (one small file each) | `<drive>/lantern-bridge/state/dev/<device-id>` |
| Used bytes per device | `<drive>/lantern-bridge/state/used/<device-id>` |
| Library list (tab-separated) | `<drive>/lantern-bridge/state/catalog.tsv` |
| Last-seen times (RAM) | `/tmp/lantern-bridge/seen.<device-id>` |
| Log | `logread \| grep -e lantern-bridge -e darkhttpd -e lighttpd -e uhttpd` |

First command to run when anything is wrong: **`lbctl doctor`**. It prints these paths and checks the drive, both
processes, both ports, the API and the key.

Common causes:

| Symptom | Look at |
|---|---|
| Service will not start, log says "no drive mounted" | the drive is not mounted: `block info`, `df -h`, `/etc/init.d/fstab restart`. The service deliberately refuses to run without it so nothing is ever written to flash |
| Panel loads, upload says "cannot write" | drive mounted read-only (`dmesg \| tail`, `fsck.ext4`), or `ROOT=` in `conf` is wrong |
| Panel loads but a device cannot reach it | the device's own router blocks nothing outbound by default; check `netstat -ln \| grep -e 7990 -e 7991` on the bridge and that the device's address range can route to the bridge's LAN address |
| Uploads fail on big files, small ones work | `uhttpd -t 300 -T 60` in the init script: raise `-t` (script timeout) if the link is slow. Chunks are 8 MB |
| "over quota" for a device that looks empty | `lbctl recount` (counters out of date after editing the drive by hand) |
| A video plays but will not seek | the media port is not served by `darkhttpd`/`lighttpd`, or something is proxying it and dropping `Range` |
| Quota or settings change has no effect | `lbctl status` shows what the router thinks; the CGI reads `conf` on every request, so no restart is needed |

## 5. How it works

**Identity.** The first `hello` from a device (`id` it chooses, plus a name) creates a *pending* record and
returns a random 24-byte **token**, shown once. The router keeps only its SHA-256. Every later call carries the
token in a standard header, `Authorization: LB token=<token>` (the owner key goes the same way,
`Authorization: LB admin=<key>`, and both can share one header). `uhttpd` hands a CGI only standard headers, so
custom `X-LB-*` headers never arrive on a router. Device ids are self-declared (LANTern's own are), so the id alone never authenticates
anyone. A device that loses its token is reset by the owner (`lbctl forget ID`) and enrols again.

**Upload.** The client sends the file in 8 MB chunks: `POST /cgi-bin/lb?op=put&id=…&path=…&offset=N`. The
router appends only if `N` equals the current size (otherwise `409` with the size to resume from), after
checking the quotas. Resuming after a drop is `op=size`, then continue. A chunk that arrives short is cut off
again so the file stays resumable. A client that vanishes mid-chunk leaves `uhttpd` waiting for the rest for
minutes; the same device's next request ends that read once the file has not grown for 10 s, the stalled
chunk is cut off, and the new request goes ahead (about 15 to 20 s on the EA8100).

**Library.** After an upload the client calls `op=commit` with a title, length and the path of a thumbnail it
made itself. The router appends one tab-separated line to `catalog.tsv`. The page reads that file.

**Two ports on purpose.** The panel and API (7991) and the uploaded media (7990) are different *origins*, so a
file a device uploaded can never script the owner's panel, even if it is HTML. The upload path also refuses
`html htm xhtml svg js xml php cgi sh` and hidden or `..` paths.

**API** (all `GET`/`POST /cgi-bin/lb?op=…` on port 7991; JSON unless noted):

| op | needs | does |
|---|---|---|
| `hello` `id` `name` | nothing | enrol or check in; returns state, token (first time only), and the caller's address and port as the router sees them |
| `info` | nothing | bridge name, free space, rules |
| `catalog` | nothing | the library list (TSV) |
| `status` | token | this device's state, quota, used, room left |
| `size` `path` | token, approved | bytes already stored (for resume) |
| `put` `path` `offset` | token, approved | append one chunk (body) |
| `commit` `path` `kind` `title` `secs` `thumb` | token, approved | list a stored file |
| `del` `path` | token, approved | delete a file and its listing |
| `devices` `settings` | owner key (`Authorization: LB admin=…`) | list devices; read rules |
| `approve` `block` `quota` `forget` `set` | owner key | change them |

Downloads and playback need nothing: `http://<router>:7990/f/<device-id>/<path>`.

## 6. Security notes

- **Reading is open to anyone who can reach the ports** (that is what lets a browser or a TV watch). Storing
  needs approval and a token. Do not forward 7990/7991 from the WAN. The package adds no firewall rule, so the
  default (WAN input rejected) keeps it LAN-only.
- Everything is plain HTTP. The owner key and device tokens cross the LAN in clear, like the router's own
  `uhttpd` on port 80 does. Do not use the owner panel from an untrusted network.
- Wrong tokens and wrong owner keys cost the caller one second each; at most 4 API requests run at once.
- Names and titles are stripped of quotes, backslashes and control characters before being stored.

## 7. Tested, and not tested

Tested on a PC (`node tools/test.mjs`, 19 checks): the whole API against the real CGI script run under a POSIX
shell, with a stand-in for `uhttpd` that, like `uhttpd`, passes only standard headers: enrolment, tokens,
approval, chunked upload and resume, wrong offsets, per-device quota, shared cap, replacing a file, path and
extension refusals, listing and deleting, one device not touching another's files, blocking, forgetting,
settings and their validation, and a client that stalls mid-chunk. The PC runs Git's `sh`, not BusyBox `ash`:
anything about the shell itself has to be checked on a router.

**Tested on a real router (Dec 8 2026, Linksys EA8100, OpenWrt 25.12.6, ext4 USB drive):** `install.sh` with
apk, `lbctl doctor` all ok, enrol, approve, a 20 MB file in 8 MB chunks (1.4 to 5.8 s each) downloaded back
byte for byte, a wrong offset answered `409` with the resume point, a stalled client released after 18 s, one
64 MB chunk streamed by `uhttpd` (free memory fell by about 11 MB, so the body is not held in RAM; 52 s),
seeking (`206`, `Content-Range`, `video/mp4`, the right bytes), folder listing refused (`403`), no server name.

**Found and fixed on a real router (OpenWrt 25.12, EA8100):**

- No `darkhttpd` package on 25.12: the media falls back to `lighttpd` (`install.sh`, `init.d`, `lbctl doctor`).
- No `od` applet: keys and tokens came out empty. `rand_hex` now uses `head -c 32 /dev/urandom | sha256sum`.
- Slow uploads: `wc -c < file` made BusyBox read the whole file (44 s for 143 MB), once per chunk. `fsize` now
  reads the size from the directory entry (`ls -ln`). Never use `wc -c < file` on this router.
- Every token was refused: `uhttpd` does not pass `X-LB-*` headers to a CGI. Token and key now travel in
  `Authorization: LB token=… admin=…` (the page, the CGI and the PC stand-in all changed).
- A client that vanished mid-chunk locked its device out for about 5 minutes (until `uhttpd`'s script timeout).
  Now the body is read by a child the next request can end (see section 5).
- In BusyBox `ash` a background command reads `/dev/null` even when written `cmd <&0 &`: the body has to be
  passed on another descriptor (`exec 3<&0; head -c N <&3 &`).

**Not tested on a real router yet:**

1. `install.sh` on 23.05/24.10 (opkg), and with `darkhttpd` (only the `lighttpd` path ran).
2. The drive unplugged while running (writes should fail with an error to the client; the service is not
   restarted by itself).
3. The page itself in a browser against the router (everything above was driven with `curl` and Python).
4. On a Baytaar router the drive is mounted by the Baytaar software at `/mnt/mw/<drive id>`, not by fstab. The
   id changes when the drive is formatted again, and then `ROOT=` in `conf` must be set again (`sh install.sh`).

Run on the PC to see it: `node tools/devserver.mjs` then open http://localhost:7991/ (owner key `testkey123`).

## 8. Honest limits and what comes next

- This is a **meeting point and drop box**, not a relay. Two devices behind different routers exchange files by
  one backing up to the drive and the other fetching it. Live things (chat, calls, games) between two devices
  below different routers are **not** carried by this package.
- The `hello` reply includes the address and port the router sees for the caller. That is the piece a client
  needs to attempt a direct connection through both NATs later (hole punching), with the drive as the fallback.
  It is not used yet.
- The page is the first client. The next one is the LANTern app (Windows, Android) doing the same calls from its
  Rust core: finding the bridge, background and resumable backups, and playing or downloading from it.
- Integration with the Baytaar panel was deliberately not done: this package is separate. To ship it with the
  Baytaar bundle later, add `lantern-bridge/files/**` to `FILES` in `build_fw.py`.
- `uhttpd` cannot seek in video (confirmed on the router), which is why a second server serves the media.

## 9. Folder contents

```
lantern-bridge/
  README.md             this file
  install.sh            run on the router (installs, starts, prints the key)
  files/                copied onto the router as they are (paths as in section 4)
    etc/init.d/lantern-bridge
    etc/lantern-bridge/{ports,mime.types}
    usr/bin/lbctl
    usr/lib/lantern-bridge/lb.sh
    usr/lib/lantern-bridge/www/{index.html,cgi-bin/lb}
  tools/                PC only, not installed: devserver.mjs (stand-in router), test.mjs (18 checks)
```
