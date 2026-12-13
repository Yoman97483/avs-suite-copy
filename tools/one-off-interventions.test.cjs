const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../web-admin/admin.js'), 'utf8');

function section(start, end) {
  const first = source.indexOf(start);
  const last = source.indexOf(end, first + start.length);
  assert.ok(first >= 0 && last > first);
  return source.slice(first, last);
}

for (const tab of ['interventionBilan', 'schedule']) {
  for (const edit of [false, true]) {
    test(`${tab} saves the shared one-off flag on ${edit ? 'edit' : 'create'}`, async () => {
      const calls = [];
      let submit;
      const id = edit ? 'existing-intervention' : '';
      const makeField = (value) => ({ value });
      const scheduleOneOffInput = { checked: tab === 'schedule' };
      const interventionBilanOneOffInput = { checked: tab === 'interventionBilan' };
      const query = {
        update(payload) { calls.push({ method: 'update', payload }); return this; },
        eq(column, value) { assert.equal(column, 'id'); assert.equal(value, id); return this; },
        select(column) { assert.equal(column, 'id'); return this; },
        async single() { return { data: { id }, error: null }; },
        async insert([payload]) { calls.push({ method: 'insert', payload }); return { error: null }; },
      };
      const noop = () => {};
      const ctx = vm.createContext({
        [`${tab}Form`]: { addEventListener(event, callback) { assert.equal(event, 'submit'); submit = callback; } },
        scheduleInterventionIdInput: makeField(id),
        interventionBilanIdInput: makeField(id),
        scheduleOneOffInput,
        interventionBilanOneOffInput,
        [`${tab}ClientSelect`]: makeField('client'),
        [`${tab}EmployeeSelect`]: makeField('employee'),
        [`${tab}DateInput`]: makeField('2026-12-14'),
        [`${tab}StartTimeInput`]: makeField('08:00'),
        [`${tab}EndTimeInput`]: makeField('09:00'),
        setScheduleFormMessage: noop,
        setInterventionBilanFormMessage: noop,
        resetScheduleForm: noop,
        resetInterventionBilanForm: noop,
        loadEmployeeSchedule: noop,
        loadInterventions: noop,
        loadInterventionBilan: noop,
        syncNeededClientDistances: async () => {},
        supabase: { from(table) { assert.equal(table, 'interventions'); return query; } },
      });
      const listener = tab === 'schedule'
        ? section('if (scheduleForm) {', 'if (scheduleTableBody) {')
        : section('if (interventionBilanForm) {', 'if (interventionBilanResetBtn) {');
      vm.runInContext(section('function syncOneOffInterventionForms(', 'function normalizeInterventionState(') + listener, ctx);
      await submit({ preventDefault() {} });
      assert.equal(calls.length, 1);
      assert.equal(calls[0].method, edit ? 'update' : 'insert');
      assert.equal(calls[0].payload.is_one_off, true);
      const other = tab === 'schedule' ? interventionBilanOneOffInput : scheduleOneOffInput;
      assert.equal(other.checked, edit);
    });
  }
}
