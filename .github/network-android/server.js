// Local server for run.sh and run-mac.sh, Node built-ins only: node server.js <certs dir>; every listener binds 127.0.0.1.
'use strict';
const http = require('http'), https = require('https'), http2 = require('http2'), net = require('net');
const fs = require('fs'), zlib = require('zlib');

const certs = process.argv[2];
const tls = (name) => ({ key: fs.readFileSync(`${certs}/${name}.key`), cert: fs.readFileSync(`${certs}/${name}.crt`) });
// NET_TEST_PORT_OFFSET, when set, is added to every port.
const OFFSET = Number(process.env.NET_TEST_PORT_OFFSET || 0);
const PORTS = { main: 19443, pinned: 19445, h1: 19446, untrusted: 19444, hold: 19447, clear: 19080 };
for (const k in PORTS) PORTS[k] += OFFSET;

// What each request of a case carried, per hop, for the app to read back from /hops.
const hops = new Map();
const held = [];

function record(c, req, rest) {
  const hop = { req, rest, t0: Date.now(), body: 0, closed: null, done: false };
  if (!hops.has(c)) hops.set(c, []);
  hops.get(c).push(hop);
  req.on('data', (d) => { hop.body += d.length; });
  return hop;
}

function describe(hop, cancelAt) {
  const h = hop.req.headers, host = h.host || h[':authority'] || '-';
  let s = `${hop.req.method} ${host}/${hop.rest} v${hop.req.httpVersion} b${hop.body} ct=${h['content-type'] || '-'} xa=${h['x-app'] || '-'}`;
  if (hop.closed !== null) s += cancelAt === null ? ' closed' : (hop.closed - cancelAt < 1000 ? ' closed<1s' : ' closed-late');
  else if (!hop.done) s += ' open';
  return s;
}

function cancelAt(q) { return q.has('cd') ? Number(q.get('cd')) : null; }

function hopsReply(q, res) {
  const c = q.get('c'), at = cancelAt(q);
  if (c === '@hold') {
    const last = held[held.length - 1];
    const state = last ? (last.closed === null ? 'open' : (at !== null && last.closed - at < 1000 ? 'closed<1s' : 'closed-late')) : 'none';
    res.end(last && 'handed' in last ? `${state} ${last.handed ? 'after-hold' : 'in-hold'}` : state);
    return;
  }
  const list = hops.get(c) || [];
  res.end(list.length ? list.map((h) => describe(h, at)).join(' | ') : 'none');
}

function isH2(req) { return req.httpVersion === '2.0'; }

// Ends the response early: 'drop' loses the connection, 'clean' closes it without an error.
function endEarly(req, res, how) {
  if (isH2(req)) {
    if (how === 'drop') req.stream.session.destroy();
    else req.stream.close(http2.constants.NGHTTP2_NO_ERROR);
  } else if (how === 'drop') res.socket.destroy();
  else res.socket.end();
}

function shortBody(req, res, q, gzip) {
  let b = Buffer.from('s'.repeat(2000));
  if (gzip) { b = zlib.gzipSync(Buffer.from(require('crypto').randomBytes(4000).toString('hex'))); res.setHeader('Content-Encoding', 'gzip'); }
  if (q.get('len') !== '0') res.setHeader('Content-Length', b.length);
  res.setHeader('Content-Type', 'text/plain');
  res.write(b.subarray(0, b.length >> 1));
  setTimeout(() => endEarly(req, res, q.get('how') || 'clean'), 200);
}

