//
//  WorkerRuntime.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  WorkerRuntime.swift
//  Addon Playground — Generate JS (embedded runtime)
//
//  GENERATED from runtime.js — edit runtime.js, then regenerate this file
//  (scripts/embed_runtime.py). The text is inserted verbatim after the
//  preamble that WorkerGenerator writes (RECIPE, manifest, TYPE, BASE, …).
//

import Foundation

enum WorkerRuntime {
    static let source = #"""

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "*",
  "Content-Type": "application/json",
  "Cache-Control": "max-age=300"
};

// `cache`: stream lists must not be cached by the client — an empty answer from a slow/blocked moment
// would otherwise stick for minutes and the episode would show no sources.
const json = (data, status = 200, cache = "max-age=300") =>
  new Response(JSON.stringify(data), { status, headers: { ...CORS, "Cache-Control": cache } });

const HAS = Object.fromEntries(["search", "catalog", "meta", "streams"].map((r) => [r, RECIPE.steps.some((s) => s.role === r)]));
const HAS_HEADER_EXTRACTOR = JSON.stringify(RECIPE.steps).includes('"kind":"header"');

// ---------- ID helpers ----------
// Item id = PFX + base64url(the recipe's own id/url). Episodes without their own id become "<metaId>:<season>:<episode>".
const b64 = (s) => {
  let bin = "";
  for (const b of new TextEncoder().encode(String(s))) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};
// Tolerant decode: restores padding and drops stray characters (clients sometimes append "=", ":1:2", "%3D"...).
const unb64 = (s) => {
  let t = s.replace(/-/g, "+").replace(/_/g, "/").replace(/[^A-Za-z0-9+/]/g, "");
  if (t.length % 4 === 1) t = t.slice(0, -1);
  const bin = atob(t + "=".repeat((4 - (t.length % 4)) % 4));
  return new TextDecoder().decode(Uint8Array.from(bin, (c) => c.charCodeAt(0)));
};
const toId = (raw) => PFX + b64(raw);
const fromId = (id) => {
  const head = String(id).split(":")[0];   // ignore ":season:episode" suffixes
  if (!head.startsWith(PFX)) throw new Error(`Invalid item id "${String(id).slice(0, 60)}" - use an id copied from the catalog (not a placeholder like <id>)`);
  return unb64(head.slice(PFX.length));
};
const clean = (o) => Object.fromEntries(Object.entries(o).filter(([, v]) => v !== "" && v != null));

// ---------- Recipe engine: templates & filters ----------
class RecipeError extends Error {}

function renderTemplate(tpl, vars, base) {
  let out = "", rest = String(tpl);
  for (;;) {
    const open = rest.indexOf("{{");
    if (open < 0) break;
    out += rest.slice(0, open);
    const after = rest.slice(open + 2);
    const close = after.indexOf("}}");
    if (close < 0) throw new RecipeError(`Template syntax error: ${tpl}`);
    out += evalExpr(after.slice(0, close), vars, base);
    rest = after.slice(close + 2);
  }
  return out + rest;
}

function evalExpr(expr, vars, base) {
  const parts = expr.split(" | ").map((s) => s.trim());
  let name = parts[0];
  if (!name) throw new RecipeError(`Template syntax error: ${expr}`);
  let optional = false;
  if (name.endsWith("?")) { optional = true; name = name.slice(0, -1); }
  const filters = parts.slice(1);
  let value;
  if (Object.prototype.hasOwnProperty.call(vars, name)) value = vars[name];
  else if (optional || filters.some((f) => f.startsWith("default:"))) value = "";
  else throw new RecipeError(`Missing variable "${name}"`);
  for (const f of filters) value = applyFilter(f, value, base);
  return value;
}

