import { pullModel } from './ollama.mjs';

try {
  await pullModel(process.argv[2]);
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
