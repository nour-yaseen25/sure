require "test_helper"

class Zakat::DebtAssessmentTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @date = Date.current
    @debt = @user.family.accounts.create!(owner: @user, name: "Isolated loan", currency: "USD", classification: "liability", balance: 320_000, accountable: Loan.new(subtype: "mortgage"))
    @base = { choice: "include", responsibility: "100", outstanding_principal: "320000", principal_due: "12000", payments_due: "yes", repayment_affected: "yes", surplus_assets: "no", unpaid_confirmed: true, not_deducted_elsewhere: true }
  end
  def build(reviews: {}, **opts)
    Zakat::DebtAssessment.new(user: @user, date: @date, currency: "USD", gross: BigDecimal("50000"), nisab: BigDecimal("10000"), original: BigDecimal("1250"), enabled: true, reviews: reviews, **opts)
  end
  def reviewed(attributes = {})
    row = build.rows.find { |r| r.account.id == @debt.id }
    review = Zakat::DebtReview.new(@base.merge(attributes))
    build(reviews: { @debt.id => review.stored(row.context) })
  end
  test "discovers only authorized liabilities without assuming deductible balances" do
    assert_includes Zakat::DebtAssessment.accounts_for(@user), @debt
    assert_not_includes Zakat::DebtAssessment.accounts_for(users(:empty)), @debt
    assert_equal :review, build.rows.find { |r| r.account == @debt }.status
    assert_equal 0, build.deduction
    assert_not_includes Zakat::DebtAssessment.accounts_for(@user), accounts(:depository)
  end
  test "mortgage principal not full balance and responsibility" do
    a = reviewed(responsibility: "50")
    assert_equal 6000, a.deduction
    row = a.rows.find { |r| r.account == @debt }
    assert_equal :potential, row.status
    assert_equal 320_000, row.balance
  end
  test "car loans use the same principal policy" do
    @debt.accountable.update!(subtype: "auto")
    assert_equal 12_000, reviewed.deduction
  end
  test "deferred student loan repayments excluded" do
    @debt.accountable.update!(subtype: "student")
    a = reviewed(payments_due: "no")
    assert_equal 0, a.deduction
    assert_equal :excluded, a.rows.find { |r| r.account == @debt }.status
  end
  test "credit card confirmed principal only" do
    card = @user.family.accounts.create!(owner: @user, name: "Card", currency: "USD", classification: "liability", balance: 1000, accountable: CreditCard.new)
    row = build.rows.find { |r| r.account == card }
    report = Zakat::DebtReview.new(@base.merge(outstanding_principal: "800", principal_due: "800"))
    assert_equal 800, build(reviews: { card.id => report.stored(row.context) }).deduction
  end
  test "missing principal separation and unpaid confirmation cannot create a deduction" do
    assert_equal 0, reviewed(outstanding_principal: nil).deduction
    assert_equal 0, reviewed(unpaid_confirmed: false).deduction
    assert_equal 0, reviewed(responsibility: nil).deduction
  end
  test "interest penalties and already deducted principal require explicit exclusion confirmation" do
    assert_equal 0, reviewed(not_deducted_elsewhere: false).deduction
    assert_equal 0, reviewed(principal_due: "320001").deduction
    assert_equal 0, reviewed(outstanding_principal: "320001").deduction
    assert_equal 0, reviewed(repayment_affected: "no").deduction
    assert_equal 0, reviewed(surplus_assets: "yes").deduction
  end
  test "strict numeric validation rejects malformed nonfinite and negative amounts" do
    %w[garbage NaN Infinity -1].each do |value|
      assert_not Zakat::DebtReview.new(@base.merge(principal_due: value)).valid?, value
    end
  end
  test "missing historical balance never uses a current balance" do
    @date -= 20
    assert_equal :review, reviewed.rows.find { |r| r.account == @debt }.status
    assert_equal 0, reviewed.deduction
  end
  test "stale review evidence invalidated when balance or scope changes" do
    row = build.rows.find { |r| r.account == @debt }
    saved = { @debt.id => Zakat::DebtReview.new(@base).stored(row.context) }
    @debt.update!(balance: 300_000)
    assert_equal 0, build(reviews: saved).deduction
    assert_equal :changed, build(reviews: saved).rows.find { |r| r.account == @debt }.reason
  end
  test "dated FX converts partial principal and missing FX never falls back one to one" do
    @debt.update!(currency: "EUR")
    converter = mock
    converter.stubs(:convert).returns(nil)
    assert_equal 0, Zakat::DebtAssessment.new(user: @user, date: @date, currency: "USD", gross: 50_000, nisab: 10_000, original: nil, converter: converter).deduction
    rate = BigDecimal("1.1")
    converter = Object.new
    converter.define_singleton_method(:convert) { |amount, from:| Zakat::CurrencyConverter::Conversion.new(amount: amount * rate, rate: rate, date: Date.current, source: :stored, provider: "Frankfurter", retrieved_at: nil, method: "stored") }
    row = build.rows.find { |r| r.account == @debt }
    report = Zakat::DebtReview.new(@base.merge(responsibility: "50"))
    a = Zakat::DebtAssessment.new(user: @user, date: @date, currency: "USD", gross: 50_000, nisab: 10_000, original: nil, converter: converter, reviews: { @debt.id => report.stored(row.context) })
    assert_equal 6600, a.deduction
  end
  test "actual Hijri anniversary determines repayment window" do
    a = build
    assert_equal Zakat::HijriCalendar.anniversary(@date), a.through
    assert_includes [354, 355], (a.through - @date).to_i
  end
  test "scheduled principal uses actual due dates excluding interest and prior payments" do
    payment = Loan::AmortizationSchedule::Payment
    @debt.accountable.stubs(:amortization_schedule).returns(stub(payments: [payment.new(number: 1, date: @date, payment: Money.new(900,"USD"), principal: Money.new(800,"USD"), interest: Money.new(100,"USD"), ending_balance: Money.new(0,"USD")), payment.new(number: 2, date: @date+1, payment: Money.new(900,"USD"), principal: Money.new(800,"USD"), interest: Money.new(100,"USD"), ending_balance: Money.new(0,"USD"))]))
    Zakat::DebtAssessment.stubs(:accounts_for).returns([@debt])
    row = build.rows.sole
    assert_equal 800, row.suggested_principal
    assert_equal 0, build.deduction
  end
  test "cash only comparison computes 950 without changing original and stays provisional" do
    Zakat::DebtAssessment.stubs(:accounts_for).returns([@debt])
    a = reviewed
    assert_equal 38_000, a.adjusted_wealth
    assert_equal 1250, a.original
    assert_equal 950, a.after
    assert_equal 300, a.difference
  end
  test "below Nisab and floor at zero" do
    Zakat::DebtAssessment.stubs(:accounts_for).returns([@debt])
    a = reviewed(principal_due: "45000")
    assert_equal 5000, a.adjusted_wealth
    assert_equal 0, a.after
    assert_equal 0, reviewed(principal_due: "60000").adjusted_wealth
  end
  test "optional preview disabled by default and incomplete reviews block comparison" do
    assert_nil build(enabled: false).after
    assert_nil build.after
    assert_nil build(gross: nil).after
  end
  test "incomplete original Hawl does not become confirmed by debt review" do
    Zakat::DebtAssessment.stubs(:accounts_for).returns([@debt])
    row = build.rows.sole
    a = build(original: nil, reviews: { @debt.id => Zakat::DebtReview.new(@base).stored(row.context) })
    assert_nil a.original
    assert_equal 950, a.after # expressly a planning projection only
  end
  test "each account counted once and unknown IDs ignored" do
    Zakat::DebtAssessment.stubs(:accounts_for).returns([@debt, @debt])
    row = build.rows.sole
    report = Zakat::DebtReview.new(@base).stored(row.context)
    a = build(reviews: { @debt.id => report, SecureRandom.uuid => report })
    assert_equal 1, a.rows.size
    assert_equal 12000, a.deduction
  end
  test "calculation never writes financial data preferences Pocket or reservations" do
    before = [@debt.reload.attributes, @user.reload.preferences.deep_dup, Account.count, Balance.count, Entry.count, Transaction.count, Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
    2.times { reviewed }
    assert_equal before, [@debt.reload.attributes, @user.reload.preferences, Account.count, Balance.count, Entry.count, Transaction.count, Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
  end
end