// trim · lower · upper · urlencode · slug · base64 · json · absurl · default:X · prefix:X · suffix:X
// · replace:from=>to · regex:pattern (group 1, else whole match) · int
function applyFilter(spec, value, base) {
  const i = spec.indexOf(":");
  const name = i < 0 ? spec : spec.slice(0, i);
  const arg = i < 0 ? null : spec.slice(i + 1);
  switch (name) {
    case "trim": return value.trim();
    case "lower": return value.toLowerCase();
    case "upper": return value.toUpperCase();
    case "urlencode": return encodeURIComponent(value).replace(/[!'()*]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase());
    case "slug": return value.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "-").replace(/^-+|-+$/g, "");
    case "base64": return b64std(value);
    case "json": return JSON.stringify(value).slice(1, -1);
    case "int": return value.replace(/[^0-9-]/g, "");
    case "default": return value === "" ? (arg ?? "") : value;
    case "prefix": return value === "" ? value : (arg ?? "") + value;
    case "suffix": return value === "" ? value : value + (arg ?? "");
    case "absurl":
      if (!base) return value;
      try { return new URL(value, base).href; } catch { return value; }
    case "replace": {
      const k = arg == null ? -1 : arg.indexOf("=>");
      if (k < 0) throw new RecipeError(`Template syntax error: ${spec}`);
      return value.split(arg.slice(0, k)).join(arg.slice(k + 2));
    }
    case "regex":
      if (arg == null) throw new RecipeError(`Template syntax error: ${spec}`);
      return rxMatches(arg, value, null)[0] ?? "";
    default: throw new RecipeError(`Unknown filter "${name}"`);
  }
}

function b64std(s) {
  let bin = "";
  for (const b of new TextEncoder().encode(String(s))) bin += String.fromCharCode(b);
  return btoa(bin);
}

// All matches; `group` defaults to 1 when the pattern has a capture group, else 0.
function rxMatches(pattern, text, group, flags = "") {
  let re;
  try { re = new RegExp(pattern, "g" + flags); } catch { throw new RecipeError(`Bad regex: ${pattern}`); }
  const groups = new RegExp(pattern + "|").exec("").length - 1;
  const g = group ?? (groups >= 1 ? 1 : 0);
  const out = [];
  for (const m of String(text).matchAll(re)) {
    const v = m[Math.min(g, m.length - 1)];
    if (v !== undefined) out.push(v);
  }
  return out;
}

// ---------- Recipe engine: JSONPath-lite ----------
//   $.a.b  $['a-b']  $.items[0]  [-1]  $.items[*]  $.map.*  $..title
function parsePath(raw) {
  const chars = [...String(raw).trim()];
  let i = 0;
  const segs = [];
  if (chars[i] === "$") i++;
  const readName = () => { let n = ""; while (i < chars.length && chars[i] !== "." && chars[i] !== "[") n += chars[i++]; return n; };
  while (i < chars.length) {
    const c = chars[i];
    if (c === ".") {
      if (chars[i + 1] === ".") {
        i += 2;
        const n = readName();
        if (!n) return null;
        segs.push({ t: "rec", k: n });
      } else {
        i += 1;
        const n = readName();
        if (!n) return null;
        segs.push(n === "*" ? { t: "all" } : { t: "key", k: n });
      }
    } else if (c === "[") {
      const close = chars.indexOf("]", i);
      if (close < 0) return null;
      const inner = chars.slice(i + 1, close).join("").trim();
      i = close + 1;
      if (inner === "*") segs.push({ t: "all" });
      else if (/^-?\d+$/.test(inner)) segs.push({ t: "idx", k: parseInt(inner, 10) });
      else if (inner.length >= 2 && ((inner[0] === "'" && inner.endsWith("'")) || (inner[0] === '"' && inner.endsWith('"')))) segs.push({ t: "key", k: inner.slice(1, -1) });
      else if (inner) segs.push({ t: "key", k: inner });
      else return null;
    } else {
      const n = readName();
      if (!n) return null;
      segs.push({ t: "key", k: n });
    }
  }
  return segs;
}

const isObj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);

function collect(key, node, out) {
  if (isObj(node)) {
    if (key in node) out.push(node[key]);
    for (const k of Object.keys(node).sort()) collect(key, node[k], out);
  } else if (Array.isArray(node)) for (const c of node) collect(key, c, out);
}

