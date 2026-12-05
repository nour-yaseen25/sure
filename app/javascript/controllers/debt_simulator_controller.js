import { Controller } from "@hotwired/stimulus";

// Hypothetical only: no fetch, form submission, storage, or assessment mutation.
// Integer minor units keep subtraction and the 2.5% calculation deterministic.
export default class extends Controller {
  static targets = ["slider", "amount", "gross", "deduction", "adjusted", "nisab", "before", "after", "difference", "status"];
  static values = { gross: String, nisab: String, currency: String, locale: String, precision: Number, below: String };
  connect() { if (this.hasSliderTarget) this.reset(); }
  units(value) {
    const match = String(value).match(/^(\d+)(?:\.(\d*))?$/);
    if (!match) return null;
    const digits = Math.max(this.precisionValue, 18);
    const fraction = (match[2] || "").padEnd(digits + 1, "0");
    let result = BigInt(match[1]) * 10n ** BigInt(digits) + BigInt(fraction.slice(0, digits) || "0");
    if (Number(fraction[digits]) >= 5) result += 1n;
    return result;
  }
  tax(value) {
    const factor = 10n ** BigInt(Math.max(this.precisionValue, 18) - this.precisionValue);
    const divisor = 40n * factor;
    return ((value + divisor / 2n) / divisor) * factor;
  }
  format(value) {
    return new Intl.NumberFormat(this.localeValue, { style: "currency", currency: this.currencyValue, minimumFractionDigits: this.precisionValue, maximumFractionDigits: this.precisionValue }).format(Number(value) / 10 ** Math.max(this.precisionValue, 18));
  }
  update() { this.amountTarget.value = this.sliderTarget.value; this.render(); }
  edit() { this.sliderTarget.value = this.amountTarget.value; this.render(); }
  reset() { this.sliderTarget.value = "0"; this.amountTarget.value = "0"; this.render(); }
  render() {
    const gross = this.units(this.grossValue), nisab = this.units(this.nisabValue), deduction = this.units(this.amountTarget.value);
    if (gross === null || nisab === null || deduction === null || deduction > gross) {
      this.amountTarget.setCustomValidity("Invalid amount");
      for (const target of [this.deductionTarget, this.adjustedTarget, this.afterTarget, this.differenceTarget]) target.textContent = "—";
      return;
    }
    this.amountTarget.setCustomValidity("");
    const adjusted = gross - deduction;
    const before = gross >= nisab ? this.tax(gross) : 0n;
    const after = adjusted >= nisab ? this.tax(adjusted) : 0n;
    for (const [key, value] of Object.entries({ gross, nisab, deduction, adjusted, before, after, difference: before - after })) this[`${key}Target`].textContent = this.format(value);
    this.statusTarget.textContent = adjusted < nisab ? this.belowValue : "";
  }
}
