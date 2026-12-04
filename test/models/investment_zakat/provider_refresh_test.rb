require "test_helper"

class InvestmentZakat::ProviderRefreshTest < ActiveSupport::TestCase
  include ProviderTestHelper

  test "account provider imports reprice an existing Zakat assessment through dated FX legs" do
    travel_to Time.utc(2024, 11, 18, 18) do
      day = Date.current
      user = users(:family_admin)
      account = user.family.accounts.create!(name: "International brokerage", owner: user,
        currency: "GBP", balance: 200, accountable: Investment.new(subtype: "brokerage"))
      security = Security.create!(ticker: "ZKREFRESH", asset_sub_class: "stock")
      account.holdings.create!(security: security, date: day, currency: "GBP", qty: 2, price: 100, amount: 200)
      key = InvestmentZakat::Assessment.position_key(account.id, security.id)
      assess = -> {
        InvestmentZakat::Assessment.new(user: user, date: day, purposes: { key => "trading" },
          ownership: { account.id => 1.to_d }).rows.find { |row| row.holding&.security_id == security.id }
      }

      prices = mock("quote provider")
      fx = mock("FX provider")
      Security.stubs(:provider).returns(prices)
      Security.any_instance.stubs(:price_data_provider).returns(prices)
      Security.any_instance.stubs(:import_provider_details)
      ExchangeRate.stubs(:provider_name).returns("frankfurter")
      ExchangeRate.stubs(:provider).returns(fx)
      prices.expects(:fetch_security_prices).with(has_entries(symbol: security.ticker))
        .returns(provider_success_response([ OpenStruct.new(date: day, price: 100, currency: "EUR") ]))
      fx.expects(:fetch_exchange_rates).with(has_entries(from: "GBP", to: "USD"))
        .returns(provider_success_response([ OpenStruct.new(date: day, rate: 1.25) ]))
      fx.expects(:fetch_exchange_rates).with(has_entries(from: "EUR", to: "GBP"))
        .returns(provider_success_response([ OpenStruct.new(date: day, rate: 0.8) ]))

      assert_nil assess.call.quote
      Account::MarketDataImporter.new(account).import_all
      assert_not ExchangeRate.exists?(from_currency: "EUR", to_currency: "USD", date: day)
      assert_equal 200.to_d, assess.call.quote.value
      assert_equal 5.to_d, assess.call.decision.potential_zakat

      prices.expects(:fetch_security_prices).with(has_entries(symbol: security.ticker))
        .returns(provider_success_response([ OpenStruct.new(date: day, price: 120, currency: "EUR") ]))
      security.import_provider_prices(start_date: day, end_date: day, clear_cache: true)
      assert_equal 6.to_d, assess.call.decision.potential_zakat

      fx.expects(:fetch_exchange_rates).with(has_entries(from: "EUR", to: "GBP"))
        .returns(provider_success_response([ OpenStruct.new(date: day, rate: 0.9) ]))
      ExchangeRate.import_provider_rates(from: "EUR", to: "GBP", start_date: day, end_date: day, clear_cache: true)
      assert_equal 6.75.to_d, assess.call.decision.potential_zakat
    end
  end
end
