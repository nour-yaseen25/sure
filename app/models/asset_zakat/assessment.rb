module AssetZakat
  class Assessment
    Observation = Data.define(:amount, :currency, :date, :updated_at, :source, :label)
    Row = Data.define(:account, :answer, :observation, :recorded_value, :fx, :opening, :decision, :market_value)
    Contribution = Data.define(:owner_id, :account_id, :date, :currency, :wealth, :potential) do
      def contribution_key
        [ owner_id, date, :trade_asset, account_id ]
      end
    end
    CashEvidence = Data.define(:entry_id, :account_id, :asset_account_id, :date, :currency, :amount, :kind, :owner_id, :ownership_percent)

    attr_reader :date, :currency, :rows

    def self.accounts_for(user)
      user.family.accounts.accessible_by(user).historical.where(accountable_type: ACCOUNT_TYPES)
    end

    def self.applicable_answers(dates, assessment_date)
      earlier = dates.keys.filter_map { |key| AssetZakat.parse_date(key) }.select { |date| date < assessment_date }.sort
      carried = earlier.each_with_object({}) do |date, answers|
        dates.fetch(date.iso8601).each do |id, answer|
          stable = answer.slice("purpose", "ownership_percent", "acquisition")
          if stable["purpose"] == "resale" && stable["acquisition"] == "exchange" && !%w[changed sold].include?(answer["trade_state"])
            stable.merge!(answer.slice("hawl_started_on", "hawl_due_on"))
          end
          answers[id] = stable
        end
      end
      carried.merge(dates.fetch(assessment_date.iso8601, {}))
    end

    def initialize(user:, date:, answers:, profile: "shafii")
      @user = user
      @date = date
      @currency = user.family.currency
      @fx = {}
      @provider_labels = property_provider_labels
      @rows = self.class.accounts_for(user).includes(:accountable).order(:name, :id).filter_map do |account|
        assess(account, answers.fetch(account.id, {}), profile)
      end
    end

    def contributions
      rows.filter_map do |row|
        decision = row.decision
        if decision.status == :provisional
          Contribution.new(@user.id, row.account.id, date, currency, decision.wealth, decision.potential)
        end
      end
    end

    EXEMPT_STATUSES = %i[personal rental business non_exchange changed sold].freeze

    def breakdown
      buckets = { eligible: 0.to_d, exempt: 0.to_d, other_owners: 0.to_d, unresolved: 0.to_d }
      rows.each do |row|
        unless row.market_value&.positive?
          buckets[:unresolved] += [row.recorded_value || 0, 0].max
          next
        end

        share = AssetZakat.decimal(row.answer["ownership_percent"])
        other = share&.positive? && share <= 100 ? row.market_value * (100 - share) / 100 : 0.to_d
        buckets[:other_owners] += other
        bucket = if row.decision.status == :provisional
          :eligible
        elsif EXEMPT_STATUSES.include?(row.decision.status)
          :exempt
        else
          :unresolved
        end
        buckets[bucket] += row.market_value - other
      end
      buckets
    end

    # A user confirms the association to an asset. The transaction remains
    # the original cash record, even when more than one asset references it.
    def cash_evidence
      @cash_evidence ||= eligible_cash_entries(receipt_claims.keys).filter_map do |entry|
        matches = receipt_claims.fetch(entry.id)
        next unless matches.one?

        _, row, kind = matches.first
        CashEvidence.new(entry.id, entry.account_id, row.account.id, entry.date, entry.currency, -entry.amount, kind,
          @user.id, AssetZakat.decimal(row.answer["ownership_percent"]))
      end
    end

    def unmatched_receipt_claims?
      cash_evidence.size != receipt_claims.size
    end

    private

      def receipt_claims
        @receipt_claims ||= rows.flat_map do |row|
          { rent: row.answer["rent_entry_id"], sale: row.answer["sale_entry_id"] }.flat_map do |kind, ids|
            ids.to_s.split(/[\s,]+/).uniq.map { |id| [ id, row, kind ] }
          end
        end.group_by(&:first)
      end

      def eligible_cash_entries(ids)
        accounts = @user.family.accounts.accessible_by(@user).historical.where(accountable_type: %w[Depository Investment])
        Entry.where(id: ids, account_id: accounts.select(:id), entryable_type: "Transaction", excluded: false)
          .where(date: ..date).where("entries.amount < 0")
          .where(entryable_id: Transaction.where.not(kind: Transaction::TRANSFER_KINDS).select(:id))
          .excluding_pending.excluding_scheduled.excluding_split_parents
      end

      def assess(account, answer, profile)
        entries = account.entries.valuations
        ledger = entries.where(date: ..date).includes(:entryable).order(date: :desc, created_at: :desc, id: :desc).first
        opening = entries.where(date: ..date, entryable_id: account.valuations.opening_anchor.select(:id)).order(:date).first
        recorded_observation = observation_for(account, ledger)
        recorded_rate = fx_for(recorded_observation.currency) if recorded_observation
        recorded = recorded_observation.amount * recorded_rate if recorded_rate

        observation = appraisal_for(account, answer) || recorded_observation
        # A present-day balance without a dated entry is useful as a record,
        # but cannot establish the market value on an assessment date.
        rate = fx_for(observation.currency) if observation
        market = observation.amount * rate if rate && market_observation?(observation)
        Row.new(account, answer, observation, recorded, @fx[observation&.currency], opening,
          AssetZakat.decide(answer, date: date, market_value: market, profile: profile), market)
      end

      def appraisal_for(account, answer)
        amount = AssetZakat.decimal(answer["appraisal_amount"])
        if answer["purpose"] == "resale" && amount&.positive?
          Observation.new(amount, answer["appraisal_currency"] || account.currency, date, answer["appraisal_saved_at"], :appraisal, nil)
        end
      end

      def observation_for(account, ledger)
        if ledger
          source = if ledger.entryable.opening_anchor?
            :purchase_anchor
          elsif account.property? && @provider_labels.key?(ledger.name)
            @provider_labels.fetch(ledger.name)
          else
            :valuation
          end
          Observation.new(ledger.amount, ledger.currency, ledger.date, ledger.updated_at, source, ledger.name)
        elsif (balance = account.balances.find_by(date: date, currency: account.currency))
          Observation.new(balance.balance, balance.currency, nil, balance.updated_at, :calculated_balance, nil)
        elsif date == Date.current && account.balance && account.currency.present?
          Observation.new(account.balance, account.currency, nil, account.updated_at, :balance, nil)
        end
      end

      def property_provider_labels
        %w[rentcast realie chimnie terrascoutx].each_with_object({}) do |key, labels|
          source = { "terrascoutx" => :tax_assessment, "realie" => :estimate_or_tax_assessment }.fetch(key, :provider_estimate)
          I18n.available_locales.each do |locale|
            name = I18n.t("properties.avm_providers.#{key}", default: key.titleize, locale: locale)
            label = I18n.t("providers.property_valuation.entry_name", provider: name, locale: locale, default: "")
            labels[label] = source if label.present?
          end
        end
      end

      def fx_for(from)
        return 1.to_d if from == currency

        record = @fx.fetch(from) { @fx[from] = ExchangeRate.find_by(from_currency: from, to_currency: currency, date: date) }
        record.rate if record && ExchangeRate.valid_rate?(record.rate)
      end

      def market_observation?(observation)
        observation&.date == date && %i[valuation provider_estimate appraisal].include?(observation.source)
      end
  end
end
