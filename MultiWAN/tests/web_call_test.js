// Website dashboard: a request that is still waiting is shared, never sent again (Dec 3 2026: the 10 s refresh sent the
// same 7 requests to a slow router again and again until the website jammed). Run by test_regress.sh with node.
// Usage: node web_call_test.js <webapp/index.html>
var fs = require('fs');
var src = fs.readFileSync(process.argv[2], 'utf8').replace(/\r\n/g, '\n');
function cut(name) {   // the top-level "function name(...) {...}" (ends at the first line that is just "}")
  var i = src.indexOf('\nfunction ' + name + '(');
  if (i < 0) return '';
  var j = src.indexOf('\n}\n', i);
  return src.slice(i, j + 3);
}
var code = 'var inflight = {};\n' + cut('call') + cut('callNow');
if (!cut('call')) { console.log('FAIL website: no function call() found in ' + process.argv[2]); process.exit(0); }
var sent = 0, pending = [];
var fetch = function () { sent++; return new Promise(function (res) { pending.push(res); }); };
var showAuth = function () {};
var window = { AbortController: undefined };
eval(code);
var out = [];
function say(ok, what) { out.push((ok ? 'PASS ' : 'FAIL ') + what); }

var reply = function () { return { status: 200, json: function () { return Promise.resolve({ ok: true }); } }; };
var a = call('api.php/r/8/devices'), b = call('api.php/r/8/devices'), c = call('api.php/r/8/devices');
say(sent === 1, 'website: the same waiting request is sent once, not again on every refresh (sent ' + sent + ')');
call('api.php/r/8/apps');
say(sent === 2, 'website: a different request still goes out');
call('api.php/r/8/x', 'POST', {}); call('api.php/r/8/x', 'POST', {});
say(sent === 4, 'website: changes (POST) are never merged');
pending.forEach(function (r) { r(reply()); });
Promise.all([a, b, c]).then(function () {
  call('api.php/r/8/devices');
  say(sent === 5, 'website: once answered, the next refresh asks again');
  say(/setTimeout\(function \(\) \{ ctl\.abort\(\); \}, \d+\)/.test(code), 'website: every request gives up after a while');
  console.log(out.join('\n'));
});
