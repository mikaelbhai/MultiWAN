<?php
// Claude connections: account-scoped keys for Claude (mcp.php), the audit log, and packages (custom buttons and
// screens that Claude builds for ONE account, shown in sandboxed frames and talking to the site through a bridge).
//
// Everything a key or a package does goes through bt_call() below, which resolves every router with router_for()
// (the account's own routers, with its role), so the website's existing rules apply unchanged: a router of another
// account is "not found", "can view" refuses every change, owner-only actions stay owner-only. Router API routes
// are allow-listed here; anything not listed is refused. No shell, no files, no SQL from outside.
// See docs/16-claude-access.md.

const CK_SCOPES = ['routers:read', 'devices:read', 'devices:write', 'routers:write', 'packages:write', 'sharing:write'];
const CK_MAX_PER_USER = 10;
const CK_PER_MIN = 60, CK_PER_HOUR = 600, CK_SET_PER_MIN = 20;

const PKG_MAX_BYTES = 262144, PKG_MAX_FILES = 40, PKG_MAX_PER_USER = 30, PKG_STORE_MAX = 65536, PKG_MAX_VERSIONS = 30;
const PKG_SLOTS = ['dashboard.tile', 'router.card', 'device.action', 'page'];
const PKG_CALLS = ['routers', 'status', 'devices', 'routerGet', 'routerSet', 'deviceUpdate', 'activity', 'events', 'store.get', 'store.set'];
const PKG_EXT = ['html' => 'text/html', 'css' => 'text/css', 'js' => 'text/javascript', 'json' => 'application/json',
                 'svg' => 'image/svg+xml', 'txt' => 'text/plain'];

// Router API routes a key or package may read (routers:read). Left out on purpose: Wi-Fi passwords, remote access,
// WireGuard, system log and backup, DDNS and drive credentials, website connection.
const RT_GET = ['/status', '/site', '/ports', '/bandwidth', '/devices', '/devices/limit', '/nodes', '/history', '/capabilities',
                '/quality', '/apps', '/apps/detail', '/guests', '/sites', '/pause', '/software', '/lines', '/exempt',
                '/lines/exceptions', '/lines/swaps', '/mwan', '/wan', '/lan', '/dhcp/leases', '/wifi', '/firewall', '/dns',
                '/adblock', '/blocklist', '/blocklist/adult', '/blocklist/games', '/alerts', '/qos', '/policy'];
// Changes about one device (devices:write, or routers:write).
const RT_SET_DEVICE = ['/devices/limit', '/guests/allow', '/guests/remove', '/pause/toggle', '/lines/device',
                       '/dhcp/static/add', '/dhcp/static/del'];
// Router settings (routers:write). Left out on purpose: WAN / LAN addresses, firewall and port forwards, DNS, remote
// access, passwords, reboot, software upgrade, drives, ports power/assign, nodes, website connection.
const RT_SET = ['/site/force', '/site/name', '/guests', '/sites/block', '/sites/unblock', '/sites/decide',
                '/pause/settings', '/pause/group', '/pause/group/delete', '/pause/reset', '/apps', '/exempt/add',
                '/exempt/del', '/lines/exceptions', '/lines/swaps', '/mwan/mode', '/mwan/wan/toggle', '/quality/test',
                '/ports/test', '/wifi', '/wifi/radio', '/blocklist', '/blocklist/add', '/blocklist/del', '/blocklist/adult',
                '/blocklist/games', '/blocklist/games/add', '/blocklist/games/del', '/adblock', '/alerts', '/qos'];

class BtError extends RuntimeException {}
function bt_err(string $msg): void { throw new BtError($msg); }