function jsonPath(path, root) {
  const segs = parsePath(path);
  if (!segs) return [];
  let cur = [root];
  for (const s of segs) {
    const next = [];
    for (const node of cur) {
      if (s.t === "key") { if (isObj(node) && s.k in node) next.push(node[s.k]); }
      else if (s.t === "idx") {
        if (Array.isArray(node)) { const ix = s.k >= 0 ? s.k : node.length + s.k; if (ix >= 0 && ix < node.length) next.push(node[ix]); }
      } else if (s.t === "all") {
        if (Array.isArray(node)) next.push(...node);
        else if (isObj(node)) for (const k of Object.keys(node).sort()) next.push(node[k]);
      } else collect(s.k, node, next);
    }
    cur = next;
  }
  return cur;
}

function jsonString(v) {
  if (v === null || v === undefined) return null;
  if (typeof v === "string") return v;
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  return JSON.stringify(v);
}
// Arrays expand to their elements; everything else is one value.
const jsonStrings = (v) => (Array.isArray(v) ? v.map(jsonString).filter((x) => x !== null) : [jsonString(v)].filter((x) => x !== null));
const parseJson = (text) => {
  let t = String(text).trim();
  if (t.charCodeAt(0) === 0xfeff) t = t.slice(1);
  if (!t) return null;
  try { return JSON.parse(t); } catch { return null; }
};

// ---------- Recipe engine: extraction ----------
function makeDoc(res) {
  let $ = null, loaded = false, parsed = null;
  return {
    text: res.text, url: res.url, headers: res.headers, vars: {},
    get $() { return $ || ($ = cheerio.load(res.text)); },
    json() { if (!loaded) { loaded = true; parsed = parseJson(res.text); } return parsed; }
  };
}

const squash = (s) => s.replace(/\s+/g, " ").trim();

function readEl(el, attr, doc) {
  const $ = doc.$;
  if (!attr || attr === "text") return squash($(el).text());
  switch (attr) {
    case "ownText": return squash($(el).contents().filter((_, n) => n.type === "text").text());
    case "html": return $(el).html() ?? "";
    case "outerHtml": return $.html(el);
    default:
      if (attr.startsWith("abs:")) {
        const v = $(el).attr(attr.slice(4)) ?? "";
        try { return v ? new URL(v, doc.url).href : ""; } catch { return v; }
      }
      return $(el).attr(attr) ?? "";
  }
}

function scriptRoots(e, doc) {
  const roots = [];
  for (const script of doc.$(e.scope || "script").toArray()) {
    let text = doc.$(script).html() || "";
    if (e.pattern) {
      const isolated = rxMatches(e.pattern, text, 1, "s")[0];
      if (isolated === undefined) continue;
      text = isolated;
    }
    const obj = parseJson(text);
    if (obj !== null) roots.push(obj);
  }
  return roots;
}

function jsonMatches(e, node) {
  if (e.kind === "json") {
    if (node.kind === "response") { const root = node.doc.json(); return root === null ? [] : jsonPath(e.path, root); }
    if (node.kind === "json") return jsonPath(e.path, node.value);
  } else if (e.kind === "scriptJSON") {
    if (node.kind === "response") {
      for (const root of scriptRoots(e, node.doc)) { const m = jsonPath(e.path, root); if (m.length) return m; }
      return [];
    }
    if (node.kind === "json") return jsonPath(e.path, node.value);
  }
  throw new RecipeError(`Unsupported: ${e.kind} extractor in this scope`);
}

