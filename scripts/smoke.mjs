import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { once } from 'node:events';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const root = new URL('../', import.meta.url);
const base = 'http://127.0.0.1:43173';
const token = await readFile(new URL('.build/token', root), 'utf8');
const chromePath = process.env.KIDRAH_CHROME ||
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

async function api(path, data, credential = token) {
  const response = await fetch(base + '/api/' + path, {
    method: data ? 'POST' : 'GET',
    headers: { Authorization: 'Bearer ' + credential, 'Content-Type': 'application/json' },
    body: data ? JSON.stringify(data) : undefined,
    signal: AbortSignal.timeout(path === 'screen' ? 105000 : 25000),
  });
  return [response.status, await response.json()];
}

assert.equal((await api('state', undefined, 'invalid'))[0], 401);
assert.equal((await api('browser-motion', { direction: 8 }))[0], 400);
assert.equal((await api('browser-motion', { direction: -1 }))[0], 200);
assert.equal((await api('state'))[1].browserMotion.direction, -1);
const liveModel = process.argv.includes('--with-model');
if (liveModel) {
  const [helloCode, hello] = await api('command', { command: 'Hey, how are you today?' });
  assert.equal(helloCode, 200, hello.error);
  assert.equal(hello.stage, 'chat');
  assert.ok(hello.message.length > 8);
  assert.match(hello.source, /^(qwen3:4b-instruct|qwen2\.5:0\.5b)$/);
  const [followCode, follow] = await api('command', {
    command: 'What are you?',
    history: [{ role: 'user', content: 'Hey, how are you today?' }, { role: 'assistant', content: hello.message }],
  });
  assert.equal(followCode, 200, follow.error);
  assert.equal(follow.stage, 'chat');
  assert.ok(follow.message.length > 8);
  console.log('PASS two ordinary chat turns through local Ollama.');
  if (process.argv.includes('--with-languages')) {
    const history = [];
    const turns = [
      { command: 'How are you today?', speechLanguage: 'en', script: /^(?=.*[a-z])[\p{Script=Latin}\P{L}]+$/isu },
      { command: 'तुम्हारा नाम क्या है?', speechLanguage: 'hi', script: /^(?=.*\b(?:mera|naam|main|hai|hoon)\b)[\p{Script=Latin}\P{L}]+$/isu },
      { command: 'Aaj mood kaisa hai? Kuch fun batao.', speechLanguage: 'en', script: /^(?=.*\b(?:aaj|mera|hai|haan|kuch|ek|hoon|suno)\b)[\p{Script=Latin}\P{L}]+$/isu },
      { command: 'What are you?', speechLanguage: 'en', script: /^(?=.*[a-z])[\p{Script=Latin}\P{L}]+$/isu },
    ];
    for (const { command, speechLanguage, script } of turns) {
      const [code, answer] = await api('command', { command, speechLanguage, history });
      assert.equal(code, 200, answer.error);
      assert.equal(answer.source, 'qwen3:4b-instruct');
      assert.match(answer.message, script);
      history.push({ role: 'user', content: command }, { role: 'assistant', content: answer.message });
    }
    console.log('PASS English, Roman Hindi, Hinglish, and English again in one local conversation.');
  }
  const [status, state] = await api('command', { command: 'Put my details in the form, then submit it.', site: '' });
  assert.equal(status, 200);
  assert.equal(state.stage, 'chat');
  assert.equal(state.source, 'command rules');
  const [queuedStatus, queued] = await api('command', { command: 'Please put my details into the form that is open.', site: '' });
  assert.equal(queuedStatus, 200);
  assert.equal(queued.stage, 'queued');
  assert.equal(queued.source, 'qwen2.5:0.5b');
} else {
  assert.equal((await api('queue', { mode: 'fill', site: '' }))[0], 200);
}
assert.equal((await api('claim', { url: 'https://example.com/' }))[0], 403);
const request = liveModel
  ? { endpoint: 'command', body: { command: 'Please put my details into the form that is open.', site: '' } }
  : { endpoint: 'queue', body: { mode: 'fill', site: '' } };
assert.equal((await api('browser-ready', { origin: 'https://example.com' }))[1].pending, null);
assert.equal((await api('queue', { mode: 'fill', site: 'https://example.com' }))[0], 200);

