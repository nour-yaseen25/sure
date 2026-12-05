class ZakatPocketsController < ZakatsController
  before_action :require_non_guest!, except: %i[show simulate]
  rescue_from ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique, with: :save_failed

  def show
    load_current
    respond_to do |format|
      format.html
      format.turbo_stream
    end
  end

  def create
    load_current
    if @pocket.persisted?
      redirect_to zakat_pocket_path
      return
    end
    @pocket.assign_attributes(plan_params.slice(:frequency, :target_date))
    @pocket.date_source = @reliable_date && @pocket.target_date == @reliable_date ? "hawl" : "personal"
    @pocket.save!
    redirect_to zakat_pocket_path
  end

  def update
    @pocket = owned_pocket!
    attrs = plan_params
    raise ActionController::ParameterMissing, :lock_version unless attrs.key?(:lock_version)
    @pocket.assign_attributes(attrs)
    @pocket.date_source = "personal" if @pocket.target_date_changed?
    @pocket.save!
    redirect_to zakat_pocket_path
  end

  def simulate
    load_current(observe: false, track_hawl: false)
    cash = Zakat::AssessmentForm.decimal(params[:cash])
    unless cash && cash.between?(0, 10**14) && @projection.status != :unavailable
      head :unprocessable_entity
      return
    end
    target = cash >= @assessment.nisab ? Zakat::Policies::CashPreview.estimate(cash) : BigDecimal("0")
    target = target.round([ Money::Currency.new(@pocket.currency).default_precision, 4 ].min)
    money = ->(amount) { amount.nil? ? "—" : Money.new(amount, @pocket.currency).format }
    render json: { target: money.call(target), remaining: money.call(@pocket.remaining(target)),
      suggested: money.call(@pocket.suggested(target)), progress: @pocket.progress(target).to_i }
  end

  def destroy
    owned_pocket!.destroy!
    redirect_to zakat_pocket_path
  end

  private
    def load_current(observe: true, track_hawl: true)
      @pocket = Zakat::Pocket.find_by(user: Current.user)
      settings = Current.user.preferences&.fetch("cash_zakat_v1", {}) || {}
      @navigation_date = Zakat::AssessmentForm.new(settings.slice("assessment_date")).assessment_date
      currency = @pocket&.currency || settings["currency"].presence || Current.family.currency
      choices = settings.slice("ownership", "eligibility", "history_confirmed")
      choices["history_confirmed"] = false if settings["assessment_date"] != Date.current.iso8601 || settings["history_start_date"].present?
      @form = automatic_form(choices.merge("assessment_date" => Date.current, "currency" => currency))
      prepare_assessment(track_hawl: track_hawl)
      @projection = Zakat::PlanningProjection.new(@assessment)
      @reliable_date = @hawl.completion_date if @hawl.status == :in_progress && @hawl.completion_date > Date.current
      @pocket ||= Zakat::Pocket.new(user: Current.user, currency: currency, target_date: @reliable_date)
      @pocket.observe!(@projection.target) if observe && @pocket.persisted? && !Current.user.guest?
      @reservations = @pocket.persisted? ? @pocket.reservations.where(removed_at: nil).order(reserved_on: :desc, created_at: :desc).to_a : []
    end

    def historical_market
      Zakat::HistoricalMarketData.new(refresh: false)
    end

    def owned_pocket!
      Zakat::Pocket.find_by!(user: Current.user)
    end

    def plan_params
      params.require(:pocket).permit(:frequency, :target_date, :status, :lock_version).to_h.symbolize_keys
    end

    def save_failed(error)
      message = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : t("zakat.pocket.save_failed")
      redirect_to zakat_pocket_path, alert: message
    end
end
