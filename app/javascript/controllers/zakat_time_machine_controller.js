import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";

// Visual filtering only: the server's complete daily evidence and Hawl stay unchanged.
export default class extends Controller {
  static targets = ["canvas", "cursor", "detail"];
  static values = {
    days: Array,
    events: Array,
    currency: String,
    locale: String,
    labels: Object,
  };

  connect() {
    this.visible = this.daysValue;
    this.observer = new ResizeObserver(() => this.draw());
    this.observer.observe(this.canvasTarget);
    this.draw();
  }

  disconnect() {
    this.observer?.disconnect();
  }

  range(event) {
    const count = Number(event.currentTarget.dataset.days);
    this.visible = count ? this.daysValue.slice(-count) : this.daysValue;
    this.element.querySelectorAll("button[data-days]").forEach((button) => {
      button.setAttribute(
        "aria-pressed",
        String(button === event.currentTarget),
      );
    });
    this.draw();
  }

  money(value) {
    return value === null || value === undefined
      ? "—"
      : new Intl.NumberFormat(this.localeValue, {
          style: "currency",
          currency: this.currencyValue,
        }).format(Number(value));
  }

  draw() {
    if (!this.visible?.length) return;
    const width = Math.max(this.canvasTarget.clientWidth, 250);
    const height = 260;
    const margin = { top: 15, right: 12, bottom: 30, left: 65 };
    const svg = d3
      .select(this.canvasTarget)
      .selectAll("svg")
      .data([0])
      .join("svg")
      .attr("viewBox", `0 0 ${width} ${height}`)
      .attr("class", "w-full");
    svg.selectAll("*").remove();
    const parse = d3.utcParse("%Y-%m-%d");
    const data = this.visible.map((day) => ({ ...day, time: parse(day.date) }));
    const extent = d3.extent(data, (day) => day.time);
    if (+extent[0] === +extent[1]) extent[1] = new Date(+extent[0] + 86400000);
    const x = d3
      .scaleUtc()
      .domain(extent)
      .range([margin.left, width - margin.right]);
    const values = data
      .flatMap((day) => [day.wealth, day.nisab])
      .filter((value) => value !== null)
      .map(Number)
      .filter(Number.isFinite);
    const y = d3
      .scaleLinear()
      .domain([0, (d3.max(values) || 1) * 1.12])
      .nice()
      .range([height - margin.bottom, margin.top]);
    svg
      .append("g")
      .attr("transform", `translate(0,${height - margin.bottom})`)
      .call(
        d3
          .axisBottom(x)
          .ticks(width < 450 ? 3 : 5)
          .tickFormat(d3.utcFormat("%m-%d")),
      )
      .attr("color", "var(--color-gray-500)");
    svg
      .append("g")
      .attr("transform", `translate(${margin.left},0)`)
      .call(d3.axisLeft(y).ticks(4).tickFormat(d3.format("~s")))
      .attr("color", "var(--color-gray-500)");
    const dayWidth = Math.max(
      1,
      (width - margin.left - margin.right) / data.length,
    );
    for (const day of data) {
      if (["missing", "review", "below"].includes(day.state)) {
        svg
          .append("rect")
          .attr("x", x(day.time))
          .attr("y", margin.top)
          .attr("width", dayWidth)
          .attr("height", height - margin.top - margin.bottom)
          .attr(
            "fill",
            day.state === "missing"
              ? "var(--color-gray-400)"
              : "var(--color-warning)",
          )
          .attr("opacity", 0.08);
      }
    }
    for (const [key, color] of [
      ["wealth", "var(--color-success)"],
      ["nisab", "var(--color-warning)"],
    ]) {
      const line = d3
        .line()
        .defined(
          (day) => day[key] !== null && Number.isFinite(Number(day[key])),
        )
        .x((day) => x(day.time))
        .y((day) => y(Number(day[key])));
      svg
        .append("path")
        .datum(data)
        .attr("d", line)
        .attr("fill", "none")
        .attr("stroke", color)
        .attr("stroke-width", 2);
    }
    for (const event of this.eventsValue.slice(0, 20)) {
      const time = parse(event.date);
      if (time >= extent[0] && time <= extent[1]) {
        svg
          .append("line")
          .attr("x1", x(time))
          .attr("x2", x(time))
          .attr("y1", margin.top)
          .attr("y2", height - margin.bottom)
          .attr("stroke", "var(--color-gray-500)")
          .attr("stroke-dasharray", "3 5")
          .attr("opacity", 0.35);
      }
    }
    svg.on("pointermove pointerdown", (event) => {
      const [position] = d3.pointer(event);
      const time = x.invert(position);
      const index = d3.bisector((day) => day.time).center(data, time);
      this.cursorTarget.value = index;
      this.show(index);
    });
    this.cursorTarget.max = data.length - 1;
    this.cursorTarget.value = data.length - 1;
    this.show(data.length - 1);
  }

  select() {
    this.show(Number(this.cursorTarget.value));
  }

  show(index) {
    const day = this.visible[index];
    if (!day) return;
    const labels = this.labelsValue;
    this.detailTarget.textContent = `${day.date} · ${day.hijri}
${labels.wealth}: ${this.money(day.wealth)} · ${labels.nisab}: ${this.money(day.nisab)}
${labels.difference}: ${this.money(day.difference)}
${labels.gold}: ${this.money(day.gold)} · ${day.gold_date || "—"}
${labels[day.state] || day.state}`;
  }
}
