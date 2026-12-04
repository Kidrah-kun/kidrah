import { localModel, ollamaOrigin } from './intent.js';

const commands = [
  'scroll up', 'scroll down', 'go to the top', 'go to the bottom',
  'volume up', 'volume down', 'mute volume', 'unmute volume',
  'pause the music', 'resume the music', 'next song', 'previous song',
  'none',
];

export async function resolveDesktopCommand(command, fetcher = fetch) {
  if (typeof command !== 'string' || command.length > 240 ||
      !/\b(?:scroll|volume|sound|quieter|louder|music|song|track|playback)\b/i.test(command) ||
      /\b(?:do not|don['’]t|never|if|unless|how|why|what|not|but|then)\b/i.test(command)) return null;
  try {
    const response = await fetcher(ollamaOrigin + '/api/generate', {
      method: 'POST',
      redirect: 'error',
      signal: AbortSignal.timeout(3500),
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: localModel,
        stream: false,
        keep_alive: '15m',
        format: {
          type: 'object',
          properties: { command: { type: 'string', enum: commands } },
          required: ['command'],
          additionalProperties: false,
        },
        options: { temperature: 0, num_predict: 24, num_ctx: 1024 },
        system: 'Choose the exact supported desktop action requested. Use none for questions, multiple actions, '
          + 'ambiguous or negated requests, and directions you are unsure about. '
          + '“Turn the sound way down” is volume down. “Make this song stop” is pause the music. '
          + '“Scroll a little further” is scroll down. “The music is nice” is none.',
        prompt: JSON.stringify({ request: command }),
      }),
    });
    if (!response.ok) return null;
    const data = JSON.parse((await response.json()).response);
    return Object.keys(data).length === 1 && commands.includes(data.command) && data.command !== 'none'
      ? data.command : null;
  } catch {
    return null;
  }
}
