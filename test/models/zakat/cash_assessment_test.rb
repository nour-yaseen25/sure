require "test_helper"

class Zakat::CashAssessmentTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @date = Date.current
    @account = @user.family.accounts.create!(owner: @user, name: "Cash preview", currency: "USD",
      balance: 50_000, accountable: Depository.new)
    balance(@account, 50_000)
  end

  test "unequal ownership calculates on the full eligible share without financial writes" do
    assessment = calculate(ownership: { @account.id => "40" })
    assert assessment.complete?
    assert_equal BigDecimal("20000"), assessment.total
    assert_equal BigDecimal("500"), assessment.estimate
    assert_equal BigDecimal("50000"), @account.reload.balance
  end

  test "exact Nisab qualifies and below Nisab does not claim an overall zero" do
    balance(@account, 8500)
    assessment = calculate(gold_price: "100")
    assert assessment.estimate.present?
    below = calculate(gold_price: "1000")
    assert below.below_nisab?
    assert_nil below.estimate
  end

  test "unknown ownership and unsupported policies block the estimate" do
    unknown = calculate(ownership: {})
    assert_includes unknown.issues, :review
    assert_nil unknown.estimate
    unsupported = calculate(policy: "shafii")
    assert_includes unsupported.issues, :unsupported_policy
    assert_nil unsupported.estimate
  end

  test "zero ownership excludes an account and negative balances never deduct wealth" do
    excluded = calculate(ownership: { @account.id => "0" })
    assert_equal :excluded, excluded.rows.find { |r| r.account.id == @account.id }.status
    balance(@account, -100)
    assessment = calculate
    assert_equal BigDecimal("0"), assessment.rows.find { |r| r.account.id == @account.id }.owned
  end

  test "historical assessment uses the last prior balance not today's account cache" do
    past = @date - 10
    balance(@account, 20_000, date: past)
    assessment = calculate(assessment_date: past, gold_date: past)
    assert_equal BigDecimal("20000"), assessment.rows.find { |r| r.account.id == @account.id }.balance
  end

  test "unconfirmed Hawl and a failed sync block calculation" do
    assert_includes calculate(hawl_confirmed: false).issues, :hawl
    @account.syncs.create!(status: "failed")
    assert_includes calculate.issues, :review
  end

  test "accounts outside the user's authorized scope are never read" do
    other = users(:empty).family.accounts.create!(owner: users(:empty), name: "Private cash",
      balance: 900_000, currency: "USD", accountable: Depository.new)
    balance(other, 900_000)
    assert_not_includes calculate.rows.map { |r| r.account.id }, other.id
  end

  test "aggregates multiple accounts before testing Nisab" do
    second = @user.family.accounts.create!(owner: @user, name: "Second cash", currency: "USD",
      balance: 4000, accountable: Depository.new)
    balance(@account, 4500)
    balance(second, 4000)
    assessment = calculate(ownership: { @account.id => "100", second.id => "100" },
      eligibility: { @account.id => "include", second.id => "include" })
    assert assessment.complete?
    assert_equal BigDecimal("8500"), assessment.total
    assert_equal BigDecimal("212.5"), assessment.estimate
  end

  test "fractional ownership is precise and missing history stays incomplete" do
    assessment = calculate(ownership: { @account.id => "12.5" })
    assert_equal BigDecimal("6250"), assessment.total
    @account.balances.delete_all
    missing = calculate
    assert_nil missing.estimate
    assert_equal :history, missing.rows.find { |r| r.account.id == @account.id }.reason
  end

  test "a newly materialized backdated balance is used on the next calculation" do
    past = @date - 10
    balance(@account, 20_000, date: past)
    first = calculate(assessment_date: past, gold_date: past)
    balance(@account, 30_000, date: past)
    updated = calculate(assessment_date: past, gold_date: past)
    assert_equal BigDecimal("20000"), first.total
    assert_equal BigDecimal("30000"), updated.total
  end

  test "preserves the manually verified multi currency preview and display rounding" do
    balance(@account, BigDecimal("6735.78"))
    euro = @user.family.accounts.create!(owner: @user, name: "EUR cash", currency: "EUR",
      balance: 31_000, accountable: Depository.new)
    balance(euro, 31_000)
    ExchangeRate.where(from_currency: "EUR", to_currency: "USD", date: @date).delete_all
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: @date, rate: "1.0829")
    result = calculate(gold_price: "130", ownership: { @account.id => "100", euro.id => "100" },
      eligibility: { @account.id => "include", euro.id => "include" })
    assert result.complete?
    assert_equal BigDecimal("33569.90"), result.rows.find { |r| r.account.id == euro.id }.conversion.amount
    assert_equal BigDecimal("40305.68"), result.total
    assert_equal BigDecimal("11050"), result.nisab
    assert_equal BigDecimal("1007.642"), result.estimate
    assert_equal "$1,007.64", Money.new(result.estimate, "USD").format
  end

  test "unresolved eligibility blocks an amount and zero cash stays zero" do
    unresolved = calculate(eligibility: { @account.id => "review" })
    assert_nil unresolved.estimate
    assert_equal :eligibility, unresolved.rows.find { |r| r.account.id == @account.id }.reason
    balance(@account, 0)
    zero = calculate
    assert_equal BigDecimal("0"), zero.total
    assert zero.below_nisab?
    assert_nil zero.estimate
  end

  test "sharing joins never count an owned account more than once" do
    @user.family.users.create!(first_name: "Cash", last_name: "Reviewer", email: "cash-reviewer@example.test", role: "member", password: "Test-password-only-123!")
    recipients = @user.family.users.where.not(id: @user.id).limit(2)
    assert_equal 2, recipients.size
    recipients.each do |recipient|
      @account.account_shares.find_or_create_by!(user: recipient) { |share| share.permission = "read_only" }
    end
    result = calculate
    assert_equal 1, result.rows.count { |row| row.account.id == @account.id }
    assert_equal BigDecimal("50000"), result.total
  end

  private
    def balance(account, amount, date: @date)
      account.balances.where(date: date, currency: account.currency).delete_all
      account.balances.create!(date: date, currency: account.currency, balance: amount,
        start_cash_balance: amount, start_non_cash_balance: 0, flows_factor: 1)
    end

    def calculate(**overrides)
      attrs = { assessment_date: @date, currency: "USD", gold_price: "100", gold_date: @date,
        gold_source: "Test quote (not market data)", hawl_confirmed: true,
        ownership: { @account.id => "100" }, eligibility: { @account.id => "include" } }.merge(overrides)
      defaults = @user.accessible_accounts.pluck(:id).index_with { "exclude" }
      attrs[:eligibility] = defaults.merge(attrs[:eligibility])
      form = Zakat::AssessmentForm.new(attrs)
      assert form.valid?, form.errors.full_messages.inspect
      Zakat::CashAssessment.new(user: @user, form: form, gold_quote: Zakat::GoldQuote.manual(form)).calculate
    end
end
