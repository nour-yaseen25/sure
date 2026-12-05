require "test_helper"

class InvestmentZakat::AssessmentTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @account = accounts(:investment)
    @date = Date.new(2024, 11, 18)
    @security = securities(:aapl)
    @security.update!(asset_sub_class: "stock")
    @key = InvestmentZakat::Assessment.position_key(@account.id, @security.id)
    @account.holdings.create!(security: @security, date: @date, currency: "USD", qty: 2.5, price: 100, amount: 250)
    @account.balances.create!(date: @date, currency: "USD", balance: 310, start_cash_balance: 60, start_non_cash_balance: 250)
  end

  test "uses dated market values, keeps cash separate and respects partial ownership" do
    @security.prices.create!(date: @date - 1, currency: "USD", price: 120)
    @security.prices.create!(date: @date + 1, currency: "USD", price: 400)
    assessment = assess
    row = assessment.rows.find(&:holding)

    assert_equal 300.to_d, row.quote.value
    assert_equal @date - 1, row.quote.date
    assert_equal 150.to_d, row.decision.wealth
    assert_equal 3.75.to_d, row.decision.potential_zakat
    assert_equal :calculated, row.decision.status
    assert_equal 60.to_d, assessment.cash_contributions.find { |cash| cash.account_id == @account.id }.amount
    assert_equal 150.to_d, assessment.identified_wealth
    assert_equal assessment.rows.map(&:decision), assess.rows.map(&:decision)
  end

  test "rejects carried-forward or future quotes and missing dated FX" do
    @security.prices.create!(date: @date, currency: "USD", price: 120, carried_forward: true)
    @security.prices.create!(date: @date + 1, currency: "USD", price: 120)
    assert_equal :missing_data, assess.rows.find(&:holding).decision.status

    @security.prices.create!(date: @date, currency: "EUR", price: 120)
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: @date + 1, rate: 2)
    assert_nil assess.rows.find(&:holding).quote
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: @date, rate: 1.25)
    assert_equal 375.to_d, assess.rows.find(&:holding).quote.value
  end

  test "never interprets access as ownership and isolates families" do
    @security.prices.create!(date: @date, currency: "USD", price: 120)
    assert_equal :ownership, assess(ownership: {}).rows.find(&:holding).decision.methodology
    assert_empty InvestmentZakat::Assessment.new(user: users(:empty), date: @date).accounts
  end

  test "hands off income receipts without adding them to brokerage cash" do
    receipt = @account.entries.create!(date: @date - 30, amount: -30, currency: "USD", name: "Dividend",
      entryable: Trade.new(security: @security, qty: 0, price: 0, currency: "USD", investment_activity_label: "Dividend"))
    @account.entries.create!(date: @date + 1, amount: -50, currency: "USD", name: "Later dividend",
      entryable: Trade.new(security: @security, qty: 0, price: 0, currency: "USD", investment_activity_label: "Dividend"))

    assessment = InvestmentZakat::Assessment.new(user: @user, date: @date, purposes: { @key => "long_term" },
      ownership: { @account.id => 0.5.to_d },
      evidence: { @key => { zakatable_assets: 0.to_d, no_zakatable_assets: true, source: "issuer accounts" } })

    assert_equal :income_only, assessment.rows.find(&:holding).decision.methodology
    assert_equal 0, assessment.identified_wealth
    assert_equal [ receipt.id ], assessment.income_receipts.map(&:entry_id)
    assert_equal @date - 30, assessment.income_receipts.sole.received_on
    assert_equal 30, assessment.income_receipts.sole.amount
    assert_equal 60, assessment.cash_contributions.find { |cash| cash.account_id == @account.id }.amount
  end

  test "stale quotes and negative cash stay visible for review" do
    @security.prices.create!(date: @date - 5, currency: "USD", price: 120)
    @account.balances.find_by!(date: @date).update!(start_cash_balance: -20)
    assessment = assess

    assert_equal :missing_data, assessment.rows.find(&:holding).decision.status
    assert assessment.rows.any? { |row| row.decision.methodology == :negative_cash }
    assert_not assessment.cash_contributions.any? { |cash| cash.account_id == @account.id }
  end

  test "all investment subtypes and unknown values are routed" do
    (Investment::SUBTYPES.keys + [ nil, "future_subtype" ]).each do |subtype|
      @account.accountable.update!(subtype: subtype)
      result = assess
      assert result.rows.any? { |row| row.account == @account }, "Missing route for #{subtype.inspect}"
    end
  end

  test "recognizes a verified Vanguard bond ETF and excludes crypto accounts" do
    bnd = Security.create!(ticker: "BND", name: "Vanguard Total Bond Market ETF", exchange_operating_mic: "XNAS")
    @account.holdings.create!(security: bnd, date: @date, currency: "USD", qty: 2, price: 75, amount: 150)
    assessment = assess
    assert_equal :bond_fund, assessment.rows.find { |row| row.holding&.security == bnd }.category
    assert_not InvestmentZakat::Classification.confirmable_stock?(bnd)
    assert assessment.accounts.all?(&:investment?)
  end

  private
    def assess(ownership: { @account.id => 0.5.to_d })
      InvestmentZakat::Assessment.new(user: @user, date: @date, purposes: { @key => "trading" }, ownership: ownership,
        evidence: { @key => { hawl_due_on: @date, company_payment: :unpaid, company_payment_source: "issuer statement" } })
    end
end
