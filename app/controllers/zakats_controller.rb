class ZakatsController < ApplicationController
  skip_before_action :sync_family
  before_action :require_non_guest!, only: :create

  def show
    load_assessment(currency: Current.family.currency)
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
    saved = Current.user.preferences&.fetch("cash_zakat_v1", {}) || {}
    scope_keys = %w[assessment_date ownership eligibility]
    if saved["history_confirmed"] && scope_keys.any? { |key| saved[key] != @form.settings[key] }
      @form.history_confirmed = false
    end
    @form.valid?
    @form.errors.add(:base, t("zakat.errors.choices")) if (submitted_ids - allowed_ids).any?

    if @form.errors.empty?
      Current.user.with_locked_preferences { |prefs| prefs["cash_zakat_v1"] = @form.settings }
    end
    prepare_assessment
    @navigation_date = @form.assessment_date
    render :cash, status: @form.errors.empty? ? :ok : :unprocessable_entity
  end

  private
    def load_assessment(currency: nil)
      settings = Current.user.preferences&.fetch("cash_zakat_v1", {}) || {}
      if params[:date].is_a?(String) && params[:date] != settings["assessment_date"]
        settings = settings.merge("assessment_date" => params[:date], "history_confirmed" => false)
      end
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
      @market_data = Zakat::MarketData.new
      @synthetic_market = Zakat::SyntheticDemoMarket.for(Current.user, @form)
      quote = @synthetic_market&.quote(@form.assessment_date)
      if @form.errors.empty? && @form.valid?
        if quote
          @gold_result = nil
        elsif @form.gold_mode == "manual"
          quote = Zakat::GoldQuote.manual(@form)
        else
          @gold_result = @market_data.gold(date: @form.assessment_date, currency: @form.currency)
          # A rejected quote currency can still use a USD gold quote and the
          # existing authorized assessment's FX conversion, with its own quota.
          if @gold_result.error == :unsupported_currency && @form.currency != "USD"
            @gold_result = @market_data.gold(date: @form.assessment_date, currency: "USD")
          end
          if @gold_result.status == :ready
            data = @gold_result.data
            quote = Zakat::GoldQuote::Quote.new(price_per_gram: BigDecimal(data.fetch("price_per_gram")),
              currency: data.fetch("currency"), date: data["quoted_at"] ? Time.iso8601(data["quoted_at"]).in_time_zone.to_date : Date.iso8601(data.fetch("date")),
              source: data.fetch("source"), retrieved_at: Time.iso8601(data.fetch("retrieved_at")), kind: :provider)
          end
        end
      end
      @assessment = Zakat::CashAssessment.new(user: Current.user, form: @form, gold_quote: quote, market_data: @market_data)
      @assessment.calculate if @form.errors.empty? && @form.valid?
      @hawl = if @form.errors.empty? && track_hawl
        @evidence = Zakat::HawlEvidence.new(user: Current.user, form: @form, assessment: @assessment, market: @synthetic_market || historical_market)
        @evidence.call
      else
        Zakat::HawlTracker::Result.new(status: :review, reason: :accounts, interruptions: [], missing: 0)
      end
      @assessment.apply_hawl(@hawl)
      if controller_name == "zakats" && @form.errors.empty?
        @combined = Zakat::CombinedAssessment.new(user: Current.user, cash: @assessment, hawl: @hawl,
          preview_enabled: preview_features_enabled?)
      end
      @accounts = Current.user.accessible_accounts.historical.where(accountable_type: "Depository").order(:name)
      @breadcrumbs = [ [ t("zakat.title"), nil ] ]
    end
end
