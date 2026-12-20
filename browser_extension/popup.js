const MAX_CAPTURE_TEXT = 16000;
const MAX_CAPTURE_URL = 32000;
const defaultUrl = 'http://localhost:8080/';
let lastValidUrl = defaultUrl;

// Only allow https app URLs (plus loopback http for local development) so a
// typo or a hostile page can never point captures at a plaintext endpoint.
function isAllowedAppUrl(value) {
  try {
    const url = new URL(value);
    if (url.protocol === 'https:') {
      return true;
    }
    return (
      url.protocol === 'http:' &&
      (url.hostname === 'localhost' ||
        url.hostname === '127.0.0.1' ||
        url.hostname === '[::1]')
    );
  } catch {
    return false;
  }
}

function truncateCaptureText(text) {
  return text.length > MAX_CAPTURE_TEXT
    ? `${text.slice(0, MAX_CAPTURE_TEXT)}\n…`
    : text;
}

// Pure capture-payload builder (unit-tested under Node): validates the app
// URL, truncates the text and guards the total URL length.
function buildCaptureTargetUrl(appUrl, page) {
  if (!isAllowedAppUrl(appUrl)) {
    return { error: 'invalid-url' };
  }
  const base = new URL(appUrl);
  base.searchParams.set('captureTitle', page.title || '');
  base.searchParams.set('captureUrl', page.url || '');
  base.searchParams.set('captureText', truncateCaptureText(page.text || ''));
  const targetUrl = base.toString();
  if (targetUrl.length > MAX_CAPTURE_URL) {
    return { error: 'too-large' };
  }
  return { url: targetUrl };
}

const hasDom = typeof document !== 'undefined';
const appUrlInput = hasDom ? document.getElementById('appUrl') : null;
const capturePage = hasDom ? document.getElementById('capturePage') : null;
const captureSelection = hasDom
  ? document.getElementById('captureSelection')
  : null;
const statusEl = hasDom ? document.getElementById('status') : null;

async function loadSettings() {
  // local (not sync): a self-hosted/internal app URL must not be uploaded
  // to the user's Google account storage.
  const stored = await chrome.storage.local.get({ appUrl: defaultUrl });
  const value = isAllowedAppUrl(stored.appUrl) ? stored.appUrl : defaultUrl;
  lastValidUrl = value;
  appUrlInput.value = value;
}

async function getActiveTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab || tab.id == null) {
    throw new Error('Nenhuma aba ativa.');
  }
  return tab;
}

async function extractPage(tabId, selectionOnly) {
  const results = await chrome.scripting.executeScript({
    target: { tabId },
    func: (selectionOnly) => {
      const selection = String(window.getSelection() || '').trim();
      if (selectionOnly) {
        return { text: selection, title: document.title, url: location.href };
      }
      const root =
        document.querySelector('article') ||
        document.querySelector('main') ||
        document.body;
      const text = selection || (root ? root.innerText : '');
      return {
        text: String(text || '').replace(/\n{3,}/g, '\n\n').trim(),
        title: document.title,
        url: location.href,
      };
    },
    args: [selectionOnly],
  });
  const result = results && results[0] && results[0].result;
  if (!result) {
    throw new Error('Não foi possível ler a página.');
  }
  return result;
}

async function capture(selectionOnly) {
  statusEl.textContent = 'Capturando…';
  try {
    const tab = await getActiveTab();
    const page = await extractPage(tab.id, selectionOnly);
    if (!page.text.trim()) {
      statusEl.textContent = selectionOnly
        ? 'Nenhum texto selecionado.'
        : 'Nenhum conteúdo encontrado.';
      return;
    }
    const configuredUrl = appUrlInput.value.trim() || defaultUrl;
    const built = buildCaptureTargetUrl(configuredUrl, page);
    if (built.error === 'invalid-url') {
      statusEl.textContent =
        'Informe uma URL https:// (http:// apenas para localhost).';
      return;
    }
    if (built.error === 'too-large') {
      statusEl.textContent =
        'O conteúdo é muito grande para a captura por URL. Selecione um trecho menor.';
      return;
    }
    await chrome.tabs.create({ url: built.url });
    statusEl.textContent = 'Captura enviada ao ForeverNote.';
  } catch (error) {
    statusEl.textContent = `Falha ao capturar: ${error}`;
  }
}

if (hasDom) {
  appUrlInput.addEventListener('change', async () => {
    const value = appUrlInput.value.trim() || defaultUrl;
    if (!isAllowedAppUrl(value)) {
      appUrlInput.value = lastValidUrl;
      statusEl.textContent =
        'Informe uma URL https:// (http:// apenas para localhost).';
      return;
    }
    lastValidUrl = value;
    appUrlInput.value = value;
    await chrome.storage.local.set({ appUrl: value });
  });
  capturePage.addEventListener('click', () => capture(false));
  captureSelection.addEventListener('click', () => capture(true));
  loadSettings();
}

if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    isAllowedAppUrl,
    truncateCaptureText,
    buildCaptureTargetUrl,
    MAX_CAPTURE_TEXT,
    MAX_CAPTURE_URL,
  };
}
