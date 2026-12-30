// Serves the page and passes /api/v1 to the devnet, whose HTTP service answers no cross-origin request.
// usage: node serve.js <port> <site folder> <devnet provider URL> <network time folder>
import { createServer, request } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';

const [port, site, provider, time] = process.argv.slice(2);
const types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
};

createServer(async (incoming, outgoing) => {
  const { pathname, search } = new URL(incoming.url, 'http://localhost');
  if (pathname.startsWith('/api/v1/')) {
    const target = new URL(provider + pathname.slice('/api/v1'.length) + search);
    const headers = { ...incoming.headers, host: target.host };
    const passed = request(target, { method: incoming.method, headers }, (answer) => {
      outgoing.writeHead(answer.statusCode, answer.headers);
      answer.pipe(outgoing);
    });
    passed.on('error', (error) => outgoing.writeHead(502).end(error.message));
    incoming.pipe(passed);
    return;
  }
  const name = normalize(pathname === '/' ? '/index.html' : pathname);
  try {
    const body = await readFile(
      name.startsWith('/time/') ? join(time, name.slice(6)) : join(site, name),
    );
    outgoing
      .writeHead(200, {
        'content-type': types[extname(name)] ?? 'application/octet-stream',
        'content-length': body.length,
      })
      .end(body);
  } catch {
    outgoing.writeHead(404).end();
  }
}).listen(Number(port), '127.0.0.1', function () {
  console.log(`http://127.0.0.1:${this.address().port}/`);
});
