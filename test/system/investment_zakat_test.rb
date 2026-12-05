require "application_system_test_case"

class InvestmentZakatTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    @account = accounts(:investment)
    @date = Date.new(2025, 3, 3)
    @account.balances.create!(date: @date, currency: "USD", balance: 20_100,
      start_cash_balance: 100, start_non_cash_balance: 20_000)

    %i[aapl msft].each do |name|
      security = securities(name)
      security.update!(asset_class: "equity", asset_sub_class: "stock")
      security.prices.create!(date: @date, currency: "USD", price: 100)
      @account.holdings.create!(security: security, date: @date, currency: "USD", qty: 100, price: 100, amount: 10_000)
      security.prices.create!(date: @date - 1, currency: "USD", price: 80)
      @account.holdings.create!(security: security, date: @date - 1, currency: "USD", qty: 100, price: 80, amount: 8_000)
    end
  end

  %w[light dark].product([ 390, 1400 ]).each do |theme, width|
    test "saves and recalculates answers in #{theme} mode at #{width}px" do
      @user.update!(theme: theme)
      sign_in @user
      page.current_window.resize_to(width, 1000)
      visit investment_zakat_path(date: @date - 1)
      assert_text "What to do next"
      assert_text "Accounts to confirm: 1"
      assert_text "Share purposes to confirm: 2"
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "investment-zakat-first-#{theme}-#{width}.png"))
      end
      select "Jointly owned", from: "Apply to accounts without an ownership answer"
      fill_in "Your share for jointly owned accounts (%)", with: "50"
      select "Active trading — purchased mainly for resale profit", from: "Default for these positions"
      click_button "Save assessment answers"
      assert_text "$200.00"
      visit investment_zakat_path(date: @date)
      assert_selector "html[data-theme='#{theme}']", visible: :all
      assert_text "Awaiting information"
      assert_text "Pending shared assessment"

      select "Fully owned", from: "Apply to accounts without an ownership answer"
      select "Active trading — purchased mainly for resale profit", from: "Default for these positions"
      click_button "Save assessment answers"
      assert_text "Assessment answers saved. The bulk choice filled 2 unanswered share positions."
      assert_text "$500.00"

      find("summary", text: /Review saved answers/i).click
      edit_answer(@account.name)
      assert_field "ownership_#{@account.id}", with: "100.0"
      within(find_field("ownership_#{@account.id}").ancestor("form")) { click_button "Cancel" }
      edit_answer("MSFT · #{@account.name}")
      within(find_field("Purpose at acquisition for MSFT").ancestor("form")) do
        select "Long-term investing — purchased mainly for ownership and returns", from: "Purpose at acquisition for MSFT"
        click_button "Cancel"
      end
      assert_text "$500.00"
      edit_answer("MSFT · #{@account.name}")
      within(find_field("Purpose at acquisition for MSFT").ancestor("form")) do
        assert_field "Purpose at acquisition for MSFT", with: "trading"
        select "Long-term investing — purchased mainly for ownership and returns", from: "Purpose at acquisition for MSFT"
        click_button "Save changes"
      end
      assert_text "$250.00"
      find("summary", text: /Review saved answers/i).click
      edit_answer("Share estimate preference")
      estimate_label = "Allow the NZF 25% proxy for confirmed long-term shares when company data is unavailable."
      within(find_field(estimate_label).ancestor("form")) do
        check estimate_label
        click_button "Save changes"
      end
      assert_text "$312.50"
      visit accounts_path
      visit investment_zakat_path(date: @date)
      assert_text "$312.50"
      assert_text "$200.00"
      assert_text "You have no new answers to give"
      assert_text "Pending shared assessment"
      assert_selector '[data-controller="time-series-chart"] svg', visible: :all
      assert_selector '[data-controller="donut-chart"] svg', visible: :all
      assert page.evaluate_script(<<~JS)
        [...document.querySelectorAll("#investment-zakat-summary dd")]
          .every(field => field.scrollWidth <= field.clientWidth + 1)
      JS
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "investment-zakat-summary-#{theme}-#{width}.png"))
      end
      within(find("article", text: /MSFT/)) do
        assert_text "$62.50"
        find("summary", text: /Calculation and sources/i).click
        assert_text "$2,500.00 identified wealth"
      end
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "investment-zakat-cards-#{theme}-#{width}.png"))
      end
      find("summary", text: /Review saved answers/i).click
      edit_answer("MSFT · #{@account.name}")
      assert_field "Purpose at acquisition for MSFT", with: "long_term"
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "investment-zakat-#{theme}-#{width}.png"))
      end
    end
  end

  test "confirms holding-period completion or full issuer payment without extra inputs" do
    key = InvestmentZakat::Assessment.position_key(@account.id, securities(:aapl).id)
    saved = { "ownership" => { @account.id => "1.0" }, "purposes" => { key => "trading" } }
    @user.update!(preferences: @user.preferences.merge("investment_zakat" => { @date.iso8601 => saved }))
    sign_in @user
    visit investment_zakat_path(date: @date)

    within(find("article", text: /AAPL/)) do
      find("summary", text: /Add or update calculation evidence/i).click
      select "The issuer confirms it paid in full on my behalf"
      assert_no_field "Date your Zakat holding period ends, if confirmed by your records or a reviewed calculation"
      select "The issuer confirms it did not pay on my behalf"
      check "If you do not have an exact date: my records confirm the applicable lunar holding period had already ended by this assessment date."
      fill_in "Statement name or reviewed calculation reference", with: "Demo dated review"
      click_button "Save evidence"
    end
    within(find("article", text: /AAPL/)) do
      assert_text "Calculated"
      assert_text "$250.00"
      find("summary", text: /Add or update calculation evidence/i).click
      select "The issuer confirms it paid in full on my behalf"
      click_button "Save evidence"
    end
    within(find("article", text: /AAPL/)) do
      assert_text "Excluded this date"
      assert_text "$0.00"
    end
  end

  test "shows verified company assets and partial ownership from trusted fixture evidence" do
    key = InvestmentZakat::Assessment.position_key(@account.id, securities(:aapl).id)
    [ [ @date, 1.to_d ], [ @date - 1, 0.4.to_d ] ].each do |date, share|
      snapshot = InvestmentZakat::Assessment.new(user: @user, date: date, purposes: { key => "long_term" },
        ownership: { @account.id => share },
        evidence: { key => { zakatable_assets: 4_000.to_d, source: "verified issuer fixture", hawl_due_on: date,
          company_payment: :unpaid, company_payment_source: "verified issuer fixture" } })
      InvestmentZakatsController.any_instance.stubs(:build_assessment).with(date, {}).returns(snapshot)
    end

    sign_in @user
    visit investment_zakat_path(date: @date)
    assert_text "$100.00"
    assert_text "Pending shared assessment"
    if ENV["ZAKAT_SCREENSHOTS"] == "1"
      page.save_screenshot(Rails.root.join("tmp", "investment-zakat-verified-assets.png"))
    end
    visit investment_zakat_path(date: @date - 1)
    assert_text "$40.00"
  end

  test "creates a brokerage in Sure and reviews its cash without asking for share purpose" do
    sign_in @user
    visit accounts_path
    click_link "New account"
    click_link "Investment", exact: true
    click_link "Enter account balance"
    fill_in "Account name*", with: "Verification only brokerage"
    fill_in "account[balance]", with: 1_000
    click_button "Create Account"
    assert_text "Verification only brokerage"
    account = @user.family.accounts.find_by!(name: "Verification only brokerage")
    date = Date.current
    account.balances.find_or_create_by!(date: date, currency: "USD") do |balance|
      balance.balance = 1_000
      balance.start_cash_balance = 1_000
    end

    visit investment_zakat_path(date: date)
    within(find("h3", text: "Verification only brokerage").find(:xpath, "..")) do
      assert_text "$1,000.00 in brokerage cash"
      assert_no_selector "select[name^='answers[purposes]']"
    end
    assert_text "Awaiting information"
  end

  test "shows supported fund and principal strategies from isolated verified evidence" do
    ownership = { @account.id => 1.to_d }
    purposes = {}
    evidence = {}
    [ [ "fixed_income", "bond", "Evidence bond", { principal: 2_000.to_d, recoverable: true } ],
      [ "fixed_income", "etf", "Evidence bond ETF", { principal: 3_000.to_d, recoverable: true, bond_fund_composition_verified: true } ],
      [ "equity", "etf", "Evidence equity ETF", { zakatable_assets: 4_000.to_d, equity_composition_verified: true,
        company_payment: :unpaid, company_payment_source: "Verified fixture" } ] ].each_with_index do |(asset_class, subclass, name, facts), index|
      security = Security.create!(ticker: "ZKEVIDENCE#{index}", name: name, asset_class: asset_class, asset_sub_class: subclass)
      @account.holdings.create!(security: security, date: @date, currency: "USD", qty: 10, price: 100, amount: 1_000)
      key = InvestmentZakat::Assessment.position_key(@account.id, security.id)
      evidence[key] = facts.merge(source: "Verified fixture", hawl_due_on: @date)
      purposes[key] = "long_term"
    end
    deposit = @user.family.accounts.create!(name: "Evidence deposit", owner: @user, currency: "USD", balance: 1_050,
      accountable: Investment.new(subtype: "fd"))
    ownership[deposit.id] = 1.to_d
    evidence[deposit.id] = { wrapper_verified: true, principal: 1_000.to_d, permissible_returns: 50.to_d,
      recoverable: true, source: "Verified fixture", hawl_due_on: @date }
    snapshot = InvestmentZakat::Assessment.new(user: @user, date: @date, ownership: ownership, purposes: purposes, evidence: evidence)
    InvestmentZakatsController.any_instance.stubs(:build_assessment).with(@date, {}).returns(snapshot)

    sign_in @user
    visit investment_zakat_path(date: @date)
    assert_text "$251.25"
    assert_text "Pending shared assessment"
    if ENV["ZAKAT_SCREENSHOTS"] == "1"
      page.save_screenshot(Rails.root.join("tmp", "investment-zakat-supported-strategies.png"))
    end
  end

  private
    def edit_answer(label)
      accessible_name = "Edit #{label}".to_json
      find("button[aria-label=#{accessible_name}]").click
    end
end
