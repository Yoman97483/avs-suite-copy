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

function context(overrides = {}) {
  const ctx = vm.createContext({
    pointagesTableBody: null,
    setupSummaryGroupToggle() {},
    ...overrides,
  });
  vm.runInContext(
    section('function escapeHtml(value)', '\n}') + '\n}\n'
    + section('function formatMonthYearLabel(', 'function getCollapsedSummaryScope(')
    + section('function getInterventionBilanWeekInfo(', 'async function loadInterventionBilanLookups(')
    + section('// --------- Gestion Pointages', 'if (pointagesTableBody) {'),
    ctx
  );
  return ctx;
}

test('fetches all pages, including pointages older than the API cap', async () => {
  const expected = Array.from({ length: 1288 }, (_, id) => ({ id }));
  const requests = [];
  const ctx = context({
    supabase: {
      from(table) {
        assert.equal(table, 'pointages');
        const order = [];
        return {
          select() { return this; },
          order(column, { ascending }) { order.push([column, ascending]); return this; },
          async range(from, to) {
            requests.push({ from, to, order });
            return { data: expected.slice(from, to + 1), error: null };
          },
        };
      },
    },
  });
  assert.deepEqual(Array.from(await ctx.fetchPointageHistory(() => true)), expected);
  assert.deepEqual(requests.map(({ from, to }) => [from, to]), [[0, 499], [500, 999], [1000, 1499]]);
  for (const { order } of requests) assert.deepEqual(order, [['timestamp', false], ['id', false]]);
});

test('a replaced request cannot finish loading older pages', async () => {
  let active = true;
  const ctx = context({
    supabase: {
      from() {
        return {
          select() { return this; },
          order() { return this; },
          async range() { active = false; return { data: [{ id: 'old' }] }; },
        };
      },
    },
  });
  assert.equal(await ctx.fetchPointageHistory(() => active), null);
});

test('groups by the intervention week and handles a missing intervention in Reunion time', () => {
  const rows = [];
  const tbody = {
    replaceChildren(fragment) { rows.push(...fragment.children); },
  };
  const ctx = context({
    pointagesTableBody: tbody,
    document: {
      createElement() { return { dataset: {} }; },
      createDocumentFragment() {
        return {
          children: [],
          appendChild(row) { this.children.push(row); },
          get lastElementChild() { return this.children.at(-1); },
        };
      },
    },
    appendSummaryGroupRow(fragment, label, colspan, key, scope, type) {
      assert.equal(colspan, 9);
      assert.equal(scope, 'pointages');
      fragment.appendChild({ label, dataset: { key, type } });
    },
    updateSummaryGroupVisibility(table, scope) {
      assert.equal(table, tbody);
      assert.equal(scope, 'pointages');
    },
  });
  ctx.renderPointageHistory([
    { id: 'monday', intervention: { date: '2026-03-30' }, timestamp: '2026-03-30T06:00:00Z' },
    { id: 'friday', intervention: { date: '2026-04-03', client: { name: '<client>' } }, timestamp: '2026-04-03T06:00:00Z' },
    { id: 'orphan', timestamp: '2025-12-31T21:30:00Z' },
  ]);
  assert.equal(ctx.getPointageGroupDate({ timestamp: '2025-12-31T21:30:00Z' }), '2026-01-01');
  assert.deepEqual(rows.filter(r => r.dataset.type === 'month').map(r => r.dataset.key), ['2026-03', '2025-12']);
  const detail = rows.filter(r => r.dataset.id);
  assert.deepEqual(detail.map(r => [r.dataset.id, r.dataset.weekKey]), [
    ['friday', '2026-03:2026-03-30'],
    ['monday', '2026-03:2026-03-30'],
    ['orphan', '2025-12:2025-12-29'],
  ]);
  assert.match(detail[0].innerHTML, /&lt;client&gt;/);
  assert.match(detail[0].innerHTML, /data-action="delete"/);
});
