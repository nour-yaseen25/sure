import { Controller } from "@hotwired/stimulus";
export default class extends Controller {
  static targets = ["choice", "questions"];
  connect() { this.toggle(); }
  toggle() { this.questionsTarget.hidden = this.choiceTarget.value !== "include"; }
}
