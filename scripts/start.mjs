import { createServer } from 'node:http';
import { randomUUID, timingSafeEqual } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { profileKeys } from '../agent/model.js';
import { resolveIntent } from '../agent/intent.js';
import { resolveDesktopCommand } from '../agent/desktop.js';
import { talk, lookAtWindow } from '../agent/chat.js';
import { serveOllama } from './ollama.mjs';

const root = new URL('../', import.meta.url);
const token = await readFile(new URL('.build/token', root), 'utf8');
const demoProfile = JSON.parse(await readFile(new URL('demo/profile.json', root), 'utf8'));
const demoPage = await readFile(new URL('demo/index.html', root));
const demoOrigin = 'http://127.0.0.1:43173';
let job;
let queueVersion = 0;
let ollama;
let browserConnection;
let browserMotion;
let browserMotionID = 0;
let state = { stage: 'idle', message: 'Talk to K, or try a form.' };

async function jsonBody(request, maximum = 128_000) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > maximum) throw new Error('Request is too large.');
    chunks.push(chunk);
  }
  return JSON.parse(Buffer.concat(chunks).toString());
}

async function profileFor(url) {
  if (url.origin === demoOrigin) return demoProfile;
  const privatePath = join(homedir(), 'Library', 'Application Support', 'Kidrah', 'profile.local.json');
  const paths = [privatePath, new URL('profile.local.json', root)];
  let file;
  for (const path of paths) {
    try {
      file = await readFile(path, 'utf8');
      break;
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
    }
  }
  if (file === undefined) throw new Error('Use Edit profile in Kidrah before running on this site.');
  const data = JSON.parse(file);
  return Object.fromEntries(profileKeys.filter(key => typeof data[key] === 'string')
    .map(key => [key, data[key].trim().slice(0, 500)]));
}

function queue(mode, siteInput, source, useCurrentTab = false) {
  const site = typeof siteInput === 'string' ? siteInput.trim() : '';
  const origin = site ? new URL(site) : useCurrentTab ? null : new URL(demoOrigin);
  if (origin && origin.origin !== demoOrigin &&
      (origin.protocol !== 'https:' || origin.username || origin.password)) return null;
  job = { id: randomUUID(), mode, source, origin: origin?.origin ?? null, expires: Date.now() + 120_000 };
  const action = mode === 'fill' ? 'Fill form' : 'Suggest answers';
  const connected = browserConnection && Date.now() - browserConnection.seen < 4500 &&
    (!job.origin || browserConnection.origin === job.origin);
  state = { stage: 'queued', message: connected
    ? action + ' · Waiting for the connected Chrome tab.'
    : action + ' · Connect Kidrah in Chrome on ' + (origin?.host ?? 'the form tab') + '.', source };
  return state;
}