function rawValues(e, node) {
  switch (e.kind) {
    case "json": case "scriptJSON":
      return jsonMatches(e, node).flatMap(jsonStrings);
    case "css": {
      let els;
      if (node.kind === "response") els = node.doc.$(e.path).toArray();
      else if (node.kind === "el") els = (!e.path || e.path === "&") ? [node.el] : node.doc.$(node.el).find(e.path).toArray();
      else throw new RecipeError("Unsupported: css extractor inside a JSON item");
      return els.map((el) => readEl(el, e.attr, node.doc));
    }
    case "regex": {
      const text = node.kind === "response" ? node.doc.text : node.kind === "el" ? node.doc.$.html(node.el) : (jsonString(node.value) ?? "");
      return rxMatches(e.path, text, e.group ?? null);
    }
    case "template":
      return [renderTemplate(e.path, node.doc.vars || {}, node.doc.url)];
    case "header": {
      const v = node.doc.headers[String(e.path).toLowerCase()];
      return v === undefined ? [] : [v];
    }
    default: throw new RecipeError(`Unsupported: ${e.kind} extractor`);
  }
}

// Every match, filters applied. Empty matches are dropped unless a `default:` filter supplies one.
function extractValues(e, node) {
  let raw = rawValues(e, node);
  const filters = e.filters || [];
  if (!raw.length && filters.some((f) => f.startsWith("default:"))) raw = [""];
  const out = [];
  for (const v of raw) {
    let value = v;
    for (const f of filters) value = applyFilter(f, value, node.doc.url);
    if (value !== "") out.push(value);
  }
  return out;
}

// First match (or all matches joined, when `rule.join` is set). null when nothing matched.
function extractValue(rule, node) {
  const all = extractValues(rule.from, node);
  if (rule.join != null) { const j = all.join(rule.join); return j === "" ? null : j; }
  return all.length ? all[0] : null;
}

function listNodes(list, doc) {
  if (list.kind === "json" || list.kind === "scriptJSON") {
    let m = jsonMatches(list, { kind: "response", doc });
    if (m.length === 1 && Array.isArray(m[0])) m = m[0];   // one array match → its elements are the items
    return m.map((value) => ({ kind: "json", value, doc }));
  }
  if (list.kind === "css") return doc.$(list.path).toArray().map((el) => ({ kind: "el", el, doc }));
  if (list.kind === "regex") return rxMatches(list.path, doc.text, list.group ?? null).map((value) => ({ kind: "json", value, doc }));
  throw new RecipeError(`Unsupported: a list of kind "${list.kind}"`);
}

function extractItems(rule, doc) {
  const warnings = [];
  const nodes = listNodes(rule.list, doc);
  if (!nodes.length) warnings.push(`list "${rule.list.path}" matched nothing`);
  let items = [], dropped = 0;
  for (const node of nodes) {
    const item = {};
    let valid = true;
    for (const field of rule.fields || []) {
      const v = extractValue(field, node);
      if (v !== null && v !== "") item[field.name] = v;
      else if (field.required) { valid = false; break; }
    }
    if (valid) items.push(item); else dropped++;
  }
  if (dropped) warnings.push(`${dropped} item(s) dropped (required field missing)`);
  if (rule.unique) {
    const seen = new Set();
    items = items.filter((it) => { const v = it[rule.unique]; if (!v) return true; if (seen.has(v)) return false; seen.add(v); return true; });
  }
  if (rule.limit != null) items = items.slice(0, rule.limit);
  return { items, warnings };
}

// ---------- Recipe engine: requests ----------
function allowedHost(url) {
  const hosts = (RECIPE.allowedHosts || []).map((h) => h.toLowerCase());
  if (!hosts.length) return true;
  const host = new URL(url).hostname.toLowerCase();
  let baseHost = "";
  try { baseHost = new URL(BASE).hostname.toLowerCase(); } catch {}
  return host === baseHost || hosts.some((h) => host === h || host.endsWith("." + h));
}

