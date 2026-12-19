const appUrlInput = document.getElementById('appUrl');
const capturePage = document.getElementById('capturePage');
const captureSelection = document.getElementById('captureSelection');
const statusEl = document.getElementById('status');

const defaultUrl = 'http://localhost:8080/';

async function loadSettings() {
  const stored = await chrome.storage.sync.get({ appUrl: defaultUrl });
  appUrlInput.value = stored.appUrl;
}

appUrlInput.addEventListener('change', async () => {
  const value = appUrlInput.value.trim() || defaultUrl;
  appUrlInput.value = value;
  await chrome.storage.sync.set({ appUrl: value });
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
    const base = new URL(appUrlInput.value.trim() || defaultUrl);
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
