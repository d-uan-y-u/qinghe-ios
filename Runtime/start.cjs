'use strict';
// NodeMobile runs this entry once for the lifetime of the iOS process.
// It keeps serving while an imported subscription is hot-swapped in the background.
const http = require('node:http');
const net = require('node:net');
const fs = require('node:fs');
const path = require('node:path');
const [root, stateFile] = process.argv.slice(2);
const liveFile = path.join(root, 'live.json');
const requestFile = path.join(root, 'reload-request');
const resultFile = path.join(root, 'reload-result.json');
const restartFile = path.join(root, 'restart-request');
const restartResultFile = path.join(root, 'restart-result.json');
const logFile = path.join(root, 'cat-runtime.log');
function log(...args) {
  try { fs.appendFileSync(logFile, new Date().toISOString() + ' ' + args.map(String).join(' ') + '\n'); } catch {}
}
// —— 防猫源把 V8 撑爆：个别猫源会在错误日志 / 定时器里对超大对象或循环错误对象做 JSON.stringify，
// iOS 上的 V8（--jitless）内存不够时不是抛异常，而是直接 FatalProcessOutOfMemory -> abort() 杀掉整个 App。
// 预检到异常大对象时不再抛错（抛错会把猫源自己的弹幕、接口请求变成 500），而是返回一段很短的
// JSON 摘要代替完整序列化：日志/错误上报照常进行，响应数据正常返回，内存也不会被撑爆。
const nativeJSONStringify = JSON.stringify;
const JSON_GUARD = { maxNodes: 300000, maxDepth: 120, maxString: 16 * 1024 * 1024 };
function jsonTooLargeReason(value) {
  if (value === null || typeof value !== 'object') {
    return (typeof value === 'string' && value.length > JSON_GUARD.maxString) ? '字符串过长' : '';
  }
  let nodes = 0;
  const stack = [value, 0];
  while (stack.length) {
    const depth = stack.pop();
    const current = stack.pop();
    if (current === null || typeof current !== 'object') continue;
    if (depth > JSON_GUARD.maxDepth) return '嵌套过深';
    if (++nodes > JSON_GUARD.maxNodes) return '节点过多';
    // Buffer / TypedArray / ArrayBuffer 不展开索引键，避免对大块二进制做 Object.keys。
    if (ArrayBuffer.isView(current) || current instanceof ArrayBuffer) {
      if (current.byteLength > JSON_GUARD.maxString) return '二进制数据过长';
      continue;
    }
    if (Array.isArray(current)) {
      const len = current.length;
      if (len > JSON_GUARD.maxNodes) return '数组过长';
      for (let i = 0; i < len; i++) {
        const item = current[i];
        if (item !== null && typeof item === 'object') stack.push(item, depth + 1);
        else if (typeof item === 'string' && item.length > JSON_GUARD.maxString) return '字符串过长';
        else if (++nodes > JSON_GUARD.maxNodes) return '节点过多';
      }
    } else {
      let fields = 0;
      for (const key in current) {
        if (!Object.prototype.hasOwnProperty.call(current, key)) continue;
        if (++fields > JSON_GUARD.maxNodes) return '字段过多';
        const item = current[key];
        if (item !== null && typeof item === 'object') stack.push(item, depth + 1);
        else if (typeof item === 'string' && item.length > JSON_GUARD.maxString) return '字符串过长';
        else if (++nodes > JSON_GUARD.maxNodes) return '节点过多';
      }
    }
  }
  return '';
}
function jsonGuardPreview(value, reason) {
  try {
    if (Array.isArray(value)) {
      return nativeJSONStringify({
        qingheGuard: reason,
        arrayLength: value.length,
        preview: value.slice(0, 2).map(item => {
          if (item === null || typeof item !== 'object') return typeof item === 'string' ? item.slice(0, 80) : item;
          if (Array.isArray(item)) return '[Array ' + item.length + ']';
          return Object.keys(item).slice(0, 8);
        })
      });
    }
    if (value && typeof value === 'object') {
      return nativeJSONStringify({ qingheGuard: reason, keys: Object.keys(value).slice(0, 12) });
    }
    if (typeof value === 'string') return nativeJSONStringify({ qingheGuard: reason, text: value.slice(0, 200) });
    return '"[qinghe-guard]"';
  } catch (_) {
    return '"[qinghe-guard]"';
  }
}
let lastGuardLogAt = 0;
JSON.stringify = function guardedJSONStringify(value, replacer, space) {
  const reason = jsonTooLargeReason(value);
  if (reason) {
    const now = Date.now();
    if (now - lastGuardLogAt > 5000) {
      lastGuardLogAt = now;
      log('JSON.stringify guard replaced large value:', reason);
    }
    return jsonGuardPreview(value, reason);
  }
  return nativeJSONStringify.apply(JSON, arguments);
};
// A stray async error inside a site must never kill the local source process.
process.on('uncaughtException', error => {
  log('uncaughtException', error && error.stack ? error.stack : error);
});
process.on('unhandledRejection', error => {
  log('unhandledRejection', error && error.stack ? error.stack : error);
});
function writeJSON(file, data) {
  try {
    const temp = file + '.tmp-' + process.pid;
    fs.writeFileSync(temp, JSON.stringify(data));
    fs.renameSync(temp, file);
  } catch (error) { log('writeJSON', file, error && error.message); }
}
function publishLive(data) { writeJSON(liveFile, data); }
function publishHandshake(data) {
  try { writeJSON(stateFile, data); } catch {}
  publishLive(data);
}
// Keep all servers created by the subscription on the phone.
const listen = net.Server.prototype.listen;
net.Server.prototype.listen = function (...args) {
  if (typeof args[0] === 'object' && args[0]?.port != null) {
    args[0] = {...args[0], host:'127.0.0.1'};
  } else if (/^\d+$/.test(String(args[0]))) {
    if (typeof args[1] === 'string') args[1] = '127.0.0.1';
    else args.splice(1, 0, '127.0.0.1');
  }
  return listen.apply(this, args);
};
process.env.NODE_PATH = root;
process.env.DEV_HTTP_PORT = '0';
process.env.NODE_ENV = 'production';
process.env.WS_NO_BUFFER_UTIL = '1';
process.env.WS_NO_UTF_8_VALIDATE = '1';
const modules = require('node:module');
process.env.NODE_PATH = path.join(__dirname, 'node_modules');
modules._initPaths();
process.env.NODE_PATH = root;
globalThis.catDartServerPort = () => 0;
globalThis.messageToDart = async () => null;
let active;
let reloading = false;
let restarting = false;
globalThis.catServerFactory = handler => {
  const server = http.createServer(handler);
  // URLSession 会复用空闲的 HTTP/1.1 长连接，而 Node 默认 5 秒就关掉 keep-alive；
  // 空闲后再发 POST 会撞上已关闭的连接（NSURLErrorNetworkConnectionLost），表现就是猫源用一会儿就“断连”。
  // 这里把服务端 keep-alive 拉长到 5 分钟，客户端再配一次断线重试，两边都不再误伤。
  server.keepAliveTimeout = 300000;
  server.headersTimeout = 305000;
  server.requestTimeout = 0;
  const current = active;
  current.server = server;
  server.once('listening', () => {
    const address = server.address();
    if (address && typeof address === 'object') current.port = address.port;
  });
  return server;
};
function sleep(ms) { return new Promise(resolve => setTimeout(resolve, ms)); }
async function stopVersion(version) {
  if (!version) return;
  const server = version.server;
  if (server) {
    try {
      await Promise.race([
        new Promise(resolve => { try { server.close(() => resolve()); } catch { resolve(); } }),
        sleep(1600)
      ]);
    } catch {}
  }
  try {
    if (version.source && typeof version.source.stop === 'function') {
      await Promise.race([Promise.resolve(version.source.stop()).catch(() => {}), sleep(2600)]);
    }
  } catch {}
}
function pushDanmaku(name, url, out) {
  const clean = String(url || '').trim();
  if (!clean || clean.length > 600 || /^(false|true|null|undefined)$/i.test(clean)) return;
  if (!/^(https?:)?\/\//i.test(clean) && !/^\//.test(clean) && !clean.includes('{')) return;
  if (out.some(item => item.url === clean)) return;
  out.push({ name: String(name || '').trim() || ('猫源弹幕 ' + (out.length + 1)), url: clean });
}
function collectDanmakuValue(value, out, keyName) {
  if (typeof value === 'string') { pushDanmaku(keyName, value, out); return; }
  if (Array.isArray(value)) { value.forEach(item => collectDanmakuValue(item, out, keyName)); return; }
  if (!value || typeof value !== 'object') return;
  const url = value.url || value.api || value.apiUrl || value.api_url || value.base || value.baseUrl || value.host || value.endpoint || '';
  const name = value.name || value.title || value.label || value.id || keyName || '';
  if (typeof url === 'string' && url) { pushDanmaku(name, url, out); return; }
  for (const [k, v] of Object.entries(value)) {
    if (typeof v === 'string' && (/^(https?:)?\/\//.test(v) || v.includes('{'))) pushDanmaku(k, v, out);
  }
}
function collectDanmaku(node, out, depth) {
  if (!node || typeof node !== 'object' || depth > 4) return;
  const entries = Array.isArray(node) ? node.map(item => ['', item]) : Object.entries(node);
  for (const [key, value] of entries) {
    if (/danmaku|danmu/i.test(key)) collectDanmakuValue(value, out, '');
    else if (value && typeof value === 'object') collectDanmaku(value, out, depth + 1);
  }
}
function extractDanmaku(body) {
  const out = [];
  try { collectDanmaku(body, out, 0); } catch {}
  return out.slice(0, 24);
}
// 猫源自带的「配置中心」：多数源会挂一个名字带「配置/设置」或 api 带 baseset/website 的站点，实际页面由本机服务提供。
// 这里只做只读探测，找到能返回 HTML 的页面路径（例如 /website），交给 App 在网盘管理里用内嵌网页打开。
function isConfigSite(site) {
  if (!site || typeof site !== 'object') return false;
  const name = String(site.name || site.key || '');
  const api = String(site.api || '');
  return /配置|设置|設定|config|setting|baseset|website/i.test(name) || /baseset|website|config|setting/i.test(api);
}
function probeHTML(base, pathname, timeout = 2200) {
  return new Promise(resolve => {
    let settled = false;
    const finish = value => { if (!settled) { settled = true; resolve(value); } };
    try {
      const request = http.get(base + pathname, response => {
        const type = String(response.headers['content-type'] || '').toLowerCase();
        let head = '';
        response.setEncoding('utf8');
        response.on('data', chunk => { if (head.length < 800) head += chunk; });
        response.on('end', () => {
          const look = head.trim().toLowerCase();
          const html = type.includes('text/html') || look.startsWith('<!doctype') || look.startsWith('<html');
          finish(response.statusCode === 200 && html);
        });
        response.on('error', () => finish(false));
      });
      request.setTimeout(timeout, () => { try { request.destroy(); } catch {} finish(false); });
      request.on('error', () => finish(false));
    } catch { finish(false); }
  });
}
function configPageCandidates(body, rawSites) {
  const list = [];
  const push = value => {
    let clean = String(value || '').trim();
    if (!clean) return;
    if (/^https?:\/\/(127\.0\.0\.1|localhost|\[::1\])/i.test(clean)) {
      try { const parsed = new URL(clean); clean = parsed.pathname + (parsed.search || ''); } catch { return; }
    }
    if (!clean.startsWith('/')) clean = '/' + clean;
    clean = clean.split('#')[0];
    if (clean.length > 180) return;
    if (!list.includes(clean)) list.push(clean);
  };
  for (const site of rawSites) {
    if (!isConfigSite(site)) continue;
    const api = String(site.api || '');
    if (/^(\/|https?:\/\/)/i.test(api)) push(api);
  }
  const scan = (node, depth, keyName) => {
    if (!node || typeof node !== 'object' || depth > 3) return;
    const entries = Array.isArray(node) ? node.map(item => ['', item]) : Object.entries(node);
    for (const [key, value] of entries) {
      if (typeof value === 'string') {
        const hay = key + ' ' + keyName;
        if (/(website|config|setting|baseset|panel|admin)/i.test(hay) && /^(\/|https?:\/\/)/i.test(value.trim())) push(value);
      } else if (value && typeof value === 'object') scan(value, depth + 1, key);
    }
  };
  try { scan(body, 0, ''); } catch {}
  for (const path of ['/website', '/config', '/settings', '/setting', '/admin', '/baseset', '/panel', '/configcenter', '/config-center', '/manage', '/']) push(path);
  return list.slice(0, 16);
}
async function discoverConfigPage(base, body, rawSites) {
  const candidates = configPageCandidates(body, rawSites);
  const checks = await Promise.all(candidates.map(path => probeHTML(base, path).then(ok => (ok ? path : ''))));
  return checks.find(Boolean) || '';
}
async function startVersion(dir) {
  const version = { phase: 'config', startedAt: Date.now() };
  active = version;
  const configPath = path.join(dir, 'index.config.js');
  const scriptPath = path.join(dir, 'index.js');
  // 重启/热更新时同一个目录可能被重新 require；清掉旧缓存才能真正创建新服务、新端口。
  for (const file of [configPath, scriptPath]) {
    try { delete require.cache[require.resolve(file)]; } catch {}
  }
  const config = fs.existsSync(configPath) ? require(configPath) : {server:{}};
  version.phase = 'script';
  const source = require(scriptPath);
  version.source = source;
  version.phase = 'start';
  await source.start(config.default || config);
  version.phase = 'listen';
  for (let i = 0; i < 400 && !version.port; i++) await sleep(50);
  if (!version.port) throw Error('listen');
  const base = 'http://127.0.0.1:' + version.port;
  version.phase = 'sites';
  // The local handshake uses Node HTTP. It does not need fetch's WebAssembly parser.
  const body = await new Promise((resolve, reject) => {
    const request = http.get(base + '/config', response => {
      if (response.statusCode !== 200) {
        response.resume();
        reject(new Error('config response'));
        return;
      }
      let data = '';
      let oversized = false;
      response.setEncoding('utf8');
      response.on('data', chunk => {
        if (oversized) return;
        data += chunk;
        // 配置 JSON 超过 48MB 视为异常源，直接放弃，免得把 V8 堆撑爆。
        if (data.length > 48 * 1024 * 1024) {
          oversized = true;
          data = '';
          try { request.destroy(); } catch {}
          reject(new Error('config too large'));
        }
      });
      response.on('error', reject);
      response.on('end', () => {
        try { resolve(JSON.parse(data)); } catch (error) { reject(error); }
      });
    });
    request.setTimeout(30000, () => request.destroy(new Error('config timeout')));
    request.on('error', reject);
  });
  const rawSites = (body.video?.sites || body.sites || []).filter(site => site && typeof site === 'object');
  const sites = rawSites.filter(site => typeof site.api === 'string' && site.api.startsWith('/'));
  if (!sites.length) throw Error('sites');
  const danmaku = extractDanmaku(body);
  const configSites = rawSites.filter(isConfigSite)
    .map(site => ({ name: String(site.name || site.key || '配置中心'), api: String(site.api || '') }))
    .slice(0, 6);
  let configPage = '';
  try { configPage = await discoverConfigPage(base, body, rawSites); } catch {}
  return {
    version,
    port: version.port,
    sites: sites.map(site => ({name:site.name || site.key, api:site.api})),
    danmaku,
    configPage,
    configSites
  };
}
function swapDirs(current, pending, previous) {
  fs.rmSync(previous, {recursive:true, force:true});
  let movedOld = false;
  if (fs.existsSync(current)) {
    fs.renameSync(current, previous);
    movedOld = true;
  }
  try {
    fs.renameSync(pending, current);
  } catch (error) {
    if (movedOld && !fs.existsSync(current) && fs.existsSync(previous)) {
      try { fs.renameSync(previous, current); } catch {}
    }
    throw error;
  }
}
let generation = Date.now();
async function processReload(current, pending, previous) {
  if (reloading || restarting) return;
  if (!fs.existsSync(requestFile) || !fs.existsSync(pending)) return;
  reloading = true;
  const old = active;
  log('reload begin');
  try {
    let next;
    try {
      next = await startVersion(pending);
    } catch (error) {
      const failedPhase = active?.phase || 'startup';
      try { await stopVersion(active); } catch {}
      active = old;
      try { fs.rmSync(pending, {recursive:true, force:true}); } catch {}
      try { fs.rmSync(requestFile, {force:true}); } catch {}
      writeJSON(resultFile, {ok:false, message:String(error && error.message ? error.message : error), phase:failedPhase, at:Date.now()});
      log('reload start failed', failedPhase, error && error.stack ? error.stack : error);
      return;
    }
    swapDirs(current, pending, previous);
    await stopVersion(old);
    active = next.version;
    generation = Math.max(Date.now(), generation + 1);
    const live = {port: next.port, sites: next.sites, danmaku: next.danmaku, configPage: next.configPage, configSites: next.configSites, generation, reloaded: true, at: Date.now()};
    publishLive(live);
    writeJSON(resultFile, {ok:true, generation, port: next.port, at: Date.now()});
    try { fs.rmSync(requestFile, {force:true}); } catch {}
    log('reload ok', next.port, next.sites.length);
  } catch (error) {
    log('reload failed', error && error.stack ? error.stack : error);
    if (active && active !== old) {
      try { await stopVersion(active); } catch {}
    }
    active = old;
    try { fs.rmSync(pending, {recursive:true, force:true}); } catch {}
    try { fs.rmSync(requestFile, {force:true}); } catch {}
    writeJSON(resultFile, {ok:false, message:String(error && error.message ? error.message : error), at:Date.now()});
  } finally {
    reloading = false;
  }
}
async function processRestart(current, previous) {
  if (reloading || restarting) return;
  if (!fs.existsSync(restartFile)) return;
  restarting = true;
  const old = active;
  log('restart begin');
  try {
    // 先清理旧的本地 HTTP 服务，再重新加载同一份猫源脚本，避免旧端口失效后一直“稍后恢复”。
    try { await stopVersion(old); } catch {}
    const dir = fs.existsSync(current) ? current : previous;
    if (!dir || !fs.existsSync(dir)) throw Error('没有可用的猫源脚本');
    active = null;
    const next = await startVersion(dir);
    active = next.version;
    generation = Math.max(Date.now(), generation + 1);
    const live = {port: next.port, sites: next.sites, danmaku: next.danmaku, configPage: next.configPage, configSites: next.configSites, generation, reloaded: true, restarted: true, at: Date.now()};
    publishLive(live);
    writeJSON(restartResultFile, {ok:true, generation, port: next.port, at: Date.now()});
    log('restart ok', next.port, next.sites.length);
  } catch (error) {
    log('restart failed', error && error.stack ? error.stack : error);
    active = old || null;
    writeJSON(restartResultFile, {ok:false, message:String(error && error.message ? error.message : error), at: Date.now()});
  } finally {
    try { fs.rmSync(restartFile, {force:true}); } catch {}
    restarting = false;
  }
}
function tickReloadAndRestart(current, pending, previous) {
  processRestart(current, previous).finally(() => processReload(current, pending, previous));
}
async function main() {
  active = { phase: 'runtime' };
  // Node 18's built-in fetch uses a WebAssembly parser unavailable with --jitless.
  let importError = null;
  try {
    const web = await import('./node_modules/node-fetch/src/index.js');
    Object.assign(globalThis, {
      fetch: web.default, Headers: web.Headers, Request: web.Request, Response: web.Response,
      FormData: web.FormData, Blob: web.Blob, File: web.File
    });
  } catch (error) { importError = error; throw error; }
  const current = path.join(root, 'current');
  const pending = path.join(root, 'pending');
  const previous = path.join(root, 'previous');
  if (!fs.existsSync(current) && fs.existsSync(previous)) fs.renameSync(previous, current);
  let fallback = false;
  if (fs.existsSync(pending)) {
    try {
      const next = await startVersion(pending);
      swapDirs(current, pending, previous);
      active = next.version;
      generation = Math.max(Date.now(), generation + 1);
      publishHandshake({port: next.port, sites: next.sites, danmaku: next.danmaku, configPage: next.configPage, configSites: next.configSites, generation, reloaded: true, at: Date.now()});
      log('startup with pending ok', next.port);
      setInterval(() => { tickReloadAndRestart(current, pending, previous); }, 700);
      return;
    } catch (error) {
      log('startup pending failed', error && error.stack ? error.stack : error);
      fallback = true;
      const failedPhase = active?.phase || 'startup';
      try { await stopVersion(active); } catch {}
      active = null;
      try { fs.rmSync(pending, {recursive:true, force:true}); } catch {}
      if (!fs.existsSync(current) && fs.existsSync(previous)) fs.renameSync(previous, current);
      if (!fs.existsSync(current)) {
        publishHandshake({error: failedPhase, at: Date.now()});
        return;
      }
    }
  }
  try {
    const next = await startVersion(current);
    active = next.version;
    publishHandshake({port: next.port, sites: next.sites, danmaku: next.danmaku, configPage: next.configPage, configSites: next.configSites, generation, fallback, at: Date.now()});
    log('startup ok', next.port, 'fallback', fallback);
  } catch (error) {
    log('startup failed', error && error.stack ? error.stack : error);
    publishHandshake({error: active?.phase || 'startup', at: Date.now()});
    return;
  }
  setInterval(() => { tickReloadAndRestart(current, pending, previous); }, 700);
}
main().catch(error => {
  log('main failed', error && error.stack ? error.stack : error);
  publishHandshake({error: active?.phase || 'startup', at: Date.now()});
});