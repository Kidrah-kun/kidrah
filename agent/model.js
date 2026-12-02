export const profileKeys = [
  'fullName', 'firstName', 'lastName', 'email', 'phone', 'country', 'city', 'startDate', 'portfolio',
];

const autocompleteKeys = {
  name: 'fullName', 'given-name': 'firstName', 'family-name': 'lastName',
  email: 'email', tel: 'phone', country: 'country', 'country-name': 'country',
  'address-level2': 'city',
};

const typeKeys = {
  text: profileKeys, email: ['email'], tel: ['phone'], date: ['startDate'],
  url: ['portfolio'], textarea: [], 'select-one': ['country', 'city'],
};

const excluded = /\b(password|passcode|pin|secret|otp|one time|verification|security|cvv|card|bank|routing|passport|aadhaar|ssn|social security|tax id|birth|citizen\w*|nationality|emergency|reference|referee|sponsor|country code)\b/;

const explicitLabels = [
  [/\b(first name|given name|forename)\b/, 'firstName', ['fullName', 'lastName']],
  [/\b(last name|family name|surname)\b/, 'lastName', ['fullName', 'firstName']],
  [/\b(city|town|municipality)\b/, 'city', ['country']],
  [/\b(country|territory)\b/, 'country', ['city']],
];

function normalize(label) {
  return label.normalize('NFKD').toLowerCase().replace(/\p{M}/gu, '')
    .replace(/[^a-z0-9]+/g, ' ').trim();
}

function features(label) {
  const normalized = normalize(label);
  const padded = ' ' + normalized + ' ';
  const counts = new Map();
  const add = term => counts.set(term, (counts.get(term) ?? 0) + 1);
  for (const word of normalized.split(' ').filter(Boolean)) add('w:' + word);
  for (let index = 0; index < padded.length - 2; index++) add('c:' + padded.slice(index, index + 3));
  return counts;
}

function vector(label, weights) {
  const entries = [...features(label)]
    .filter(([key]) => Object.hasOwn(weights, key))
    .map(([key, count]) => [key, Math.sqrt(count) * weights[key]]);
  const magnitude = Math.hypot(...entries.map(([, value]) => value));
  return Object.fromEntries(entries.map(([key, value]) => [key, value / magnitude]));
}

export function train(examples) {
  const records = Object.entries(examples).flatMap(([key, labels]) => labels.map(label => ({ key, label })));
  const documentFrequency = new Map();
  for (const { label } of records) {
    for (const key of features(label).keys()) {
      documentFrequency.set(key, (documentFrequency.get(key) ?? 0) + 1);
    }
  }
  const weights = Object.fromEntries([...documentFrequency].map(([key, frequency]) => [
    key, Math.log((records.length + 1) / (frequency + 1)) + 1,
  ]));
  return {
    weights,
    neighbors: records.map(({ key, label }) => ({ key, vector: vector(label, weights) })),
  };
}

export function classify(field, model) {
  const allowed = typeKeys[field.type] ?? [];
  const label = normalize(field.label ?? '');
  const autocomplete = (field.autocomplete ?? '').toLowerCase().split(/\s+/).at(-1);
  if (!allowed.length || excluded.test(label)) return null;
  if (Object.hasOwn(autocompleteKeys, autocomplete)) {
    const key = autocompleteKeys[autocomplete];
    return allowed.includes(key) ? { key, source: 'autocomplete' } : null;
  }
  if (autocomplete && autocomplete !== 'off' && autocomplete !== 'on') return null;

  const cues = explicitLabels.filter(([pattern]) => pattern.test(label));
  if (cues.length > 1 || (cues.length === 1 && !allowed.includes(cues[0][1]))) return null;
  const conflicts = cues[0]?.[2] ?? [];
  const input = Object.entries(vector(label, model.weights));
  const bestByClass = new Map();
  for (const neighbor of model.neighbors) {
    if (conflicts.includes(neighbor.key)) continue;
    const score = input.reduce((sum, [key, weight]) => sum + weight * (neighbor.vector[key] ?? 0), 0);
    bestByClass.set(neighbor.key, Math.max(score, bestByClass.get(neighbor.key) ?? 0));
  }
  const [[key, score], [, second]] = [...bestByClass].sort((left, right) => right[1] - left[1]);
  if (!allowed.includes(key) || score < 0.47 || score - second < 0.08) return null;
  return { key, source: 'trained model', score: Math.round(score * 100) / 100 };
}
