module InvestmentZakat
  class Classification
    VANGUARD_BND = "https://investor.vanguard.com/investment-products/etfs/profile/bnd".freeze
    SUBCLASSES = {
      "stock" => :equity, "etf" => :equity_fund, "mutual_fund" => :equity_fund,
      "bond" => :bond, "precious_metal" => :metal, "cryptocurrency" => :crypto,
      "private_equity" => :private_equity, "cash" => :cash_equivalent
    }.freeze
    RETIREMENT = %w[
      401k roth_401k 403b 457b tsp ira roth_ira sep_ira simple_ira sipp workplace_pension_uk
      rrsp dpsp prpp lira rrif lif lrif prif rlif super smsf pillar_3a riester nps apy epf pension retirement
    ].freeze
    REVIEW_SUBTYPES = {
      "fd" => :deposit, "rd" => :deposit, "pomis" => :deposit,
      "g_sec" => :bond, "sdl" => :bond, "corporate_bond" => :bond,
      "infrastructure_bond" => :bond, "tax_free_bond" => :bond,
      "gold" => :metal, "gold_etf" => :metal, "gold_mf" => :metal, "sgb" => :contract,
      "trust" => :trust, "life_insurance" => :insurance, "assurance_vie" => :insurance,
      "angel" => :private_equity, "other" => :unclassified_contract,
      "529_plan" => :contract, "hsa" => :contract, "ugma" => :contract, "utma" => :contract,
      "fhsa" => :contract, "rdsp" => :contract, "resp" => :contract,
      "ppf" => :contract, "ssy" => :contract, "nsc" => :contract, "scss" => :contract, "kvp" => :contract
    }.freeze

    def self.account(account)
      return :crypto if account.crypto?
      return :unclassified_contract if account.subtype.present? && !Investment::SUBTYPES.key?(account.subtype)
      return :retirement if RETIREMENT.include?(account.subtype)

      REVIEW_SUBTYPES.fetch(account.subtype, :unclassified)
    end

    def self.security(security)
      return :synthetic_cash if security.cash?
      return :crypto if security.crypto?
      return :bond_fund if issuer_source(security) || (fund?(security) && security.asset_class == "fixed_income")
      return :fund if fund?(security) && security.asset_class != "equity"

      SUBCLASSES.fetch(security.asset_sub_class, :unclassified)
    end

    def self.issuer_source(security)
      if security.ticker == "BND" && (security.exchange_operating_mic == "XNAS" ||
          security.name.to_s.match?(/\bVanguard\s+Total Bond Market\b/i))
        VANGUARD_BND
      end
    end

    def self.fund?(security)
      %w[etf mutual_fund].include?(security.asset_sub_class) ||
        security.name.to_s.match?(/\b(?:ETF|mutual fund|index fund|bond fund)\b/i)
    end

    def self.confirmable_stock?(security)
      security.asset_sub_class.nil? && [ nil, "equity" ].include?(security.asset_class) && self.security(security) == :unclassified
    end
  end
end
