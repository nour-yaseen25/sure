require "test_helper"

class Zakat::HawlEvidenceTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @start = Date.new(2023, 7, 19)
    @finish = Date.new(2024, 7, 8)
    @account = @user.family.accounts.create!(owner: @user, name: "Historical cash", currency: "USD",
      balance: 50_000, accountable: Depository.new)
    balance(@account, 50_000, @start)
    @gold = (@start - 5..@finish).index_with { BigDecimal("100") }
    @fx = (@start - 5..@finish).index_with { BigDecimal("2") }
    @market = mock("historical cache only")
    @market.stubs(:pending).returns(false)
    @market.stubs(:errors).returns([])
    @market.stubs(:series).with("gold", "USD", anything).returns(@gold)
    @market.stubs(:series).with("fx", "EUR", anything).returns(@fx)
  end

  test "reliable unchanged balances complete automatically and enable full cash estimate without financial writes" do
    form, assessment = assessment_for
    counts = [ Account.count, Balance.count, Entry.count, ExchangeRate.count, Sync.count ]
    result = evidence(form, assessment)
    assert result.completed?
    assert_equal @start, result.start_date
    assert_equal @finish, result.completion_date
    assert_nil assessment.estimate
    assessment.apply_hawl(result)
    assert_equal BigDecimal("1250"), assessment.estimate
    assert_equal counts, [ Account.count, Balance.count, Entry.count, ExchangeRate.count, Sync.count ]
  end

  test "ownership history needs explicit confirmation and never queues market history before it" do
    @market.expects(:series).never
    form, assessment = assessment_for(history_confirmed: false)
    result = evidence(form, assessment)
    assert_equal :confirmation, result.reason
    assert_nil result.progress
    assert_nil assessment.estimate
  end

  test "historical gold gaps block completion instead of using today's quote" do
    @gold.reject! { |date, _| date.between?(@start + 30, @start + 40) }
    result = evidence(*assessment_for)
    assert_equal :insufficient, result.status
    assert_equal :market, result.reason
    assert_nil result.progress
  end

  test "historical FX and multiple owned accounts determine daily Nisab independently of today's FX" do
    balance(@account, 1000, @start)
    euro = @user.family.accounts.create!(owner: @user, name: "Historical EUR", currency: "EUR",
      balance: 10_000, accountable: Depository.new)
    balance(euro, 10_000, @start)
    ExchangeRate.where(from_currency: "EUR", to_currency: "USD", date: @finish).delete_all
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: @finish, rate: "1")
    attrs = { ownership: { @account.id => "100", euro.id => "50" }, eligibility: { @account.id => "include", euro.id => "include" } }
    result = evidence(*assessment_for(**attrs))
    assert result.completed?, result.inspect
    @fx.transform_values! { BigDecimal("0.5") }
    result = evidence(*assessment_for(**attrs))
    assert_equal :below_nisab, result.status
    @fx.clear
    result = evidence(*assessment_for(**attrs))
    assert_equal :insufficient, result.status
    assert_nil result.progress
  end

  test "missing ownership or eligibility never verifies history" do
    [ { ownership: {} }, { eligibility: { @account.id => "review" } } ].each do |attrs|
      result = evidence(*assessment_for(**attrs))
      assert_equal :review, result.status
      assert_nil result.progress
    end
  end

  test "new cash and pending recalculation require review and backdated changes are read afresh" do
    entry = @account.entries.create!(date: @start + 30, name: "New income", amount: -100,
      currency: "USD", entryable: Transaction.new)
    # An entry newer than the materialized balance cannot be silently ignored.
    missing = evidence(*assessment_for)
    assert_equal :insufficient, missing.status
    balance(@account, 50_100, entry.date)
    review = evidence(*assessment_for)
    assert_equal :review, review.status
    assert_equal :new_funds, review.reason
    assert_nil review.progress
    entry.update!(amount: 100)
    balance(@account, 1000, entry.date)
    balance(@account, 50_000, entry.date + 1)
    updated = evidence(*assessment_for)
    assert_equal :in_progress, updated.status
    assert_equal entry.date + 1, updated.start_date
    assert_equal [ entry.date ], updated.interruptions
  end

  test "a confirmed internal transfer preserves the same owned cash without double counting" do
    second = @user.family.accounts.create!(owner: @user, name: "Other owned cash", currency: "USD",
      balance: 0, accountable: Depository.new)
    balance(second, 0, @start)
    outflow = @account.entries.create!(date: @start + 30, name: "Internal outflow", amount: 100,
      currency: "USD", entryable: Transaction.new)
    inflow = second.entries.create!(date: @start + 30, name: "Internal inflow", amount: -100,
      currency: "USD", entryable: Transaction.new)
    Transfer.create!(outflow_transaction: outflow.entryable, inflow_transaction: inflow.entryable, status: "confirmed")
    balance(@account, 49_900, outflow.date)
    balance(second, 100, inflow.date)
    form, assessment = assessment_for(ownership: { @account.id => "100", second.id => "100" },
      eligibility: { @account.id => "include", second.id => "include" })
    result = evidence(form, assessment)
    assert result.completed?, result.inspect
    assert_equal BigDecimal("50000"), assessment.total
  end

  test "chart days and completion events come from the same validated evidence" do
    reader = Zakat::HawlEvidence.new(user: @user, form: assessment_for.first, assessment: assessment_for.last, market: @market)
    result = reader.call
    assert result.completed?
    assert_equal 356, reader.days.size
    first = reader.days.first
    assert_equal @start.iso8601, first[:date]
    assert_equal Zakat::HijriCalendar.format(@start), first[:hijri]
    assert_equal BigDecimal("50000"), BigDecimal(first[:wealth])
    assert_equal BigDecimal("8500"), BigDecimal(first[:nisab])
    assert_operator Date.iso8601(first[:gold_date]), :<=, @start
    assert_equal :completed, reader.events.last[:kind]
    assert_equal @finish, reader.events.last[:date]
  end

  test "missing gold is a gap with a missing event not an invented zero" do
    @gold.reject! { |date, _| date.between?(@start + 20, @start + 30) }
    form, assessment = assessment_for
    reader = Zakat::HawlEvidence.new(user: @user, form: form, assessment: assessment, market: @market)
    assert_equal :insufficient, reader.call.status
    gap = reader.days.find { |day| day[:date] == (@start + 28).iso8601 }
    assert_nil gap[:nisab]
    assert_nil gap[:gold]
    assert_includes gap[:missing], "gold"
    assert reader.events.any? { |event| event[:kind] == :missing }
    assert_not reader.events.any? { |event| event[:kind] == :completed }
  end

  test "partial owned cash and chart reporting currency use dated historical FX" do
    ExchangeRate.where(from_currency: "USD", to_currency: "EUR", date: @finish).delete_all
    ExchangeRate.create!(from_currency: "USD", to_currency: "EUR", date: @finish, rate: "0.5")
    form, assessment = assessment_for(currency: "EUR", ownership: { @account.id => "50" })
    reader = Zakat::HawlEvidence.new(user: @user, form: form, assessment: assessment, market: @market)
    reader.call
    assert_equal BigDecimal("12500"), BigDecimal(reader.days.first[:wealth])
    assert_equal BigDecimal("4250"), BigDecimal(reader.days.first[:nisab])
    assert_equal BigDecimal("50"), BigDecimal(reader.days.first[:gold])
  end

  private
    def balance(account, amount, date)
      account.balances.where(date: date, currency: account.currency).delete_all
      account.balances.create!(date: date, currency: account.currency, balance: amount,
        start_cash_balance: amount, start_non_cash_balance: 0, flows_factor: 1)
    end

    def assessment_for(**overrides)
      attrs = { assessment_date: @finish, currency: "USD", history_confirmed: true, history_start_date: @start,
        gold_price: "100", gold_date: @finish, gold_source: "Isolated test fixture",
        ownership: { @account.id => "100" }, eligibility: { @account.id => "include" } }.merge(overrides)
      attrs[:eligibility] = @user.accessible_accounts.pluck(:id).index_with { "exclude" }.merge(attrs[:eligibility])
      form = Zakat::AssessmentForm.new(attrs)
      assessment = Zakat::CashAssessment.new(user: @user, form: form, gold_quote: Zakat::GoldQuote.manual(form)).calculate
      [ form, assessment ]
    end

    def evidence(form, assessment)
      Zakat::HawlEvidence.new(user: @user, form: form, assessment: assessment, market: @market).call
    end
end
