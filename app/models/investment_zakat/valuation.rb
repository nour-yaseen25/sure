module InvestmentZakat
  class Valuation
    Quote = Data.define(:value, :date, :source, :fx_date, :unit_price, :price_currency, :price_updated_at, :fx_records) do
      def initialize(value:, date:, source:, fx_date: nil, unit_price: nil, price_currency: nil, price_updated_at: nil, fx_records: [])
        super
      end
    end
    MAX_QUOTE_AGE = 4

    def initialize(date:, currency:)
      @date = date
      @currency = currency
      @rates = {}
      @prices = {}
    end

    def preload(security_ids)
      @prices = Security::Price.where(security_id: security_ids, date: (@date - MAX_QUOTE_AGE)..@date,
        carried_forward: false, provisional: false).where("price > 0")
        .order(date: :desc, currency: :asc).group_by(&:security_id)
      @splits = Security::Split.where(security_id: security_ids, ex_date: (@date - MAX_QUOTE_AGE)..@date)
        .group_by(&:security_id)
    end

    def holding(holding)
      prices = @prices.fetch(holding.security_id) do
        next [] if @splits

        @prices[holding.security_id] = holding.security.prices
          .where(date: (@date - MAX_QUOTE_AGE)..@date, carried_forward: false, provisional: false)
          .where("price > 0")
          .order(date: :desc, currency: :asc).to_a
      end
      quote_date = prices.first&.date
      return unless quote_date
      split = if @splits
        @splits.fetch(holding.security_id, []).any? { |record| record.ex_date > quote_date }
      else
        holding.security.splits.where(ex_date: (quote_date + 1)..@date).exists?
      end
      return if split

      candidates = prices.take_while { |price| price.date == quote_date }
        .sort_by { |price| [ price.currency == @currency ? 0 : 1, price.currency == holding.currency ? 0 : 1, price.currency ] }
      candidates.each do |price|
        quote = convert(holding.qty * price.price, price.currency, date: quote_date, source: "security_prices",
          via: holding.account.currency)
        if quote
          return quote.with(unit_price: price.price, price_currency: price.currency, price_updated_at: price.updated_at)
        end
      end
      nil
    end

    def convert(amount, currency, date: @date, source:, via: nil)
      return if amount.nil? || currency.blank? || @currency.blank?
      return Quote.new(value: amount.to_d, date: date, source: source) if currency == @currency

      # Reporting FX can use future or parity fallbacks. An assessment cannot.
      records = [ exact_rate(currency, @currency) ].compact
      if records.empty? && via.present? && via != currency && via != @currency
        first_leg = exact_rate(currency, via)
        second_leg = exact_rate(via, @currency)
        records = [ first_leg, second_leg ] if first_leg && second_leg
      end
      return if records.empty?

      Quote.new(value: records.reduce(amount.to_d) { |value, record| value * record.rate },
        date: date, source: source, fx_date: @date, fx_records: records)
    end

    private
      def exact_rate(from, to)
        key = [ from, to ]
        @rates.fetch(key) do
          record = ExchangeRate.find_by(from_currency: from, to_currency: to, date: @date)
          @rates[key] = record if ExchangeRate.valid_rate?(record&.rate)
        end
      end
  end
end
