import Foundation

/// JavaScript injected into every frame at document start.
/// Hooks console / errors / fetch / XHR / resource timing and exposes `window.__wi`
/// (DOM tree, mutations, highlight, element picker, web storage) to the native side.
enum InspectorScript {
    static let source = #"""
(function () {
  'use strict';
  if (window.__wi) return;

  var enabled = true;
  var isTop = window === window.top;
  var pfx = Math.random().toString(36).slice(2, 6);
  var seq = 0;
  var MAX_TEXT = 20000;
  var MAX_BODY = 200000;

  function post(msg) {
    if (!enabled) return;
    try {
      msg.top = isTop;
      window.webkit.messageHandlers.wiBridge.postMessage(msg);
    } catch (e) {}
  }
  function cut(s, n) {
    s = String(s);
    return s.length > n ? s.slice(0, n) + '\u2026 (' + (s.length - n) + ' more chars)' : s;
  }
  function absURL(u) {
    try { return new URL(u, location.href).href; } catch (e) { return String(u); }
  }

  // ---------------------------------------------------------------- formatting
  var stack = [];
  function nodeLabel(n) {
    if (n.nodeType !== 1) return n.nodeName;
    var s = '<' + n.localName;
    if (n.id) s += ' id="' + n.id + '"';
    var c = n.getAttribute('class');
    if (c) s += ' class="' + c + '"';
    return s + '>';
  }
  function fmt(v, d) {
    d = d || 0;
    if (v === null) return 'null';
    var t = typeof v;
    if (t === 'undefined') return 'undefined';
    if (t === 'string') return d ? JSON.stringify(v) : v;
    if (t === 'number' || t === 'boolean') return String(v);
    if (t === 'bigint') return v + 'n';
    if (t === 'symbol') return v.toString();
    if (t === 'function') return '\u0192 ' + (v.name || 'anonymous') + '()';
    try {
      if (v instanceof Error) return d ? String(v) : (v.stack ? String(v) + '\n' + v.stack : String(v));
      if (typeof Node !== 'undefined' && v instanceof Node) return nodeLabel(v);
      if (v instanceof Date) return isNaN(v) ? 'Invalid Date' : v.toISOString();
      if (v instanceof RegExp) return String(v);
      if (d > 3) return Array.isArray(v) ? '[\u2026]' : '{\u2026}';
      if (stack.indexOf(v) >= 0) return '[Circular]';
      stack.push(v);
      try {
        var arr = null;
        if (Array.isArray(v)) arr = v;
        else if ((typeof NodeList !== 'undefined' && v instanceof NodeList) ||
                 (typeof HTMLCollection !== 'undefined' && v instanceof HTMLCollection)) arr = Array.prototype.slice.call(v);
        if (arr) {
          var items = arr.slice(0, 100).map(function (x) { return fmt(x, d + 1); });
          return '[' + items.join(', ') + (arr.length > 100 ? ', \u2026 ' + (arr.length - 100) + ' more' : '') + ']';
        }
        if (typeof Map !== 'undefined' && v instanceof Map) {
          var mp = [];
          v.forEach(function (val, k) { if (mp.length < 50) mp.push(fmt(k, d + 1) + ' => ' + fmt(val, d + 1)); });
          return 'Map(' + v.size + ') {' + mp.join(', ') + '}';
        }
        if (typeof Set !== 'undefined' && v instanceof Set) {
          var sp = [];
          v.forEach(function (val) { if (sp.length < 50) sp.push(fmt(val, d + 1)); });
          return 'Set(' + v.size + ') {' + sp.join(', ') + '}';
        }
        var keys = Object.keys(v);
        var ctor = v.constructor && v.constructor.name;
        var prefix = ctor && ctor !== 'Object' ? ctor + ' ' : '';
        var parts = keys.slice(0, 50).map(function (k) {
          var val;
          try { val = fmt(v[k], d + 1); } catch (e) { val = '[unreadable]'; }
          return k + ': ' + val;
        });
        return prefix + '{' + parts.join(', ') + (keys.length > 50 ? ', \u2026 ' + (keys.length - 50) + ' more' : '') + '}';
      } finally {
        stack.pop();
      }
    } catch (e) {
      return Object.prototype.toString.call(v);
    }
  }
  function formatArgs(a) {
    var args = Array.prototype.slice.call(a);
    if (typeof args[0] === 'string' && args[0].indexOf('%') >= 0 && args.length > 1) {
      var i = 1;
      args[0] = args[0].replace(/%([sdifoOjc%])/g, function (m, c) {
        if (c === '%') return '%';
        if (i >= args.length) return m;
        var x = args[i++];
        if (c === 'c') return '';
        if (c === 'd' || c === 'i') return String(parseInt(x, 10));
        if (c === 'f') return String(parseFloat(x));
        if (c === 's') return typeof x === 'string' ? x : fmt(x, 1);
        return fmt(x, 1);
      });
      args = [args[0]].concat(args.slice(i));
    }
    return args.map(function (x) { return fmt(x, 0); }).join(' ');
  }

  // ------------------------------------------------------------------- console
  ['log', 'info', 'warn', 'error', 'debug'].forEach(function (level) {
    var orig = console[level];
    if (typeof orig !== 'function') return;
    console[level] = function () {
      try { post({ t: 'console', l: level, a: cut(formatArgs(arguments), MAX_TEXT), ts: Date.now(), u: location.href }); } catch (e) {}
      return orig.apply(console, arguments);
    };
  });
  var origClear = console.clear;
  console.clear = function () {
    post({ t: 'clear' });
    return origClear && origClear.apply(console, arguments);
  };
  var origAssert = console.assert;
  console.assert = function (cond) {
    if (!cond) {
      post({ t: 'console', l: 'error', a: 'Assertion failed: ' + cut(formatArgs(Array.prototype.slice.call(arguments, 1)), MAX_TEXT), ts: Date.now(), u: location.href });
    }
    return origAssert && origAssert.apply(console, arguments);
  };

  window.addEventListener('error', function (e) {
    if (e.target && e.target !== window && (e.target.src || e.target.href)) {
      post({ t: 'console', l: 'error', a: 'Failed to load <' + e.target.localName + '>: ' + (e.target.src || e.target.href), ts: Date.now(), u: location.href });
      return;
    }
    post({ t: 'console', l: 'error', a: (e.message || 'Script error') + (e.filename ? '\n    at ' + e.filename + ':' + e.lineno + ':' + e.colno : ''), ts: Date.now(), u: location.href });
  }, true);
  window.addEventListener('unhandledrejection', function (e) {
    post({ t: 'console', l: 'error', a: 'Unhandled promise rejection: ' + cut(fmt(e.reason, 0), MAX_TEXT), ts: Date.now(), u: location.href });
  });

  // ------------------------------------------------------------------- network
  function hdrObj(h) {
    var o = {};
    try {
      if (!h) return o;
      if (typeof Headers !== 'undefined' && !(h instanceof Headers)) h = new Headers(h);
      h.forEach(function (v, k) { o[k] = v; });
    } catch (e) {}
    return o;
  }
  function bodyText(b) {
    if (b === null || b === undefined) return null;
    if (typeof b === 'string') return cut(b, MAX_BODY);
    if (typeof URLSearchParams !== 'undefined' && b instanceof URLSearchParams) return b.toString();
    if (typeof FormData !== 'undefined' && b instanceof FormData) {
      var p = [];
      b.forEach(function (v, k) { p.push(k + '=' + (typeof v === 'string' ? v : '[File ' + (v.name || '') + ']')); });
      return p.join('&');
    }
    if (typeof Blob !== 'undefined' && b instanceof Blob) return '[Blob ' + b.size + ' bytes ' + b.type + ']';
    if (b instanceof ArrayBuffer || ArrayBuffer.isView(b)) return '[Binary ' + b.byteLength + ' bytes]';
    return '[' + Object.prototype.toString.call(b) + ']';
  }
  function isTextual(ct) {
    return /json|text|xml|javascript|html|x-www-form-urlencoded|graphql/i.test(ct || '') && !/event-stream/i.test(ct || '');
  }

  var _fetch = window.fetch;
  if (typeof _fetch === 'function') {
    window.fetch = function (input, init) {
      var id = pfx + '-' + (++seq);
      var started = Date.now();
      var isReq = typeof Request !== 'undefined' && input instanceof Request;
      var url = absURL(isReq ? input.url : input);
      var method = String((init && init.method) || (isReq && input.method) || 'GET').toUpperCase();
      var rh = hdrObj((init && init.headers) || (isReq ? input.headers : null));
      var rb = init && init.body != null ? bodyText(init.body) : null;
      post({ t: 'net', id: id, k: 'fetch', m: method, u: url, rh: rh, rb: rb, ts: started });
      var p = _fetch.apply(this, arguments);
      p.then(function (res) {
        try {
          var ct = res.headers.get('content-type') || '';
          var len = parseInt(res.headers.get('content-length') || '', 10);
          var end = { t: 'netEnd', id: id, s: res.status, st: res.statusText, rsh: hdrObj(res.headers), mime: ct.split(';')[0], te: Date.now(), size: isNaN(len) ? null : len, ru: res.url };
          if (isTextual(ct) && (isNaN(len) || len < 1000000) && res.type !== 'opaque') {
            res.clone().text().then(function (txt) {
              end.body = cut(txt, MAX_BODY);
              if (end.size === null) end.size = txt.length;
              post(end);
            }, function () { post(end); });
          } else {
            post(end);
          }
        } catch (e) {}
      }, function (err) {
        post({ t: 'netEnd', id: id, err: String(err), te: Date.now() });
      });
      return p;
    };
  }

  var XHR = window.XMLHttpRequest;
  if (XHR) {
    var _open = XHR.prototype.open, _send = XHR.prototype.send, _setHeader = XHR.prototype.setRequestHeader;
    XHR.prototype.open = function (m, u) {
      this.__wi = { id: pfx + '-' + (++seq), m: String(m).toUpperCase(), u: absURL(u), h: {} };
      return _open.apply(this, arguments);
    };
    XHR.prototype.setRequestHeader = function (k, v) {
      if (this.__wi) this.__wi.h[k] = v;
      return _setHeader.apply(this, arguments);
    };
    XHR.prototype.send = function (body) {
      var xhr = this, info = xhr.__wi;
      if (info) {
        post({ t: 'net', id: info.id, k: 'xhr', m: info.m, u: info.u, rh: info.h, rb: bodyText(body), ts: Date.now() });
        xhr.addEventListener('loadend', function () {
          var hs = {};
          try {
            (xhr.getAllResponseHeaders() || '').trim().split(/[\r\n]+/).forEach(function (line) {
              var i = line.indexOf(': ');
              if (i > 0) hs[line.slice(0, i).toLowerCase()] = line.slice(i + 2);
            });
          } catch (e) {}
          var out = null;
          try {
            if (xhr.responseType === '' || xhr.responseType === 'text') out = xhr.responseText;
            else if (xhr.responseType === 'json') out = JSON.stringify(xhr.response);
            else out = '[' + xhr.responseType + ']';
          } catch (e) {}
          post({
            t: 'netEnd', id: info.id, s: xhr.status, st: xhr.statusText, rsh: hs,
            mime: (hs['content-type'] || '').split(';')[0], te: Date.now(),
            size: out !== null ? out.length : null, body: out !== null ? cut(out, MAX_BODY) : null,
            err: xhr.status === 0 ? 'Request failed or was aborted' : null, ru: xhr.responseURL
          });
        });
      }
      return _send.apply(this, arguments);
    };
  }

  try {
    new PerformanceObserver(function (list) {
      list.getEntries().forEach(function (e) {
        if (e.initiatorType === 'fetch' || e.initiatorType === 'xmlhttprequest') return;
        post({
          t: 'res', k: 'resource', id: pfx + '-r' + (++seq), u: e.name, it: e.initiatorType,
          ts: Math.round(performance.timeOrigin + e.startTime), d: Math.round(e.duration),
          size: e.transferSize || e.encodedBodySize || null, s: e.responseStatus || null
        });
      });
    }).observe({ type: 'resource', buffered: true });
  } catch (e) {}

  window.addEventListener('load', function () {
    if (!isTop) return;
    try {
      var nav = performance.getEntriesByType('navigation')[0];
      if (nav) post({
        t: 'res', k: 'document', id: pfx + '-doc' + (++seq), u: location.href, it: 'document',
        ts: Math.round(performance.timeOrigin), d: Math.round(nav.duration),
        size: nav.transferSize || nav.encodedBodySize || null, s: nav.responseStatus || null
      });
    } catch (e) {}
  });

  // ---------------------------------------------------------------- navigation
  if (isTop) {
    var ready = function () { post({ t: 'nav', phase: 'ready', u: location.href, title: document.title }); };
    if (document.readyState === 'loading') {
      post({ t: 'nav', phase: 'start', u: location.href, title: '' });
      document.addEventListener('DOMContentLoaded', ready);
    } else {
      ready();
    }
  }

  // ----------------------------------------------------------------------- DOM
  var nodeIds = new WeakMap();
  var nodeRefs = new Map();
  var nextNode = 1;
  function idOf(n) {
    var i = nodeIds.get(n);
    if (!i) { i = nextNode++; nodeIds.set(n, i); nodeRefs.set(i, new WeakRef(n)); }
    return i;
  }
  function byId(i) {
    if (i === 0) return document;
    var r = nodeRefs.get(i);
    return r ? (r.deref() || null) : null;
  }
  function kids(n) {
    var out = [], c = n.childNodes;
    for (var i = 0; i < c.length; i++) {
      var k = c[i];
      if (k.__wiHidden) continue;
      if (k.nodeType === 3) { if (k.nodeValue.trim()) out.push(k); }
      else if (k.nodeType === 1 || k.nodeType === 8 || k.nodeType === 10) out.push(k);
    }
    return out;
  }
  function ser(n) {
    var o = { id: idOf(n), type: n.nodeType, n: 0 };
    if (n.nodeType === 1) {
      o.tag = n.localName;
      o.attrs = Array.prototype.map.call(n.attributes, function (a) { return [a.name, cut(a.value, 300)]; });
      var k = kids(n);
      if (k.length === 1 && k[0].nodeType === 3) o.text = cut(k[0].nodeValue.trim(), 300);
      else o.n = k.length;
    } else if (n.nodeType === 10) {
      o.text = '<!DOCTYPE ' + n.name + '>';
    } else {
      o.text = cut((n.nodeValue || '').trim(), 500);
    }
    return o;
  }
  function selectorOf(n) {
    var parts = [];
    while (n && n.nodeType === 1 && n !== document.documentElement) {
      var s = n.localName;
      if (n.id) { parts.unshift(s + '#' + CSS.escape(n.id)); return parts.join(' > '); }
      var p = n.parentElement;
      if (p) {
        var cur = n;
        var same = Array.prototype.filter.call(p.children, function (c) { return c.localName === cur.localName; });
        if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(n) + 1) + ')';
      }
      parts.unshift(s);
      n = p;
    }
    if (n === document.documentElement) parts.unshift('html');
    return parts.join(' > ');
  }
  function guard(id, fn) {
    try {
      var n = byId(id);
      if (!n) return { ok: false, error: 'Node no longer exists' };
      fn(n);
      return { ok: true };
    } catch (e) {
      return { ok: false, error: String(e) };
    }
  }

  var overlay = null;
  function ensureOverlay() {
    if (!overlay) {
      overlay = document.createElement('div');
      overlay.__wiHidden = true;
      overlay.setAttribute('data-wi-overlay', '');
      overlay.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;display:none;box-sizing:border-box;background:rgba(99,102,241,.30);outline:1px solid rgba(129,140,248,.95);';
    }
    if (!overlay.parentNode) (document.documentElement || document).appendChild(overlay);
    return overlay;
  }

  var picking = false;
  function swallow(e) { if (picking) e.stopPropagation(); }
  ['pointerdown', 'touchstart', 'mousedown'].forEach(function (t) { document.addEventListener(t, swallow, true); });
  document.addEventListener('click', function (e) {
    if (!picking) return;
    e.preventDefault();
    e.stopPropagation();
    e.stopImmediatePropagation();
    picking = false;
    var t = e.target;
    api.highlight(idOf(t), false);
    post({ t: 'picked', id: idOf(t) });
  }, true);

  var domTimer = null;
  function scheduleDOM() {
    if (domTimer) return;
    domTimer = setTimeout(function () { domTimer = null; post({ t: 'dom' }); }, 600);
  }
  if (isTop) {
    try {
      new MutationObserver(function (recs) {
        for (var i = 0; i < recs.length; i++) {
          var r = recs[i];
          if (r.target && r.target.__wiHidden) continue;
          var changed = Array.prototype.slice.call(r.addedNodes).concat(Array.prototype.slice.call(r.removedNodes));
          if (changed.length && changed.every(function (x) { return x.__wiHidden; })) continue;
          scheduleDOM();
          return;
        }
      }).observe(document, { childList: true, subtree: true, characterData: true });
    } catch (e) {}
  }

  // ------------------------------------------------------------------- storage
  function store(kind) { return kind === 'session' ? window.sessionStorage : window.localStorage; }

  var api = {
    fmt: fmt,
    setEnabled: function (b) { enabled = !!b; return { ok: true }; },

    children: function (id) { var n = byId(id); return n ? kids(n).map(ser) : []; },
    chain: function (id) {
      var n = byId(id), out = [];
      while (n && n !== document) { out.unshift(idOf(n)); n = n.parentNode; }
      return out;
    },
    info: function (id) {
      var n = byId(id);
      if (!n) return { ok: false, error: 'Node no longer exists' };
      var r = n.getBoundingClientRect ? n.getBoundingClientRect() : null;
      var comp = [];
      if (n.nodeType === 1) {
        var cs = getComputedStyle(n);
        ['display', 'position', 'width', 'height', 'margin', 'padding', 'color', 'background-color', 'font-size', 'font-family', 'z-index', 'opacity', 'overflow'].forEach(function (p) {
          comp.push([p, cs.getPropertyValue(p)]);
        });
      }
      return {
        ok: true, id: id, tag: n.localName || n.nodeName, selector: selectorOf(n),
        html: n.nodeType === 1 ? cut(n.outerHTML, 100000) : (n.nodeValue || ''),
        attrs: n.attributes ? Array.prototype.map.call(n.attributes, function (a) { return [a.name, a.value]; }) : [],
        rect: r ? [Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)] : null,
        computed: comp
      };
    },
    setAttr: function (id, name, value) { return guard(id, function (n) { n.setAttribute(name, value); }); },
    removeAttr: function (id, name) { return guard(id, function (n) { n.removeAttribute(name); }); },
    setText: function (id, text) { return guard(id, function (n) { n.textContent = text; }); },
    setHTML: function (id, html) { return guard(id, function (n) { n.outerHTML = html; }); },
    remove: function (id) { return guard(id, function (n) { n.remove(); }); },
    highlight: function (id, scroll) {
      var n = byId(id);
      if (!n || n.nodeType !== 1) return { ok: false, error: 'Not an element' };
      if (scroll) n.scrollIntoView({ block: 'center', inline: 'center' });
      var r = n.getBoundingClientRect(), o = ensureOverlay();
      o.style.display = 'block';
      o.style.left = r.left + 'px';
      o.style.top = r.top + 'px';
      o.style.width = r.width + 'px';
      o.style.height = r.height + 'px';
      return { ok: true };
    },
    clearHighlight: function () { if (overlay) overlay.style.display = 'none'; return { ok: true }; },
    pick: function (on) {
      picking = !!on;
      if (!on) api.clearHighlight();
      return { ok: true };
    },

    storage: function (kind) {
      try {
        var s = store(kind), out = [];
        for (var i = 0; i < s.length; i++) {
          var k = s.key(i), v = s.getItem(k) || '';
          out.push([k, v.length > 200 ? v.slice(0, 200) + '\u2026' : v]);
        }
        return { ok: true, items: out };
      } catch (e) { return { ok: false, error: String(e), items: [] }; }
    },
    getItem: function (kind, key) {
      try { return { ok: true, value: store(kind).getItem(key) }; }
      catch (e) { return { ok: false, error: String(e) }; }
    },
    setItem: function (kind, key, value) {
      try { store(kind).setItem(key, value); return { ok: true }; }
      catch (e) { return { ok: false, error: String(e) }; }
    },
    removeItem: function (kind, key) {
      try { store(kind).removeItem(key); return { ok: true }; }
      catch (e) { return { ok: false, error: String(e) }; }
    },
    clearStorage: function (kind) {
      try { store(kind).clear(); return { ok: true }; }
      catch (e) { return { ok: false, error: String(e) }; }
    }
  };

  Object.defineProperty(window, '__wi', { value: api, enumerable: false, configurable: true });
})();
"""#
}
