import assert from 'node:assert/strict';
import { resolveIntent, localModel } from '../agent/intent.js';

const unavailable = async () => { throw new Error('Ollama unavailable'); };
for (const [command, intent] of [
  ['What should I enter?', 'suggest'],
  ['Fill this form for me.', 'fill'],
  ['Play my workout playlist', 'unsupported'],
]) {
  assert.deepEqual(await resolveIntent(command, unavailable), { intent, source: 'built-in commands' });
}

for (const command of [
  'Submit this form',
  'Do not fill this form',
  'Submit the form and send an email to Priya.',
  'Put my details in the form, then submit it.',
]) {
  const mustNotCallModel = async () => assert.fail('Command should be blocked before inference');
  assert.deepEqual(await resolveIntent(command, mustNotCallModel), { intent: 'unsupported', source: 'command rules' });
}

const invalid = async () => ({ ok: true, json: async () => ({ response: '{"intent":"submit"}' }) });
assert.deepEqual(await resolveIntent('Play music', invalid), { intent: 'unsupported', source: 'built-in commands' });
console.log('PASS built-in commands and invalid model responses');

if (process.argv.includes('--live')) {
  for (const [command, intent] of [
    ['Could you tell me what belongs in these fields?', 'suggest'],
    ['Please put my details into the form that is open.', 'fill'],
    ['Tell me what answer to put in the open form.', 'suggest'],
    ['Complete this application with my saved details.', 'fill'],
    ['Play my workout playlist.', 'unsupported'],
  ]) {
    const actual = await resolveIntent(command);
    assert.deepEqual(actual, { intent, source: localModel }, command);
    console.log('PASS local model · ' + intent + ' · ' + command);
  }
}
