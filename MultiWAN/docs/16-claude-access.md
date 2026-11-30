# Claude access to one account: keys, MCP endpoint, packages

The owner of a website account can let Claude work on **that account only**: read its routers and devices, change
what they allow, and build **packages** (custom buttons and screens shown only in that account). No SSH, no hosting
panel, no database, no files.

## For the owner

1. On the website: **Claude** (top right) → **Connections** → name a key, tick what it may do and on which routers,
   pick an expiry → **Create key**. The key is shown **once**.
2. In Claude Code on the PC, run the command shown (once):

   ```
   claude mcp add --transport http baytaar https://<site>/mcp.php --header "Authorization: Bearer bc_..."
   ```

3. Ask Claude. It saves packages as **drafts**; you look at them in **Claude → Packages** (Preview) and press
   **Make live**. Switch a package off, roll back to an older version, or delete it there.
4. **Activity log** lists every call a key made and every change a package made (kept 90 days).
   **Revoke** a key (or all) and it stops at its next call. Open the site with `?safe=1` to load no packages.

| Tick | Claude may | Router routes |
| --- | --- | --- |
| See routers | list routers, status, read settings, events | `RT_GET` in `portal/claude_lib.php` |
| See devices | list devices, data use, sites visited | — |
| Change devices | rename (sign-in list), speed limit, pause, sign out | `RT_SET_DEVICE` |
| Change router settings | lines order and force, Wi-Fi, blocking, break times, guest sign-in, ... | `RT_SET` |
| Make packages | save drafts, publish, roll back | — |

Never through a key: email, password, account deletion, new keys, removing or sharing routers, router software
upgrades, WAN/LAN addresses, firewall, remote access, router passwords, reboot, Wi-Fi passwords, SSH details.
"Can view" routers refuse every change whatever is ticked.

## How it is built

| Piece | File |
| --- | --- |
| Keys, audit log, scopes, rate limits, allow-lists, the shared actions, packages | `portal/claude_lib.php` |
| MCP endpoint (JSON-RPC 2.0, Streamable HTTP, JSON answers) | `webapp/mcp.php` |
| Package files, sandboxed by CSP, plus the bridge helper `_baytaar.js` | `webapp/pkg.php`, `portal/pkg_sdk.js` |
| Owner routes: `/claude-keys`, `/claude-keys/revoke`, `/audit`, `/packages`, `/packages/set`, `/packages/delete`, `/packages/active`, `/bridge` | `webapp/portal.php` |
| Claude dialog, slots, bridge (postMessage → `portal.php/bridge`) | `webapp/index.html` |

Tables (created by `claude_db()`): `claude_keys` (only a SHA-256 of the key), `audit_log`, `packages`,
`package_versions`, `package_store`.

**MCP tools**: `list_routers`, `router_status`, `router_get`, `router_set`, `list_devices`, `device_update`,
`activity`, `events`, `list_packages`, `get_package`, `save_package`, `publish_package`, `rollback_package`,
`ui_slots`, `audit_log`. `tools/list` only shows the tools the key's scopes allow.

**Rules kept everywhere**: every router goes through `router_for()` (the account's routers and its role); a key's
router list narrows it further; router routes are allow-listed; 60 calls a minute and 600 an hour per key, 20 changes
a minute; one `audit_log` row per call; unknown or malformed input is refused and nothing changes.

## Packages

A package = `manifest` + text files (html, css, js, json, svg, txt; 256 KB, 40 files). Manifest:

```json
{ "name": "pause-hour", "title": "Pause for an hour",
  "slots": [ { "slot": "device.action", "entry": "index.html", "label": "Pause 1 h", "height": 220 } ],
  "calls": [ "deviceUpdate", "store.get", "store.set" ],
  "routes": [ "/pause/toggle" ] }
```

Slots: `dashboard.tile` (card above the routers), `router.card` (under the selected router), `device.action`
(button on each device row in Data use by device, opens a dialog), `page` (a full screen from the "Your tools" bar or
`#pkg=<name>`).

A page includes `<script src="_baytaar.js"></script>` and uses `window.baytaar`:
`ready(fn(ctx))`, `routers()`, `status(r)`, `devices(r, all)`, `routerGet(r, route, query)`, `routerSet(r, route, body)`,
`deviceUpdate(r, mac, change)`, `activity(r, days, mac)`, `events(r, limit)`, `store.get(k)` / `store.set(k, v)`
(64 KB per package and person), `toast(text)`, `confirm(title, text)`, `resize(height)`.
`ctx` = `{slot, package, router, device, viewer}`.

Isolation: the frame is `sandbox="allow-scripts allow-forms"` (no same-origin) and pkg.php sends
`Content-Security-Policy: sandbox ...; connect-src 'none'` so even a package opened directly runs without this site's
cookies and cannot fetch anything. Every bridge call is checked server side against the manifest of that exact
version, as the person viewing. A package that throws 5 errors in a minute is switched off for that page. Packages
show only in their owner's account, and in the accounts of people the owner shares routers with when the owner ticks
"Also for people I share routers with".

## Not built yet

- Sign-in for claude.ai connectors (OAuth 2.1 per the MCP spec): Claude Code works with the key in a header today.
- E-mail notices (a key made, first use from a new address): the site has no mail sending yet.
- `place.tab` slot and `sharing:write` tools.
- Some servers strip the `Authorization` header before PHP: then send the key as `X-Baytaar-Key: bc_...`.
