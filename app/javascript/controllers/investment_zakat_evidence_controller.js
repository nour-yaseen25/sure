import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["payment", "purpose", "basis", "assets"];

  connect() {
    this.refresh();
  }

  refresh() {
    this.basisTarget.hidden =
      this.hasPaymentTarget && this.paymentTarget.value === "fully_paid";

    if (this.hasAssetsTarget && this.hasPurposeTarget) {
      this.assetsTarget.hidden = this.purposeTarget.value === "trading";
    }
  }
}
