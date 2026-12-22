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
  '.traineddata': 'application/octet-stream',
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
          script.src = new URL('tesseract/tesseract.min.js', location.href).href;
          return 'assigned';
        } catch (error) {
          return 'blocked:' + error.name;
        }
      })(),
    })`);

    const blobFrame = await evaluate(`(async () => {
      const iframe = document.createElement('iframe');
      iframe.style.cssText =
        'position:fixed;left:-64px;top:-64px;width:16px;height:16px;';
      let violation = null;
      const onViolation = (event) => {
        violation = event.effectiveDirective;
      };
      document.addEventListener('securitypolicyviolation', onViolation);
      const url = URL.createObjectURL(
        new Blob(['<!doctype html><title>blob-frame-ok</title>'], {
          type: 'text/html',
        }),
      );
      let assigned = true;
      let error = '';
      try {
        iframe.src = url;
      } catch (assignError) {
        assigned = false;
        error = String(assignError);
      }
      const loadedPromise = new Promise((resolve) => {
        const timer = setTimeout(() => resolve(false), 1500);
        iframe.addEventListener(
          'load',
          () => {
            clearTimeout(timer);
            resolve(iframe.contentDocument?.title === 'blob-frame-ok');
          },
          { once: true },
        );
      });
      document.body.appendChild(iframe);
      const loaded = await loadedPromise;
      const result = { assigned, loaded, violation, error };
      iframe.remove();
      URL.revokeObjectURL(url);
      document.removeEventListener('securitypolicyviolation', onViolation);
      return result;
    })()`);

    const ocr = await evaluate(`(async () => {
      try {
        const policy = trustedTypes.createPolicy('flutter-tesseract', {
          createScriptURL: (url) => {
            const parsed = new URL(url, location.href);
            if (
              parsed.origin !== location.origin ||
              !parsed.pathname.includes('/tesseract/')
            ) {
              throw new TypeError('blocked:' + url);
            }
            return url;
          },
        });
        window.__fnTrustedScriptUrl = (url) =>
          typeof url === 'string' && trustedTypes
            ? policy.createScriptURL(url)
            : url;
        await new Promise((resolve, reject) => {
          const script = document.createElement('script');
          script.src = policy.createScriptURL(
            new URL('tesseract/tesseract.min.js', location.href).href,
          );
          script.onload = resolve;
          script.onerror = () => reject(new Error('loader failed'));
          document.head.appendChild(script);
        });
        const canvas = document.createElement('canvas');
        canvas.width = 640;
        canvas.height = 180;
        const context = canvas.getContext('2d');
        context.fillStyle = 'white';
        context.fillRect(0, 0, canvas.width, canvas.height);
        context.fillStyle = 'black';
        context.font = '56px sans-serif';
        context.fillText('HELLO OCR 123', 24, 110);
        const image = canvas.toDataURL('image/png');
        const worker = await Tesseract.createWorker('eng', 1, {
          langPath: new URL('assets/assets/tessdata', location.href).href,
          workerPath: new URL('tesseract/worker.min.js', location.href).href,
          corePath: new URL(
            'tesseract/tesseract-core-simd.wasm.js',
            location.href,
          ).href,
          workerBlobURL: false,
          legacyCore: false,
          legacyLang: false,
          gzip: false,
        });
        const result = await worker.recognize(image);
        await worker.terminate();
        return { ok: true, text: result.data.text };
      } catch (error) {
        return {
          ok: false,
          error: String(error),
          stack: error && error.stack ? String(error.stack) : '',
        };
      }
    })()`);

    socket.close();

    const ocrText = String(ocr?.text ?? '').toUpperCase();
    const ok =
      loaded &&
      summary?.hasTrustedTypes === true &&
      summary?.defaultPolicy === null &&
      summary?.disallowedPolicy === 'blocked:TypeError' &&
      summary?.directScriptSrc === 'blocked:TypeError' &&
      blobFrame?.assigned === true &&
      blobFrame?.loaded === true &&
      !blobFrame?.violation &&
      ocr?.ok === true &&
      ocrText.includes('HELLO') &&
      ocrText.includes('123');

    console.log(
      JSON.stringify({ ok, loaded, summary, blobFrame, ocr, problems }, null, 2),
    );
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
