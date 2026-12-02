import { classify } from './model.js';

function decide(field, profile, model) {
  const mapping = classify(field, model);
  if (!mapping) return { field, status: 'unmapped' };
  const value = profile[mapping.key];
  if (typeof value !== 'string' || !value.trim()) return { field, mapping, status: 'missing' };
  return { field, mapping, value, status: 'ready' };
}

export async function run({ mode, inspect, fill, profile, model }) {
  const trace = [];
  const attempted = new Set();
  const verified = new Map();
  const failed = [];
  let limitReached = false;

  while (true) {
    const fields = await inspect(Object.fromEntries([...verified].map(([id, entry]) => [id, entry.value])));
    trace.push({ tool: 'inspect_page', detail: `${fields.length} visible fields` });
    const suggestions = fields.filter(field => field.empty).map(field => decide(field, profile, model));
    const ready = suggestions.find(item => item.status === 'ready' && !attempted.has(item.field.id));
    if (mode === 'suggest' || !ready || attempted.size >= 24) {
      limitReached = Boolean(mode === 'fill' && ready);
      const active = new Map(fields.map(field => [field.id, field]));
      const filled = [];
      for (const [id, { field, value }] of verified) {
        if (active.get(id)?.matches === value) {
          filled.push(field.label);
        } else if (active.has(id)) {
          failed.push({ label: field.label, detail: 'The value changed after the agent filled it.' });
        } else {
          failed.push({ label: field.label, detail: 'The field disappeared after the agent filled it.' });
        }
      }
      return {
        filled, failed, trace, limitReached,
        suggestions: suggestions.filter(item => !attempted.has(item.field.id)).map(item => ({
          label: item.field.label, status: item.status, key: item.mapping?.key, value: item.value,
        })),
      };
    }

    const { field, mapping, value } = ready;
    attempted.add(field.id);
    trace.push({ tool: 'map_field', detail: `${field.label} → ${mapping.key} (${mapping.source})` });
    const result = await fill(field, value);
    trace.push({ tool: 'fill_field', detail: field.label });
    trace.push({ tool: 'verify_field', detail: `${field.label} · ${result.ok ? 'verified' : result.detail}` });
    if (result.ok) verified.set(field.id, { field, value: result.actual ?? value });
    else failed.push({ label: field.label, detail: result.detail });
  }
}
