// Verifies the release web build under CSP + Trusted Types in headless
// Chromium (Chrome, Brave, etc.). Requires a prior `flutter build web --release`.
//
// Usage:
//   node tool/check_web_trusted_types.mjs [build/web] [browser-executable]
//
// Exit code 0 means the app loaded and the Trusted Types allowlist is enforced.

import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, normalize, resolve } from 'node:path';

const root = resolve(process.argv[2] ?? 'build/web');
const browser =
  process.argv[3] ??
  process.env.CHROME_PATH ??
  [
    '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
  ].find((candidate) => existsSync(candidate));

if (!browser) {
  console.error('No Chromium browser found; pass the executable path.');
  process.exit(2);
}
if (!existsSync(join(root, 'index.html'))) {
  console.error(`Build not found at ${root}. Run: fvm flutter build web --release`);
  process.exit(2);
}

const mime = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.css': 'text/css; charset=utf-8',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
};

const server = createServer((req, res) => {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  let filePath = normalize(join(root, decodeURIComponent(url.pathname)));
  if (!filePath.startsWith(root)) {
    res.writeHead(403).end();
    return;
  }
  if (existsSync(filePath) && statSync(filePath).isDirectory()) {
    filePath = join(filePath, 'index.html');
  }
  if (!existsSync(filePath)) {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, {
    'content-type': mime[extname(filePath)] ?? 'application/octet-stream',
  });
  res.end(readFileSync(filePath));
});

const listen = (server) =>
  new Promise((resolveListen, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolveListen(server.address().port));
  });

const sleep = (ms) => new Promise((resolveSleep) => setTimeout(resolveSleep, ms));

async function main() {
  const port = await listen(server);
  const profile = mkdtempSync(join(tmpdir(), 'forevernote-web-tt-'));
  const debugPort = 9300 + Math.floor(Math.random() * 500);
  const child = spawn(
    browser,
    [
      '--headless=new',
      '--no-sandbox',
      '--disable-gpu',
      `--remote-debugging-port=${debugPort}`,
      `--user-data-dir=${profile}`,
      'about:blank',
    ],
    { stdio: ['ignore', 'ignore', 'pipe'] },
  );

  try {
    let target;
    for (let attempt = 0; attempt < 60 && !target; attempt++) {
      try {
        const targets = await fetch(`http://127.0.0.1:${debugPort}/json`).then(
          (response) => response.json(),
        );
        target = targets.find((item) => item.type === 'page');
      } catch (_) {
        await sleep(250);
      }
    }
    if (!target) {
      throw new Error('Browser DevTools endpoint did not start');
    }

    const socket = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((resolveOpen, reject) => {
      socket.onopen = resolveOpen;
      socket.onerror = reject;
    });

    let nextId = 1;
    const pending = new Map();
    const problems = [];
    socket.onmessage = (event) => {
      const message = JSON.parse(event.data);
      if (message.id && pending.has(message.id)) {
        pending.get(message.id)(message);
        pending.delete(message.id);
        return;
      }
      if (message.method === 'Runtime.exceptionThrown') {
        const details = message.params.exceptionDetails;
        problems.push(`EXCEPTION ${details?.text ?? ''} ${details?.exception?.description ?? ''}`.trim());
      } else if (message.method === 'Runtime.consoleAPICalled') {
        const text = message.params.args
          .map((argument) => argument.value ?? argument.description ?? '')
          .join(' ');
        if (
          message.params.type === 'error' &&
          !text.includes('evil-policy') &&
          !text.includes("'TrustedScriptURL'")
        ) {
          problems.push(`CONSOLE(${message.params.type}) ${text}`);
        }
      } else if (message.method === 'Log.entryAdded') {
        const entry = message.params.entry;
        const expectedProbe =
          entry.text.includes('evil-policy') ||
          entry.text.includes("'TrustedScriptURL'");
        if (
          !expectedProbe &&
          (entry.level === 'error' ||
            /trusted|content security policy|csp|refused/i.test(entry.text))
        ) {
          problems.push(`LOG(${entry.level}) ${entry.text}`);
        }
      }
    };
    const send = (method, params = {}) =>
      new Promise((resolveSend) => {
        const id = nextId++;
        pending.set(id, resolveSend);
        socket.send(JSON.stringify({ id, method, params }));
      });
    const evaluate = async (expression) => {
      const result = await send('Runtime.evaluate', {
        expression,
        returnByValue: true,
        awaitPromise: true,
      });
      return result.result?.result?.value;
    };

    await send('Runtime.enable');
    await send('Log.enable');
    await send('Page.enable');
    await send('Page.navigate', { url: `http://127.0.0.1:${port}/` });

    let loaded = false;
    for (let attempt = 0; attempt < 60 && !loaded; attempt++) {
      await sleep(500);
      loaded = await evaluate(
        "!!document.querySelector('flutter-view') && !!document.querySelector('flt-glass-pane')",
      );
    }

    const summary = await evaluate(`({
      hasTrustedTypes: typeof trustedTypes !== 'undefined',
      defaultPolicy: typeof trustedTypes !== 'undefined' ? trustedTypes.defaultPolicy : 'missing',
      flutterView: !!document.querySelector('flutter-view'),
      glassPane: !!document.querySelector('flt-glass-pane'),
      disallowedPolicy: (() => {
        try {
          trustedTypes.createPolicy('evil-policy', { createScriptURL: (u) => u });
          return 'allowed';
        } catch (error) {
          return 'blocked:' + error.name;
        }
      })(),
      directScriptSrc: (() => {
        const script = document.createElement('script');
        try {
          script.src = 'https://cdn.jsdelivr.net/npm/tesseract.js@6.0.1/dist/tesseract.min.js';
          return 'assigned';
        } catch (error) {
          return 'blocked:' + error.name;
        }
      })(),
      tesseractPolicy: (() => {
        try {
          const policy = trustedTypes.createPolicy('flutter-tesseract', {
            createScriptURL: (url) => url,
          });
          const script = document.createElement('script');
          script.src = policy.createScriptURL(
            'https://cdn.jsdelivr.net/npm/tesseract.js@6.0.1/dist/tesseract.min.js',
          );
          return 'assigned:' + script.src;
        } catch (error) {
          return 'error:' + error.name + ':' + error.message;
        }
      })(),
    })`);

    socket.close();

    const ok =
      loaded &&
      summary?.hasTrustedTypes === true &&
      summary?.defaultPolicy === null &&
      summary?.disallowedPolicy === 'blocked:TypeError' &&
      summary?.directScriptSrc === 'blocked:TypeError' &&
      String(summary?.tesseractPolicy).startsWith('assigned:https://cdn.jsdelivr.net/');

    console.log(JSON.stringify({ ok, loaded, summary, problems }, null, 2));
    if (!ok || problems.length > 0) {
      process.exitCode = 1;
    }
  } finally {
    child.kill('SIGKILL');
    server.close();
    rmSync(profile, { recursive: true, force: true });
  }
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