const server = createServer(async (request, response) => {
  const reply = (status, data) => {
    response.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
    response.end(JSON.stringify(data));
  };
  if (request.headers.host !== '127.0.0.1:43173') return reply(403, { error: 'Invalid host.' });
  if (request.method === 'GET' && request.url === '/demo') {
    response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
    return response.end(demoPage);
  }
  const auth = Buffer.from(request.headers.authorization ?? '');
  const expected = Buffer.from('Bearer ' + token);
  if (auth.length !== expected.length || !timingSafeEqual(auth, expected)) {
    return reply(401, { error: 'Unauthorized.' });
  }

  try {
    if (job && Date.now() > job.expires) {
      job = undefined;
      state = { stage: 'error', message: 'The request expired. Select Suggest or Fill to try again.' };
    }
    if (request.method === 'GET' && request.url === '/api/state') {
      const browserHost = browserConnection && Date.now() - browserConnection.seen < 5000
        ? new URL(browserConnection.origin).host : null;
      return reply(200, { ...state, browserHost,
        browserMotion: browserMotion && Date.now() - browserMotion.at < 2000 ? browserMotion : null });
    }
    if (request.method !== 'POST') return reply(404, { error: 'Unknown endpoint.' });
    const body = await jsonBody(request, request.url === '/api/screen' ? 1_500_000 : 128_000);
    if (request.url === '/api/private') {
      ++queueVersion;
      if (job?.origin !== demoOrigin) job = undefined;
      state = { stage: 'idle', message: 'Local-only mode is active.' };
      return reply(200, state);
    }
    if (request.url === '/api/browser-motion') {
      if (![-1, 0, 1].includes(body.direction)) return reply(400, { error: 'Invalid tab direction.' });
      browserMotion = { id: ++browserMotionID, at: Date.now(), direction: body.direction };
      return reply(200, { received: true });
    }
    if (request.url === '/api/screen') {
      if (typeof body.question !== 'string' || body.question.length > 1000 ||
          typeof body.image !== 'string' || body.image.length > 1_400_000 ||
          !/^[A-Za-z0-9+/]+=*$/.test(body.image)) return reply(400, { error: 'Share a window and try again.' });
      try {
        const result = await lookAtWindow({ question: body.question, image: body.image,
          visibleText: typeof body.visibleText === 'string' ? body.visibleText.slice(0, 6000) : '',
          draft: body.draft === true });
        return reply(200, { stage: 'chat', ...result });
      } catch (error) {
        return reply(503, { error: error.message });
      }
    }
    if (request.url === '/api/queue' || request.url === '/api/command') {
      if (job?.running && request.url === '/api/queue') return reply(409, { error: 'A form is already being processed.' });
      const version = ++queueVersion;
      let source;
      let mode = body.mode;
      if (request.url === '/api/command') {
        if (typeof body.command !== 'string' || !body.command.trim() || body.command.length > 1000) {
          return reply(400, { error: 'Enter a message of up to 1,000 characters.' });
        }
        const command = body.command.trim();
        const formLanguage = /\b(form|field|fields|boxes|fill|autofill|enter|application|submit)\b/i.test(command);
        const resolution = formLanguage ? await resolveIntent(command) : { intent: 'unsupported' };
        if (version !== queueVersion) return reply(409, { error: 'The request changed. Try again.' });
        ({ intent: mode, source } = resolution);
        if (mode === 'unsupported' && source !== 'command rules') {
          const desktopCommand = await resolveDesktopCommand(command);
          if (version !== queueVersion) return reply(409, { error: 'The request changed. Try again.' });
          if (desktopCommand) return reply(200, { stage: 'desktop', message: '', desktopCommand, source: 'Local command model' });
          try {
            const answer = await talk(command, body.history, fetch, body.spoken === true);
            return reply(200, { stage: 'chat', ...answer });
          } catch {
            return reply(503, { error: 'The local chat model is unavailable. Restart Kidrah and check that Ollama is installed.' });
          }
        }
        if (mode === 'unsupported') {
          return reply(200, { stage: 'chat', message: 'I can help with suggestions or fill a form for you to review. You submit it yourself.', source });
        }
        if (job?.running) return reply(409, { error: 'A form is already being processed.' });
      }
      if (!['suggest', 'fill'].includes(mode)) return reply(400, { error: 'Choose Suggest or Fill.' });
      const allowExternal = body.localOnly === false;
      const queued = queue(mode, allowExternal ? body.site : '', source,
        allowExternal && body.useCurrentTab === true);
      return queued ? reply(200, queued)
        : reply(400, { error: 'Enter a valid HTTPS address, such as https://example.com.' });
    }
    if (request.url === '/api/browser-ready') {
      const origin = new URL(body.origin);
      if (origin.origin !== body.origin || (origin.protocol !== 'https:' && origin.origin !== demoOrigin)) {
        return reply(400, { error: 'Open a form on an HTTPS page in Chrome.' });
      }
      browserConnection = { origin: origin.origin, seen: Date.now() };
      return reply(200, { pending: job && !job.running && (!job.origin || job.origin === origin.origin) ? job.id : null });
    }
    if (request.url === '/api/claim') {
      if (!job || job.running) return reply(409, { error: 'Ask Kidrah to suggest or fill a form first.' });
      const current = job;
      if (body.expectedJob && body.expectedJob !== current.id) {
        return reply(409, { error: 'A newer command replaced this action.' });
      }
      const url = new URL(body.url);
      if (!current.origin && url.protocol !== 'https:' && url.origin !== demoOrigin) {
        return reply(403, { error: 'Open a form on an HTTPS page in Chrome.' });
      }
      if (current.origin && url.origin !== current.origin) {
        state = { stage: 'queued', message: 'Open a form on ' + new URL(current.origin).host + ' and connect the extension there.' };
        return reply(403, { error: 'This page does not match the approved site.' });
      }
      let profile;
      try {
        profile = await profileFor(url);
      } catch (error) {
        if (job === current) {
          job = undefined;
          state = { stage: 'error', message: error.message };
        }
        return reply(400, { error: error.message });
      }
      if (job !== current || current.running) return reply(409, { error: 'The request changed.' });
      current.running = true;
      current.expires = Date.now() + 45_000;
      state = { stage: 'running', message: 'Reading the form on ' + url.host + '…' };
      return reply(200, { job: { id: current.id, mode: current.mode }, profile });
    }
    if (request.url === '/api/permit-page-step') {
      if (!job?.running || job.id !== body.id) return reply(409, { error: 'The form request is no longer active.' });
      return reply(200, { allowed: true });
    }
    if (request.url === '/api/finish' && job?.running && job.id === body.id) {
      state = body.error
        ? { stage: 'error', message: body.error }
        : { stage: 'done', message: job.mode === 'suggest' ? 'Suggestions ready.' : 'Review the form in Chrome.', result: body.result, source: job.source };
      job = undefined;
      return reply(200, state);
    }
    return reply(404, { error: 'Unknown endpoint or expired request.' });
  } catch (error) {
    return reply(400, { error: error instanceof TypeError ? 'Check the site address.' : 'Invalid request.' });
  }
});

server.on('error', error => {
  console.error(error.message);
  process.exitCode = 1;
});
server.listen(43173, '127.0.0.1', async () => {
  if (process.argv.includes('--with-model') || !process.argv.includes('--server-only')) {
    try {
      ollama = await serveOllama();
    } catch (error) {
      console.warn('Could not start Ollama:', error.message);
    }
  }
  console.log('Sample form: ' + demoOrigin + '/demo');
  if (process.argv.includes('--server-only')) {
    for (const signal of ['SIGINT', 'SIGTERM']) {
      process.once(signal, () => { ollama?.kill(); server.close(); });
    }
    return;
  }
  const bundle = fileURLToPath(new URL('.build/Kidrah.app', root));
  const app = spawn('/usr/bin/open', ['-W', '-n', '-a', bundle, '--env', 'KIDRAH_MANAGED=1'], { stdio: 'inherit' });
  app.on('error', error => {
    console.error(error.message);
    process.exitCode = 1;
    ollama?.kill();
    server.close();
  });
  app.on('exit', code => {
    if (code) process.exitCode = code;
    ollama?.kill();
    server.close();
  });
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.once(signal, () => { app.kill(); ollama?.kill(); server.close(); });
  }
});