function buildRequest(step, vars, env) {
  const spec = step.request;
  const rendered = renderTemplate(spec.url, vars, BASE);
  let url;
  try { url = new URL(rendered.trim(), BASE || undefined); } catch { throw new RecipeError(`Bad URL: ${rendered}`); }
  for (const k of Object.keys(spec.query || {}).sort()) {
    const v = renderTemplate(spec.query[k], vars, BASE);
    url.search += (url.search ? "&" : "?") + encodeURIComponent(k) + "=" + encodeURIComponent(v);
  }
  if (!allowedHost(url.href)) throw new RecipeError(`Host not allowed: ${url.hostname}`);

  const headers = {};
  headers["User-Agent"] = RECIPE.userAgent || UA;
  if (RECIPE.acceptLanguage) headers["Accept-Language"] = RECIPE.acceptLanguage;
  for (const [k, v] of Object.entries(spec.headers || {})) headers[k] = renderTemplate(v, vars, BASE);
  // Cookies are never exported with a recipe: set the COOKIE secret (wrangler secret put COOKIE) if the site needs them.
  if (env?.COOKIE && !Object.keys(headers).some((k) => k.toLowerCase() === "cookie")) headers.Cookie = env.COOKIE;

  let body;
  if (spec.body != null) {
    body = renderTemplate(spec.body, vars, BASE);
    if (!Object.keys(headers).some((k) => k.toLowerCase() === "content-type")) {
      if (spec.bodyType === "json") headers["Content-Type"] = "application/json";
      else if (spec.bodyType === "form") headers["Content-Type"] = "application/x-www-form-urlencoded";
    }
  }
  return { method: (spec.method || "GET").toUpperCase(), url: url.href, headers, body, timeout: spec.timeout || 20 };
}

// Edge-cached GET (bodies only, so steps that read response headers skip the cache).
async function send(req, ctx) {
  const cacheable = req.method === "GET" && req.body == null && CACHE_TTL > 0 && !HAS_HEADER_EXTRACTOR;
  const cache = caches.default;
  const key = new Request(req.url);
  if (cacheable) {
    const hit = await cache.match(key);
    if (hit) return { status: 200, url: hit.headers.get("X-Final-Url") || req.url, headers: {}, text: await hit.text() };
  }
  const res = await fetch(req.url, {
    method: req.method, headers: req.headers, body: req.body, redirect: "follow",
    signal: AbortSignal.timeout(req.timeout * 1000)
  });
  const buf = await res.arrayBuffer();
  const charset = /charset=([\w-]+)/i.exec(res.headers.get("content-type") || "")?.[1];
  let text;
  try { text = new TextDecoder(charset || "utf-8").decode(buf); } catch { text = new TextDecoder().decode(buf); }
  const headers = {};
  res.headers.forEach((v, k) => { headers[k.toLowerCase()] = v; });
  const out = { status: res.status, url: res.url || req.url, headers, text };
  if (cacheable && res.ok) {
    ctx.waitUntil(cache.put(key, new Response(text, { headers: { "Cache-Control": `max-age=${CACHE_TTL}`, "X-Final-Url": out.url } })));
  }
  return out;
}

// ---------- Recipe engine: running a role ----------
const stepSource = (fan) => String(fan.source).replace(/\.items$/, "");

function planFor(role) {
  const byId = new Map();
  for (const s of RECIPE.steps) if (!byId.has(s.id)) byId.set(s.id, s);
  const needed = new Set();
  const add = (id) => {
    const step = byId.get(id);
    if (!step) throw new RecipeError(`Unknown step "${id}"`);
    if (needed.has(id)) return;
    needed.add(id);
    for (const d of step.dependsOn || []) add(d);
    if (step.foreach) add(stepSource(step.foreach));
  };
  for (const s of RECIPE.steps) if (s.role === role) add(s.id);
  if (!needed.size) throw new RecipeError(`Recipe has no step for role "${role}"`);
  return RECIPE.steps.filter((s) => needed.has(s.id));   // declared order is execution order
}

