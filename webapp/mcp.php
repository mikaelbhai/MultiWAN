<?php
// The MCP endpoint for Claude: one account, through a "Claude connection" key (bc_...), never more.
//
//   POST mcp.php   JSON-RPC 2.0 (MCP over Streamable HTTP, JSON answers)
//   Authorization: Bearer bc_...      (or X-Baytaar-Key: bc_... where a server drops Authorization)
//
// Connect from Claude Code:
//   claude mcp add --transport http baytaar https://<site>/mcp.php --header "Authorization: Bearer bc_..."
//
// Every tool goes through bt_call() / the package functions in portal/claude_lib.php: the account's own routers only,
// its roles, the key's scopes and routers, allow-listed router routes, rate limits, and one audit_log row per call.
require __DIR__ . '/../portal/lib.php';
require __DIR__ . '/../portal/activity_lib.php';
require __DIR__ . '/../portal/caps_lib.php';
require __DIR__ . '/../portal/claude_lib.php';

const MCP_VERSIONS = ['2025-06-18', '2025-03-26', '2024-11-05'];

function rpc_out(int $http, $payload): void {
    http_response_code($http);
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    header('X-Content-Type-Options: nosniff');
    echo json_encode($payload, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    exit;
}
function rpc_error($id, int $code, string $msg): array { return ['jsonrpc' => '2.0', 'id' => $id, 'error' => ['code' => $code, 'message' => $msg]]; }

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
if ($method === 'GET' || $method === 'DELETE') { header('Allow: POST'); http_response_code(405); exit; }
if ($method !== 'POST') rpc_out(405, rpc_error(null, -32600, 'POST only.'));
$https = (($_SERVER['HTTPS'] ?? '') !== '' && ($_SERVER['HTTPS'] ?? '') !== 'off') || ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https';
if (!$https) rpc_out(400, rpc_error(null, -32600, 'Use https.'));

$auth = ck_auth();
if (!$auth) {
    header('WWW-Authenticate: Bearer realm="baytaar"');
    rpc_out(401, rpc_error(null, -32001, 'Missing, expired or revoked key. Make one on the website: Claude connections.'));
}
[$user, $key] = $auth;

$raw = file_get_contents('php://input', false, null, 0, 700001);
if ($raw === false || strlen($raw) > 700000) rpc_out(413, rpc_error(null, -32600, 'Request too large.'));
$req = json_decode($raw, true);
if (!is_array($req)) rpc_out(400, rpc_error(null, -32700, 'Parse error.'));

// ---- tools ------------------------------------------------------------------------------------------------------
function T(string $name, string $desc, array $props = [], array $required = [], array $extra = []): array {
    return array_merge(['name' => $name, 'description' => $desc,
                        'inputSchema' => ['type' => 'object', 'properties' => $props ?: new stdClass(), 'required' => $required, 'additionalProperties' => false]], $extra);
}
$R = ['type' => 'integer', 'description' => 'Router id (from list_routers).'];
$MAC = ['type' => 'string', 'description' => 'Device MAC address, aa:bb:cc:dd:ee:ff.'];
$RO = ['annotations' => ['readOnlyHint' => true]];
$TOOLS = [
    'list_routers'   => [T('list_routers', 'Routers of this account (and places): id, name, access (owner / manage / view), online, internet, active line, device count, software.', [], [], $RO), 'routers:read'],
    'router_status'  => [T('router_status', 'Live status of one router: every internet line, which is active, speeds, devices. Falls back to its last report when offline.', ['router' => $R], ['router'], $RO), 'routers:read'],
    'router_get'     => [T('router_get', 'Read one route of the router API (GET). Allowed routes: ' . implode(' ', RT_GET), ['router' => $R, 'route' => ['type' => 'string', 'enum' => RT_GET], 'query' => ['type' => 'string', 'description' => 'Optional query string, e.g. mac=aa:bb:...']], ['router', 'route'], $RO), 'routers:read'],
    'router_set'     => [T('router_set', 'Change a router setting through the router API (POST), with the same JSON body the website sends. Device routes (' . implode(' ', RT_SET_DEVICE) . ') need devices:write; the rest (' . implode(' ', RT_SET) . ') need routers:write. "Can view" routers refuse every change.', ['router' => $R, 'route' => ['type' => 'string', 'enum' => array_merge(RT_SET_DEVICE, RT_SET)], 'body' => ['type' => 'object']], ['router', 'route'], ['annotations' => ['destructiveHint' => true]]), 'routers:write'],
    'list_devices'   => [T('list_devices', 'Devices a router reported: MAC, IP, name, Wi-Fi or cable, connected now. all=true includes ones not connected now.', ['router' => $R, 'all' => ['type' => 'boolean']], ['router'], $RO), 'devices:read'],
    'device_update'  => [T('device_update', 'Change one device: name (kept in the sign-in list, which also lets it through sign-in), limit {down_mbit, up_mbit} or null to remove it, pause true/false, sign_out true.', ['router' => $R, 'mac' => $MAC, 'change' => ['type' => 'object', 'properties' => ['name' => ['type' => 'string'], 'limit' => ['type' => ['object', 'null']], 'pause' => ['type' => 'boolean'], 'sign_out' => ['type' => 'boolean']]]], ['router', 'mac', 'change']), 'devices:write'],
    'activity'       => [T('activity', 'Sites and apps used on a router over 1 to 90 days, newest first; optionally one device.', ['router' => $R, 'days' => ['type' => 'integer', 'minimum' => 1, 'maximum' => 90], 'mac' => $MAC], ['router'], $RO), 'devices:read'],
    'events'         => [T('events', "The router's event log (outages, cables, forced lines, alerts), newest first.", ['router' => $R, 'limit' => ['type' => 'integer', 'minimum' => 1, 'maximum' => 500]], ['router'], $RO), 'routers:read'],
    'list_packages'  => [T('list_packages', "This account's packages: name, title, live version, versions, slots, calls, on/off.", [], [], $RO), 'packages:write'],
    'get_package'    => [T('get_package', 'One package version: its manifest and every file. Without version: the newest.', ['name' => ['type' => 'string'], 'version' => ['type' => 'integer']], ['name'], $RO), 'packages:write'],
    'save_package'   => [T('save_package', 'Save a NEW DRAFT version of a package (creates the package the first time). manifest = {name, title, description?, slots:[{slot, entry, label?, height?}], calls:[...], routes?:[...]}; files = {"index.html": "...", ...} (html css js json svg txt, 256 KB in all). Pages load the bridge with <script src="_baytaar.js"></script>; see ui_slots. Not shown to anyone until published.', ['manifest' => ['type' => 'object'], 'files' => ['type' => 'object'], 'note' => ['type' => 'string']], ['manifest', 'files']), 'packages:write'],
    'publish_package'=> [T('publish_package', 'Make a saved version of a package live (and switch it on). Ask the owner first.', ['name' => ['type' => 'string'], 'version' => ['type' => 'integer']], ['name', 'version']), 'packages:write'],
    'rollback_package'=> [T('rollback_package', 'Go back to an earlier version of a package (makes that version live).', ['name' => ['type' => 'string'], 'version' => ['type' => 'integer']], ['name', 'version']), 'packages:write'],
    'ui_slots'       => [T('ui_slots', 'Where packages can appear on the website, and the bridge calls a package page may use (window.baytaar from _baytaar.js).', [], [], $RO), null],
    'audit_log'      => [T('audit_log', 'What this key has done, newest first.', ['limit' => ['type' => 'integer', 'minimum' => 1, 'maximum' => 200]], [], $RO), null],
];

function ui_slots(): array {
    return ['slots' => [
            ['slot' => 'dashboard.tile', 'where' => 'a card on the main page, above the routers', 'context' => 'none'],
            ['slot' => 'router.card', 'where' => 'a section under the selected router', 'context' => 'router {id, name}'],
            ['slot' => 'device.action', 'where' => 'a button on each device row (Data use by device); opens the entry page in a dialog', 'context' => 'router {id, name}, device {mac, name, ip}'],
            ['slot' => 'page', 'where' => 'a full screen of its own, opened from the tools bar or #pkg=<name>', 'context' => 'none'],
        ],
        'bridge' => ['include' => '<script src="_baytaar.js"></script>',
            'api' => ['baytaar.ready(fn(context))', 'baytaar.routers()', 'baytaar.status(router)', 'baytaar.devices(router, all?)',
                      'baytaar.routerGet(router, route, query?)', 'baytaar.routerSet(router, route, body)', 'baytaar.deviceUpdate(router, mac, change)',
                      'baytaar.activity(router, days?, mac?)', 'baytaar.events(router, limit?)', 'baytaar.store.get(key)', 'baytaar.store.set(key, value)',
                      'baytaar.toast(text)', 'baytaar.confirm(title, text) -> true/false', 'baytaar.resize(height)'],
            'calls_names' => PKG_CALLS,
            'rules' => 'Each call used must be listed in manifest.calls (toast, confirm, resize are always allowed). The page runs in a sandboxed frame: no network, no cookies; everything goes through the bridge, as the person viewing, with their access. routerGet/routerSet take the same routes as router_get/router_set; manifest.routes narrows them further.'],
        'limits' => ['size' => PKG_MAX_BYTES, 'files' => PKG_MAX_FILES, 'store_bytes' => PKG_STORE_MAX]];
}

function run_tool(array $user, array $key, string $name, array $a) {
    switch ($name) {
        case 'list_routers':  return bt_call($user, $key, 'routers', $a);
        case 'router_status': return bt_call($user, $key, 'status', $a);
        case 'router_get':    return bt_call($user, $key, 'routerGet', $a);
        case 'router_set':    return bt_call($user, $key, 'routerSet', $a);
        case 'list_devices':  return bt_call($user, $key, 'devices', $a);
        case 'device_update': return bt_call($user, $key, 'deviceUpdate', $a);
        case 'activity':      return bt_call($user, $key, 'activity', $a);
        case 'events':        return bt_call($user, $key, 'events', $a);
        case 'ui_slots':      return ui_slots();
        case 'audit_log': {
            $st = claude_db()->prepare('SELECT ts, tool, router_id, summary, ok FROM audit_log WHERE key_id = ? ORDER BY id DESC LIMIT ' . max(1, min(200, (int) ($a['limit'] ?? 50))));
            $st->execute([$key['id']]);
            return ['entries' => $st->fetchAll()];
        }
        case 'list_packages': return ['packages' => array_map(function ($p) { unset($p['token']); return $p; }, pkg_list($user))];
        case 'get_package': {
            $p = pkg_row($user, (string) ($a['name'] ?? ''));
            if (!$p) bt_err('No package "' . ($a['name'] ?? '') . '" on this account.');
            $vs = pkg_versions((int) $p['id']);
            $v = isset($a['version']) ? (int) $a['version'] : ($vs ? $vs[0]['version'] : 0);
            $row = pkg_version((int) $p['id'], $v);
            if (!$row) bt_err('No such version.');
            return ['name' => $p['name'], 'version' => $v, 'live_version' => $p['live_version'] !== null ? (int) $p['live_version'] : null,
                    'manifest' => $row['manifest'], 'files' => $row['files'], 'note' => $row['note']];
        }
        case 'save_package':
            if (!is_array($a['manifest'] ?? null) || !is_array($a['files'] ?? null)) bt_err('Give manifest (object) and files (object of path: text).');
            return pkg_save($user, $a['manifest'], $a['files'], (string) ($a['note'] ?? ''));
        case 'publish_package':
        case 'rollback_package':
            return pkg_publish($user, (string) ($a['name'] ?? ''), (int) ($a['version'] ?? 0));
    }
    bt_err('Unknown tool ' . $name . '.');
}

function handle(array $m, array $user, array $key, array $TOOLS) {
    $id = $m['id'] ?? null;
    $method = (string) ($m['method'] ?? '');
    $isNote = !array_key_exists('id', $m);
    if (($m['jsonrpc'] ?? '') !== '2.0' || $method === '') return $isNote ? null : rpc_error($id, -32600, 'Invalid request.');
    if ($isNote) return null;                                    // notifications/initialized and friends: nothing to answer
    $p = is_array($m['params'] ?? null) ? $m['params'] : [];
    switch ($method) {
        case 'initialize':
            $v = in_array($p['protocolVersion'] ?? '', MCP_VERSIONS, true) ? $p['protocolVersion'] : MCP_VERSIONS[0];
            return ['jsonrpc' => '2.0', 'id' => $id, 'result' => [
                'protocolVersion' => $v,
                'capabilities' => ['tools' => ['listChanged' => false]],
                'serverInfo' => ['name' => 'baytaar', 'title' => 'Baytaar routers', 'version' => '1.0'],
                'instructions' => 'Baytaar: this key acts as ONE website account (' . preg_replace('/^(.).*(@.*)$/', '$1...$2', $user['email']) . '), only on its routers, only with these scopes: ' . implode(', ', $key['scopes']) .
                    '. Start with list_routers. Ask the person before router_set, device_update or publish_package. Packages are saved as drafts (save_package) and only shown after publish_package; ui_slots explains how to write one.']];
        case 'ping':
            return ['jsonrpc' => '2.0', 'id' => $id, 'result' => new stdClass()];
        case 'tools/list': {
            $list = [];
            foreach ($TOOLS as $t) {
                [$def, $scope] = $t;
                if ($scope === 'routers:write') { if (!array_intersect(['routers:write', 'devices:write'], $key['scopes'])) continue; }
                elseif ($scope !== null && !in_array($scope, $key['scopes'], true)) continue;
                $list[] = $def;
            }
            return ['jsonrpc' => '2.0', 'id' => $id, 'result' => ['tools' => $list]];
        }
        case 'tools/call': {
            $name = (string) ($p['name'] ?? '');
            $args = is_array($p['arguments'] ?? null) ? $p['arguments'] : [];
            if (!isset($TOOLS[$name])) return rpc_error($id, -32602, 'Unknown tool: ' . $name);
            $rid = isset($args['router']) ? (int) $args['router'] : null;
            $change = in_array($name, ['router_set', 'device_update', 'save_package', 'publish_package', 'rollback_package'], true);
            $sum = $name === 'router_set' ? (string) ($args['route'] ?? '') : ($name === 'device_update' ? (string) ($args['mac'] ?? '') . ' ' . implode(',', array_keys((array) ($args['change'] ?? [])))
                 : (in_array($name, ['save_package', 'publish_package', 'rollback_package', 'get_package'], true) ? (string) ($args['name'] ?? ($args['manifest']['name'] ?? '')) . (isset($args['version']) ? ' v' . (int) $args['version'] : '') : ''));
            try {
                if ($TOOLS[$name][1] !== null && $TOOLS[$name][1] !== 'routers:write') ck_need($key, $TOOLS[$name][1]);
                ck_rate($key, $change);
                $data = run_tool($user, $key, $name, $args);
                $ok = !(is_array($data) && array_key_exists('ok', $data) && $data['ok'] === false);
                audit($user, $key, 'mcp', $name, $rid, $sum, $ok);
                return ['jsonrpc' => '2.0', 'id' => $id, 'result' => [
                    'content' => [['type' => 'text', 'text' => json_encode($data, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT)]],
                    'isError' => !$ok]];
            } catch (BtError $e) {
                audit($user, $key, 'mcp', $name, $rid, $sum . ' -> ' . $e->getMessage(), false);
                return ['jsonrpc' => '2.0', 'id' => $id, 'result' => ['content' => [['type' => 'text', 'text' => $e->getMessage()]], 'isError' => true]];
            }
        }
    }
    return rpc_error($id, -32601, 'Method not found: ' . $method);
}

if (array_is_list($req) && $req) {                                  // a batch (older clients)
    $out = [];
    foreach ($req as $m) { if (is_array($m) && ($r = handle($m, $user, $key, $TOOLS)) !== null) $out[] = $r; }
    if (!$out) { http_response_code(202); exit; }
    rpc_out(200, $out);
}
$r = handle($req, $user, $key, $TOOLS);
if ($r === null) { http_response_code(202); exit; }
rpc_out(200, $r);
