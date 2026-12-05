import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const source = readFileSync(new URL('../../app/javascript/controllers/debt_simulator_controller.js', import.meta.url), 'utf8').replace(/^import .*;$/m, '').replace('export default class', '(class') + ')';
const ControllerClass = vm.runInNewContext(source, { Controller: class {}, Intl, BigInt, Number, String, Object });
function simulator() {
  const c = new ControllerClass();
  Object.assign(c, { precisionValue: 2, currencyValue: 'USD', localeValue: 'en', grossValue: '50000', nisabValue: '10000', belowValue: 'Below Nisab', hasSliderTarget: true });
  for (const key of ControllerClass.targets) c[key + 'Target'] = { value: '0', textContent: '', setCustomValidity(s) { this.validity = s; } };
  return c;
}
test('50k cash minus 12k principal gives 950, difference 300', () => { const c = simulator(); c.amountTarget.value = '12000'; c.edit(); assert.equal(c.afterTarget.textContent, '$950.00'); assert.equal(c.beforeTarget.textContent, '$1,250.00'); assert.equal(c.differenceTarget.textContent, '$300.00'); });
test('below Nisab, zero wealth and reset', () => { const c = simulator(); c.amountTarget.value = '45000'; c.edit(); assert.equal(c.afterTarget.textContent, '$0.00'); assert.equal(c.statusTarget.textContent, 'Below Nisab'); c.amountTarget.value='50000';c.edit();assert.equal(c.adjustedTarget.textContent,'$0.00'); c.reset();assert.equal(c.afterTarget.textContent,'$1,250.00');assert.equal(c.amountTarget.value,'0'); });
test('invalid values never produce a plausible amount', () => { const c=simulator(); for(const v of ['-1','NaN','50001','Infinity','']) {c.amountTarget.value=v;c.edit();assert.equal(c.afterTarget.textContent,'—');assert.ok(c.amountTarget.validity);} });
test('unrounded dated Nisab controls boundary comparisons', () => { const c=simulator();c.grossValue='10000.003';c.nisabValue='10000.004';c.render();assert.equal(c.afterTarget.textContent,'$0.00');c.grossValue='10000.004';c.nisabValue='10000.003';c.render();assert.equal(c.afterTarget.textContent,'$250.00'); });
test('zero and three decimal currencies round at currency precision', () => { const c=simulator();c.currencyValue='JPY';c.precisionValue=0;c.amountTarget.value='12000';c.edit();assert.equal(c.tax(c.units('38000')),c.units('950'));c.currencyValue='KWD';c.precisionValue=3;assert.equal(c.tax(c.units('38.02')),c.units('0.951')); });
test('simulation has no persistence or network dependency and leaves assessment inputs intact', () => { const c=simulator();const original=[c.grossValue,c.nisabValue];c.sliderTarget.value='12000';c.update();assert.deepEqual([c.grossValue,c.nisabValue],original);assert.doesNotMatch(source,/\b(fetch|localStorage|sessionStorage|XMLHttpRequest)\s*[.(]/); });