async function runOnce(step, vars, state, ctx, env) {
  const started = Date.now();
  const t = { step: step.id, method: (step.request.method || "GET").toUpperCase(), url: step.request.url, warnings: [] };
  try {
    const req = buildRequest(step, vars, env);
    t.url = req.url;
    const res = await send(req, ctx);
    t.status = res.status;
    const accepted = step.expectStatus || null;
    if (accepted ? !accepted.includes(res.status) : !(res.status >= 200 && res.status < 400)) {
      throw new RecipeError(`Step "${step.id}" got HTTP ${res.status} from ${res.url}`);
    }
    const doc = makeDoc(res);
    doc.vars = vars;
    const values = {};
    for (const rule of step.values || []) {
      const v = extractValue(rule, { kind: "response", doc });
      if (v !== null && v !== "") values[rule.name] = v;
      else if (rule.required) throw new RecipeError(`Step "${step.id}": required value "${rule.name}" not found`);
      else t.warnings.push(`value "${rule.name}" not found`);
    }
    let items = [];
    if (step.items) {
      const r = extractItems(step.items, doc);
      items = r.items;
      t.warnings.push(...r.warnings);
    }
    t.values = Object.keys(values).length;
    t.items = items.length;
    return { values, items };
  } catch (e) {
    t.error = e.message;
    throw e;
  } finally {
    t.ms = Date.now() - started;
    state.trace.push(t);
  }
}

async function runRole(role, inputs, ctx, env) {
  const plan = planFor(role);
  const state = { vars: { ...(RECIPE.variables || {}), ...inputs }, values: {}, items: {}, trace: [] };
  const store = (step, out) => {
    state.values[step.id] = out.values;
    state.items[step.id] = out.items;
    for (const [k, v] of Object.entries(out.values)) state.vars[`${step.id}.${k}`] = v;
  };

  for (const step of plan) {
    const fan = step.foreach;
    if (!fan) { store(step, await runOnce(step, state.vars, state, ctx, env)); continue; }

    let source = state.items[stepSource(fan)] || [];
    if (fan.match && Object.keys(fan.match).length) {
      // Only items whose fields equal the rendered template run (empty rendering = no constraint).
      const wanted = {};
      for (const [k, tpl] of Object.entries(fan.match)) {
        let v = "";
        try { v = renderTemplate(tpl, state.vars, BASE); } catch {}
        if (v) wanted[k] = v;
      }
      source = source.filter((it) => Object.entries(wanted).every(([k, v]) => it[k] === v));
    }
    const limit = Math.max(0, Math.min(fan.limit ?? MAX_FANOUT, MAX_FANOUT));
    const alias = fan.alias || "item";
    const all = [];
    let firstValues = null, attempted = 0;
    const failures = [];
    for (const [index, item] of source.slice(0, limit).entries()) {
      attempted++;
      const vars = { ...state.vars, [`${alias}.index`]: String(index) };
      for (const [k, v] of Object.entries(item)) vars[`${alias}.${k}`] = v;
      try {
        const out = await runOnce(step, vars, state, ctx, env);
        all.push(...out.items);
        if (!firstValues) firstValues = out.values;
      } catch (e) { failures.push(e); }   // one bad item must not sink the whole fan-out
    }
    if (attempted > 0 && failures.length === attempted) throw failures[0];
    store(step, { values: firstValues || {}, items: all });
  }

  const values = {}, items = [];
  for (const step of plan.filter((s) => s.role === role)) {
    Object.assign(values, state.values[step.id] || {});
    items.push(...(state.items[step.id] || []));
  }
  return { role, values, items, trace: state.trace };
}

// ---------- Stremio objects ----------
// Stremio Desktop / TV / Android TV run the official Rust core, which parses poster/background/thumbnail
// as URLs: an empty string ("") makes the WHOLE meta fail -> "No metadata found". Never emit empty URL fields.
const isHttpUrl = (u) => { try { return /^https?:$/.test(new URL(u).protocol); } catch { return false; } };

function catalogItems(r) {
  const seen = new Set();
  const metas = [];
  for (const d of r.items) {
    const raw = d.id || d.url;
    if (!d.name || !raw || seen.has(raw)) continue;
    seen.add(raw);
    metas.push(clean({ id: toId(raw), type: TYPE, name: d.name, poster: d.poster, releaseInfo: d.year }));
  }
  return metas;
}