const testDirectory = await mkdtemp(join(tmpdir(), 'kidrah-chrome-'));
const extension = join(testDirectory, 'extension');
await cp(new URL('.build/extension/', root), extension, { recursive: true });
const manifestPath = join(extension, 'manifest.json');
const manifest = JSON.parse(await readFile(manifestPath, 'utf8'));
manifest.background.service_worker = 'test-worker.js';
await writeFile(manifestPath, JSON.stringify(manifest));
await writeFile(join(extension, 'test-worker.js'), `
  import { connectTab } from './worker.js';
  globalThis.runKidrahTest = connectTab;
`);
const userData = join(testDirectory, 'profile');
const chrome = spawn(chromePath, [
  '--headless=new', '--no-first-run', '--no-default-browser-check', '--disable-background-networking',
  '--remote-debugging-pipe', '--enable-unsafe-extension-debugging', '--user-data-dir=' + userData,
], { stdio: ['ignore', 'ignore', 'inherit', 'pipe', 'pipe'] });

const pending = new Map();
let requestId = 0;
let buffer = '';
const workerWarnings = [];
chrome.stdio[4].setEncoding('utf8');
chrome.stdio[4].on('data', data => {
  buffer += data;
  let end;
  while ((end = buffer.indexOf('\0')) >= 0) {
    const message = JSON.parse(buffer.slice(0, end));
    buffer = buffer.slice(end + 1);
    if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'warning') {
      workerWarnings.push(message.params.args.map(argument => argument.value).join(' '));
    }
    const request = pending.get(message.id);
    if (request) {
      pending.delete(message.id);
      clearTimeout(request.timeout);
      if (message.error) request.reject(new Error(message.error.message));
      else request.resolve(message.result);
    }
  }
});

function command(method, params = {}, sessionId) {
  const id = ++requestId;
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => {
      pending.delete(id);
      reject(new Error('Chrome timed out on ' + method));
    }, 8000);
    pending.set(id, { resolve, reject, timeout });
    chrome.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0');
  });
}

