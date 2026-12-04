module InvestmentZakat
  class Valuation
    Quote = Data.define(:value, :date, :source, :fx_date)
    MAX_QUOTE_AGE = 4

    def initialize(date:, currency:)
      @date = date
      @currency = currency
      @rates = {}
      @prices = {}
    end

    def holding(holding)
      prices = @prices.fetch(holding.security_id) do
        @prices[holding.security_id] = holding.security.prices
          .where(date: (@date - MAX_QUOTE_AGE)..@date, carried_forward: false, provisional: false)
          .where("price > 0")
          .order(date: :desc, currency: :asc).to_a
      end
      quote_date = prices.first&.date
      return unless quote_date
      return if holding.security.splits.where(ex_date: (quote_date + 1)..@date).exists?

      candidates = prices.take_while { |price| price.date == quote_date }
        .sort_by { |price| [ price.currency == @currency ? 0 : 1, price.currency == holding.currency ? 0 : 1, price.currency ] }
      candidates.each do |price|
        quote = convert(holding.qty * price.price, price.currency, date: quote_date, source: "security_prices")
        return quote if quote
      end
      nil
    end

    def convert(amount, currency, date: @date, source:)
      return if amount.nil? || currency.blank? || @currency.blank?
      return Quote.new(amount.to_d, date, source, nil) if currency == @currency

      # Reporting FX can use future or parity fallbacks. An assessment cannot.
      rate = @rates.fetch(currency) do
        @rates[currency] = ExchangeRate.find_by(from_currency: currency, to_currency: @currency, date: @date)&.rate
      end
      return unless ExchangeRate.valid_rate?(rate)

      Quote.new(amount.to_d * rate, date, source, @date)
    end
  end
end
