class InvestmentZakatsController < ApplicationController
  before_action :require_preview_features!
  before_action :set_assessment_date

  def show
    @answers = Current.user.preferences&.dig("investment_zakat", @date.iso8601) || {}
    @assessment = InvestmentZakat::Assessment.new(user: Current.user, date: @date,
      estimate: @answers["estimate"] == true, purposes: @answers.fetch("purposes", {}),
      ownership: @answers.fetch("ownership", {}).transform_values(&:to_d),
      confirmed_equities: @answers.fetch("equities", []))
  end

  def update
    answers = params.expect(answers: [ :estimate, :bulk, :confirm_bulk, { ownership: {}, purposes: {}, equities: {} } ])
    assessment = InvestmentZakat::Assessment
    classification = InvestmentZakat::Classification
    accounts = assessment.accounts_for(Current.user)
    holdings = accounts.includes(:accountable).flat_map do |account|
      next [] unless classification.account(account) == :unclassified

      assessment.holdings_for(account, @date).where("qty > 0").map do |holding|
        [ assessment.position_key(account.id, holding.security_id), holding.security ]
      end
    end.to_h

    confirmed = holdings.select { |key, security| classification.confirmable_stock?(security) && answers.dig(:equities, key) == "1" }.keys
    eligible = holdings.select { |key, security| classification.security(security) == :equity || confirmed.include?(key) }.keys
    purposes = eligible.to_h { |key| [ key, answers.dig(:purposes, key).presence_in(%w[trading long_term]) ] }
    bulk = answers[:bulk].presence_in(%w[trading long_term])
    if bulk && answers[:confirm_bulk] == "1"
      purposes.transform_values! { |purpose| purpose || bulk }
    end

    ownership = accounts.pluck(:id).to_h do |id|
      percent = answers.dig(:ownership, id)
      value = BigDecimal(percent, exception: false) if percent.is_a?(String) && percent.match?(/\A[0-9]{1,3}(?:\.[0-9]{1,6})?\z/)
      return head :unprocessable_entity if percent.present? && !(value && value.positive? && value <= 100)

      [ id, value && (value / 100).to_s("F") ]
    end
    Current.user.with_locked_preferences do |preferences|
      preferences["investment_zakat"] ||= {}
      preferences["investment_zakat"][@date.iso8601] = {
        "estimate" => answers[:estimate] == "1", "purposes" => purposes.compact,
        "ownership" => ownership.compact, "equities" => confirmed
      }
    end
    redirect_to investment_zakat_path(date: @date), status: :see_other
  end

  private
    def set_assessment_date
      @date = params[:date].present? ? Date.iso8601(params[:date]) : Date.current
      head :bad_request if @date > Date.current
    rescue ArgumentError, TypeError
      head :bad_request
    end
end
