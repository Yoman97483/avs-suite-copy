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

function context() {
  const ctx = vm.createContext({
    document: {
      getElementById() { return null; },
      createElement(tag) { return { tag, dataset: {} }; },
    },
    setupSummaryGroupToggle() {},
  });
  vm.runInContext(
    section('function escapeHtml(value)', '\n}') + '\n}\n'
    + section('function formatMonthYearLabel(', 'function getMonthParts(')
    + section("const carolineKmTableBody = ", 'async function loadCarolineKmReport('),
    ctx
  );
  return ctx;
}

test('annual mileage lists all twelve months and distinguishes no data from zero', () => {
  const row = context().renderCarolineAnnualKmSummary({
    year: 2025, km: 310.44, missing: 0, final_amount: 188.13,
    months: [{ month_start: '2025-12-01', km: 310.44, missing: 0 }],
  });
  assert.equal(row.dataset.yearKey, '2025');
  assert.equal(row.className, 'summary-detail-row');
  const tbody = row.innerHTML.match(/<tbody>(.*)<\/tbody>/s)[1];
  assert.equal([...tbody.matchAll(/<tr>/g)].length, 12);
  assert.equal([...tbody.matchAll(/Aucune donnée enregistrée/g)].length, 11);
  assert.match(tbody, /janvier 2025/);
  assert.match(tbody, /décembre 2025<\/th><td>310,44 km/);
  assert.match(row.innerHTML, /Montant définitif<\/th><td>188,13\s*€/);
});

test('annual mileage shows zero for a recorded empty month and does not finalize incomplete data', () => {
  const row = context().renderCarolineAnnualKmSummary({
    year: 2025, km: 12.5, missing: 1, final_amount: null,
    months: [
      { month_start: '2025-11-01', km: 0, missing: 0 },
      { month_start: '2025-12-01', km: 12.5, missing: 1 },
    ],
  });
  assert.match(row.innerHTML, /novembre 2025<\/th><td>0 km/);
  assert.match(row.innerHTML, /12,5 km · 1 trajet\(s\) sans distance/);
  assert.match(row.innerHTML, /Total annuel provisoire/);
  assert.match(row.innerHTML, /En attente des distances/);
});