function claude_db(): PDO {
    static $ready = false;
    $pdo = db();
    if ($ready) return $pdo;
    $pdo->exec('CREATE TABLE IF NOT EXISTS claude_keys (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        name TEXT NOT NULL, key_hash TEXT UNIQUE NOT NULL, prefix TEXT NOT NULL, scopes TEXT NOT NULL, router_ids TEXT,
        created INTEGER NOT NULL, expires INTEGER, last_used INTEGER, last_ip TEXT, uses INTEGER NOT NULL DEFAULT 0, revoked INTEGER NOT NULL DEFAULT 0)');
    $pdo->exec('CREATE TABLE IF NOT EXISTS audit_log (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL, key_id INTEGER, via TEXT NOT NULL,
        tool TEXT NOT NULL, router_id INTEGER, summary TEXT, ok INTEGER NOT NULL, ts INTEGER NOT NULL, ip TEXT)');
    $pdo->exec('CREATE INDEX IF NOT EXISTS audit_key_ts ON audit_log (key_id, ts)');
    $pdo->exec('CREATE INDEX IF NOT EXISTS audit_user_ts ON audit_log (user_id, ts)');
    $pdo->exec('CREATE TABLE IF NOT EXISTS packages (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        name TEXT NOT NULL, title TEXT NOT NULL, token TEXT UNIQUE NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, share_with_shared INTEGER NOT NULL DEFAULT 0,
        live_version INTEGER, created INTEGER NOT NULL, updated INTEGER NOT NULL, UNIQUE (user_id, name))');
    $pdo->exec('CREATE TABLE IF NOT EXISTS package_versions (id INTEGER PRIMARY KEY, package_id INTEGER NOT NULL REFERENCES packages(id) ON DELETE CASCADE,
        version INTEGER NOT NULL, manifest TEXT NOT NULL, files TEXT NOT NULL, size INTEGER NOT NULL, created INTEGER NOT NULL, note TEXT,
        UNIQUE (package_id, version))');
    $pdo->exec('CREATE TABLE IF NOT EXISTS package_store (package_id INTEGER NOT NULL REFERENCES packages(id) ON DELETE CASCADE, user_id INTEGER NOT NULL,
        k TEXT NOT NULL, v TEXT NOT NULL, updated INTEGER NOT NULL, PRIMARY KEY (package_id, user_id, k))');
    $ready = true;
    return $pdo;
}

// ---- keys -------------------------------------------------------------------------------------------------------

function ck_presented(): string {
    $h = $_SERVER['HTTP_AUTHORIZATION'] ?? ($_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '');
    if ($h === '' && function_exists('getallheaders')) {
        foreach (getallheaders() as $k => $v) if (strtolower($k) === 'authorization') $h = $v;
    }
    if (preg_match('/^Bearer\s+(bc_[a-f0-9]{40})\s*$/i', (string) $h, $m)) return strtolower($m[1]);
    $x = (string) ($_SERVER['HTTP_X_BAYTAAR_KEY'] ?? '');       // some servers drop Authorization before PHP sees it
    if (preg_match('/^bc_[a-f0-9]{40}$/', $x)) return $x;
    return '';
}

