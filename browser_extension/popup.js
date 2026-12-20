const appUrlInput = document.getElementById('appUrl');
const capturePage = document.getElementById('capturePage');
const captureSelection = document.getElementById('captureSelection');
const statusEl = document.getElementById('status');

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

async function loadSettings() {
  // local (not sync): a self-hosted/internal app URL must not be uploaded
  // to the user's Google account storage.
  const stored = await chrome.storage.local.get({ appUrl: defaultUrl });
  const value = isAllowedAppUrl(stored.appUrl) ? stored.appUrl : defaultUrl;
  lastValidUrl = value;
  appUrlInput.value = value;
}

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
    const limit = 16000;
    const text =
      page.text.length > limit
        ? `${page.text.slice(0, limit)}\n…`
        : page.text;
    const configuredUrl = appUrlInput.value.trim() || defaultUrl;
    if (!isAllowedAppUrl(configuredUrl)) {
      statusEl.textContent =
        'Informe uma URL https:// (http:// apenas para localhost).';
      return;
    }
    const base = new URL(configuredUrl);
    base.searchParams.set('captureTitle', page.title || '');
    base.searchParams.set('captureUrl', page.url || '');
    base.searchParams.set('captureText', text);
    const targetUrl = base.toString();
    if (targetUrl.length > 32000) {
      statusEl.textContent =
        'O conteúdo é muito grande para a captura por URL. Selecione um trecho menor.';
      return;
    }
    await chrome.tabs.create({ url: targetUrl });
    statusEl.textContent = 'Captura enviada ao ForeverNote.';
  } catch (error) {
    statusEl.textContent = `Falha ao capturar: ${error}`;
  }
}

capturePage.addEventListener('click', () => capture(false));
captureSelection.addEventListener('click', () => capture(true));
loadSettings();
