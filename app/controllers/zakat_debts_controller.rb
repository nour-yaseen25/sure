class ZakatDebtsController < ZakatsController
  before_action :require_non_guest!, only: :update
  def show
    load_debts
    head :bad_request if @form.errors.any?
  end
  def update
    load_debts
    return head :bad_request if @form.errors.any?
    if params.key?(:debt)
      @row = @debts.rows.find { |row| row.account.id == params[:account_id] }
      raise ActiveRecord::RecordNotFound unless @row
      input = params.require(:debt).permit(:choice, :responsibility, :outstanding_principal, :principal_due,
        :payments_due, :repayment_affected, :surplus_assets, :unpaid_confirmed, :not_deducted_elsewhere)
      review = Zakat::DebtReview.new(input.to_h)
      unless params.dig(:debt, :context) == @row.context && review.valid? && (!review.principal_due || !review.outstanding_principal || review.principal_due <= review.outstanding_principal) &&
        (!review.outstanding_principal || (@row.balance && review.outstanding_principal <= @row.balance))
        flash.now[:alert] = t("zakat.debts.invalid")
        @row.review = review
        render :show, status: :unprocessable_entity
        return
      end
      Current.user.with_locked_preferences do |prefs|
        settings = prefs["zakat_debt_review_v1"] ||= {}
        dates = settings["dated_reviews"] ||= {}
        reviews = dates[@form.assessment_date.iso8601] ||= {}
        reviews[@row.account.id] = review.stored(@row.context)
      end
    elsif params.key?(:debt_preview)
      Current.user.with_locked_preferences do |prefs|
        prefs["zakat_debt_review_v1"] ||= {}
        prefs["zakat_debt_review_v1"]["enabled"] = params.dig(:debt_preview, :enabled) == "1"
      end
    else
      raise ActionController::ParameterMissing, :debt
    end
    redirect_to zakat_debts_path(date: @form.assessment_date), status: :see_other
  end
  private
    def historical_market
      Zakat::HistoricalMarketData.new(refresh: false)
    end
    def load_debts
      load_assessment(currency: Current.family.currency)
      return if @form.errors.any?
      saved = Current.user.preferences&.fetch("zakat_debt_review_v1", {}) || {}
      reviews = saved.fetch("reviews", {}).merge(saved.dig("dated_reviews", @form.assessment_date.iso8601) || {})
      projection = Zakat::PlanningProjection.new(@assessment)
      @debts = Zakat::DebtAssessment.new(user: Current.user, date: @form.assessment_date, currency: @form.currency,
        gross: projection.status == :unavailable ? nil : @assessment.total, nisab: @assessment.nisab,
        original: @assessment.estimate, reviews: reviews, enabled: saved["enabled"] == true)
    end
end
