import { Controller } from "@hotwired/stimulus";
export default class extends Controller {
  static targets = ["cash", "result"];
  static values = { url: String, original: String, error: String };
  async calculate() {
    this.request?.abort();
    this.request = new AbortController();
    const url = new URL(this.urlValue, window.location.origin);
    url.searchParams.set("cash", this.cashTarget.value);
    try {
      const response = await fetch(url, {
        credentials: "same-origin",
        signal: this.request.signal,
        headers: { Accept: "application/json" },
      });
      if (!response.ok) throw new Error("Unavailable");
      const data = await response.json();
      this.resultTarget.textContent = `${this.cashTarget.value} → ${data.target} · ${data.remaining} · ${data.suggested} · ${data.progress}%`;
    } catch (error) {
      if (error.name !== "AbortError")
        this.resultTarget.textContent = this.errorValue;
    }
  }
  reset() {
    this.request?.abort();
    this.cashTarget.value = this.originalValue;
    this.resultTarget.textContent = "";
  }
  disconnect() {
    this.request?.abort();
  }
}
