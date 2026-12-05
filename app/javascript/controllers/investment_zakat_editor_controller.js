import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["edit", "form"];

  open() {
    this.formTarget.hidden = false;
    this.editTarget.hidden = true;
    this.formTarget.querySelector("input:not([type=hidden]), select")?.focus();
  }

  cancel() {
    this.formTarget.reset();
    this.formTarget.hidden = true;
    this.editTarget.hidden = false;
    this.editTarget.focus();
  }
}
