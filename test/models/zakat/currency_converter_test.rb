require "test_helper"

class Zakat::CurrencyConverterTest < ActiveSupport::TestCase
  test "uses dated inverse quotes and never uses future or stale rates" do
    ExchangeRate.where(from_currency: %w[USD EUR], to_currency: %w[USD EUR]).delete_all
    date = Date.new(2025, 2, 10)
    ExchangeRate.create!(from_currency: "USD", to_currency: "EUR", date: date - 1, rate: "0.8")
    converter = Zakat::CurrencyConverter.new(currency: "USD", date: date)
    result = converter.convert(BigDecimal("80"), from: "EUR")
    assert_equal BigDecimal("100"), result.amount
    assert_equal date - 1, result.date

    assert_nil Zakat::CurrencyConverter.new(currency: "USD", date: date - 2).convert(80, from: "EUR")
    assert_nil Zakat::CurrencyConverter.new(currency: "USD", date: date + 6).convert(80, from: "EUR")
  end
end
