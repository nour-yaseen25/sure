class InvestmentZakatsController < ApplicationController
  before_action :require_preview_features!
  before_action :set_assessment_date

  def show
    @saved_dates = Current.user.preferences&.fetch("investment_zakat", {}) || {}
    @answers = @saved_dates.fetch(@date.iso8601, {})
    @assessment = build_assessment(@date, @answers)
    @history = @saved_dates.keys.filter_map { |value| Date.iso8601(value) rescue nil }
      .select { |date| date < @date }.sort.last(5).map { |date| build_assessment(date, @saved_dates.fetch(date.iso8601)) }
    @history << @assessment
  end

  def update
    return update_reported_evidence if params.key?(:reported_evidence)

    answers = params.expect(answers: [ :estimate, :bulk, :ownership_mode, :joint_percent, :reuse_purposes,
      { ownership: {}, ownership_exceptions: {}, purposes: {}, equities: {} } ])
    assessment = InvestmentZakat::Assessment
    classification = InvestmentZakat::Classification
    accounts = assessment.accounts_for(Current.user)
    holdings = accounts.includes(:accountable).flat_map do |account|
      next [] unless classification.account(account) == :unclassified

      assessment.holdings_for(account, @date).where("qty > 0").map do |holding|
        [ assessment.position_key(account.id, holding.security_id), holding.security ]
      end
    end.to_h

    bulk = answers[:bulk].presence_in(%w[trading long_term])
    account_ids = accounts.pluck(:id)
    Current.user.with_locked_preferences do |preferences|
      preferences["investment_zakat"] ||= {}
      saved = preferences["investment_zakat"].fetch(@date.iso8601, {})
      exceptions = account_ids.select do |id|
        value = answers.dig(:ownership_exceptions, id)
        value.nil? ? Array(saved["ownership_exceptions"]).include?(id) : value == "1"
      end
      ownership, ownership_count = ownership_answers(answers, account_ids - exceptions, saved.fetch("ownership", {}))
      submitted_purposes = answers[:purposes] || {}
      submitted_equities = answers[:equities] || {}
      confirmed = Array(saved["equities"]).select { |key| account_ids.include?(key.split(":", 2).first) }
      holdings.each do |key, security|
        next unless classification.confirmable_stock?(security)

        confirmed.delete(key) if submitted_purposes.key?(key)
        confirmed |= [ key ] if submitted_equities[key] == "1"
      end
      purposes = saved.fetch("purposes", {}).select { |key, _| account_ids.include?(key.split(":", 2).first) }
      earlier = answers[:reuse_purposes] == "1" ? assessment.earlier_purposes(preferences["investment_zakat"], @date) : {}
      bulk_count = 0
      holdings.each do |key, security|
        next unless classification.security(security) == :equity || confirmed.include?(key)

        if submitted_purposes.key?(key)
          purposes[key] = submitted_purposes[key].presence_in(%w[trading long_term])
        end
        if bulk && purposes[key].nil?
          purposes[key] = bulk
          bulk_count += 1
        elsif purposes[key].nil? && earlier.key?(key) && classification.security(security) == :equity
          purposes[key] = earlier[key].presence_in(%w[trading long_term])
        end
      end
      updated = {
        "estimate" => answers.key?(:estimate) ? answers[:estimate] == "1" : saved["estimate"] == true,
        "purposes" => purposes.compact, "ownership" => ownership.compact,
        "ownership_exceptions" => exceptions, "equities" => confirmed
      }
      updated["reported_evidence"] = saved["reported_evidence"] if saved.key?("reported_evidence")
      changed = updated.any? { |key, value| saved.fetch(key) { key == "estimate" ? false : value.class.new } != value }
      preferences["investment_zakat"][@date.iso8601] = updated if changed
      flash[:investment_zakat_saved] = if changed
        bulk && bulk_count.positive? ? t(".saved_with_bulk", count: bulk_count) : t(".saved")
      end
      messages = []
      messages << t(".no_bulk_purpose") if bulk && bulk_count.zero?
      messages << t(".no_bulk_ownership") if answers[:ownership_mode].present? && ownership_count.zero?
      messages << t(".no_changes") if messages.empty? && !changed
      flash[:investment_zakat_notice] = messages.join(" ") if messages.any?
    end
    redirect_to investment_zakat_path(date: @date), status: :see_other
  rescue InvalidOwnership
    flash[:investment_zakat_error] = t(".invalid_ownership")
    redirect_to investment_zakat_path(date: @date), status: :see_other
  end

  private
    InvalidOwnership = Class.new(StandardError)

    def build_assessment(date, answers)
      InvestmentZakat::Assessment.new(user: Current.user, date: date,
        estimate: answers["estimate"] == true, purposes: answers.fetch("purposes", {}),
        ownership: answers.fetch("ownership", {}).transform_values(&:to_d),
        confirmed_equities: answers.fetch("equities", []), reported_evidence: answers.fetch("reported_evidence", {}))
    end

    def update_reported_evidence
      input = params.expect(reported_evidence: %i[key source hawl_due_on company_payment zakatable_assets
        no_zakatable_assets purpose composition_verified principal permissible_returns recoverable wrapper_verified use_stored_cost])
      changed = false
      Current.user.with_locked_preferences do |preferences|
        dates = preferences.fetch("investment_zakat", {})
        answers = dates.fetch(@date.iso8601, {})
        rows = build_assessment(@date, answers).rows.select { |row| row.evidence_key == input[:key] }
        row = rows.first
        unless rows.one? && InvestmentZakat::ReportedEvidence.supported?(row.category) &&
            (!row.holding || row.holding.qty.positive?)
          raise InvestmentZakat::ReportedEvidence::Invalid
        end

        record = InvestmentZakat::ReportedEvidence.parse(row.category, input, currency: row.account.currency)
        if record["use_stored_cost"]
          holding = row.holding
          raise InvestmentZakat::ReportedEvidence::Invalid unless holding&.known_cost_basis&.positive?

          record["stored_cost_amount"] = (holding.qty * holding.known_cost_basis).to_s("F")
          record["stored_cost_currency"] = holding.currency
        end
        reports = answers.fetch("reported_evidence", {})
        changed = reports[input[:key]] != record
        if changed
          preferences["investment_zakat"] = dates.merge(@date.iso8601 => answers.merge(
            "reported_evidence" => reports.merge(input[:key] => record)))
        end
      end
      if changed
        flash[:investment_zakat_saved] = t(".saved")
      else
        flash[:investment_zakat_notice] = t(".no_changes")
      end
      redirect_to investment_zakat_path(date: @date), status: :see_other
    rescue InvestmentZakat::ReportedEvidence::Invalid
      flash[:investment_zakat_error] = t(".invalid_evidence")
      redirect_to investment_zakat_path(date: @date), status: :see_other
    end

    def ownership_answers(answers, ids, saved)
      default = case answers[:ownership_mode]
      when "full" then "1.0"
      when "joint" then ownership_fraction(answers[:joint_percent]) || raise(InvalidOwnership)
      end
      submitted = answers[:ownership] || {}
      count = 0
      ownership = ids.to_h do |id|
        share = submitted.key?(id) ? ownership_fraction(submitted[id]) : saved[id]
        if default && !share && !saved[id]
          share = default
          count += 1
        end
        [ id, share ]
      end
      [ ownership, count ]
    end

    def ownership_fraction(percent)
      return if percent.blank?
      raise InvalidOwnership unless percent.is_a?(String) && percent.match?(/\A[0-9]{1,3}(?:\.[0-9]{1,6})?\z/)

      value = BigDecimal(percent)
      raise InvalidOwnership unless value.positive? && value <= 100

      (value / 100).to_s("F")
    end

    def set_assessment_date
      @date = params[:date].present? ? Date.iso8601(params[:date]) : Date.current
      head :bad_request if @date > Date.current
    rescue ArgumentError, TypeError
      head :bad_request
    end
end
