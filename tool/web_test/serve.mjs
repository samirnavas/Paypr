import { createReadStream } from 'node:fs';
import { readFile, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../build/web', import.meta.url));
const config = JSON.parse(await readFile(new URL('../../vercel.json', import.meta.url)));
const types = {
  '.css': 'text/css', '.html': 'text/html', '.js': 'text/javascript',
  '.json': 'application/json', '.png': 'image/png', '.svg': 'image/svg+xml',
  '.wasm': 'application/wasm', '.ttf': 'font/ttf', '.otf': 'font/otf',
};

async function serveStatic(pathname, response) {
  const entry = pathname === '/' || pathname === '/auth/callback' ? '/index.html' : pathname;
  try {
    const file = resolve(root, `.${decodeURIComponent(entry)}`);
    if (!file.startsWith(root + sep)) throw new Error('Outside output directory');
    const info = await stat(file);
    if (!info.isFile()) throw new Error('Not a file');

    const headers = {
      'Content-Type': types[extname(file)] ?? 'application/octet-stream',
      'Content-Length': info.size,
    };
    for (const rule of config.headers) {
      if (rule.source === '/(.*)' || rule.source === pathname) {
        for (const { key, value } of rule.headers) headers[key] = value;
      }
    }
    response.writeHead(200, headers);
    createReadStream(file).pipe(response);
  } catch {
    response.writeHead(404).end();
  }
}

for (const port of [4173, 4174, 4175, 4176]) {
  let online = true;
  createServer((request, response) => {
    const url = new URL(request.url, 'http://localhost');
    if (request.method === 'POST' && url.pathname === '/__paypr_test_network') {
      online = url.searchParams.get('online') === '1';
      response.writeHead(204).end();
    } else if (!online) {
      request.socket.destroy();
    } else {
      void serveStatic(url.pathname, response);
    }
  }).listen(port, '127.0.0.1');
}
