module InvestmentZakat
  class Assessment
    Row = Data.define(:account, :holding, :category, :quote, :decision, :ownership) do
      def purpose_position?
        holding && holding.qty.positive? &&
          (category == :equity || Classification.confirmable_stock?(holding.security))
      end

      def position_key
        Assessment.position_key(account.id, holding.security_id)
      end

      def contribution_key
        [ account.id, holding ? holding.security_id : category, holding&.currency ]
      end
    end

    CashContribution = Data.define(:account_id, :date, :currency, :amount, :ownership, :source) do
      def contribution_key
        [ account_id, :brokerage_cash, date, currency ]
      end
    end

    IncomeReceipt = Data.define(:entry_id, :account_id, :security_id, :received_on, :amount, :currency, :ownership)

    attr_reader :date, :currency, :rows, :cash_contributions, :income_receipts, :account_values, :accounts

    def initialize(user:, date:, profile: "shafii", estimate: false, purposes: {}, ownership: {}, evidence: {}, confirmed_equities: [])
      raise ArgumentError, "Assessment requires a user and a non-future date" unless user && date.is_a?(Date) && date <= Date.current

      @date = date
      @currency = user.family.currency
      @valuation = Valuation.new(date: date, currency: currency)
      @rules = Rules.new(profile: profile, estimate: estimate)
      @purposes = purposes
      @ownership = ownership
      @evidence = evidence
      @confirmed_equities = confirmed_equities
      @rows = []
      @cash_contributions = []
      @income_receipts = []
      @account_values = []

      @accounts = self.class.accounts_for(user).includes(:accountable).order(:name, :id).to_a
      @balances = Balance.where(account_id: accounts.map(&:id), date: date).index_by { |balance| [ balance.account_id, balance.currency ] }
      @holdings = Holding.where(account_id: accounts.map(&:id), date: date).where.not(qty: 0).includes(:security, :account).group_by(&:account_id)
      @valuation.preload(@holdings.values.flatten.map(&:security_id).uniq)
      accounts.each { |account| assess_account(account) }
    end

    def self.accounts_for(user)
      user.family.accounts.accessible_by(user).where(accountable_type: "Investment")
    end

    def self.holdings_for(account, date)
      account.holdings.where(date: date).where.not(qty: 0).includes(:security)
    end

    def self.position_key(account_id, security_id)
      "#{account_id}:#{security_id}"
    end

    def known_investment_value
      account_values.compact.sum(&:value)
    end

    # Includes estimates and evidence still awaiting Hawl confirmation. The
    # shared engine must select eligible contributions and apply Nisab.
    def identified_wealth
      rows.sum { |row| row.decision.status == :not_due ? 0 : row.decision.wealth || 0 }
    end

    def provisional_zakat
      amounts = rows.filter_map do |row|
        decision = row.decision
        decision.potential_zakat unless decision.status == :not_due || decision.methodology == :income_only
      end
      amounts.sum if amounts.any?
    end

    def outstanding_count
      rows.count { |row| !%i[calculated not_due].include?(row.decision.status) } + cash_contributions.size
    end

    def purpose_positions
      rows.select(&:purpose_position?).uniq(&:position_key)
    end

    # Compare like-for-like market values within each account. Keep anything
    # that cannot be allocated conservatively in the review bucket.
    def breakdown
      totals = { assessed: 0.to_d, non_zakatable: 0.to_d, awaiting: 0.to_d }
      by_account = rows.group_by(&:account)
      accounts.zip(account_values).each do |account, balance|
        positions = by_account.fetch(account, []).select(&:holding)
        known_positions = 0.to_d
        positions.each do |row|
          value = row.quote&.value
          next unless value&.positive?

          known_positions += value
          exempt = row.decision.methodology == :income_only ? value * row.ownership : 0.to_d
          assessed = row.decision.status == :not_due ? 0.to_d : [ row.decision.wealth || 0, value - exempt ].min
          totals[:assessed] += assessed
          totals[:non_zakatable] += exempt
          totals[:awaiting] += value - assessed - exempt
        end
        totals[:awaiting] += [ (balance&.value || 0) - known_positions, 0 ].max
      end
      totals
    end

    private
      def assess_account(account)
        category = Classification.account(account)
        ownership = @ownership[account.id]
        balance = @balances[[ account.id, account.currency ]]
        quote = balance && @valuation.convert(balance.end_balance, balance.currency, source: "balances")
        account_values << quote
        holdings = @holdings.fetch(account.id, [])

        if category == :crypto || (category != :unclassified && @evidence.dig(account.id, :wrapper_verified) != true)
          rows << review(account, category, quote, :unsupported, :account_terms, ownership)
          return
        end

        if holdings.empty? && %i[deposit bond].include?(category)
          decision = @rules.assess(category: category, market_value: quote&.value, date: date,
            ownership: ownership, evidence: @evidence.fetch(account.id, {}))
          rows << Row.new(account, nil, category, quote, decision, ownership)
          return
        end

        holdings.each { |holding| assess_holding(account, holding, ownership) }
        add_cash(account, balance, ownership)
        verify_coverage(account, balance, holdings, quote, ownership)
      end

      def assess_holding(account, holding, ownership)
        key = self.class.position_key(account.id, holding.security_id)
        category = Classification.security(holding.security)
        category = :equity if Classification.confirmable_stock?(holding.security) && @confirmed_equities.include?(key)
        quote = @valuation.holding(holding) if holding.qty.positive? && category != :synthetic_cash
        decision = if holding.qty.negative? || category == :synthetic_cash
          Rules::Decision.new(:needs_confirmation, category == :synthetic_cash ? :synthetic_cash : :short_position, nil, nil, nil)
        else
          @rules.assess(category: category, market_value: quote&.value, date: date, ownership: ownership,
            purpose: @purposes[key], evidence: @evidence.fetch(key, {}))
        end
        rows << Row.new(account, holding, category, quote, decision, ownership)
        collect_receipts(account, holding, ownership) if decision.methodology == :income_only
      end

      def collect_receipts(account, holding, ownership)
        account.trades.with_entry.where(security_id: holding.security_id, investment_activity_label: "Dividend", qty: 0)
          .where(entries: { date: ..date, excluded: false }).where("entries.amount < 0")
          .pluck("entries.id", "entries.date", "entries.amount", "entries.currency")
          .each do |id, received_on, amount, currency|
            next if income_receipts.any? { |receipt| receipt.entry_id == id }

            income_receipts << IncomeReceipt.new(id, account.id, holding.security_id, received_on, -amount, currency, ownership)
          end
      end

      def add_cash(account, balance, ownership)
        return unless balance
        cash = balance.end_cash_balance
        return if cash.zero?
        if cash.negative?
          rows << review(account, :brokerage_cash, nil, :needs_confirmation, :negative_cash, ownership)
          return
        end
        cash_contributions << CashContribution.new(account.id, date, balance.currency, cash, ownership, "balances.end_cash_balance")
      end

      def verify_coverage(account, balance, holdings, quote, ownership)
        if !balance || !quote || (holdings.empty? && !balance.end_non_cash_balance.zero?)
          rows << review(account, :unclassified, quote, :missing_data, :account_snapshot, ownership)
        elsif holdings.any?
          values = holdings.map { |holding| @valuation.convert(holding.amount, holding.currency, source: "holdings") }
          non_cash = @valuation.convert(balance.end_non_cash_balance, balance.currency, source: "balances")
          if values.any?(&:nil?) || (values.sum(&:value) - non_cash.value).abs > BigDecimal("0.01")
            rows << review(account, :unclassified, quote, :needs_confirmation, :snapshot_mismatch, ownership)
          end
        end
      end

      def review(account, category, quote, status, methodology, ownership)
        Row.new(account, nil, category, quote, Rules::Decision.new(status, methodology, nil, nil, nil), ownership)
      end
  end
end
