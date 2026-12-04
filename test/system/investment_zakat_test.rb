require "application_system_test_case"

class InvestmentZakatTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    @account = accounts(:investment)
    @date = Date.new(2025, 3, 3)
    @account.balances.create!(date: @date, currency: "USD", balance: 500,
      start_cash_balance: 100, start_non_cash_balance: 400)

    %i[aapl msft].each do |name|
      security = securities(name)
      security.update!(asset_class: "equity", asset_sub_class: "stock")
      security.prices.create!(date: @date, currency: "USD", price: 100)
      @account.holdings.create!(security: security, date: @date, currency: "USD", qty: 2, price: 100, amount: 200)
    end
  end

  %w[light dark].each do |theme|
    test "saves and recalculates bulk and individual answers in #{theme} mode" do
      @user.update!(theme: theme)
      sign_in @user
      visit investment_zakat_path(date: @date)
      assert_selector "html[data-theme='#{theme}']", visible: :all
      assert_text "Awaiting information"
      assert_text "Pending shared assessment"

      select "Fully owned", from: "Apply to accounts without an ownership answer"
      check "I confirm this share for the accounts without individual answers."
      select "Active trading — purchased mainly for resale profit", from: "Default for these positions"
      check "Apply this answer to eligible stocks lacking an individual answer on this date."
      click_button "Save assessment answers"
      assert_text "$10.00"

      find("summary", text: /#{Regexp.escape(@account.name)}/i).click
      assert_field "ownership_#{@account.id}", with: "100.0"
      select "Long-term investing — purchased mainly for ownership and returns", from: "Purpose at acquisition for MSFT"
      check "Allow the NZF 25% proxy for confirmed long-term shares when company data is unavailable."
      click_button "Save assessment answers"
      assert_text "$6.25"
      visit investment_zakat_path(date: @date)
      assert_text "$6.25"
      assert_text "Pending shared assessment"
    end
  end
end
