import { Controller } from "@hotwired/stimulus";
import { Turbo } from "@hotwired/turbo-rails";

export default class extends Controller {
  static values = { url: String, enabled: Boolean };

  connect() {
    if (!this.enabledValue) return;
    this.timer = window.setInterval(() => this.refresh(), 60000);
  }

  async refresh() {
    if (document.visibilityState !== "visible" || this.loading) return;
    this.loading = true;
    try {
      const response = await fetch(this.urlValue, {
        credentials: "same-origin",
        headers: { Accept: "text/vnd.turbo-stream.html" },
      });
      if (
        response.ok &&
        response.headers.get("content-type")?.includes("turbo-stream")
      ) {
        Turbo.renderStreamMessage(await response.text());
      }
    } catch {
      // Keep the last visible result; no rapid retries during an outage.
    } finally {
      this.loading = false;
    }
  }

  disconnect() {
    window.clearInterval(this.timer);
  }
}