// [user, key] for the presented key, or null
function ck_auth(): ?array {
    $k = ck_presented();
    if ($k === '') return null;
    $st = claude_db()->prepare('SELECT k.*, u.email FROM claude_keys k JOIN users u ON u.id = k.user_id
                                WHERE k.key_hash = ? AND k.revoked = 0 AND (k.expires IS NULL OR k.expires > ?)');
    $st->execute([hash('sha256', $k), time()]);
    $r = one($st);
    if (!$r) return null;
    $user = ['id' => (int) $r['user_id'], 'email' => $r['email'], 'is_admin' => 0];
    $key = ['id' => (int) $r['id'], 'name' => $r['name'], 'scopes' => json_decode($r['scopes'], true) ?: [],
            'router_ids' => $r['router_ids'] === null ? null : array_map('intval', json_decode($r['router_ids'], true) ?: [])];
    db_retry(function () use ($r) {
        claude_db()->prepare('UPDATE claude_keys SET last_used = ?, last_ip = ?, uses = uses + 1 WHERE id = ?')->execute([time(), client_ip(), $r['id']]);
    });
    return [$user, $key];
}

function ck_create(array $user, string $name, array $scopes, ?array $routerIds, int $days): array {
    $pdo = claude_db();
    $name = trim(preg_replace('/\s+/', ' ', $name));
    if ($name === '' || mb_strlen($name) > 40) bt_err('Name the key (up to 40 characters), e.g. "Claude on my PC".');
    $scopes = array_values(array_unique(array_filter($scopes, function ($s) { return in_array($s, CK_SCOPES, true); })));
    if (!$scopes) bt_err('Tick at least one thing the key may do.');
    if (!in_array($days, [0, 7, 30, 90], true)) bt_err('Pick an expiry: 7, 30 or 90 days, or never.');
    if ($routerIds !== null) {
        $mine = array_map(function ($r) { return (int) $r['id']; }, routers_of($user));
        $routerIds = array_values(array_unique(array_map('intval', $routerIds)));
        if (!$routerIds || array_diff($routerIds, $mine)) bt_err('Pick routers of this account.');
    }
    $st = $pdo->prepare('SELECT COUNT(*) FROM claude_keys WHERE user_id = ? AND revoked = 0 AND (expires IS NULL OR expires > ?)');
    $st->execute([$user['id'], time()]);
    $n = (int) $st->fetchColumn(); $st->closeCursor();
    if ($n >= CK_MAX_PER_USER) bt_err('This account already has ' . CK_MAX_PER_USER . ' Claude keys. Revoke one first.');
    $key = 'bc_' . bin2hex(random_bytes(20));
    db_retry(function () use ($pdo, $user, $name, $key, $scopes, $routerIds, $days) {
        $pdo->prepare('INSERT INTO claude_keys (user_id, name, key_hash, prefix, scopes, router_ids, created, expires) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
            ->execute([$user['id'], $name, hash('sha256', $key), substr($key, 0, 9), json_encode($scopes),
                       $routerIds === null ? null : json_encode($routerIds), time(), $days ? time() + $days * 86400 : null]);
    });
    return [(int) $pdo->lastInsertId(), $key];
}

function ck_list(array $user): array {
    $st = claude_db()->prepare('SELECT id, name, prefix, scopes, router_ids, created, expires, last_used, last_ip, uses, revoked FROM claude_keys
                                WHERE user_id = ? AND (revoked = 0 OR created > ?) ORDER BY revoked, id DESC');
    $st->execute([$user['id'], time() - 30 * 86400]);
    $names = [];
    foreach (routers_of($user) as $r) $names[(int) $r['id']] = $r['name'];
    return array_map(function ($k) use ($names) {
        $rids = $k['router_ids'] === null ? null : array_map('intval', json_decode($k['router_ids'], true) ?: []);
        return ['id' => (int) $k['id'], 'name' => $k['name'], 'prefix' => $k['prefix'], 'scopes' => json_decode($k['scopes'], true) ?: [],
                'routers' => $rids === null ? null : array_map(function ($i) use ($names) { return $names[$i] ?? ('router ' . $i); }, $rids),
                'created' => (int) $k['created'], 'expires' => $k['expires'] ? (int) $k['expires'] : null,
                'last_used' => $k['last_used'] ? (int) $k['last_used'] : null, 'uses' => (int) $k['uses'],
                'state' => $k['revoked'] ? 'revoked' : (($k['expires'] && $k['expires'] < time()) ? 'expired' : 'active')];
    }, $st->fetchAll());
}

function ck_need(?array $key, string $scope): void {
    if ($key === null) return;                       // the signed-in person (a package runs as the viewer)
    if (!in_array($scope, $key['scopes'], true)) bt_err('This key may not do that: it needs "' . $scope . '". Tick it on the website (Claude connections) with a new key.');
}

// A minute and an hour of calls per key; changes have their own, lower limit.
function ck_rate(?array $key, bool $change): void {
    if ($key === null) return;
    $st = claude_db()->prepare('SELECT SUM(ts > ?), COUNT(*), SUM(ts > ? AND tool IN (\'router_set\', \'device_update\')) FROM audit_log WHERE key_id = ? AND ts > ?');
    $now = time();
    $st->execute([$now - 60, $now - 60, $key['id'], $now - 3600]);
    [$min, $hour, $sets] = array_map('intval', $st->fetch(PDO::FETCH_NUM)); $st->closeCursor();
    if ($min >= CK_PER_MIN || $hour >= CK_PER_HOUR) bt_err('Too many calls with this key. Wait a minute and try again.');
    if ($change && $sets >= CK_SET_PER_MIN) bt_err('Too many changes in a minute with this key. Wait a minute and try again.');
}

function audit(array $user, ?array $key, string $via, string $tool, ?int $routerId, string $summary, bool $ok): void {
    try {
        db_retry(function () use ($user, $key, $via, $tool, $routerId, $summary, $ok) {
            $pdo = claude_db();
            $pdo->prepare('INSERT INTO audit_log (user_id, key_id, via, tool, router_id, summary, ok, ts, ip) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
                ->execute([$user['id'], $key['id'] ?? null, $via, $tool, $routerId, mb_substr($summary, 0, 300), $ok ? 1 : 0, time(), client_ip()]);
            if (random_int(1, 200) === 1) $pdo->prepare('DELETE FROM audit_log WHERE ts < ?')->execute([time() - 90 * 86400]);
        });
    } catch (Throwable $e) { /* the log never stops the call it describes */ }
}

// ---- the shared actions (MCP tools and package bridge calls) ------------------------------------------------------

function bt_router(array $user, ?array $key, $rid, bool $change): array {
    $rid = (int) $rid;
    $r = $rid ? router_for($user, $rid) : null;
    if (!$r || ($key && $key['router_ids'] !== null && !in_array($rid, $key['router_ids'], true))) bt_err('No router ' . $rid . ' on this account (or this key may not use it). list_routers shows the ids.');
    if ($change && ($r['access'] ?? 'owner') === 'view') bt_err($r['name'] . ' is shared with this account as "can view": nothing can be changed on it.');
    return $r;
}

function bt_decode(?array $res, string $what) {
    if ($res === null) bt_err('The router is offline, or its tunnel to the website is not connected.');
    [$code, $ctype, $payload] = $res;
    if (strlen($payload) > 400000) bt_err('The router answered with too much data for ' . $what . '.');
    $j = json_decode($payload, true);
    if (!is_array($j)) bt_err('The router gave an unexpected answer for ' . $what . ' (HTTP ' . $code . ').');
    return $j;
}

function bt_mac(string $m): string {
    $m = strtolower(trim($m));
    if (!preg_match('/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/', $m)) bt_err('A device is named by its MAC address, like aa:bb:cc:dd:ee:ff.');
    return $m;
}

// $limitRoutes: a package that listed "routes" in its manifest may use only those.
function bt_call(array $user, ?array $key, string $call, array $a, ?array $limitRoutes = null) {
    switch ($call) {
        case 'routers': {
            ck_need($key, 'routers:read');
            $locs = [];
            $lq = db()->prepare('SELECT DISTINCT l.id, l.name FROM locations l JOIN routers r ON r.location_id = l.id
                                 JOIN user_routers ur ON ur.router_id = r.id WHERE ur.user_id = ?');
            $lq->execute([$user['id']]);
            foreach ($lq->fetchAll() as $l) $locs[(int) $l['id']] = $l['name'];
            $out = [];
            foreach (routers_of($user) as $r) {
                if ($key && $key['router_ids'] !== null && !in_array((int) $r['id'], $key['router_ids'], true)) continue;
                $s = $r['last_state'] ? (json_decode($r['last_state'], true) ?: []) : [];
                $caps = $r['caps_json'] ? (json_decode($r['caps_json'], true) ?: []) : [];
                $out[] = ['id' => (int) $r['id'], 'name' => $r['name'], 'access' => $r['access'] ?? 'owner',
                          'place' => $r['location_id'] ? ($locs[(int) $r['location_id']] ?? null) : null,
                          'role_in_place' => in_array($r['role'], ['main', 'branch'], true) ? $r['role'] : null,
                          'online' => $r['last_seen'] && (int) $r['last_seen'] > time() - 300, 'last_seen' => $r['last_seen'] ? (int) $r['last_seen'] : null,
                          'internet' => $s['internet'] ?? null, 'active_line' => ($s['active_label'] ?? '') !== '' ? $s['active_label'] : (($s['active_isp'] ?? '') !== '' ? $s['active_isp'] : ($s['active_wan'] ?? null)),
                          'devices' => $s['devices_total'] ?? null, 'location' => $s['location'] ?? null, 'software' => $caps['software'] ?? null];
            }
            return ['routers' => $out];
        }
        case 'status': {
            ck_need($key, 'routers:read');
            $r = bt_router($user, $key, $a['router'] ?? 0, false);
            $res = router_call($r, '/site', 'GET', '', null, 15);
            if ($res && $res[0] === 200 && is_array($j = json_decode($res[2], true))) return ['live' => true, 'site' => $j];
            return ['live' => false, 'note' => 'The router did not answer; this is what it last reported.',
                    'last_seen' => $r['last_seen'] ? (int) $r['last_seen'] : null, 'site' => $r['last_state'] ? json_decode($r['last_state'], true) : null];
        }
        case 'routerGet': {
            ck_need($key, 'routers:read');
            $route = (string) ($a['route'] ?? '');
            if (!in_array($route, RT_GET, true)) bt_err('Route ' . $route . ' cannot be read this way. Readable: ' . implode(' ', RT_GET));
            if ($limitRoutes !== null && !in_array($route, $limitRoutes, true)) bt_err('This package did not list ' . $route . ' in its manifest.');
            $r = bt_router($user, $key, $a['router'] ?? 0, false);
            return bt_decode(router_call($r, $route, 'GET', clean_query((string) ($a['query'] ?? '')), null, 30), $route);
        }
        case 'routerSet': {
            $route = (string) ($a['route'] ?? '');
            $device = in_array($route, RT_SET_DEVICE, true);
            if (!$device && !in_array($route, RT_SET, true)) bt_err('Route ' . $route . ' cannot be changed this way. Allowed: ' . implode(' ', array_merge(RT_SET_DEVICE, RT_SET)));
            if ($limitRoutes !== null && !in_array($route, $limitRoutes, true)) bt_err('This package did not list ' . $route . ' in its manifest.');
            if ($key && !($device && in_array('devices:write', $key['scopes'], true))) ck_need($key, 'routers:write');
            $r = bt_router($user, $key, $a['router'] ?? 0, true);
            if (function_exists('caps_gate') && ($refuse = caps_gate($r, $route))) return $refuse;
            $body = is_array($a['body'] ?? null) ? $a['body'] : [];
            return bt_decode(router_call($r, $route, 'POST', '', $body, 60), $route);
        }
        case 'devices': {
            ck_need($key, 'devices:read');
            $r = bt_router($user, $key, $a['router'] ?? 0, false);
            $all = !empty($a['all']);
            $st = db()->prepare('SELECT mac, ip, host, name, wifi, seen FROM devices_now WHERE router_id = ?' . ($all ? '' : ' AND seen > ?') . ' ORDER BY seen DESC LIMIT 500');
            $st->execute($all ? [(int) $r['id']] : [(int) $r['id'], time() - 300]);
            $devs = array_map(function ($d) { return ['mac' => $d['mac'], 'ip' => $d['ip'], 'name' => $d['name'] ?: null, 'host' => $d['host'] ?: null,
                                                      'link' => $d['wifi'] ? 'wifi' : 'cable', 'connected_now' => (int) $d['seen'] > time() - 300,
                                                      'seen' => (int) $d['seen']]; }, $st->fetchAll());
            return ['router' => (int) $r['id'], 'devices' => $devs, 'note' => 'Devices the router reported (about once a minute). Add all=true for ones not connected now.'];
        }
        case 'deviceUpdate': {
            if ($key && !in_array('devices:write', $key['scopes'], true)) ck_need($key, 'routers:write');
            $r = bt_router($user, $key, $a['router'] ?? 0, true);
            $mac = bt_mac((string) ($a['mac'] ?? ''));
            $c = is_array($a['change'] ?? null) ? $a['change'] : [];
            $done = [];
            if (isset($c['name'])) {           // the name lives in the sign-in list (it also lets the device through sign-in)
                $nm = trim((string) $c['name']); if ($nm === '' || mb_strlen($nm) > 40) bt_err('A device name is 1 to 40 characters.');
                $done['name'] = bt_decode(router_call($r, '/guests/allow', 'POST', '', ['mac' => $mac, 'name' => $nm], 30), 'rename');
            }
            if (array_key_exists('limit', $c)) {
                $l = $c['limit'];
                $body = $l === null || $l === false ? ['mac' => $mac, 'enabled' => '0']
                      : ['mac' => $mac, 'enabled' => '1', 'down_mbit' => (string) (float) ($l['down_mbit'] ?? 0), 'up_mbit' => (string) (float) ($l['up_mbit'] ?? 0),
                         'name' => (string) ($c['name'] ?? '')];
                $done['limit'] = bt_decode(router_call($r, '/devices/limit', 'POST', '', $body, 30), 'limit');
            }
            if (array_key_exists('pause', $c)) {
                $done['pause'] = bt_decode(router_call($r, '/pause/toggle', 'POST', '', ['owner' => $mac, 'on' => $c['pause'] ? '1' : '0'], 30), 'pause');
            }
            if (!empty($c['sign_out'])) {
                $done['sign_out'] = bt_decode(router_call($r, '/guests/remove', 'POST', '', ['mac' => $mac], 30), 'sign out');
            }
            if (!$done) bt_err('Say what to change: name, limit {down_mbit, up_mbit} or null, pause true/false, sign_out true.');
            return ['router' => (int) $r['id'], 'mac' => $mac, 'results' => $done];
        }
        case 'activity': {
            ck_need($key, 'devices:read');
            $r = bt_router($user, $key, $a['router'] ?? 0, false);
            $days = max(1, min(KEEP_DAYS, (int) ($a['days'] ?? 1)));
            $sql = 'SELECT ts, mac, ip, name, domain, app, blocked FROM visits WHERE router_id = ? AND ts >= ?';
            $args = [(int) $r['id'], time() - $days * 86400];
            if (!empty($a['mac'])) { $sql .= ' AND mac = ?'; $args[] = bt_mac((string) $a['mac']); }
            $st = act_db()->prepare($sql . ' ORDER BY ts DESC LIMIT 400'); $st->execute($args);
            $visits = $st->fetchAll();
            $tq = act_db()->prepare('SELECT app, COUNT(*) n, COUNT(DISTINCT mac) devices FROM visits WHERE router_id = ? AND ts >= ? AND blocked = 0' . (!empty($a['mac']) ? ' AND mac = ?' : '') . ' GROUP BY app ORDER BY n DESC LIMIT 20');
            $tq->execute($args);
            return ['router' => (int) $r['id'], 'days' => $days, 'top_apps' => $tq->fetchAll(), 'recent_visits' => $visits];
        }
        case 'events': {
            ck_need($key, 'routers:read');
            $r = bt_router($user, $key, $a['router'] ?? 0, false);
            $limit = max(1, min(500, (int) ($a['limit'] ?? 100)));
            $st = act_db()->prepare('SELECT ts, kind, sev, msg FROM events WHERE router_id = ? ORDER BY ts DESC LIMIT ' . $limit);
            $st->execute([(int) $r['id']]);
            return ['router' => (int) $r['id'], 'events' => $st->fetchAll()];
        }
    }
    bt_err('Unknown call ' . $call . '.');
}

// ---- packages ---------------------------------------------------------------------------------------------------

function pkg_row(array $user, string $name): ?array {
    $st = claude_db()->prepare('SELECT * FROM packages WHERE user_id = ? AND name = ?');
    $st->execute([$user['id'], $name]);
    return one($st) ?: null;
}

function pkg_versions(int $pid): array {
    $st = claude_db()->prepare('SELECT version, size, created, note, manifest FROM package_versions WHERE package_id = ? ORDER BY version DESC');
    $st->execute([$pid]);
    return array_map(function ($v) {
        $m = json_decode($v['manifest'], true) ?: [];
        return ['version' => (int) $v['version'], 'size' => (int) $v['size'], 'created' => (int) $v['created'], 'note' => $v['note'],
                'slots' => $m['slots'] ?? [], 'calls' => $m['calls'] ?? []];
    }, $st->fetchAll());
}

function pkg_version(int $pid, int $v): ?array {
    $st = claude_db()->prepare('SELECT * FROM package_versions WHERE package_id = ? AND version = ?');
    $st->execute([$pid, $v]);
    $r = one($st);
    if (!$r) return null;
    $r['manifest'] = json_decode($r['manifest'], true) ?: [];
    $r['files'] = json_decode($r['files'], true) ?: [];
    return $r;
}

// Checks a manifest + files; returns the cleaned manifest. Throws BtError with what is wrong.
function pkg_check(array $m, array $files): array {
    $name = (string) ($m['name'] ?? '');
    if (!preg_match('/^[a-z0-9][a-z0-9-]{1,39}$/', $name)) bt_err('manifest.name: 2 to 40 lowercase letters, digits and dashes, e.g. "pause-hour".');
    $title = trim((string) ($m['title'] ?? ''));
    if ($title === '' || mb_strlen($title) > 60) bt_err('manifest.title: 1 to 60 characters, shown to people.');
    if (count($files) > PKG_MAX_FILES) bt_err('At most ' . PKG_MAX_FILES . ' files.');
    $size = 0;
    foreach ($files as $path => $text) {
        if (!is_string($path) || !preg_match('#^[A-Za-z0-9_-][A-Za-z0-9_./-]{0,80}$#', $path) || strpos($path, '..') !== false || $path === '_baytaar.js')
            bt_err('File name not allowed: ' . $path . ' (letters, digits, - _ . / only; _baytaar.js is provided by the site).');
        $ext = strtolower(pathinfo($path, PATHINFO_EXTENSION));
        if (!isset(PKG_EXT[$ext])) bt_err('File type not allowed: ' . $path . ' (html, css, js, json, svg, txt).');
        if (!is_string($text)) bt_err('Each file is text: ' . $path);
        $size += strlen($text);
    }
    if ($size > PKG_MAX_BYTES) bt_err('The package is ' . round($size / 1024) . ' KB; at most ' . (PKG_MAX_BYTES / 1024) . ' KB.');
    $slots = [];
    foreach ((array) ($m['slots'] ?? []) as $s) {
        $slot = (string) ($s['slot'] ?? '');
        if (!in_array($slot, PKG_SLOTS, true)) bt_err('slot must be one of: ' . implode(', ', PKG_SLOTS));
        $entry = (string) ($s['entry'] ?? 'index.html');
        if (!isset($files[$entry]) || strtolower(pathinfo($entry, PATHINFO_EXTENSION)) !== 'html') bt_err('slot ' . $slot . ': entry ' . $entry . ' must be one of the package html files.');
        $label = trim((string) ($s['label'] ?? $title));
        if (mb_strlen($label) > 30) bt_err('slot ' . $slot . ': label at most 30 characters.');
        $h = (int) ($s['height'] ?? ($slot === 'page' ? 600 : 160));
        $slots[] = ['slot' => $slot, 'entry' => $entry, 'label' => $label, 'height' => max(40, min(1600, $h))];
    }
    if (!$slots) bt_err('manifest.slots: at least one, e.g. [{"slot":"dashboard.tile","entry":"index.html"}].');
    $calls = array_values(array_unique(array_map('strval', (array) ($m['calls'] ?? []))));
    foreach ($calls as $c) if (!in_array($c, PKG_CALLS, true)) bt_err('calls: unknown "' . $c . '". Known: ' . implode(', ', PKG_CALLS));
    $out = ['name' => $name, 'title' => $title, 'slots' => $slots, 'calls' => $calls, 'description' => mb_substr((string) ($m['description'] ?? ''), 0, 300)];
    if (isset($m['routes'])) {
        $routes = array_values(array_unique(array_map('strval', (array) $m['routes'])));
        foreach ($routes as $r) if (!in_array($r, array_merge(RT_GET, RT_SET, RT_SET_DEVICE), true)) bt_err('routes: ' . $r . ' is not an allowed router route.');
        $out['routes'] = $routes;
    }
    return $out;
}

function pkg_save(array $user, array $manifest, array $files, string $note): array {
    $m = pkg_check($manifest, $files);
    $pdo = claude_db();
    $p = pkg_row($user, $m['name']);
    if (!$p) {
        $c = $pdo->prepare('SELECT COUNT(*) FROM packages WHERE user_id = ?'); $c->execute([$user['id']]);
        $n = (int) $c->fetchColumn(); $c->closeCursor();
        if ($n >= PKG_MAX_PER_USER) bt_err('This account has ' . PKG_MAX_PER_USER . ' packages. Delete one first.');
    }
    $size = array_sum(array_map('strlen', $files));
    $ver = 0;
    db_retry(function () use ($pdo, $user, $m, $files, $note, $size, &$p, &$ver) {
        if (!$p) {
            $pdo->prepare('INSERT INTO packages (user_id, name, title, token, created, updated) VALUES (?, ?, ?, ?, ?, ?)')
                ->execute([$user['id'], $m['name'], $m['title'], bin2hex(random_bytes(16)), time(), time()]);
            $p = ['id' => (int) $pdo->lastInsertId(), 'live_version' => null];
        }
        $q = $pdo->prepare('SELECT COALESCE(MAX(version), 0) FROM package_versions WHERE package_id = ?'); $q->execute([$p['id']]);
        $ver = (int) $q->fetchColumn() + 1; $q->closeCursor();
        $pdo->prepare('INSERT INTO package_versions (package_id, version, manifest, files, size, created, note) VALUES (?, ?, ?, ?, ?, ?, ?)')
            ->execute([$p['id'], $ver, json_encode($m), json_encode($files, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE), $size, time(), mb_substr($note, 0, 200)]);
        $pdo->prepare('UPDATE packages SET title = ?, updated = ? WHERE id = ?')->execute([$m['title'], time(), $p['id']]);
        // keep the newest versions and whatever is live
        $pdo->prepare('DELETE FROM package_versions WHERE package_id = ? AND version <= ? AND version != COALESCE((SELECT live_version FROM packages WHERE id = ?), -1)')
            ->execute([$p['id'], $ver - PKG_MAX_VERSIONS, $p['id']]);
    });
    return ['name' => $m['name'], 'version' => $ver, 'live_version' => $p['live_version'] !== null ? (int) $p['live_version'] : null, 'size' => $size,
            'note' => 'Saved as a draft. It is not shown to anyone until it is published (publish_package, or the owner on the website).'];
}

function pkg_publish(array $user, string $name, int $version): array {
    $p = pkg_row($user, $name);
    if (!$p) bt_err('No package "' . $name . '" on this account.');
    if (!pkg_version((int) $p['id'], $version)) bt_err('Package "' . $name . '" has no version ' . $version . '.');
    db_retry(function () use ($p, $version) {
        claude_db()->prepare('UPDATE packages SET live_version = ?, enabled = 1, updated = ? WHERE id = ?')->execute([$version, time(), $p['id']]);
    });
    return ['name' => $name, 'live_version' => $version];
}

function pkg_list(array $user): array {
    $st = claude_db()->prepare('SELECT * FROM packages WHERE user_id = ? ORDER BY updated DESC');
    $st->execute([$user['id']]);
    $out = [];
    foreach ($st->fetchAll() as $p) {
        $live = $p['live_version'] !== null ? pkg_version((int) $p['id'], (int) $p['live_version']) : null;
        $out[] = ['id' => (int) $p['id'], 'name' => $p['name'], 'title' => $p['title'], 'enabled' => (bool) $p['enabled'],
                  'share_with_shared' => (bool) $p['share_with_shared'], 'live_version' => $p['live_version'] !== null ? (int) $p['live_version'] : null,
                  'slots' => $live ? $live['manifest']['slots'] : [], 'calls' => $live ? $live['manifest']['calls'] : [],
                  'versions' => pkg_versions((int) $p['id']), 'token' => $p['token'], 'updated' => (int) $p['updated']];
    }
    return $out;
}

// Packages the viewer's page shows: their own (enabled, published) and, when the owner allowed it, the packages of the
// owners of routers shared with them.
function pkg_active(array $user): array {
    $st = claude_db()->prepare("SELECT p.*, (p.user_id = ?) AS mine FROM packages p WHERE p.enabled = 1 AND p.live_version IS NOT NULL AND
        (p.user_id = ? OR (p.share_with_shared = 1 AND p.user_id IN (SELECT o.user_id FROM user_routers o JOIN user_routers me ON me.router_id = o.router_id
                                                                    WHERE o.role = 'owner' AND me.user_id = ? AND me.role != 'owner')))
        ORDER BY p.id");
    $st->execute([$user['id'], $user['id'], $user['id']]);
    $out = [];
    foreach ($st->fetchAll() as $p) {
        $v = pkg_version((int) $p['id'], (int) $p['live_version']);
        if (!$v) continue;
        $out[] = ['id' => (int) $p['id'], 'name' => $p['name'], 'title' => $p['title'], 'mine' => (bool) $p['mine'], 'version' => (int) $p['live_version'],
                  'base' => 'pkg.php/' . $p['token'] . '/' . (int) $p['live_version'] . '/', 'slots' => $v['manifest']['slots'], 'calls' => $v['manifest']['calls']];
    }
    return $out;
}

// A bridge call from a package frame, as the signed-in viewer.
function pkg_bridge(array $user, int $pid, int $version, string $call, array $args) {
    $st = claude_db()->prepare('SELECT * FROM packages WHERE id = ?'); $st->execute([$pid]);
    $p = one($st);
    if (!$p) bt_err('No such package.');
    $visible = false;
    foreach (pkg_active($user) as $a) if ($a['id'] === $pid && $a['version'] === $version) $visible = true;
    $preview = (int) $p['user_id'] === (int) $user['id'];         // the owner may try a draft version
    if (!$visible && !$preview) bt_err('This package is not switched on for this account.');
    $v = pkg_version($pid, $version);
    if (!$v) bt_err('No such package version.');
    $m = $v['manifest'];
    if (!in_array($call, $m['calls'], true)) bt_err('This package did not declare "' . $call . '" in its manifest.');
    if ($call === 'store.get' || $call === 'store.set') {
        $k = (string) ($args['key'] ?? '');
        if (!preg_match('/^[A-Za-z0-9_.:-]{1,64}$/', $k)) bt_err('store keys: 1 to 64 letters, digits, _ . : -');
        $pdo = claude_db();
        if ($call === 'store.get') {
            $q = $pdo->prepare('SELECT v FROM package_store WHERE package_id = ? AND user_id = ? AND k = ?'); $q->execute([$pid, $user['id'], $k]);
            $row = one($q);
            return ['key' => $k, 'value' => $row ? json_decode($row['v'], true) : null];
        }
        $val = json_encode($args['value'] ?? null);
        $q = $pdo->prepare('SELECT COALESCE(SUM(LENGTH(v)), 0) FROM package_store WHERE package_id = ? AND user_id = ? AND k != ?'); $q->execute([$pid, $user['id'], $k]);
        $used = (int) $q->fetchColumn(); $q->closeCursor();
        if ($used + strlen($val) > PKG_STORE_MAX) bt_err('The package store is full (' . (PKG_STORE_MAX / 1024) . ' KB per package).');
        db_retry(function () use ($pdo, $pid, $user, $k, $val) {
            $pdo->prepare('INSERT INTO package_store (package_id, user_id, k, v, updated) VALUES (?, ?, ?, ?, ?)
                           ON CONFLICT (package_id, user_id, k) DO UPDATE SET v = excluded.v, updated = excluded.updated')->execute([$pid, $user['id'], $k, $val, time()]);
        });
        return ['key' => $k, 'saved' => true];
    }
    $res = bt_call($user, null, $call, $args, $m['routes'] ?? null);
    if (in_array($call, ['routerSet', 'deviceUpdate'], true)) {
        audit($user, null, 'package:' . $p['name'], $call, isset($args['router']) ? (int) $args['router'] : null,
              ($args['route'] ?? '') . ' ' . ($args['mac'] ?? ''), empty($res['ok']) ? !isset($res['error']) : true);
    }
    return $res;
}
