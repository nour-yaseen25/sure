class Zakat::CurrencyConverter
  Conversion = Data.define(:amount, :rate, :date, :source, :provider, :retrieved_at, :method)

  def initialize(currency:, date:, market_data: Zakat::MarketData.new)
    @currency, @date, @market_data = currency, date, market_data
    @rates = {}
  end

  def convert(amount, from:)
    if from == @currency || amount.zero?
      return Conversion.new(amount: amount, rate: from == @currency ? BigDecimal("1") : nil,
        date: @date, source: from == @currency ? :same_currency : :zero,
        provider: nil, retrieved_at: nil, method: nil)
    end
    quote = @rates.fetch(from) { @rates[from] = quote_for(from) }
    return unless quote
    rate = Zakat::AssessmentForm.decimal(quote["rate"])
    return unless rate&.positive?
    Conversion.new(amount: amount * rate, rate: rate, date: Date.iso8601(quote["date"]),
      source: quote["method"] == "stored_inverse" ? :stored : (quote["method"] == "stored" ? :stored : :provider),
      provider: quote["provider"], retrieved_at: quote["retrieved_at"], method: quote["method"])
  end

  private
    def quote_for(from)
      result = @market_data.fx(from: from, to: @currency, date: @date)
      return result.data if result&.status == :ready
      # Prior stored reference data stays usable within the explicit five-day
      # convention, but its provider is unknown and it is never called live.
      scope = ExchangeRate.where(date: (@date - 5)..@date).where("rate > 0")
      direct = scope.where(from_currency: from, to_currency: @currency).order(date: :desc).first
      inverse = scope.where(from_currency: @currency, to_currency: from).order(date: :desc).first unless direct
      row = direct || inverse
      return unless row
      { "rate" => (direct ? row.rate : BigDecimal("1") / row.rate).to_s("F"),
        "date" => row.date.iso8601, "provider" => "Sure",
        "retrieved_at" => nil, "method" => direct ? "stored" : "stored_inverse" }
    end
end
