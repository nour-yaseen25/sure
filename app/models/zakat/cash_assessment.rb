class Zakat::CashAssessment
  Row = Struct.new(:account, :balance, :balance_date, :percentage, :owned, :conversion, :status, :reason, keyword_init: true)
  attr_reader :form, :rows, :issues, :total, :nisab, :estimate, :gold_quote, :gold_conversion

  def initialize(user:, form:, gold_quote: nil, market_data: Zakat::MarketData.new)
    @user, @form, @gold_quote = user, form, gold_quote
    @issues = []
    @total = BigDecimal("0")
    @converter = Zakat::CurrencyConverter.new(currency: form.currency, date: form.assessment_date, market_data: market_data)
    @rows = []
  end

  def calculate
    @issues = []
    @total = BigDecimal("0")
    @rows = []
    @nisab = @estimate = @gold_conversion = nil
    return self unless form.valid?
    @issues << :unsupported_policy unless Zakat::Policies::CashPreview.supported?(form.policy)
    @issues << :hawl unless form.hawl_confirmed
    accounts = @user.accessible_accounts.historical.where(accountable_type: "Depository")
      .includes(:accountable, :syncs).order(:name).to_a
    balances = Balance.where(account_id: accounts.map(&:id), date: ..form.assessment_date)
      .select("DISTINCT ON (account_id, currency) balances.*")
      .order(:account_id, :currency, date: :desc).to_a.group_by(&:account_id)
    @rows = accounts.map { |account| build_row(account, balances.fetch(account.id, [])) }
    @issues << :no_accounts if rows.empty?
    @issues << :review if rows.any? { |row| row.status == :review }
    @issues << :gold unless usable_gold?
    @estimate = Zakat::Policies::CashPreview.estimate(total) if issues.empty? && total >= nisab
    self
  end

  def apply_hawl(result)
    return self unless result.completed?
    issues.delete(:hawl)
    @estimate = Zakat::Policies::CashPreview.estimate(total) if issues.empty? && total >= nisab
    self
  end

  def complete?
    form.errors.empty? && issues.empty?
  end

  def below_nisab?
    complete? && total < nisab
  end

  private
    def build_row(account, balances)
      balance = balances.find { |b| b.currency == account.currency }
      row = Row.new(account: account, balance: balance&.end_balance, balance_date: balance&.date, status: :review, reason: :ownership)
      percentage = Zakat::AssessmentForm.decimal(form.ownership[account.id])
      row.percentage = percentage
      choice = form.eligibility[account.id]
      if choice == "exclude" || percentage&.zero?
        row.status = :excluded
        return row
      end
      return row unless percentage&.between?(0, 100)
      row.reason = :eligibility
      return row unless choice == "include"
      row.reason = :sync
      return row if account.syncing? || account.latest_sync_record&.status.in?(%w[failed stale])
      row.reason = :history
      return row unless balance
      row.balance, row.balance_date = balance.end_balance, balance.date
      row.owned = [ row.balance, BigDecimal("0") ].max * percentage / 100
      row.conversion = @converter.convert(row.owned, from: account.currency)
      row.reason = :fx
      return row unless row.conversion

      @total += row.conversion.amount
      row.status = :included
      row
    end

    def usable_gold?
      return false unless gold_quote && gold_quote.date <= form.assessment_date && gold_quote.date >= form.assessment_date - 5
      @gold_conversion = @converter.convert(gold_quote.price_per_gram, from: gold_quote.currency)
      return false unless gold_conversion
      @nisab = Zakat::Policies::CashPreview.nisab(gold_conversion.amount)
      true
    end
end