function buildMeta(r, requestedId) {
  const v = r.values;
  if (!v.name) return null;
  const poster = v.poster || "";
  const videos = r.items.map((d, i) => {
    const season = parseInt(d.season, 10) || 1;
    const episode = parseInt(d.episode, 10) || i + 1;
    return clean({
      id: d.id ? toId(d.id) : `${requestedId}:${season}:${episode}`,
      title: d.title || `Episode ${episode}`,
      thumbnail: poster,
      season,
      episode,
      // No dates on most pages; synthesize monotonic ones so Stremio sorts by episode.
      released: new Date(Date.UTC(2000, 0, episode)).toISOString()
    });
  });
  const genres = (v.genres || "").split(",").map((g) => g.trim()).filter(Boolean);
  // meta.id must equal the id that was requested (re-encoding can change it).
  return clean({
    id: requestedId, type: TYPE, name: v.name, poster, background: v.background || poster,
    description: v.description, releaseInfo: v.releaseInfo, genres: genres.length ? genres : "", videos: videos.length ? videos : ""
  });
}

function buildStreams(r, pageUrl) {
  const out = [], seen = new Set();
  for (const d of r.items) {
    let url;
    try { url = d.url ? new URL(d.url.trim().replace(/[\\,;)\]}]+$/, "").replace(/^\/\//, "https://"), pageUrl || BASE).href : null; } catch { url = null; }
    if (!url || !isHttpUrl(url) || seen.has(url)) continue;
    seen.add(url);
    const headers = {};
    for (const [k, v] of Object.entries(d)) if (k.startsWith("header.")) headers[k.slice(7)] = v;
    out.push(clean({
      name: d.name || manifest.name,
      title: [d.title, d.quality].filter(Boolean).join(" · ") || "Stream",
      url,
      behaviorHints: Object.keys(headers).length ? { notWebReady: true, proxyHeaders: { request: headers } } : ""
    }));
  }
  return out;
}

