# Separate, optional cash planning comparison. Never establishes net-of-debt Hawl.
class Zakat::DebtAssessment
  Row = Struct.new(:account, :balance, :balance_date, :review, :context, :suggested_principal,
    :status, :reason, :conversion, :outstanding_conversion, keyword_init: true)
  attr_reader :rows, :date, :through, :currency, :deduction, :outstanding, :gross, :nisab, :original, :enabled
  def self.accounts_for(user)
    user.accessible_accounts.historical.where(classification: "liability").includes(:accountable).order(:name)
  end
  def initialize(user:, date:, currency:, gross:, nisab:, original:, reviews: {}, enabled: false, converter: nil)
    @date, @currency, @gross, @nisab, @original, @enabled = date, currency, gross, nisab, original, enabled
    @through = Zakat::HijriCalendar.anniversary(date)
    @converter = converter || Zakat::CurrencyConverter.new(currency: currency, date: date, market_data: CachedMarket.new)
    accounts = self.class.accounts_for(user).to_a
    balances = Balance.where(account_id: accounts.map(&:id), date: ..date).select("DISTINCT ON (account_id, currency) balances.*").order(:account_id, :currency, date: :desc).to_a.group_by(&:account_id)
    @rows = accounts.uniq(&:id).map { |a| build_row(a, balances.fetch(a.id, []), reviews[a.id] || {}) }
    @deduction = rows.sum(BigDecimal("0")) { |row| row.status == :potential ? row.conversion.amount : 0 }
    @outstanding = rows.all?(&:outstanding_conversion) ? rows.sum(BigDecimal("0")) { |row| row.outstanding_conversion.amount } : nil
  end
  # Cached/stored FX only: no network requests or background scheduling.
  class CachedMarket
    def fx(from:, to:, date:)
      payload = Zakat::MarketData.store.read(Zakat::MarketData.cache_key("fx", from, to, date))
      data = payload && Time.iso8601(payload.fetch("expires_at")) > Time.current ? payload["data"] : nil
      Zakat::MarketData::Result.new(data: data, status: data ? :ready : :missing, error: nil)
    rescue ArgumentError, KeyError
      Zakat::MarketData::Result.new(data: nil, status: :missing, error: :malformed)
    end
  end
  def review_count = rows.count { |row| row.status == :review }
  def adjusted_wealth = gross && [ gross - deduction, BigDecimal("0") ].max
  def after
    return unless enabled && review_count.zero? && gross && nisab&.positive?
    adjusted_wealth < nisab ? BigDecimal("0") : Zakat::Policies::CashPreview.estimate(adjusted_wealth)
  end
  def before = gross && nisab&.positive? ? (gross < nisab ? BigDecimal("0") : Zakat::Policies::CashPreview.estimate(gross)) : nil
  def difference = after && before ? before - after : nil
  private
    def build_row(account, balances, saved)
      balance = balances.find { |b| b.currency == account.currency }
      amount = balance&.end_balance
      amount ||= account.balance if date == Date.current
      context = Digest::SHA256.hexdigest([ date, through, currency, account.id, amount, account.updated_at.iso8601(6), account.accountable&.updated_at&.iso8601(6) ].join("/"))
      review = Zakat::DebtReview.new(saved["context"] == context ? saved.except("context") : {})
      row = Row.new(account: account, balance: amount, balance_date: balance&.date, context: context,
        review: review, status: :review, reason: :evidence)
      row.suggested_principal = suggested(account)
      row.outstanding_conversion = @converter.convert([amount, 0].max, from: account.currency) if amount
      if review.choice == "exclude"
        row.status, row.reason = :excluded, :excluded
      elsif review.payments_due == "no"
        row.status, row.reason = :excluded, :deferred
      elsif review.repayment_affected == "no" || review.surplus_assets == "yes"
        row.status, row.reason = :excluded, :conditions
      elsif saved.present? && saved["context"] != context
        row.reason = :changed
      elsif amount.nil? || amount.negative?
        row.reason = :balance
      elsif review.confirmed? && review.outstanding_principal <= amount
        principal = review.principal_due * review.responsibility / 100
        row.conversion = @converter.convert(principal, from: account.currency)
        row.status, row.reason = row.conversion ? [ :potential, :principal ] : [ :review, :fx ]
      end
      row
    end
    def suggested(account)
      return unless account.accountable.is_a?(Loan)
      schedule = account.accountable.amortization_schedule
      return unless schedule
      schedule.payments.select { |p| p.date > date && p.date <= through }.uniq(&:date).sum(BigDecimal("0")) { |p| p.principal.amount }
    end
end