const ACTIONS = {
  text: (req, res) => { res.setHeader('Content-Type', 'text/plain'); res.end('hello world'); },
  json: (req, res) => { res.setHeader('Content-Type', 'application/json'); res.end('{"a":1,"b":[true,null]}'); },
  utf8: (req, res) => { res.setHeader('Content-Type', 'text/plain; charset=utf-8'); res.end('añ€😀z'); },
  lines: (req, res) => { res.setHeader('Content-Type', 'text/plain'); res.end('one\ntwo\r\nthree\tend\n'); },
  bin: (req, res) => {
    const b = Buffer.alloc(1024); for (let i = 0; i < b.length; i++) b[i] = i & 255;
    res.setHeader('Content-Type', 'application/octet-stream'); res.end(b);
  },
  big: (req, res) => { res.setHeader('Content-Type', 'text/plain'); res.end('z'.repeat(200000)); },
  hdr: (req, res) => {
    res.setHeader('Content-Type', 'application/json'); res.setHeader('ETag', '"v1"'); res.setHeader('X-Mixed-Case', 'v');
    res.setHeader('Cache-Control', 'no-store'); res.setHeader('Set-Cookie', ['a=1; Path=/', 'b=2']); res.end('{}');
  },
  auth: (req, res) => { res.statusCode = 401; res.setHeader('WWW-Authenticate', 'Basic realm="t"'); res.end('who'); },
  gz: (req, res) => {
    const b = zlib.gzipSync('y'.repeat(5000));
    res.setHeader('Content-Encoding', 'gzip'); res.setHeader('Content-Length', b.length); res.setHeader('Content-Type', 'text/plain'); res.end(b);
  },
  empty: (req, res, q) => { res.statusCode = Number(q.get('s')); res.end(); },
  status: (req, res, q) => {
    res.statusCode = Number(q.get('s')); res.setHeader('Content-Type', 'text/plain');
    res.end(res.statusCode === 204 ? undefined : `status ${res.statusCode}`);
  },
  // all=1 answers with every request header, sorted, instead of the short form.
  echo: (req, res, q) => {
    let n = 0; req.on('data', (d) => { n += d.length; });
    req.on('end', () => {
      const h = req.headers, ua = h['user-agent'] || '-';
      res.setHeader('Content-Type', 'text/plain');
      if (q.has('all')) res.end(`${req.method} b=${n} ${Object.keys(h).sort().map((k) => `${k}: ${h[k]}`).join('; ')}`);
      else res.end(`${req.method} b=${n} ct=${h['content-type'] || '-'} ua=${ua.split('/')[0]} xa=${h['x-app'] || '-'}`);
    });
  },
  delay: (req, res, q) => { setTimeout(() => ACTIONS.text(req, res), Number(q.get('ms'))); },
  stall: (req, res) => { setTimeout(() => res.destroy(), 60000); },
  drip: (req, res, q) => {
    const n = Number(q.get('n')), ms = Number(q.get('ms')); let i = 0;
    res.setHeader('Content-Type', 'application/octet-stream'); res.setHeader('Content-Length', n * 1000);
    const t = setInterval(() => { res.write('d'.repeat(1000)); if (++i === n) { clearInterval(t); res.end(); } }, ms);
    res.on('close', () => clearInterval(t));
  },
  slowread: (req, res, q) => {
    let n = 0; req.pause();
    const t = setInterval(() => { req.resume(); setTimeout(() => req.pause(), 20); }, 200);
    req.on('data', (d) => { n += d.length; });
    req.on('end', () => {
      clearInterval(t); res.setHeader('Content-Type', 'text/plain');
      if (q.has('to')) { res.statusCode = 307; res.setHeader('Location', q.get('to')); }
      res.end(`${req.method} b=${n}`);
    });
    res.on('close', () => clearInterval(t));
  },
  cut: (req, res) => {
    res.setHeader('Content-Length', '100000'); res.setHeader('Content-Type', 'text/plain'); res.write('c'.repeat(1000));
    setTimeout(() => endEarly(req, res, 'drop'), 200);
  },
  // Reads the whole request and loses the connection without an answer; a second copy of the request is answered.
  loseonce: (req, res) => {
    const isFirst = hops.get(req.url.split('/')[2]).length === 1;
    req.resume(); req.on('end', () => setTimeout(() => (isFirst ? endEarly(req, res, 'drop') : ACTIONS.text(req, res)), 50));
  },
  // Loses the first copy after its first body bytes; a second copy is answered.
  losemid: (req, res) => {
    const isFirst = hops.get(req.url.split('/')[2]).length === 1;
    if (isFirst) return req.once('data', () => endEarly(req, res, 'drop'));
    req.resume(); req.on('end', () => ACTIONS.text(req, res));
  },
  // HTTP/2: refuses the first copy as not processed; a second copy is answered.
  refuseonce: (req, res) => {
    const isFirst = hops.get(req.url.split('/')[2]).length === 1;
    if (isFirst && isH2(req)) return req.stream.close(http2.constants.NGHTTP2_REFUSED_STREAM);
    req.resume(); req.on('end', () => ACTIONS.text(req, res));
  },
  // Answers, then closes the connection once it is idle.
  closeidle: (req, res) => {
    const { session } = isH2(req) ? req.stream : {};
    ACTIONS.text(req, res); if (session) setTimeout(() => session.destroy(), 300);
  },
  // The same, over HTTP/1.1 too.
  idleclose: (req, res) => {
    ACTIONS.closeidle(req, res); if (!isH2(req)) setTimeout(() => req.socket.end(), 300);
  },
  short: (req, res, q) => shortBody(req, res, q, false),
  shortgz: (req, res, q) => shortBody(req, res, q, true),
  r: (req, res, q) => {
    res.statusCode = Number(q.get('s')); res.setHeader('Content-Type', 'text/plain');
    if (q.has('to')) res.setHeader('Location', q.get('to'));
    req.resume(); req.on('end', () => res.end('moved'));
  },
  chain: (req, res, q) => {
    const n = Number(q.get('n'));
    if (n === 0) return ACTIONS.text(req, res);
    res.statusCode = 302; res.setHeader('Location', `chain?n=${n - 1}`); res.end();
  },
};

