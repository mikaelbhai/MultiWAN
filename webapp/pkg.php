<?php
// Package files, for the sandboxed frames the website page makes:   pkg.php/<token>/<version>/<file>
//
// Served with a Content-Security-Policy that SANDBOXES the document itself (even if someone opens the address
// directly, it runs in an opaque origin: no cookies, no access to this site's pages), forbids every network request
// (connect-src 'none': everything goes through the page's bridge), and only loads the package's own files.
// The token is a random 32-hex name per package; without it a package cannot be found. _baytaar.js (the bridge
// helper) is served for every package.
require __DIR__ . '/../portal/lib.php';
require __DIR__ . '/../portal/claude_lib.php';

function pkg_nope(int $code, string $msg): void {
    http_response_code($code);
    header('Content-Type: text/plain; charset=utf-8');
    header('X-Content-Type-Options: nosniff');
    echo $msg;
    exit;
}

$path = $_SERVER['PATH_INFO'] ?? '';
if ($path === '') {
    $uri = strtok($_SERVER['REQUEST_URI'] ?? '', '?');
    $pos = strpos($uri, 'pkg.php');
    $path = $pos === false ? '' : substr($uri, $pos + 7);
}
if (!preg_match('#^/([a-f0-9]{32})/(\d{1,6})/([A-Za-z0-9_./-]{1,90})$#', $path, $m) || strpos($m[3], '..') !== false) pkg_nope(404, 'Not found.');
[$all, $token, $ver, $file] = $m;

header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');
header("Content-Security-Policy: sandbox allow-scripts allow-forms; default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; media-src 'self' data:; connect-src 'none'; form-action 'none'; base-uri 'none'; frame-ancestors 'self'");

if ($file === '_baytaar.js') {
    header('Content-Type: text/javascript; charset=utf-8');
    header('Cache-Control: public, max-age=3600');
    readfile(__DIR__ . '/../portal/pkg_sdk.js');
    exit;
}

$st = claude_db()->prepare('SELECT id FROM packages WHERE token = ?');
$st->execute([$token]);
$p = one($st);
if (!$p) pkg_nope(404, 'Not found.');
$v = pkg_version((int) $p['id'], (int) $ver);
if (!$v || !isset($v['files'][$file]) || !is_string($v['files'][$file])) pkg_nope(404, 'Not found.');
$ext = strtolower(pathinfo($file, PATHINFO_EXTENSION));
if (!isset(PKG_EXT[$ext])) pkg_nope(404, 'Not found.');
header('Content-Type: ' . PKG_EXT[$ext] . '; charset=utf-8');
header('Cache-Control: private, max-age=86400, immutable');       // a version never changes
echo $v['files'][$file];
