# 14: Mode 3 (node: cable, mesh, repeater), 128 MB routers, and the universal package (2026-11-27)

## The three modes

| | Mode 1: main router | Mode 2: Router 2 | Mode 3: node |
|---|---|---|---|
| Job | multi-WAN gateway | a second router with its own network behind Router 1 | adds Wi-Fi to Router 2's network |
| Addresses (DHCP) | gives out | gives out (its own range, default 192.168.2.x) | none (Router 2 does) |
| Routing, NAT, firewall | yes | yes | no |
| Uplink | its lines | one cable to Router 1 | cable, Wi-Fi mesh, or any Wi-Fi (repeater) |

Mode 3 replaces "Router 2 with DHCP off" (the old access point mode, mode file `ap`, still works and shows as
"Mode 3: node (cable)").

### Mode 3 uplinks (`lib/node.sh`, `modeswitch.sh to-node`)

- **Cable:** all ports bridged, the router is a DHCP client of Router 2's network, DHCP and DNS off.
- **Wi-Fi mesh:** the same, but the link to Router 2 is an encrypted 802.11s mesh on 5 GHz (`wireless.mwmesh`, SAE,
  `mesh_fwding 1`, bridged into the LAN). Needs `wpad-mesh-mbedtls` instead of `wpad-basic-mbedtls`: installed at switch
  time, while the router still has its current connection. Router 2 turns on **Mesh for nodes** (Operating mode page,
  `POST /wifi/mesh`): the same mesh link on its 5 GHz radio, on a fixed channel (every member of a mesh must share it).
- **Repeater:** joins any Wi-Fi as a client (`wireless.mwsta`, `network.wwan` DHCP) and passes it through with relayd
  (`network.mwrelay`, proto relay, lan + wwan), so devices get their addresses from that Wi-Fi. Picked from a scan
  (`GET /wifi/scan`) or typed. By default it repeats under the same name and password (devices move between them by
  themselves); or its own name. The router keeps a management address 192.168.199.1 on its own ports. Needs `relayd`.

Every node broadcasts the given Wi-Fi name and password with **fast roaming**: 802.11r (`ieee80211r`, mobility domain
derived from the Wi-Fi name so every router with that name matches, `ft_psk_generate_local`) and 802.11v
(`bss_transition`). Router 2's own Wi-Fi gets the same when Mesh for nodes is turned on. 802.11k needs the full wpad and
is not set.

Same safety as the other modes: the main-router profile is saved first, the node is built from it, and the 90-second
rollback restores the previous mode unless confirmed. `modeswitch.sh preview-node <file>` shows the result on a copy.

## 128 MB routers (memory profile)

`common.sh` reads MemTotal. Under ~200 MB (a 128 MB router; its /tmp is then ~60 MB) the same software uses smaller RAM
caches: DNS query log 2 MB (second guard 4 MB), activity records 1 MB, app details 1500 rows, address names 2500, and the
clutter guard acts at 45 % instead of 60 %. Everything else, including the website connection, is unchanged.

## Universal package (any OpenWrt router)

- `lib/hwdetect.sh`: board, ports (from `/etc/board.json`: the WAN device and the LAN ports), DSA or not, radios, USB,
  free storage, memory, package manager; `hwdetect.sh env N` writes the port layout for N lines (WAN = the WAN port,
  extra lines = the first LAN ports; an older swconfig router gets one line). Panel/API: `GET /hardware`.
- `openwrt/baytaar-multiwan/Makefile`: one package (`PKGARCH all`: scripts and web pages only) built with the OpenWrt
  SDK by `.github/workflows/openwrt-package.yml`: `.apk` for OpenWrt 25.12, `.ipk` for 24.10. Its files are the website
  bundle (`build_fw.py` -> `openwrt/stage_root.py`), so both always install the same software. Depends on mwan3, curl,
  nlbwmon, conntrack, uhttpd, jsonfilter, ip-full. postinst runs `lib/setup.sh` (the same setup the website upgrade
  runs; `apply.sh` now calls it too).
- After installing: `baytaar-setup` over SSH asks the essentials (lines, main line type, router address, Wi-Fi, website
  key) with this router's own port names and applies the stages in the background.

## Tested, and not tested

Tested on the real routers, without changing them: hardware detection on both (ports, radios, USB, storage); the three
node types previewed on a copy of Router 2's settings (bridging, DHCP off, mesh link, repeater client and relay, fast
roaming with a matching mobility domain, a Wi-Fi password with quotes and `$` intact); a mesh request without a mesh
password refused; the Wi-Fi scan on Router 1 (6 networks with signal and security). The package file tree staged locally.

