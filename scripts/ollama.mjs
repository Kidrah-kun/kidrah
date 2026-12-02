import { spawn } from 'node:child_process';
import { mkdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { localModel, ollamaOrigin } from '../agent/intent.js';

const modelPath = fileURLToPath(new URL('../.build/ollama-models/', import.meta.url));
const env = { ...process.env, OLLAMA_HOST: new URL(ollamaOrigin).host, OLLAMA_MODELS: modelPath, OLLAMA_NO_CLOUD: '1' };

export async function serveOllama({ quiet = true } = {}) {
  await mkdir(modelPath, { recursive: true });
  const service = spawn('ollama', ['serve'], {
    env, stdio: ['ignore', quiet ? 'ignore' : 'inherit', quiet ? 'ignore' : 'inherit'],
  });
  service.on('error', error => {
    if (quiet) console.warn('Ollama could not start. Kidrah can still use its built-in commands.');
    else console.error(error.message);
  });
  return service;
}

export async function pullModel(model = localModel) {
  const service = await serveOllama({ quiet: false });
  try {
    for (let attempt = 0; attempt < 40; attempt++) {
      const healthy = await fetch(ollamaOrigin + '/api/tags', { signal: AbortSignal.timeout(1000) })
        .then(response => response.ok, () => false);
      if (healthy) {
        const pull = spawn('ollama', ['pull', model], { env, stdio: 'inherit' });
        await new Promise((resolve, reject) => {
          pull.once('error', reject);
          pull.once('exit', code => code === 0 ? resolve() : reject(new Error('Model download failed.')));
        });
        return;
      }
      await new Promise(resolve => setTimeout(resolve, 250));
    }
    throw new Error('The local Ollama service did not start.');
  } finally {
    service.kill();
  }
}
