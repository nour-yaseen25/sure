module InvestmentZakat
  # Dated facts transcribed from a statement or a reviewed calculation.
  # They never replace trusted inputs supplied by an integration.
  class ReportedEvidence
    Invalid = Class.new(StandardError)
    EQUITY = %w[equity equity_fund].freeze
    PRINCIPAL = %w[deposit bond bond_fund].freeze

    def self.supported?(category)
      (EQUITY + PRINCIPAL).include?(category.to_s)
    end

    def self.parse(category, params, currency:)
      category = category.to_s
      raise Invalid unless supported?(category)

      source = params[:source].to_s.strip
      raise Invalid if source.length > 160

      values = { "category" => category, "currency" => currency, "source" => source.presence }
      if params[:hawl_due_on].present?
        values["hawl_due_on"] = Date.iso8601(params[:hawl_due_on]).iso8601
      elsif params[:hawl_met] == "1"
        values["hawl_met"] = true
      end
      if EQUITY.include?(category)
        values["company_payment"] = params[:company_payment].presence_in(%w[unpaid fully_paid partial])
        values["zakatable_assets"] = amount(params[:zakatable_assets])
        values["no_zakatable_assets"] = true if params[:no_zakatable_assets] == "1"
        if category == "equity_fund"
          values["purpose"] = params[:purpose].presence_in(%w[trading long_term])
          values["equity_composition_verified"] = true if params[:composition_verified] == "1"
        end
      else
        values["principal"] = amount(params[:principal])
        values["use_stored_cost"] = true if category == "bond" && params[:use_stored_cost] == "1" && values["principal"].nil?
        values["permissible_returns"] = amount(params[:permissible_returns]) if category == "deposit"
        values["recoverable"] = true if params[:recoverable] == "1"
        values["bond_fund_composition_verified"] = true if category == "bond_fund" && params[:composition_verified] == "1"
        values["wrapper_verified"] = true if params[:wrapper_verified] == "1"
      end
      raise Invalid if values.except("category", "currency", "source").compact.present? && source.blank?

      values.compact
    rescue Date::Error, TypeError
      raise Invalid
    end

    def self.for_rules(record, category:, currency:, valuation:)
      return {} unless record && record["category"] == category.to_s && record["source"].present?

      facts = record.except("category", "purpose", "currency").symbolize_keys
      facts[:source] = "Statement or reviewed calculation: #{facts.fetch(:source)}"
      facts[:hawl_due_on] = Date.iso8601(facts[:hawl_due_on]) if facts[:hawl_due_on]
      if facts[:company_payment]
        facts[:company_payment] = facts[:company_payment].to_sym
        facts[:company_payment_source] = facts[:source]
      end
      %i[principal permissible_returns zakatable_assets].each do |field|
        next unless facts[field]

        facts[field] = valuation.convert(facts[field].to_d, record.fetch("currency", currency), source: "reported_evidence")&.value
        facts[:unavailable_evidence_fx] = true if facts[field].nil?
      end
      facts
    end

    def self.amount(value)
      return if value.blank?
      raise Invalid unless value.is_a?(String) && value.match?(/\A[0-9]{1,14}(?:\.[0-9]{1,6})?\z/)

      BigDecimal(value).to_s("F")
    end
    private_class_method :amount
  end
end