function handle(req, res) {
  const [path, query = ''] = req.url.split('?');
  const q = new URLSearchParams(query);
  if (path === '/hops') return hopsReply(q, res);
  if (path === '/h1only') return h1only(q, res);
  if (path === '/cert') return useCert(q, res);
  if (path === '/closeall') { sockets.forEach((c) => c.destroy()); return res.end('closed'); }
  const m = /^\/c\/([^/]+)\/(.*)$/.exec(path);
  const action = m && ACTIONS[m[2].split('/').pop()];
  if (!action) { res.statusCode = 404; res.end('unknown'); return; }
  const hop = record(decodeURIComponent(m[1]), req, req.url.slice(m[0].length - m[2].length));
  res.on('finish', () => { hop.done = true; });
  // Node marks an HTTP/2 response as finished also when the client reset its stream.
  res.on('close', () => { if (!hop.done || (res.stream && res.stream.rstCode)) hop.closed = Date.now() - hop.t0; });
  action(req, res, q);
}

const quiet = (s) => { s.on('error', () => {}); s.on('sessionError', () => {}); s.on('clientError', () => {}); return s; };
const listen = (s, port) => quiet(s).listen(port, '127.0.0.1');

// The main port hands each connection to the HTTP/2 server, the HTTP/1.1-only one (/h1only) or a /cert server.
const secure = (name) => quiet(http2.createSecureServer({ ...tls(name), allowHTTP1: true }, handle));
const main = secure('leaf');
const h1 = https.createServer(tls('leaf'), handle);
const sessions = new Set(), sockets = new Set(), certServers = {};
let isH1only = false, cert = null, revert = null;
main.on('session', (s) => { sessions.add(s); s.on('close', () => sessions.delete(s)); });
function h1only(q, res) {
  isH1only = q.get('on') === '1';
  if (isH1only) sessions.forEach((s) => s.close());
  res.end(String(isH1only));
}
// Closes every connection to the main port, so the next request makes a new handshake with the new certificate.
function useCert(q, res) {
  const name = q.get('use');
  clearTimeout(revert);
  cert = name === 'leaf' ? null : { server: certServers[name] || (certServers[name] = secure(name)), hold: Number(q.get('hold') || 0) };
  sessions.forEach((s) => s.close());
  setTimeout(() => { sockets.forEach((c) => c.destroy()); if (res) res.end(name); }, 100);
  // A case that never restores the certificate must not break the ones after it.
  if (cert) revert = setTimeout(() => useCert(new URLSearchParams('use=leaf')), 20000);
}
function hand(c) {
  if (!cert) return (isH1only ? h1 : main).emit('connection', c);
  if (!cert.hold) return cert.server.emit('connection', c);
  // Reads the hello while holding, so a client that gives up is seen; the server reads it back after the hold.
  const { server } = cert, e = { t0: Date.now(), closed: null, handed: false }, hello = [], keep = (d) => hello.push(d);
  held.push(e);
  c.on('data', keep); c.on('close', () => { e.closed = Date.now() - e.t0; }); c.on('error', () => {});
  setTimeout(() => {
    if (e.closed !== null) return;
    c.removeListener('data', keep); c.pause(); c.unshift(Buffer.concat(hello));
    e.handed = true; server.emit('connection', c);
  }, cert.hold);
}
listen(net.createServer((c) => { sockets.add(c); c.on('close', () => sockets.delete(c)); hand(c); }), PORTS.main);
listen(http2.createSecureServer({ ...tls('leaf'), allowHTTP1: true }, handle), PORTS.pinned);
listen(h1, PORTS.h1);
listen(http2.createSecureServer({ ...tls('untrusted'), allowHTTP1: true }, handle), PORTS.untrusted);
listen(http.createServer(handle), PORTS.clear);
// Accepts and never answers, so a client waits in its TLS handshake.
listen(net.createServer((c) => {
  const e = { t0: Date.now(), closed: null }; held.push(e);
  c.on('close', () => { e.closed = Date.now() - e.t0; }); c.on('error', () => {});
  setTimeout(() => c.destroy(), 60000);
}), PORTS.hold);
// 100 ports above main, h1 and clear: after 700 ms idle, a connection's next bytes get a reset, as if closed unheard.
for (const name of ['main', 'h1', 'clear']) {
  listen(net.createServer((c) => {
    const u = net.connect(PORTS[name], '127.0.0.1');
    let last = Date.now();
    u.on('data', (d) => { last = Date.now(); c.write(d); });
    c.on('data', (d) => {
      if (Date.now() - last > 700) { c.resetAndDestroy(); u.destroy(); return; }
      last = Date.now(); u.write(d);
    });
    for (const [x, y] of [[c, u], [u, c]]) { x.on('error', () => {}); x.on('close', () => y.destroy()); }
  }), PORTS[name] + 100);
}
console.log('ready');
