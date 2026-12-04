import { run } from './agent/run.js';
import { pageTool } from './fields.js';
import { token, base } from './config.js';

let running = false;
let badgeGeneration = 0;
let checking = false;
let timer;
const lastTabIndex = new Map();
const alarm = 'kidrah-awaiting-command';

function matchOrigin(url) {
  try {
    const parsed = new URL(url);
    return parsed.protocol === 'https:' || parsed.origin === base ? parsed.origin : null;
  } catch {
    return null;
  }
}

async function monitor() {
  if (checking) return;
  checking = true;
  try {
    const { connectedTab } = await chrome.storage.session.get('connectedTab');
    if (!connectedTab) {
      clearTimeout(timer);
      timer = undefined;
      await chrome.alarms.clear(alarm);
      return;
    }
    const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
    if (!running && tab?.id === connectedTab.id && matchOrigin(tab.url) === connectedTab.origin) {
      const { pending } = await request('/api/browser-ready', { origin: connectedTab.origin });
      if (pending) await runForTab(tab, pending);
    }
  } catch {
    // A stopped desktop service or suspended Chrome window can reconnect on the next check.
  } finally {
    checking = false;
    if (timer !== undefined) {
      clearTimeout(timer);
      timer = setTimeout(monitor, 1500);
    }
  }
}

async function watch() {
  if (!(await chrome.alarms.get(alarm))) await chrome.alarms.create(alarm, { periodInMinutes: 0.5 });
  timer ??= setTimeout(monitor, 1500);
  await monitor();
}

export async function connectTab(tab) {
  const origin = matchOrigin(tab.url);
  if (tab.id == null || !origin) return;
  const { connectedTab } = await chrome.storage.session.get('connectedTab');
  if (connectedTab && connectedTab.id !== tab.id) {
    await chrome.action.setBadgeText({ tabId: connectedTab.id, text: '' }).catch(() => {});
    await chrome.action.setTitle({ tabId: connectedTab.id, title: 'Connect this tab to Kidrah' }).catch(() => {});
  }
  await chrome.storage.session.set({ connectedTab: { id: tab.id, origin } });
  if (Number.isInteger(tab.index)) lastTabIndex.set(tab.windowId, tab.index);
  await chrome.action.setTitle({ tabId: tab.id, title: 'Connected to Kidrah. Ask K to suggest or fill this form.' });
  await chrome.action.setBadgeText({ tabId: tab.id, text: 'K' });
  await watch();
}

async function forgetTab(id, url) {
  const { connectedTab } = await chrome.storage.session.get('connectedTab');
  if (connectedTab?.id !== id || (url && matchOrigin(url) === connectedTab.origin)) return;
  await chrome.storage.session.remove('connectedTab');
  if (url) {
    await chrome.action.setBadgeText({ tabId: id, text: '' }).catch(() => {});
    await chrome.action.setTitle({ tabId: id, title: 'Connect this tab to Kidrah' }).catch(() => {});
  }
}

async function request(path, data) {
  const response = await fetch(base + path, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
    signal: AbortSignal.timeout(5000),
    redirect: 'error',
  });
  const body = await response.json();
  if (!response.ok) throw new Error(body.error ?? 'Kidrah could not reach the local service.');
  return body;
}

function badge(tabId, text, color) {
  const generation = ++badgeGeneration;
  chrome.action.setBadgeBackgroundColor({ tabId, color }).catch(() => {});
  chrome.action.setBadgeText({ tabId, text }).catch(() => {});
  setTimeout(() => {
    if (generation === badgeGeneration) chrome.storage.session.get('connectedTab').then(({ connectedTab }) =>
      chrome.action.setBadgeText({ tabId, text: connectedTab?.id === tabId ? 'K' : '' })).catch(() => {});
  }, 4000);
}

export async function runForTab(tab, expectedJob) {
  if (running || tab.id == null) return;
  running = true;
  let job;
  try {
    await chrome.action.setTitle({ tabId: tab.id, title: 'Connected to Kidrah' });
    const engines = await request('/api/claim', { url: tab.url ?? '', expectedJob });
    job = engines.job;
    const model = await (await fetch(chrome.runtime.getURL('model.json'))).json();
    let documentId;
    async function execute(command, ...args) {
      await request('/api/permit-page-step', { id: job.id });
      const [current] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
      if (current?.id !== tab.id || current.url !== tab.url) {
        throw new Error('The Chrome tab changed. Run Kidrah again on the form.');
      }
      const target = documentId ? { tabId: tab.id, documentIds: [documentId] } : { tabId: tab.id };
      const [result] = await chrome.scripting.executeScript({ target, func: pageTool, args: [command, ...args] });
      if (!result) throw new Error('Chrome did not return a result for this page.');
      documentId ??= result.documentId;
      return result.result;
    }
    const result = await run({
      mode: job.mode,
      profile: engines.profile,
      model,
      inspect: values => execute('inspect', values),
      fill: (field, value) => execute('fill', field, value),
    });
    await request('/api/finish', { id: job.id, result });
    badge(tab.id, '✓', '#0b7167');
  } catch (error) {
    console.warn('Kidrah could not run on this tab:', error.message);
    if (job) await request('/api/finish', { id: job.id, error: error.message }).catch(() => {});
    await chrome.action.setTitle({ tabId: tab.id, title: error.message }).catch(() => {});
    badge(tab.id, '!', '#a3432d');
  } finally {
    running = false;
  }
}

chrome.action.onClicked.addListener(tab => { void connectTab(tab); });
chrome.alarms.onAlarm.addListener(event => { if (event.name === alarm) void watch(); });
chrome.tabs.onRemoved.addListener(id => { void forgetTab(id); });
chrome.tabs.onUpdated.addListener((id, change) => { if (change.url) void forgetTab(id, change.url); });
chrome.tabs.onActivated.addListener(({ tabId, windowId }) => {
  if (timer !== undefined) void monitor();
  void chrome.tabs.get(tabId).then(tab => {
    const prior = lastTabIndex.get(windowId);
    lastTabIndex.set(windowId, tab.index);
    return request('/api/browser-motion', { direction: prior === undefined ? 0 : Math.sign(tab.index - prior) });
  }).catch(() => {});
});
chrome.windows.onRemoved.addListener(windowId => lastTabIndex.delete(windowId));