// ---------- Router ----------
export default {
  async fetch(request, env, ctx) {
    let { pathname } = new URL(request.url);
    // /nuvio/... = same addon, but video entries also carry `name` (Nuvio reads it instead of `title`).
    // Official Stremio clients must NOT get it: their core rejects a video with both fields.
    let nuvio = false;
    if (pathname === "/nuvio" || pathname.startsWith("/nuvio/")) {
      nuvio = true;
      pathname = pathname.slice(6) || "/";   // "/nuvio/meta/..." -> "/meta/..."
    }

    if (request.method === "OPTIONS") {
      // Old TV browsers (webOS / Tizen Chromium) don't honour "Allow-Headers: *": echo what they ask for.
      return new Response(null, {
        status: 204,
        headers: {
          "Access-Control-Allow-Origin": "*",
          "Access-Control-Allow-Methods": "GET, HEAD, POST, OPTIONS",
          "Access-Control-Allow-Headers": request.headers.get("Access-Control-Request-Headers") ||
            "Range, Content-Type, Accept, Origin, Authorization, X-Requested-With, If-Range, If-None-Match, If-Modified-Since",
          "Access-Control-Max-Age": "86400"
        }
      });
    }

    console.log(`req ${request.method} ${pathname.slice(0, 90)} ua="${(request.headers.get("user-agent") || "").slice(0, 40)}"`);

    if (pathname === "/" || pathname === "/manifest.json") return json(manifest);

    const params = new URL(request.url).searchParams;
    const withDebug = (body, r) => (params.has("debug") && r ? { ...body, debug: r.trace } : body);   // ?debug=1 -> show every step

    try {
      // /catalog/<type>/<id>[/skip=20&search=foo].json
      let m = pathname.match(/^\/catalog\/([^/]+)\/([^/]+?)(?:\/([^/]+))?\.json$/);
      if (m && m[1] === TYPE && m[2] === CATALOG_ID) {
        const extra = Object.fromEntries(new URLSearchParams(decodeURIComponent(m[3] || "")));
        const skip = parseInt(extra.skip, 10) || 0;
        const inputs = { skip: String(skip), page: String(Math.floor(skip / PAGE_SIZE) + 1) };
        if (extra.genre) inputs.genre = extra.genre;
        let role = "catalog";
        if (extra.search && HAS.search) { role = "search"; inputs.query = extra.search; }
        else if (!HAS.catalog) return json({ metas: [] });
        const r = await runRole(role, inputs, ctx, env);
        return json(withDebug({ metas: catalogItems(r) }, r));
      }

      // /selftest : loads the first catalog item, its meta and its streams, and reports what a client would see.
      if (pathname === "/selftest") {
        const report = { version: manifest.version, steps: {} };
        const first = HAS.catalog ? await runRole("catalog", { skip: "0", page: "1" }, ctx, env)
          : HAS.search ? await runRole("search", { query: "a" }, ctx, env) : null;
        const cat = first ? catalogItems(first) : [];
        report.steps.catalog = { items: cat.length };
        if (cat.length && HAS.meta) {
          const meta = buildMeta(await runRole("meta", { id: fromId(cat[0].id) }, ctx, env), cat[0].id);
          report.steps.meta = { ok: !!meta, name: meta?.name, episodes: meta?.videos?.length ?? 0, noEmptyStrings: !JSON.stringify(meta).includes('":""') };
          if (HAS.streams && meta) {
            const vid = meta.videos?.[0]?.id || cat[0].id;
            const parts = vid.split(":");
            const inputs = { id: fromId(parts[0]) };
            if (parts.length >= 3) { inputs.season = parts[1]; inputs.episode = parts[2]; }
            const sr = await runRole("streams", inputs, ctx, env);
            report.steps.streams = { count: buildStreams(sr).length };
          }
        }
        report.ok = cat.length > 0;
        return json(report, 200, "no-store");
      }

      // /meta/<type>/<id>.json
      m = pathname.match(/^\/meta\/([^/]+)\/(.+)\.json$/);
      if (m && m[1] === TYPE && HAS.meta) {
        let id = m[2];
        try { id = decodeURIComponent(m[2]); } catch {}
        const raw = fromId(id);
        try {
          const r = await runRole("meta", { id: raw }, ctx, env);
          const meta = buildMeta(r, id);
          if (!meta) throw new Error("meta came back without a name");
          if (nuvio && meta.videos) meta.videos = meta.videos.map((v) => ({ ...v, name: v.title }));
          return json(withDebug({ meta }, r));
        } catch (err) {
          // Site unreachable from the Worker: answer with a minimal valid meta (title from the id)
          // so Stremio shows the item instead of "No metadata found".
          const slug = decodeURIComponent(String(raw).split(/[?#]/)[0]).split("/").filter(Boolean).pop() || "Item";
          return json({ meta: { id, type: TYPE, name: slug.replace(/[-_]+/g, " ") }, error: err.message });
        }
      }

      // /stream/<type>/<id>.json  (id = meta id, or "<metaId>:<season>:<episode>" / an episode's own id)
      m = pathname.match(/^\/stream\/([^/]+)\/(.+)\.json$/);
      if (m && m[1] === TYPE && HAS.streams) {
        const rawId = decodeURIComponent(m[2]);
        const parts = rawId.split(":");
        const inputs = { id: fromId(parts[0]) };
        if (parts.length >= 3) {
          const season = parseInt(parts[1], 10), episode = parseInt(parts[2], 10);
          if (Number.isFinite(season)) inputs.season = String(season);
          if (Number.isFinite(episode)) inputs.episode = String(episode);
        }
        const r = await runRole("streams", inputs, ctx, env);
        return json(withDebug({ streams: buildStreams(r) }, r), 200, "no-store");
      }
    } catch (err) {
      // Empty-but-valid payloads keep Stremio from showing a hard error.
      const empty = pathname.startsWith("/catalog") ? { metas: [] }
        : pathname.startsWith("/meta") ? { meta: null }
        : { streams: [] };
      return json({ ...empty, error: err.message }, 200, pathname.startsWith("/stream") ? "no-store" : "max-age=60");
    }

    return json({ error: "Not Found" }, 404);
  }
};
"""#
}
