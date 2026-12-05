import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = [
    "purpose",
    "acquisition",
    "tradeState",
    "ownershipFields",
    "acquisitionFields",
    "tradeStateFields",
    "hawlFields",
    "rentFields",
  ];

  connect() {
    this.update();
  }

  update() {
    const resale = this.purposeTarget.value === "resale";
    const exchange = resale && this.acquisitionTarget.value === "exchange";
    const held = exchange && this.tradeStateTarget.value === "held";

    const rental = this.purposeTarget.value === "rental";
    this.toggle(this.ownershipFieldsTarget, rental || held);
    this.toggle(this.acquisitionFieldsTarget, resale);
    this.toggle(this.tradeStateFieldsTarget, exchange);
    this.toggle(this.hawlFieldsTarget, held);
    this.toggle(this.rentFieldsTarget, rental || this.rentFieldsTarget.dataset.hasReceipts === "true");
  }

  toggle(fieldset, visible) {
    fieldset.hidden = !visible;
    fieldset.disabled = !visible;
  }
}