**Not tested:** a real switch to Mode 3 of any kind, a real mesh link or roaming between two routers, a repeater joining
a real Wi-Fi, a 128 MB router, the package on another brand, `baytaar-setup` on a fresh OpenWrt. Router 2's Wi-Fi scan
returned nothing (its driver gave no results while serving devices; typing the name works).

## 2026-12-02: Mode 3 in one step

The owner asked for Mode 3 to be one thing: connect, and the router works out the rest. The three uplink buttons are
gone from the page. Mode 3 now has:

1. **Step 1, connect.** "Find Wi-Fi nearby" (pick one, enter its password) and "Connect and check", or "Check cable".
   `POST /mode/node/probe {via, ssid, key, enc, band}` runs `node.sh probe wifi|cable` as a background job;
   `GET /mode/node/probe` gives its progress and result. By Wi-Fi it joins that Wi-Fi for a moment (`wireless.mwprobe`,
   `network.mwprobe`, DHCP without default route or DNS) and asks the gateway. By cable it asks the gateway of every
   connection that has one (the internet port, or the home ports when it is already a node).
2. **What it finds:**

   | | Baytaar router | anything else |
   |---|---|---|
   | Wi-Fi | it hands over its mesh (`POST /mesh/join {via: wifi}`), turning Mesh for nodes on by itself if it was off; this router links over the 802.11s mesh instead of as a Wi-Fi device (uplink mesh) | wireless bridge (uplink repeater) |
   | cable | its Wi-Fi name and password; fast roaming is switched on there too (uplink cable) | plain access point on that network (uplink cable), keeping this router's own Wi-Fi |

   A Baytaar router with older software (it has `/ping` but no `/mesh/hello`) is treated as "anything else", and the
   page says to update it. The guest Wi-Fi of a Baytaar router is refused, with the advice to use its main Wi-Fi.
3. **Step 2, one question:** the same Wi-Fi name and password as the other router (one Wi-Fi, phones move between them),
   or its own. Then "Make this a node": `POST /mode/node {from_probe: 1, own, ssid, key}` takes the settings the check
   saved (`/tmp/mwadmin/nodeprobe/node.env`, readable by root only) to the usual switch with the 90-second rollback.

**The other router's side** (`cgi-bin/mwadmin`, `node.sh node_public`): `GET /mesh/hello` (is this Baytaar, its name, has
5 GHz, mesh ready; no secrets) and `POST /mesh/join` (Wi-Fi name and password, mesh name, mesh password, channel). They
need no password, but answer only devices on that router's own home network: not the guest network, not the website
tunnel, not the router itself. A router owner can stop it with **Let new nodes join by themselves** (Operating mode,
Mesh for nodes; `mwadmin.mesh.autojoin=0`). Every join is logged and added to the router's events.

**By cable and mesh together:** a cable node gets the same Wi-Fi with fast roaming (802.11r/v), so phones move between
the routers. It does not also run the 802.11s link: a cable and a mesh link between the same two routers would make a
loop.

Mesh for nodes on the other router now only switches on fast roaming for its own Wi-Fi (`node_roaming_on`); before, it
also turned on Wi-Fi that was switched off.

Tested on the PC with stand-ins for uci, ubus, curl and jsonfilter (40 checks); the gateway lookup and the address check
were tried read-only on Router 1. Not yet tried between two real routers.

## 2026-12-02 (later): why the first real switch rolled back, and the fix

Router-2 in the AI Lab was switched to Mode 3 by cable from the website. The switch worked, then rolled back after 90 s.
Three faults, all in AP mode / Mode 3 / Router 2 without DHCP (anything where lan is a DHCP client and DNS is off):

1. **The router could not look up names.** dnsmasq runs with `port 0` there, but still writes `nameserver 127.0.0.1`
   into /tmp/resolv.conf (localuse defaults to on). So no website link, no updates, no alerts. Fix: `apply_ap_mode`
   sets `dhcp.@dnsmasq[0].localuse=0` and links /tmp/resolv.conf to resolv.conf.auto; `init.d/mwadmin` fixes routers
   that were switched earlier.
2. **The panel stayed on the old address.** uhttpd listens on specific addresses only, picked at start; after the
   switch's network restart the old address is gone. Fix: `/etc/hotplug.d/iface/94-mwlanaddr` restarts mwadmin when lan
   (proto dhcp) comes up on an address the panel does not listen on. The website relay (`relay.sh`) and the cgi
   tunnel check now use `mw_lan_addr` (common.sh), which falls back to the br-lan address.
