# A local, explicitly synthetic USD series. Never used for other dates or users.
class Zakat::SyntheticDemoMarket
  SOURCE = "Synthetic demo gold price (USD 100/g)"
  PRICE = BigDecimal("100")

  def self.for(user, form)
    return unless Rails.env.development? && user.email == "user@example.com" && form.currency == "USD"

    fixture = user.preferences&.fetch("zakat_synthetic_market_demo", nil)
    return unless fixture && fixture["date"] == form.assessment_date&.iso8601
    return unless form.eligibility.is_a?(Hash) && form.eligibility.select { |_, choice| choice == "include" }.keys == [ fixture["cash_account_id"] ]

    new
  end

  def quote(date)
    Zakat::GoldQuote::Quote.new(price_per_gram: PRICE, currency: "USD", date: date, source: SOURCE, retrieved_at: nil, kind: :manual)
  end

  def series(kind, currency, from:, through:, known: {})
    return known unless kind == "gold" && currency == "USD"

    (from..through).index_with { PRICE }
  end

  def pending = false
  def errors = []
end
