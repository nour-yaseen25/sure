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
        return quote if quote
      end
      nil
    end

    def convert(amount, currency, date: @date, source:, via: nil)
      return if amount.nil? || currency.blank? || @currency.blank?
      return Quote.new(amount.to_d, date, source, nil) if currency == @currency

      # Reporting FX can use future or parity fallbacks. An assessment cannot.
      rate = exact_rate(currency, @currency)
      if !rate && via.present? && via != currency && via != @currency
        first_leg = exact_rate(currency, via)
        second_leg = exact_rate(via, @currency)
        rate = first_leg * second_leg if first_leg && second_leg
      end
      return unless rate

      Quote.new(amount.to_d * rate, date, source, @date)
    end

    private
      def exact_rate(from, to)
        key = [ from, to ]
        @rates.fetch(key) do
          rate = ExchangeRate.find_by(from_currency: from, to_currency: to, date: @date)&.rate
          @rates[key] = ExchangeRate.valid_rate?(rate) ? rate : nil
        end
      end
  end
end
