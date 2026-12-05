class ZakatsController < ApplicationController
  skip_before_action :sync_family
  before_action :require_non_guest!, only: :create

  def show
    load_assessment(currency: Current.family.currency)
    if @form.errors.empty?
      @combined = Zakat::CombinedAssessment.new(user: Current.user, cash: @assessment, hawl: @hawl,
        preview_enabled: preview_features_enabled?, synthetic: @synthetic_market.present?)
    end
  end

  def cash
    load_assessment
    respond_to do |format|
      format.html { render :cash }
      format.turbo_stream { render :cash }
    end
  end

  def create
    @form = automatic_form(assessment_params)
    allowed_ids = Current.user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id)
    submitted_ids = (@form.ownership.is_a?(Hash) ? @form.ownership.keys : []) |
      (@form.eligibility.is_a?(Hash) ? @form.eligibility.keys : [])
    @form.valid?
    @form.errors.add(:base, t("zakat.errors.choices")) if (submitted_ids - allowed_ids).any?

    if @form.errors.empty?
      Current.user.with_locked_preferences do |prefs|
        saved = Zakat::AssessmentForm.saved_settings(prefs, @form.assessment_date)
        scope_keys = %w[ownership eligibility]
        if saved["history_confirmed"] && scope_keys.any? { |key| saved[key] != @form.settings[key] }
          @form.history_confirmed = false
        end
        Zakat::AssessmentForm.save_settings(prefs, @form.settings)
      end
    end
    prepare_assessment
    @navigation_date = @form.assessment_date
    render :cash, status: @form.errors.empty? ? :ok : :unprocessable_entity
  end

  private
    def load_assessment(currency: nil)
      date = params[:date] if params[:date].is_a?(String)
      settings = Zakat::AssessmentForm.saved_settings(Current.user.preferences, date)
      settings = settings.merge("currency" => params[:currency]) if params[:currency].is_a?(String)
      settings = settings.merge("currency" => currency) if currency
      @form = automatic_form(settings.compact)
      @form.history_confirmed = false if settings["history_start_date"].present?
      @navigation_date = @form.assessment_date
      prepare_assessment
    end

    def assessment_params
      params.require(:zakat).permit(:assessment_date, :currency, :history_confirmed, ownership: {}, eligibility: {}).to_h
    end

    def automatic_form(attributes)
      # Legacy overrides and submitted hidden fields never enter the normal flow.
      choices = attributes.slice("assessment_date", "currency", "ownership", "eligibility", "history_confirmed")
      choices["ownership"] = choices["ownership"].compact_blank if choices["ownership"].is_a?(Hash)
      Zakat::AssessmentForm.new(choices.merge("currency" => choices["currency"].presence || Current.family.currency))
    end

    def historical_market
      Zakat::HistoricalMarketData.new
    end

    def prepare_assessment(track_hawl: true)
      snapshot = Zakat::CashSnapshot.new(user: Current.user, form: @form,
        historical_market: historical_market, track_hawl: track_hawl)
      @market_data, @synthetic_market, @gold_result = snapshot.market_data, snapshot.synthetic_market, snapshot.gold_result
      @assessment, @hawl, @evidence = snapshot.assessment, snapshot.hawl, snapshot.evidence
      @accounts = Current.user.accessible_accounts.historical.where(accountable_type: "Depository").order(:name)
      @breadcrumbs = [ [ t("zakat.title"), nil ] ]
    end
end
