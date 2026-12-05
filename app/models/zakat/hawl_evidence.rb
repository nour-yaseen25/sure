class Zakat::HawlEvidence
  MAX_DAYS = 370
  attr_reader :market, :days, :events

  def initialize(user:, form:, assessment:, market: Zakat::HistoricalMarketData.new, policy: Zakat::Policies::ContinuousNisab.new)
    @days, @events = [], []
    @user, @form, @assessment, @market, @policy = user, form, assessment, market, policy
  end

  def call
    rows = @assessment.rows
    result = Zakat::HawlTracker::Result.new(status: :review, reason: :accounts,
      interruptions: [], missing: 0, window_end: @form.assessment_date)
    return result unless @form.valid?
    return result if rows.empty? || rows.any? { |row| row.status == :review }
    included = rows.select { |row| row.status == :included }
    if included.empty?
      result.status, result.reason = :not_started, :accounts
      return result
    end
    @accounts = included.map(&:account).uniq(&:id)
    return result unless (@accounts.map(&:id) - @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id)).empty?
    @percentages = included.to_h { |row| [ row.account.id, row.percentage ] }
    firsts = Balance.where(account_id: @percentages.keys).group(:account_id).minimum(:date)
    return result if firsts.size != @accounts.size
    from = @form.history_start_date || firsts.values.max
    from = [ from, @form.assessment_date - MAX_DAYS ].max
    result.window_start = from
    unless @form.history_confirmed
      result.reason = :confirmation
      result.status = :below_nisab if @assessment.nisab && @assessment.total < @assessment.nisab
      return result
    end

    through = @form.assessment_date
    balances = Balance.where(account_id: @percentages.keys, date: ..through)
      .where("date >= ? OR id IN (SELECT DISTINCT ON (account_id, currency) id FROM balances WHERE account_id IN (?) AND date < ? ORDER BY account_id, currency, date DESC)", from, @percentages.keys, from)
      .order(:date).to_a.group_by(&:account_id)
    @entries = Entry.where(account_id: @percentages.keys, date: from..through)
      .excluding_pending.excluding_split_parents.includes(:entryable).order(:date).to_a
    previous_entry_dates = Entry.where(account_id: @percentages.keys, date: ...from)
      .excluding_pending.excluding_split_parents.group(:account_id).maximum(:date)
    entries = @entries.group_by(&:account_id)
    gold = market.series("gold", "USD", from: from - 5, through: through)
    rates = historical_rates(from - 5, through)
    states = @accounts.to_h do |account|
      [ account.id, { balances: (balances[account.id] || []).select { |b| b.currency == account.currency },
        entries: entries[account.id] || [], balance: nil, latest_entry: previous_entry_dates[account.id], bi: 0, ei: 0 } ]
    end
    missing_fx = false
    rates[@form.currency] ||= historical_rates(from - 5, through, [ @form.currency ])[@form.currency] unless @form.currency == "USD"
    points = (from..through).map do |date|
      missing_types = []
      wealth = BigDecimal("0")
      valid = true
      @accounts.each do |account|
        state = states.fetch(account.id)
        while (next_balance = state[:balances][state[:bi]]) && next_balance.date <= date
          state[:balance] = next_balance
          state[:bi] += 1
        end
        while (next_entry = state[:entries][state[:ei]]) && next_entry.date <= date
          state[:latest_entry] = next_entry.date
          state[:ei] += 1
        end
        balance, latest_entry = state.values_at(:balance, :latest_entry)
        if balance.nil? || latest_entry && latest_entry > balance.date
          missing_types << "balance"
          valid = false
          next
        end
        rate = account.currency == "USD" ? BigDecimal("1") : dated_value(rates[account.currency] || {}, date)
        if rate.nil?
          missing_types << "fx"
          missing_fx = true
          valid = false
          next
        end
        wealth += [ balance.end_balance, BigDecimal("0") ].max * @percentages[account.id] / 100 * rate
      end
      price = dated_value(gold, date)
      reporting_rate = @form.currency == "USD" ? BigDecimal("1") : dated_value(rates[@form.currency] || {}, date)
      factor = reporting_rate && BigDecimal("1") / reporting_rate
      missing_types << "gold" unless price
      missing_types << "reporting_fx" unless factor
      @days << { missing: missing_types.uniq, date: date.iso8601, hijri: Zakat::HijriCalendar.format(date),
        gold_date: (0..5).filter_map { |offset| (date - offset).iso8601 if gold[date - offset]&.positive? }.first,
        difference: valid && price && factor ? ((wealth - Zakat::Policies::CashPreview.nisab(price)) * factor).to_s("F") : nil,
        wealth: valid && factor ? (wealth * factor).to_s("F") : nil,
        gold: price && factor ? (price * factor).to_s("F") : nil,
        nisab: price && factor ? Zakat::Policies::CashPreview.nisab(price * factor).to_s("F") : nil,
        state: !valid || !price || !factor ? "missing" : (@policy.qualifies?(wealth, Zakat::Policies::CashPreview.nisab(price)) ? "above" : "below") }
      Zakat::HawlTracker::Point.new(date: date, wealth: valid ? wealth : nil,
        nisab: price && Zakat::Policies::CashPreview.nisab(price))
    end
    tracker = Zakat::HawlTracker.new(points: points, from: from, through: through, policy: @policy)
    result = tracker.call
    @events = tracker.events.dup
    result.reason = market.pending ? :loading : :market if result.status == :insufficient && (missing_fx || points.any? { |p| p.nisab.nil? })
    if result.status == :insufficient
      result.reason = :quota if market.errors.include?(:rate_limited)
      result.reason = :historical_key if market.errors.include?(:missing_key)
    end
    if @policy.review_new_funds? && result.start_date && new_funds_after?(result.start_date)
      result.status, result.reason, result.progress = :review, :new_funds, nil
    end
    @events << { date: result.completion_date, kind: :completed } if result.completed?
    if result.reason == :new_funds
      @events.reject! { |event| event[:kind] == :completed }
      @events << { date: @review_dates.min, kind: :new_funds }
      @days.each { |day| day[:state] = "review" if day[:state] != "missing" && Date.iso8601(day[:date]) >= @review_dates.min }
    end
    @days.select { |day| day[:state] == "missing" }.chunk_while { |a, b| Date.iso8601(b[:date]) == Date.iso8601(a[:date]) + 1 }.each do |gap|
      @events << { date: Date.iso8601(gap.first[:date]), kind: :missing, count: gap.size }
    end
    @events.sort_by! { |event| event[:date] }
    result
  end

  private
    def dated_value(values, date)
      (0..5).each do |offset|
        value = values[date - offset]
        return value if value&.positive?
      end
      nil
    end

    def historical_rates(from, through, currencies = @accounts.map(&:currency).uniq)
      currencies = currencies - [ "USD" ]
      records = ExchangeRate.where(date: from..through).where("rate > 0")
        .where("(from_currency IN (?) AND to_currency = 'USD') OR (from_currency = 'USD' AND to_currency IN (?))", currencies, currencies)
        .order(:date).to_a
      currencies.to_h do |currency|
        known = {}
        records.each do |row|
          if row.from_currency == currency && row.to_currency == "USD"
            known[row.date] = row.rate
          elsif row.from_currency == "USD" && row.to_currency == currency
            known[row.date] ||= BigDecimal("1") / row.rate
          end
        end
        [ currency, market.series("fx", currency, from: from, through: through, known: known) ]
      end
    end

    def new_funds_after?(start)
      inflows = @entries.select { |entry| entry.date > start && entry.transaction? && entry.amount.negative? }
      return false if inflows.empty?
      # Only confirmed transfers between included accounts with equal owned
      # shares are known internal movements. Unmatched/external inflows need review.
      internal = Transfer.where(status: "confirmed", inflow_transaction_id: inflows.map(&:entryable_id))
        .joins("INNER JOIN entries hi ON hi.entryable_id = transfers.inflow_transaction_id AND hi.entryable_type = 'Transaction'")
        .joins("INNER JOIN entries ho ON ho.entryable_id = transfers.outflow_transaction_id AND ho.entryable_type = 'Transaction'")
        .where("hi.account_id IN (?) AND ho.account_id IN (?)", @percentages.keys, @percentages.keys)
        .pluck("transfers.inflow_transaction_id", "hi.account_id", "ho.account_id")
        .filter_map { |id, into, out| id if @percentages[into] == @percentages[out] }
      @review_dates = inflows.reject { |entry| internal.include?(entry.entryable_id) }.map(&:date).uniq
      @review_dates.any?
    end
end