3. **Only a browser confirm counted.** A switch made from the website can never be confirmed in time. Fix:
   `mode_online_ok` in modeswitch.sh. From 20 s on, a switch to node or AP mode keeps itself once the NEW connection
   (lan, or wwan for a repeater; netifd's running state, not uci) is up with a gateway that answers a ping. Logged as
   "mode switch kept by itself" plus an event. Router 2 / Router modes still need a confirm.

Tests: scratchpad MultiWAN/tests/test_keep.sh (27). Bundle 1.1.0.202612021722.

Result on hardware (Dec 2 2026, 18:15): with 1722, Router-2's cable switch was kept by itself in 1 second after its
DHCP lease ("mode switch kept by itself: it reaches 192.168.20.1 on its new connection (lan)"). It also showed the
panel moving to 192.168.1.254: the saved Mode 1 profile brings its fixed panel alias (.254) and block-page address
(.253) along. On another router's network those can clash with real devices. apply_ap_mode now deletes lan_admin and
lan_block; init.d/mwadmin removes them once on routers switched earlier; the panel, the hotplug and mw_lan_addr take
the DHCP address from netifd (ubus) before the first address on br-lan.

## 2026-12-02 (evening): cable first, the Wi-Fi mesh as backup (like Google Wifi's wired backhaul)

A node joined to a Baytaar router (by cable or by Wi-Fi) now gets the mesh AND uses every port, so it can be linked
both ways at once. One bridge with two links is a loop, so the main router and its nodes run spanning tree on br-lan
(`node_stp`: hello 1 s, max age 6 s, forward delay 4 s; main router priority 4096 so it is always the root, nodes
32768). Each node uses its cheapest path to the root: a cable (cost 4 at 1 Gb/s, 19 at 100 Mb/s) beats the mesh (100).

* Cable pulled out: noticed at once, the mesh forwards after 2 x 4 s (about 8 s).
* Cable plugged in but dead (switch off, broken wire): 6 s without hellos, then 8 s: about 14 s.
* Cable works again: it takes over the same way, the mesh port is blocked (stays peered, ready).
No separate pinging: the bridges' own hellos (every second, over every link) are the check.

Where: node.sh `node_stp`, `node_backhaul` (the kernel bridge's root port: cable or mesh), `node_backhaul_watch`
(nodewatch.sh, once a minute: an event when the link changes), `node_root_fixups` (a mesh turned on by older
software gets roaming and spanning tree when a node joins). `node_join` by cable hands over the mesh too when both
have 5 GHz; `node_probe` cable then writes uplink "mesh". `node_mesh_root` turns spanning tree on and off with the
mesh (a network reload: a few seconds' pause on the home ports, once). The node's Operating mode page shows "Link to
the main router: By cable / Over the Wi-Fi mesh". Plain access points (not a Baytaar router upstream) stay cable only,
without spanning tree.

Caution: spanning tree hellos also go out of the main router's home ports. A managed switch with BPDU guard on its
port would shut that port. Home switches ignore them.

Tests: MultiWAN/tests/test_backhaul.sh (24), test_node.sh (45), test_keep.sh (32).

1827 on Router-2 (Mode 3, cable): after the update the website could not reach it, while Router-1 still saw it and
the computers behind it online. Cause: 1827's relay asked the panel at the DHCP address (192.168.20.73), but the
update does not restart the panel service, so the panel still listened on the old alias 192.168.1.254 (the fixes in
init.d/mwadmin only run when it starts). Fix (next bundle): relay.sh asks the address uhttpd.mwadmin really listens
on first; setup.sh restarts mwadmin after an update when lan is a DHCP client. Router-2 itself recovers at its next
start (power cycle), or by itself at its next DHCP renewal (hotplug 94-mwlanaddr, about 6 hours).

### So it cannot happen again (bundle after 1938, same day)

- One answer to "where does the panel listen": common.sh `mw_panel_addr` (the IPv4 address uhttpd.mwadmin has for
  the panel port, else `mw_lan_addr`). The website relay, the SSH tunnel and the update check all use it.
- Self-repair: when a website call finds nothing listening (curl exit 7), relay.sh restarts the panel
  (`mw_panel_heal`, at most once every 10 minutes, logged and shown in the router's events) and asks again. A slow
  answer (timeout) never restarts anything.
- SSH tunnel: tunnel.sh now forwards to `mw_panel_addr` (before: network.lan.ipaddr, empty in Mode 3, then the first
  br-lan address, which could be an old alias). It writes the address to /tmp/mwremote.target; init.d/mwadmin
  reconnects the tunnel when the panel moves elsewhere.
- Update check and undo (fw.sh `fw_install`): before installing, every file the new version replaces is copied to RAM.
  After installing, the panel must answer at `mw_panel_addr` within about a minute, or after one restart of it.
  Otherwise the copied files go back, files the new version added are removed, the previous setup.sh runs and the
  website shows "went back to version X by itself". An install that stops part way is undone the same way. When the
  panel did not answer before the update either, nothing is undone. The check runs in the installed fw.sh, so it
  protects updates installed by a router that already has this version, not the update to it.

Tests: MultiWAN/tests/test_heal.sh (52).
