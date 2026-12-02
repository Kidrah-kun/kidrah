import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { train } from '../agent/model.js';

const root = new URL('../', import.meta.url);
const examples = JSON.parse(await readFile(new URL('agent/examples.json', root), 'utf8'));
const model = train(examples);
await mkdir(new URL('.build/', root), { recursive: true });
await writeFile(new URL('.build/model.json', root), JSON.stringify(model));
console.log(`Trained on ${model.neighbors.length} labeled examples across ${Object.keys(examples).length} classes.`);
