module InvestmentZakat
  class Rules
    PROFILES = %w[shafii hanafi maliki hanbali].freeze
    RATE = BigDecimal("0.025")
    NZF_EQUITY_RATIO = BigDecimal("0.25")

    Decision = Data.define(:status, :methodology, :wealth, :hawl_due_on, :source) do
      def potential_zakat
        wealth && (status == :not_due ? 0.to_d : wealth * Rules::RATE)
      end
    end

    def initialize(profile: "shafii", estimate: false)
      @profile = profile
      @estimate = estimate
    end

    # Evidence is supplied by the caller for this assessment date, in report
    # currency. An absent fact stays unknown, including an absent ownership share.
    def assess(category:, market_value:, date:, ownership:, purpose: nil, evidence: {})
      return Decision.new(:unsupported, :profile, nil, nil, nil) unless @profile == "shafii"
      return Decision.new(:unsupported, category, nil, nil, nil) unless %i[equity equity_fund deposit bond bond_fund].include?(category)
      return Decision.new(:needs_confirmation, :ownership, nil, nil, nil) unless positive_fraction?(ownership)
      if %i[equity equity_fund].include?(category) && evidence[:company_payment] == :fully_paid && evidence[:company_payment_source].present?
        return Decision.new(:not_due, :company_paid, 0.to_d, nil, evidence[:company_payment_source])
      end
      if evidence[:unavailable_evidence_fx]
        return Decision.new(:missing_data, :evidence_fx, nil, nil, evidence[:source])
      end

      decision = if %i[deposit bond bond_fund].include?(category)
        principal(category, evidence)
      else
        equity(category, market_value, purpose, evidence)
      end
      return decision unless decision.wealth
      return decision if decision.methodology == :income_only

      due_on = evidence[:hawl_due_on]
      status = if due_on.is_a?(Date) && due_on > date
        :not_due
      elsif !due_on.is_a?(Date) && evidence[:hawl_met] != true && decision.status != :estimated
        :needs_confirmation
      else
        decision.status
      end
      decision.with(wealth: decision.wealth * ownership, status: status, hawl_due_on: due_on)
    end

    private
      def equity(category, market_value, purpose, evidence)
        if category == :equity_fund && evidence[:equity_composition_verified] != true
          return Decision.new(:missing_data, :fund_composition, nil, nil, nil)
        end
        return Decision.new(:needs_confirmation, :purpose, nil, nil, nil) unless %w[trading long_term].include?(purpose)
        payment = evidence[:company_payment]
        if payment == :partial
          return Decision.new(:needs_confirmation, :company_paid, nil, nil, evidence[:company_payment_source])
        end

        status = payment == :unpaid && evidence[:company_payment_source].present? ? :calculated : :needs_confirmation
        if purpose == "trading"
          return Decision.new(:missing_data, :market_value, nil, nil, nil) unless nonnegative?(market_value)
          return Decision.new(status, :trading, market_value, nil, nil)
        end

        assets = evidence[:zakatable_assets]
        if nonnegative?(assets) && evidence[:source].present?
          return Decision.new(status, :underlying_assets, assets, nil, evidence[:source]) if assets.positive?
          # The principal contributes zero. Retained receipts belong to cash
          # and need their own Hawl, so never add dividends to this position.
          if evidence[:no_zakatable_assets] == true
            return Decision.new(:needs_confirmation, :income_only, 0.to_d, nil, evidence[:source])
          end
        end

        if @estimate && category == :equity && nonnegative?(market_value)
          return Decision.new(:estimated, :nzf_proxy, market_value * NZF_EQUITY_RATIO, nil, nil)
        end

        Decision.new(:missing_data, :underlying_assets, nil, nil, nil)
      end

      def principal(category, evidence)
        if category == :bond_fund && evidence[:bond_fund_composition_verified] != true
          return Decision.new(:missing_data, :bond_fund, nil, nil, nil)
        end

        unless evidence[:recoverable] == true && nonnegative?(evidence[:principal]) && evidence[:source].present?
          return Decision.new(:missing_data, :recoverable_principal, nil, nil, nil)
        end

        returns = category == :deposit ? evidence[:permissible_returns] : 0.to_d
        return Decision.new(:missing_data, :permissible_returns, nil, nil, nil) unless nonnegative?(returns)

        Decision.new(:calculated, category, evidence[:principal] + returns, nil, evidence[:source])
      end

      def nonnegative?(value)
        value.is_a?(BigDecimal) && value.finite? && value >= 0
      end

      def positive_fraction?(value)
        nonnegative?(value) && value.positive? && value <= 1
      end
  end
end
