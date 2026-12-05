require "test_helper"

class AssetZakat::AssessmentTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @date = Date.new(2025, 3, 4)
    @property = create_asset(Property.new(subtype: "agri_land"), "USD", 100_000)
    @vehicle = create_asset(Vehicle.new(subtype: "unknown"), "EUR", 20_000)
    @trade = {
      "purpose" => "resale", "acquisition" => "exchange", "trade_state" => "held",
      "hawl_due_on" => @date.iso8601, "ownership_percent" => "100"
    }
  end

  test "dated market observations update automatically and require exact-date FX" do
    valuation(@vehicle, @date - 1, 20_000)
    exchange_rate(@date - 1)
    assert_equal :valuation_required, row(@vehicle, @trade).decision.status

    entry = valuation(@vehicle, @date, 20_000)
    assert_equal :valuation_required, row(@vehicle, @trade).decision.status
    exchange_rate(@date)
    assert_equal 500, row(@vehicle, @trade).decision.potential
    entry.update!(amount: 21_000)
    assert_equal 525, row(@vehicle, @trade).decision.potential
  end

  test "breakdown separates eligible wealth, other owners and carried amounts" do
    valuation(@property, @date, 100_000)
    answers = { @property.id => @trade.merge("ownership_percent" => "50") }
    assert_equal({ eligible: 50_000, exempt: 0, other_owners: 50_000, unresolved: 0 }, assessment(answers).breakdown)

    stale = AssetZakat::Assessment.new(user: @user, date: @date + 641,
      answers: answers)
    carried = stale.rows.find { |row| row.account == @property }
    assert_equal 100_000, carried.recorded_value
    assert_equal @date, carried.observation.date
    assert_nil carried.market_value
    assert_operator stale.breakdown.fetch(:unresolved), :>=, carried.recorded_value
    assert_equal :valuation_required, carried.decision.status
    assert_empty stale.contributions
  end

  test "agricultural land uses trade rules only when trade acquisition is confirmed and loans are excluded" do
    create_asset(Loan.new(subtype: "mortgage"), "USD", 90_000)
    assert_equal :business, row(@property, { "purpose" => "business" }).decision.status
    preview = assessment(@property.id => @trade.merge("appraisal_amount" => "100000", "ownership_percent" => "50"))
    assert_equal [ 1250 ], preview.contributions.map(&:potential)
    assert_equal [ @user.id, @date, :trade_asset, @property.id ], preview.contributions.first.contribution_key
  end

  test "provider estimates use stored observations and a failed refresh cannot invent an appraisal" do
    entry = valuation(@property, @date - 1, 100_000)
    entry.update!(name: I18n.t("providers.property_valuation.entry_name", provider: I18n.t("properties.avm_providers.rentcast")))
    result = row(@property, @trade)
    assert_equal :provider_estimate, result.observation.source
    assert_equal :valuation_required, result.decision.status
  end

  test "tax rolls and ambiguous provider records require an independent as-is appraisal" do
    entry = valuation(@property, @date, 100_000)
    { terrascoutx: :tax_assessment, realie: :estimate_or_tax_assessment }.each do |provider, source|
      entry.update!(name: I18n.t("providers.property_valuation.entry_name", provider: I18n.t("properties.avm_providers.#{provider}")))
      preview = assessment(@property.id => @trade)
      observation = preview.rows.find { |row| row.account == @property }.observation
      assert_equal source, observation.source
      assert_nil preview.rows.find { |row| row.account == @property }.market_value
      assert_empty preview.contributions
    end
    # A building under construction uses the as-is value at the assessment date.
    assert_equal 2000, row(@property, @trade.merge("appraisal_amount" => "80000")).decision.potential
  end

  test "receipts are evidenced once and transfers and unauthorized records are excluded" do
    cash = accounts(:depository)
    receipt = cash.entries.create!(name: "Rent", date: @date, amount: -1000, currency: cash.currency,
      entryable: Transaction.new)
    rental = { "purpose" => "rental", "rent_entry_id" => receipt.id }
    assert_equal [ receipt.id ], assessment(@property.id => rental).cash_evidence.map(&:entry_id)
    assert_empty assessment(@property.id => rental, @vehicle.id => rental).cash_evidence
    receipt.entryable.update!(kind: "loan_payment")
    assert_empty assessment(@property.id => rental).cash_evidence

    outsider = users(:empty)
    assert_empty AssetZakat::Assessment.new(user: outsider, date: @date, answers: { @property.id => rental }).rows
  end

  private

    def create_asset(accountable, currency, balance)
      @user.family.accounts.create!(name: accountable.class.name, accountable: accountable,
        owner: @user, currency: currency, balance: balance)
    end

    def valuation(account, date, amount)
      account.entries.create!(name: "Recorded valuation", date: date, amount: amount,
        currency: account.currency, entryable: Valuation.new)
    end

    def exchange_rate(date)
      ExchangeRate.find_or_create_by!(from_currency: "EUR", to_currency: "USD", date: date) { |rate| rate.rate = 1 }
    end

    def assessment(answers)
      AssetZakat::Assessment.new(user: @user, date: @date, answers: answers)
    end

    def row(account, answer)
      assessment(account.id => answer).rows.find { |row| row.account == account }
    end
end
