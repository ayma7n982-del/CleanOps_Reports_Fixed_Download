const {test} = require('node:test');
const assert = require('node:assert/strict');
const {reportDay, officialNumber, freezeWorkReport} = require('../lib/report_identity');
test('official number uses Hebron calendar, ordered sequence and rejects corrupt counters', () => {
  assert.equal(reportDay(new Date('2026-12-03T23:00:00Z')), '20261204');
  assert.deepEqual(officialNumber('20261204', undefined), {number:'20261204-000001',sequence:1});
  assert.equal(officialNumber('20261204',1).number, '20261204-000002');
  for (const value of [-1, 1.5, '4', NaN]) assert.throws(() => officialNumber('20261204',value));
});
test('snapshot keeps reviewed content without accepting client identity or operational metadata', () => {
  assert.deepEqual(freezeWorkReport({completedWork:'عمل محفوظ',attendance:4,sourceSnapshot:{counts:{attendance:4}},
    officialReportNumber:'forged',status:'approved',revision:3}),
    {completedWork:'عمل محفوظ',attendance:4,sourceSnapshot:{counts:{attendance:4}}});
});
