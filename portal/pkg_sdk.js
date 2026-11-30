/* _baytaar.js: the bridge between a package page (in its sandboxed frame) and the Baytaar website page around it.
   The frame has no network and no cookies; every call goes to the parent page by postMessage, which checks it
   against the package's manifest and runs it as the person viewing, with their access.

     <script src="_baytaar.js"></script>
     baytaar.ready(function (ctx) { ... ctx.slot, ctx.router, ctx.device, ctx.package ... });
     baytaar.devices(ctx.router.id).then(function (r) { ... });                                                  */
(function () {
  var n = 0, wait = {}, ctx = null, cbs = [], host = window.parent;
  function send(m) { try { host.postMessage(m, '*'); } catch (e) {} }
  function report(x) { send({ type: 'baytaar:error', message: String((x && (x.message || x.reason)) || x).slice(0, 300) }); }
  window.addEventListener('message', function (e) {
    if (e.source !== host) return;
    var m = e.data || {};
    if (m.type === 'baytaar:init') {
      ctx = m.context || {};
      cbs.splice(0).forEach(function (f) { try { f(ctx); } catch (x) { report(x); } });
    } else if (m.type === 'baytaar:result' && wait[m.id]) {
      var w = wait[m.id]; delete wait[m.id];
      if (m.ok) w[0](m.result); else w[1](new Error(m.error || 'The call failed.'));
    }
  });
  window.addEventListener('error', function (e) { report(e.message || 'error'); });
  window.addEventListener('unhandledrejection', function (e) { report(e.reason); });
  function call(name, args) {
    return new Promise(function (res, rej) { var id = ++n; wait[id] = [res, rej]; send({ type: 'baytaar:call', id: id, call: name, args: args || {} }); });
  }
  window.baytaar = {
    ready: function (f) { if (ctx) f(ctx); else cbs.push(f); },
    context: function () { return ctx; },
    call: call,
    routers: function () { return call('routers'); },
    status: function (r) { return call('status', { router: r }); },
    devices: function (r, all) { return call('devices', { router: r, all: !!all }); },
    routerGet: function (r, route, query) { return call('routerGet', { router: r, route: route, query: query || '' }); },
    routerSet: function (r, route, body) { return call('routerSet', { router: r, route: route, body: body || {} }); },
    deviceUpdate: function (r, mac, change) { return call('deviceUpdate', { router: r, mac: mac, change: change || {} }); },
    activity: function (r, days, mac) { return call('activity', { router: r, days: days || 1, mac: mac || '' }); },
    events: function (r, limit) { return call('events', { router: r, limit: limit || 100 }); },
    store: { get: function (k) { return call('store.get', { key: k }).then(function (x) { return x.value; }); },
             set: function (k, v) { return call('store.set', { key: k, value: v }); } },
    toast: function (t) { return call('toast', { text: String(t) }); },
    confirm: function (t, x) { return call('confirm', { title: String(t), text: String(x || '') }); },
    resize: function (h) { return call('resize', { height: h }); }
  };
  function hello() { send({ type: 'baytaar:ready' }); }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', hello); else hello();
  // keep the frame as tall as its content
  var last = 0;
  function fit() { var h = Math.ceil(document.documentElement.scrollHeight); if (Math.abs(h - last) > 2) { last = h; send({ type: 'baytaar:call', id: 0, call: 'resize', args: { height: h } }); } }
  if (window.ResizeObserver) new ResizeObserver(fit).observe(document.documentElement); else setInterval(fit, 1000);
})();
