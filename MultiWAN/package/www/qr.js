/* qr.js: a small QR code maker for the router panel (no internet needed, no library).
   Byte mode, error correction level L, versions 1 to 5 (one block each): enough for a link of up to about 100
   characters. The structure follows the QR standard (ISO/IEC 18004) as laid out in Nayuki's reference
   implementation; checked module by module against the Python "qrcode" package for every mask.
     qrMatrix(text[, mask]) -> {size, modules: [[bool]]}     qrSvg(text, px) -> '<svg ...>' */
(function () {
  var CAP = [0, 19, 34, 55, 80, 108];          // data codewords, level L, versions 1..5
  var ECC = [0, 7, 10, 15, 20, 26];            // error correction codewords
  var ALIGN = [0, 0, 18, 22, 26, 30];          // the one alignment centre of versions 2..5 (besides 6)

  function utf8(s) { return Array.prototype.map.call(unescape(encodeURIComponent(s)), function (c) { return c.charCodeAt(0); }); }

  // GF(256), x^8 + x^4 + x^3 + x^2 + 1
  function gmul(x, y) {
    var z = 0;
    for (var i = 7; i >= 0; i--) { z = (z << 1) ^ ((z >>> 7) * 0x11D); z ^= ((y >>> i) & 1) * x; }
    return z & 0xFF;
  }
  function rsDivisor(n) {
    var r = []; for (var i = 0; i < n - 1; i++) r.push(0); r.push(1);
    var root = 1;
    for (var i = 0; i < n; i++) {
      for (var j = 0; j < r.length; j++) { r[j] = gmul(r[j], root); if (j + 1 < r.length) r[j] ^= r[j + 1]; }
      root = gmul(root, 0x02);
    }
    return r;
  }
  function rsRemainder(data, div) {
    var r = div.map(function () { return 0; });
    data.forEach(function (b) {
      var f = b ^ r.shift(); r.push(0);
      div.forEach(function (c, i) { r[i] ^= gmul(c, f); });
    });
    return r;
  }

  function encode(bytes) {
    var v = 1; while (v <= 5 && bytes.length + 2 > CAP[v]) v++;
    if (v > 5) throw new Error('Text too long for this QR code');
    var bits = [];
    function put(val, n) { for (var i = n - 1; i >= 0; i--) bits.push((val >>> i) & 1); }
    put(4, 4); put(bytes.length, 8); bytes.forEach(function (b) { put(b, 8); });
    var cap = CAP[v] * 8;
    put(0, Math.min(4, cap - bits.length));
    put(0, (8 - bits.length % 8) % 8);
    for (var p = 0xEC; bits.length < cap; p ^= 0xEC ^ 0x11) put(p, 8);
    var data = [];
    for (var i = 0; i < bits.length; i += 8) { var b = 0; for (var j = 0; j < 8; j++) b = (b << 1) | bits[i + j]; data.push(b); }
    return { version: v, codewords: data.concat(rsRemainder(data, rsDivisor(ECC[v]))) };
  }

  function build(codewords, version, mask) {
    var size = version * 4 + 17, m = [], fn = [];
    for (var y = 0; y < size; y++) { m.push([]); fn.push([]); for (var x = 0; x < size; x++) { m[y].push(false); fn[y].push(false); } }
    function set(x, y, dark) { m[y][x] = dark; fn[y][x] = true; }
    for (var i = 0; i < size; i++) { set(6, i, i % 2 === 0); set(i, 6, i % 2 === 0); }
    [[3, 3], [size - 4, 3], [3, size - 4]].forEach(function (c) {
      for (var dy = -4; dy <= 4; dy++) for (var dx = -4; dx <= 4; dx++) {
        var d = Math.max(Math.abs(dx), Math.abs(dy)), xx = c[0] + dx, yy = c[1] + dy;
        if (xx >= 0 && xx < size && yy >= 0 && yy < size) set(xx, yy, d !== 2 && d !== 4);
      }
    });
    if (version >= 2) {
      var a = ALIGN[version];
      for (var dy = -2; dy <= 2; dy++) for (var dx = -2; dx <= 2; dx++) set(a + dx, a + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
    }
    function formatBits(mk) {
      var data = (1 << 3) | mk, rem = data;               // level L = 01
      for (var i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >>> 9) * 0x537);
      var b = ((data << 10) | rem) ^ 0x5412;
      function bit(i) { return ((b >>> i) & 1) !== 0; }
      for (var i = 0; i <= 5; i++) set(8, i, bit(i));
      set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8));
      for (var i = 9; i < 15; i++) set(14 - i, 8, bit(i));
      for (var i = 0; i < 8; i++) set(size - 1 - i, 8, bit(i));
      for (var i = 8; i < 15; i++) set(8, size - 15 + i, bit(i));
      set(8, size - 8, true);
    }
    formatBits(0);                                          // reserves the format areas
    var k = 0, total = codewords.length * 8;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      for (var vert = 0; vert < size; vert++) for (var j = 0; j < 2; j++) {
        var x = right - j, up = ((right + 1) & 2) === 0, y = up ? size - 1 - vert : vert;
        if (!fn[y][x] && k < total) { m[y][x] = ((codewords[k >>> 3] >>> (7 - (k & 7))) & 1) !== 0; k++; }
      }
    }
    for (var y = 0; y < size; y++) for (var x = 0; x < size; x++) {
      var inv;
      switch (mask) {
        case 0: inv = (x + y) % 2 === 0; break;
        case 1: inv = y % 2 === 0; break;
        case 2: inv = x % 3 === 0; break;
        case 3: inv = (x + y) % 3 === 0; break;
        case 4: inv = (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0; break;
        case 5: inv = x * y % 2 + x * y % 3 === 0; break;
        case 6: inv = (x * y % 2 + x * y % 3) % 2 === 0; break;
        default: inv = ((x + y) % 2 + x * y % 3) % 2 === 0;
      }
      if (!fn[y][x] && inv) m[y][x] = !m[y][x];
    }
    formatBits(mask);
    return { size: size, modules: m };
  }

  // The standard's penalty (lower reads better): runs of 5+, 2x2 blocks, finder-like patterns, dark balance.
  function penalty(q) {
    var n = q.size, m = q.modules, s = 0, dark = 0;
    function line(get) {
      for (var a = 0; a < n; a++) {
        var run = 1;
        for (var b = 1; b <= n; b++) {
          if (b < n && get(a, b) === get(a, b - 1)) run++;
          else { if (run >= 5) s += run - 2; run = 1; }
        }
        for (var b = 0; b + 10 < n + 4; b++) {         // 1011101 with 4 light modules on one side (outside = light)
          var pat = [1, 0, 1, 1, 1, 0, 1], ok1 = true, ok2 = true;
          for (var t = 0; t < 7; t++) { var v = b + t < n ? get(a, b + t) : false; if (v !== !!pat[t]) { ok1 = false; ok2 = false; break; } }
          if (!ok1) continue;
          for (var t = 1; t <= 4; t++) { if (b - t >= 0 && get(a, b - t)) ok1 = false; if (b + 6 + t < n && get(a, b + 6 + t)) ok2 = false; }
          if (ok1 || ok2) s += 40;
        }
      }
    }
    line(function (a, b) { return m[a][b]; });
    line(function (a, b) { return m[b][a]; });
    for (var y = 0; y < n - 1; y++) for (var x = 0; x < n - 1; x++) {
      var c = m[y][x]; if (c === m[y][x + 1] && c === m[y + 1][x] && c === m[y + 1][x + 1]) s += 3;
    }
    for (var y = 0; y < n; y++) for (var x = 0; x < n; x++) if (m[y][x]) dark++;
    s += Math.floor(Math.abs(dark * 20 - n * n * 10) / (n * n)) * 10;
    return s;
  }

  window.qrMatrix = function (text, mask) {
    var e = encode(utf8(String(text)));
    if (mask !== undefined) return build(e.codewords, e.version, mask);
    var best = null, bestS = Infinity;
    for (var mk = 0; mk < 8; mk++) { var q = build(e.codewords, e.version, mk), sc = penalty(q); if (sc < bestS) { best = q; bestS = sc; } }
    return best;
  };
  window.qrSvg = function (text, px) {
    var q = window.qrMatrix(text), n = q.size + 8, d = '';
    for (var y = 0; y < q.size; y++) for (var x = 0; x < q.size; x++) if (q.modules[y][x]) d += 'M' + (x + 4) + ' ' + (y + 4) + 'h1v1h-1z';
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + n + ' ' + n + '" width="' + (px || 220) + '" height="' + (px || 220) +
      '" shape-rendering="crispEdges" role="img" aria-label="QR code"><rect width="' + n + '" height="' + n + '" fill="#fff"/><path d="' + d + '" fill="#000"/></svg>';
  };
})();
