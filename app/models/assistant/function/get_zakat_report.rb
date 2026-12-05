class Assistant::Function::GetZakatReport < Assistant::Function
  def self.name
    "get_zakat_report"
  end

  def self.description
    "Read dated Zakat category decisions, missing evidence and page links. Category previews are provisional; a final unified liability is unavailable. Optional cash scenario modifies no records."
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(properties: { date: { type: "string" }, scenario_cash: { type: "string" } })
  end

  def call(params = {})
    date = params["date"].present? ? Date.iso8601(params["date"]) : Date.current
    return { error: "invalid_date" } unless date.between?(Entry.min_supported_date, Date.current)
    prefs = user.preferences || {}
    saved = prefs.fetch("cash_zakat_v1", {})
    choices = saved.slice("ownership", "eligibility", "history_confirmed")
    choices["history_confirmed"] = false if saved["assessment_date"] != date.iso8601 || saved["history_start_date"].present?
    form = Zakat::AssessmentForm.new(choices.merge("assessment_date" => date, "currency" => family.currency))
    market = Zakat::MarketData.new
    result = market.gold(date: date, currency: form.currency)
    result = market.gold(date: date, currency: "USD") if result.error == :unsupported_currency && form.currency != "USD"
    data = result.data if result.status == :ready
    quote = if data
      Zakat::GoldQuote::Quote.new(price_per_gram: BigDecimal(data.fetch("price_per_gram")),
        currency: data.fetch("currency"), date: data["quoted_at"] ? Time.iso8601(data["quoted_at"]).in_time_zone.to_date : Date.iso8601(data.fetch("date")),
        source: data.fetch("source"), retrieved_at: Time.iso8601(data.fetch("retrieved_at")), kind: :provider)
    end
    cash = Zakat::CashAssessment.new(user: user, form: form, gold_quote: quote, market_data: market).calculate
    hawl = Zakat::HawlEvidence.new(user: user, form: form, assessment: cash,
      market: Zakat::HistoricalMarketData.new(refresh: false)).call
    cash.apply_hawl(hawl)
    assets = AssetZakat::Assessment.new(user: user, date: date, answers: prefs.dig("asset_zakat", date.iso8601) || {})
    report = {
      date: date, currency: family.currency, status: "provisional", final_payable: nil,
      aggregation: "Owner-level cross-category Nisab, Hawl and deduplication are pending. Never sum category previews into final payable. Do not double count brokerage cash and receipts.",
      methodology: { cash: "cash_preview: 85 grams gold, 2.5%; not a finalized Shafii ruling",
        investments_and_assets: "Documented shafii profile; engine decisions and dated evidence govern eligibility",
        sources: [ "docs/asset-zakat.md", "docs/investment-zakat.md" ] },
      cash: { status: cash.complete? ? "complete_cash_preview" : "incomplete", wealth: cash.total,
        nisab: cash.nisab, estimate: cash.estimate, issues: cash.issues, hawl_status: hawl.status,
        hawl_reason: hawl.reason, gold_source: quote&.source, gold_date: quote&.date,
        rows: cash.rows.map { |r| { account_id: r.account.id, name: r.account.name, currency: r.account.currency,
          balance: r.balance, balance_date: r.balance_date, ownership_percent: r.percentage,
          status: r.status, reason: r.reason } } },
      assets: assets.rows.map { |r| { account_id: r.account.id, name: r.account.name, category: r.account.accountable_type,
        status: r.decision.status, wealth: r.decision.wealth, potential: r.decision.potential,
        answers: r.answer, valuation_date: r.observation&.date, valuation_source: r.observation&.source,
        valuation_review: r.observation.nil? || r.observation.date.nil? || r.observation.date < date } },
      links: { cash: "/zakat", investments: "/investment_zakat?date=#{date}", assets: "/asset_zakat?date=#{date}", planning: "/zakat_pocket" }
    }
    if user.preview_features_enabled?
      saved = prefs.dig("investment_zakat", date.iso8601) || {}
      investment = InvestmentZakat::Assessment.new(user: user, date: date, estimate: saved["estimate"] == true,
        purposes: saved.fetch("purposes", {}), ownership: saved.fetch("ownership", {}).transform_values(&:to_d),
        confirmed_equities: saved.fetch("equities", []), reported_evidence: saved.fetch("reported_evidence", {}))
      report[:investments] = { status: "provisional", potential: investment.provisional_zakat,
        outstanding_count: investment.outstanding_count, brokerage_cash: investment.cash_contributions.map(&:to_h),
        rows: investment.rows.map { |r| { account_id: r.account.id, name: r.account.name,
          position_key: r.evidence_key, category: r.category, ownership: r.ownership,
          decision: r.decision.to_h, potential: r.decision.potential_zakat } } }
    else
      report[:investments] = { status: "preview_disabled" }
    end
    if params.key?("scenario_cash")
      amount = Zakat::AssessmentForm.decimal(params["scenario_cash"])
      return { error: "invalid_scenario" } unless amount && amount.between?(0, 10**14)
      report[:scenario] = { status: "hypothetical", wealth: amount, nisab: cash.nisab,
        potential: cash.nisab ? (amount >= cash.nisab ? Zakat::Policies::CashPreview.estimate(amount) : 0.to_d) : nil,
        missing: cash.nisab ? [] : [ "verified_nisab" ], records_modified: false }
    end
    report
  rescue Date::Error, TypeError
    { error: "invalid_date" }
  end
end
