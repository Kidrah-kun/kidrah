// Executed in Chrome's isolated world. Keep IDs tied to the actual controls.
export async function pageTool(command, argument, value) {
  const state = globalThis.deskBuddyFields ??= { ids: new WeakMap(), nextId: 1 };
  const supported = new Set(['text', 'email', 'tel', 'date', 'url', 'textarea', 'select-one']);
  function labelText(source) {
    const copy = source.cloneNode(true);
    copy.querySelectorAll('input, textarea, select, button, [hidden]').forEach(node => node.remove());
    return copy.textContent.replace(/\s+/g, ' ').trim();
  }
  const signals = element => [...(element.labels ?? [])].map(labelText).filter(Boolean);
  const labelFor = element => {
    const reference = (element.getAttribute('aria-labelledby') ?? '').split(/\s+/)
      .map(id => document.getElementById(id)?.innerText?.trim()).filter(Boolean).join(' ');
    return (reference || element.getAttribute('aria-label') || signals(element).join(' ') ||
      element.getAttribute('placeholder') || '').trim().slice(0, 200);
  };
  const available = element => supported.has(element.type) && !element.matches(':disabled') &&
    !element.readOnly && !element.closest('[inert], [aria-hidden="true"]') &&
    element.checkVisibility({ visibilityProperty: true, opacityProperty: true });

  const controls = [...document.querySelectorAll('input, select, textarea')].filter(available);
  const fields = controls.map(element => {
    if (!state.ids.has(element)) state.ids.set(element, String(state.nextId++));
    return {
      id: state.ids.get(element), label: labelFor(element), type: element.type,
      autocomplete: element.getAttribute('autocomplete') ?? '',
      empty: element.value.trim() === '', raw: element.value,
    };
  });

  if (command === 'inspect') {
    const verifiedValues = argument ?? {};
    return fields.map(({ raw, ...field }) => ({
      ...field, matches: verifiedValues[field.id] === raw ? raw : null,
    }));
  }
  if (command !== 'fill') throw new Error('Unsupported browser tool.');
  const index = fields.findIndex(field => field.id === argument.id);
  const field = fields[index];
  const element = controls[index];
  if (!field || !field.empty || field.label !== argument.label ||
      field.type !== argument.type || field.autocomplete !== argument.autocomplete) {
    return { ok: false, detail: 'The field changed before it could be filled.' };
  }

  const prototype = element.type === 'select-one' ? HTMLSelectElement.prototype :
    element.type === 'textarea' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  const set = Object.getOwnPropertyDescriptor(prototype, 'value').set;
  let target = value;
  if (element.type === 'select-one') {
    const normalize = text => text.trim().toLowerCase();
    const options = [...element.options].filter(option => !option.matches(':disabled'));
    const match = options.find(option => normalize(option.value) === normalize(value)) ??
      options.find(option => normalize(option.text) === normalize(value));
    if (!match?.value) return { ok: false, detail: 'No matching option is available.' };
    target = match.value;
  }

  const update = next => {
    set.call(element, next);
    element.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
    element.dispatchEvent(new Event('change', { bubbles: true }));
  };
  const previous = element.value;
  update(target);
  await new Promise(resolve => setTimeout(resolve, 100));
  if (element.isConnected && available(element) && element.value === target && element.validity.valid) {
    return { ok: true, actual: target };
  }
  const detail = element.isConnected && element.value === target && !element.validity.valid
    ? element.validationMessage : 'The page did not retain the value.';
  if (element.isConnected && element.value === target) update(previous);
  return { ok: false, detail };
}