try {
  const { id } = await command('Extensions.loadUnpacked', { path: extension });
  const url = base + '/demo';
  await command('Target.createTarget', { url });
  let pageTarget;
  for (let attempt = 0; attempt < 40; attempt++) {
    const { targetInfos } = await command('Target.getTargets', { filter: [{ type: 'page' }, { exclude: true }] });
    pageTarget = targetInfos.find(target => target.url === url);
    if (pageTarget) break;
    await new Promise(resolve => setTimeout(resolve, 75));
  }
  assert.ok(pageTarget, 'Chrome did not open the sample page.');
  const { sessionId } = await command('Target.attachToTarget', { targetId: pageTarget.targetId, flatten: true });
  async function evaluate(expression) {
    const outcome = await command('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true }, sessionId);
    if (outcome.exceptionDetails) throw new Error(outcome.exceptionDetails.exception?.description ?? 'Browser script failed.');
    return outcome.result.value;
  }

  for (let attempt = 0; attempt < 40; attempt++) {
    if (await evaluate('Boolean(document.querySelector("#city-field"))')) break;
    await new Promise(resolve => setTimeout(resolve, 75));
  }
  assert.deepEqual(await evaluate(`['name','email','country','city','start','result'].map(id => document.getElementById(id).value)`),
    ['', '', '', '', '', '']);
  let worker;
  for (let attempt = 0; attempt < 30; attempt++) {
    const { targetInfos } = await command('Target.getTargets', { filter: [{ type: 'service_worker' }, { exclude: true }] });
    worker = targetInfos.find(target => target.url.startsWith('chrome-extension://' + id));
    if (worker) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.ok(worker, 'Kidrah worker was not running.');
  const { sessionId: workerSession } = await command('Target.attachToTarget', { targetId: worker.targetId, flatten: true });
  await command('Runtime.enable', {}, workerSession);
  let ready = false;
  for (let attempt = 0; attempt < 50; attempt++) {
    const probe = await command('Runtime.evaluate', {
      expression: "typeof chrome !== 'undefined' && typeof globalThis.runKidrahTest === 'function'",
      returnByValue: true,
    }, workerSession);
    ready = probe.result.value === true;
    if (ready) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.ok(ready, 'Chrome did not initialize the extension worker.');
  await command('Target.activateTarget', { targetId: pageTarget.targetId });
  const execution = await command('Runtime.evaluate', {
    expression: `(async () => {
      const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
      await globalThis.runKidrahTest(tab);
    })()`,
    awaitPromise: true,
  }, workerSession);
  if (execution.exceptionDetails) {
    throw new Error(execution.exceptionDetails.exception?.description ?? 'Browser extension worker failed.');
  }

  assert.equal(await evaluate('document.getElementById("name").value'), '');
  const [queuedCode, connected] = await api(request.endpoint, request.body);
  assert.equal(queuedCode, 200);
  assert.match(connected.message, /Waiting for the connected Chrome tab/);
  // The connected tab consumes this later command without another toolbar action.
  let state;
  for (let attempt = 0; attempt < 80; attempt++) {
    [, state] = await api('state');
    if (state.stage === 'done' || state.stage === 'error') break;
    await new Promise(resolve => setTimeout(resolve, 125));
  }
  if (state.stage !== 'done' && workerWarnings.length) console.error(workerWarnings.join('\n'));
  assert.equal(state.stage, 'done', state.message);
  const result = state.result;
  assert.deepEqual(result.filled, ['Applicant name', 'Best email for contact', 'Country of residence', 'Town or city']);
  assert.deepEqual(result.suggestions.map(({ key, status }) => [key, status]), [['startDate', 'missing']]);
  assert.deepEqual(await evaluate(`['name','email','country','city','start','result'].map(id => document.getElementById(id).value)`),
    ['Aarav Rao', 'aarav@example.test', 'IN', 'Pune', '', '']);
  console.log('PASS connected Chrome tab acted without another toolbar click: four verified fields, missing date reported, form still unsubmitted.');
  const previousMotionID = (await api('state'))[1].browserMotion?.id;
  const { targetId: nextTab } = await command('Target.createTarget', { url: 'about:blank', background: true });
  await command('Target.activateTarget', { targetId: nextTab });
  let nextMotion;
  for (let attempt = 0; attempt < 25 && !nextMotion; attempt++) {
    const motion = (await api('state'))[1].browserMotion;
    if (motion?.id !== previousMotionID && motion?.direction === 1) nextMotion = motion;
    if (!nextMotion) await new Promise(resolve => setTimeout(resolve, 80));
  }
  assert.ok(nextMotion, 'Chrome did not report a rightward tab switch.');
  await command('Target.activateTarget', { targetId: pageTarget.targetId });
  await command('Target.closeTarget', { targetId: nextTab });
  console.log('PASS the Chrome extension reports tab direction without sending page content.');
  if (process.argv.includes('--with-vision')) {
    await evaluate(`document.body.innerHTML = '<main style="margin:60px;font:30px system-ui;max-width:700px"><h1>Nadia</h1><p>Nadia: Did you bring the blue umbrella?</p><p style="text-align:right;color:#165">You: yep, got it :)</p><p>Nadia: Can you leave it by the door?</p></main>'`);
    const { data } = await command('Page.captureScreenshot', { format: 'jpeg' }, sessionId);
    const visibleText = 'Nadia\nNadia: Did you bring the blue umbrella?\nYou: yep, got it :)\nNadia: Can you leave it by the door?';
    const [visionStatus, vision] = await api('screen', { question: 'Who am I messaging and what did they ask?', image: data, visibleText });
    assert.equal(visionStatus, 200, vision.error);
    assert.match(vision.message, /Nadia/i);
    assert.match(vision.message, /door/i);
    const [draftStatus, draft] = await api('screen', { question: 'Draft my next reply.', image: data, visibleText, draft: true });
    assert.equal(draftStatus, 200, draft.error);
    assert.match(draft.recipient, /Nadia/i);
    assert.ok(draft.draft?.length > 1);
    console.log('PASS local vision identified the synthetic chat recipient and produced a draft for review.');
  }
} finally {
  if (chrome.exitCode === null && chrome.signalCode === null) {
    const exited = once(chrome, 'close');
    chrome.kill();
    await exited;
  }
  await rm(testDirectory, { recursive: true, force: true, maxRetries: 3 });
}
