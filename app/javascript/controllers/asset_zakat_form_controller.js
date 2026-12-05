import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = [
    "purpose",
    "acquisition",
    "tradeState",
    "hawl",
    "ownershipFields",
    "acquisitionFields",
    "tradeStateFields",
    "hawlFields",
    "valuationFields",
  ];

  static values = { date: String };

  connect() {
    this.update();
  }

  update() {
    const resale = this.purposeTarget.value === "resale";
    const exchange = resale && this.acquisitionTarget.value === "exchange";
    const held = exchange && this.tradeStateTarget.value === "held";
    const dueOn = this.hawlTarget.value;

    this.toggle(this.ownershipFieldsTarget, this.purposeTarget.value !== "");
    this.toggle(this.acquisitionFieldsTarget, resale);
    this.toggle(this.tradeStateFieldsTarget, exchange);
    this.toggle(this.hawlFieldsTarget, held);
    this.toggle(this.valuationFieldsTarget, held && dueOn !== "" && dueOn <= this.dateValue);
  }

  toggle(fieldset, visible) {
    fieldset.hidden = !visible;
    fieldset.disabled = !visible;
  }
}
