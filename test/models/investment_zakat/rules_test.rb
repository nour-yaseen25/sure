require "test_helper"

class InvestmentZakat::RulesTest < ActiveSupport::TestCase
  setup do
    @date = Date.new(2025, 3, 1)
    @unpaid = { company_payment: :unpaid, company_payment_source: "issuer", hawl_due_on: @date }
  end

  test "applies the NZF proxy only to eligible equity and only by choice" do
    decision = assess(estimate: true)
    assert_equal :estimated, decision.status
    assert_equal 2500.to_d, decision.wealth
    assert_equal 62.5.to_d, decision.potential_zakat
    assert_equal :missing_data, assess.status
    assert_equal :fund_composition, assess(estimate: true, category: :equity_fund).methodology
    assert_equal :unsupported, assess(estimate: true, category: :crypto).status
  end

  test "prefers verified company data and requires specific evidence for income-only" do
    evidence = @unpaid.merge(zakatable_assets: 1200.to_d, source: "company accounts")
    assert_equal 30.to_d, assess(estimate: true, evidence: evidence).potential_zakat
    assert_equal :missing_data, assess(evidence: evidence.merge(zakatable_assets: 0.to_d)).status
    income = assess(evidence: evidence.merge(zakatable_assets: 0.to_d, no_zakatable_assets: true))
    assert_equal :income_only, income.methodology
    assert_equal 0.to_d, income.wealth
  end

  test "verified underlying company wealth yields one hundred dollars and respects fractional ownership" do
    evidence = @unpaid.merge(zakatable_assets: 4_000.to_d, source: "verified issuer accounts")
    assert_equal 100.to_d, assess(evidence: evidence).potential_zakat
    assert_equal 40.to_d, assess(evidence: evidence, ownership: 0.4.to_d).potential_zakat
  end

  test "honors Hawl evidence and dated company payment without paying twice" do
    assert_equal :needs_confirmation, assess(purpose: "trading", evidence: {}).status
    assert_equal :calculated, assess(purpose: "trading").status
    assert_equal :not_due, assess(purpose: "trading", evidence: @unpaid.merge(hawl_due_on: @date + 1)).status
    paid = assess(purpose: "trading", evidence: { company_payment: :fully_paid, company_payment_source: "issuer and period" })
    assert_equal :not_due, paid.status
    assert_equal 0.to_d, paid.potential_zakat
  end

  test "accepts confirmed holding-period completion without inventing an anniversary" do
    evidence = @unpaid.except(:hawl_due_on).merge(hawl_met: true)
    result = assess(purpose: "trading", evidence: evidence)
    assert_equal :calculated, result.status
    assert_nil result.hawl_due_on
    assert_equal 250.to_d, result.potential_zakat
    assert_equal :not_due, assess(purpose: "trading", evidence: evidence.merge(hawl_due_on: @date + 1)).status
  end

  test "verified issuer settlement does not require an unrelated estimate or price" do
    result = InvestmentZakat::Rules.new.assess(category: :equity, market_value: nil,
      date: @date, ownership: 1.to_d,
      evidence: { company_payment: :fully_paid, company_payment_source: "Dated issuer statement" })
    assert_equal :company_paid, result.methodology
    assert_equal :not_due, result.status
    assert_equal 0.to_d, result.potential_zakat
  end

  test "does not apply Shafii calculations under another profile or accept invalid ownership" do
    %w[hanafi maliki hanbali].each { |profile| assert_equal :unsupported, assess(profile: profile).status }
    [ nil, -1.to_d, 0.to_d, 1.01.to_d ].each { |ownership| assert_equal :ownership, assess(ownership: ownership).methodology }
  end

  test "uses recoverable principal and excludes bond interest" do
    evidence = { principal: 1000.to_d, permissible_returns: 25.to_d, recoverable: true, source: "contract", hawl_due_on: @date }
    assert_equal 1025.to_d, assess(category: :deposit, evidence: evidence).wealth
    assert_equal 1000.to_d, assess(category: :bond, evidence: evidence).wealth
    assert_equal :missing_data, assess(category: :bond_fund, estimate: true, evidence: evidence).status
    assert_equal 1000.to_d, assess(category: :bond_fund, evidence: evidence.merge(bond_fund_composition_verified: true)).wealth
    assert_equal :missing_data, assess(category: :bond, evidence: evidence.merge(recoverable: false)).status
  end

  private
    def assess(estimate: false, profile: "shafii", category: :equity, purpose: "long_term", evidence: @unpaid, ownership: 1.to_d)
      InvestmentZakat::Rules.new(profile: profile, estimate: estimate).assess(category: category,
        market_value: 10_000.to_d, date: @date, ownership: ownership, purpose: purpose, evidence: evidence)
    end
end
