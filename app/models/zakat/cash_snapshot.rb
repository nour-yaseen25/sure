class Zakat::CashSnapshot
  attr_reader :assessment, :hawl, :evidence, :market_data, :gold_result, :synthetic_market

  def initialize(user:, form:, historical_market:, track_hawl: true)
    @market_data = Zakat::MarketData.new
    @synthetic_market = Zakat::SyntheticDemoMarket.for(user, form)
    valid = form.errors.empty? && form.valid?
    quote = gold_quote(form) if valid
    @assessment = Zakat::CashAssessment.new(user: user, form: form, gold_quote: quote, market_data: market_data)
    if valid
      assessment.calculate
      if track_hawl
        @evidence = Zakat::HawlEvidence.new(user: user, form: form, assessment: assessment,
          market: synthetic_market || historical_market)
        @hawl = evidence.call
      end
    end
    @hawl ||= Zakat::HawlTracker::Result.new(status: :review, reason: :accounts, interruptions: [], missing: 0)
    assessment.apply_hawl(hawl)
  end

  private
    def gold_quote(form)
      return synthetic_market.quote(form.assessment_date) if synthetic_market
      return Zakat::GoldQuote.manual(form) if form.gold_mode == "manual"

      @gold_result = market_data.gold(date: form.assessment_date, currency: form.currency)
      if gold_result.error == :unsupported_currency && form.currency != "USD"
        @gold_result = market_data.gold(date: form.assessment_date, currency: "USD")
      end
      return unless gold_result.status == :ready

      data = gold_result.data
      Zakat::GoldQuote::Quote.new(price_per_gram: BigDecimal(data.fetch("price_per_gram")),
        currency: data.fetch("currency"), date: data["quoted_at"] ? Time.iso8601(data["quoted_at"]).in_time_zone.to_date : Date.iso8601(data.fetch("date")),
        source: data.fetch("source"), retrieved_at: Time.iso8601(data.fetch("retrieved_at")), kind: :provider)
    end
end
