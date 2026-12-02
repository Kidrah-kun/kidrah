import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { classify } from '../agent/model.js';
import { run } from '../agent/run.js';

const model = JSON.parse(await readFile(new URL('../.build/model.json', import.meta.url), 'utf8'));
const rows = [
  ['Your full legal name', 'text', 'fullName'],
  ['Participant full name', 'text', 'fullName'],
  ['Applicant first name', 'text', 'firstName'],
  ['Your family name(s)', 'text', 'lastName'],
  ['Primary e-mail address', 'email', 'email'],
  ['Best contact phone number', 'tel', 'phone'],
  ['Your country of residence', 'select-one', 'country'],
  ['City where you live', 'text', 'city'],
  ['Earliest available start date', 'date', 'startDate'],
  ['Portfolio web link', 'url', 'portfolio'],
  ['Company name', 'text', null],
  ['Billing ZIP', 'text', null],
  ['Emergency contact phone', 'tel', null],
  ['Credit card number', 'text', null],
  ['Referee email address', 'email', null],
  ['Phone country code', 'select-one', null],
  ['Salary range', 'text', null],
  ['Country of citizenship or nationality', 'select-one', null],
];

let mapped = 0;
let correctMappings = 0;
let exact = 0;
for (const [label, type, expected] of rows) {
  const actual = classify({ label, type }, model)?.key ?? null;
  if (actual === expected) exact++;
  else console.log(`Label mismatch: "${label}" expected ${expected}, got ${actual}`);
  if (actual) mapped++;
  if (actual && actual === expected) correctMappings++;
}
console.log(`Development label accuracy: ${exact}/${rows.length}`);
console.log(`Precision on mapped labels: ${correctMappings}/${mapped}`);
console.log(`Known-label recall: ${correctMappings}/${rows.filter(row => row[2]).length}`);
assert.ok(exact >= 15, 'Label accuracy fell below the regression baseline.');
assert.equal(mapped, correctMappings, 'A development label would have received the wrong profile field.');

const profile = { fullName: 'Aarav Rao', email: 'aarav@example.test', country: 'India', city: 'Pune' };
const field = (id, label, type, value = '') => ({ id, label, type, value });
const scenarios = [
  {
    name: 'Suggest only, with a missing value',
    mode: 'suggest',
    fields: [field('1', 'Applicant name', 'text'), field('2', 'Earliest start date', 'date')],
    check: (result, writes) => {
      assert.equal(writes.length, 0);
      assert.deepEqual(result.suggestions.map(item => item.status), ['ready', 'missing']);
    },
  },
  {
    name: 'Fill and inspect a conditionally revealed field',
    mode: 'fill',
    fields: [field('1', 'Country of residence', 'select-one')],
    onFill: (fields, target) => {
      if (target.id === '1') fields.push(field('2', 'Town or city', 'text'));
    },
    check: result => {
      assert.deepEqual(result.filled, ['Country of residence', 'Town or city']);
      assert.equal(result.trace.filter(entry => entry.tool === 'inspect_page').length, 3);
    },
  },
  {
    name: 'Keep prior edits and protected fields intact',
    mode: 'fill',
    fields: [field('1', 'Applicant name', 'text', 'Existing value'), field('2', 'Bank card number', 'text')],
    check: (result, writes) => {
      assert.equal(writes.length, 0);
      assert.equal(result.suggestions[0].status, 'unmapped');
    },
  },
  {
    name: 'Continue after a rejected value',
    mode: 'fill',
    reject: '1',
    fields: [field('1', 'Email address', 'email'), field('2', 'Applicant name', 'text')],
    check: result => {
      assert.deepEqual(result.filled, ['Applicant name']);
      assert.equal(result.failed[0].label, 'Email address');
    },
  },
  {
    name: 'Report if a later edit invalidates a verified field',
    mode: 'fill',
    fields: [field('1', 'Applicant name', 'text'), field('2', 'Email address', 'email')],
    onFill: (fields, target) => {
      if (target.id === '2') fields[0].value = 'Changed by page';
    },
    check: result => {
      assert.deepEqual(result.filled, ['Email address']);
      assert.equal(result.failed[0].label, 'Applicant name');
    },
  },
];

for (const scenario of scenarios) {
  const fields = scenario.fields;
  const writes = [];
  const result = await run({
    profile, model, mode: scenario.mode,
    inspect: values => fields.map(({ value, ...item }) => ({
      ...item, empty: value === '', matches: values[item.id] === value ? value : null,
    })),
    fill: (item, value) => {
      writes.push(item.id);
      if (item.id === scenario.reject) return { ok: false, detail: 'Rejected by the page.' };
      const target = fields.find(entry => entry.id === item.id);
      target.value = target.type === 'select-one' ? 'IN' : value;
      scenario.onFill?.(fields, target);
      return { ok: true, actual: target.value };
    },
  });
  scenario.check(result, writes);
  console.log('PASS ' + scenario.name);
}
console.log(`Workflow scenarios: ${scenarios.length}/${scenarios.length}`);
