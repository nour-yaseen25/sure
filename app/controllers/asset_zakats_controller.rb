class AssetZakatsController < ApplicationController
  before_action :set_date

  def show
    @saved = saved_dates.fetch(@date.iso8601, {})
    @assessment = build_assessment(@date, @saved)
    saved_history = saved_dates.keys.filter_map { |key| AssetZakat.parse_date(key) }.select { |date| date < @date }
    accounts = AssetZakat::Assessment.accounts_for(Current.user)
    observed_history = Entry.valuations.where(account_id: accounts.select(:id), date: ...@date)
      .distinct.order(date: :desc).limit(5).pluck(:date)
    @history = (saved_history | observed_history).sort.last(5).map do |date|
      build_assessment(date, saved_dates.fetch(date.iso8601, {}))
    end
    @history << @assessment
  end

  def update
    accounts = AssetZakat::Assessment.accounts_for(Current.user)
    Current.user.with_locked_preferences do |preferences|
      dates = preferences["asset_zakat"] ||= {}
      answers = dates.fetch(@date.iso8601, {}).deep_dup
      if params[:bulk] == "1" || params[:bulk_purpose].present? || params[:bulk_full] == "1"
        apply_bulk(accounts, answers)
      else
        account = accounts.find(params[:account_id])
        answers[account.id] = individual_answer(account, answers.fetch(account.id, {}))
      end
      dates[@date.iso8601] = answers
    end
    redirect_to asset_zakat_path(date: @date), notice: t("asset_zakats.saved"), status: :see_other
  rescue ArgumentError
    redirect_to asset_zakat_path(date: @date), alert: t("asset_zakats.invalid"), status: :see_other
  end

  private

    def set_date
      @date = params[:date].present? ? AssetZakat.parse_date(params[:date]) : Date.current
      head :bad_request unless @date && @date <= Date.current && @date >= Entry.min_supported_date
    end

    def saved_dates
      Current.user.preferences&.fetch("asset_zakat", {}) || {}
    end

    def build_assessment(date, answers)
      AssetZakat::Assessment.new(user: Current.user, date: date, answers: answers)
    end

    def apply_bulk(accounts, answers)
      purpose = params[:bulk_purpose].presence
      raise ArgumentError if (purpose && !AssetZakat::PURPOSES.include?(purpose)) || (!purpose && params[:bulk_full] != "1")

      accounts.pluck(:id).each do |id|
        answer = answers[id] ||= {}
        answer["purpose"] ||= purpose if purpose
        answer["ownership_percent"] ||= "100" if params[:bulk_full] == "1"
      end
    end

    def individual_answer(account, previous)
      input = params.require(:answer).permit(:purpose, :ownership_percent, :acquisition, :trade_state,
        :hawl_due_on, :appraisal_amount, :confirmed_market_value, :rent_entry_id, :sale_entry_id)
      answer = previous.merge(input.to_h.transform_values { |value| value.to_s.strip.presence }).compact

      { "purpose" => AssetZakat::PURPOSES, "acquisition" => AssetZakat::ACQUISITIONS, "trade_state" => AssetZakat::TRADE_STATES }.each do |key, options|
        raise ArgumentError if answer[key] && !options.include?(answer[key])
      end
      if answer["ownership_percent"]
        share = AssetZakat.decimal(answer["ownership_percent"])
        raise ArgumentError unless share&.positive? && share <= 100
      end
      if answer["hawl_due_on"] && !AssetZakat.parse_date(answer["hawl_due_on"])
        raise ArgumentError
      end
      if answer["appraisal_amount"]
        amount = AssetZakat.decimal(answer["appraisal_amount"])
        raise ArgumentError unless amount&.positive? && amount < 1_000_000_000_000_000
        if input[:appraisal_amount].present? && (answer["appraisal_amount"] != previous["appraisal_amount"] || previous["appraisal_currency"] != account.currency)
          answer["appraisal_saved_at"] = Time.current.iso8601
          answer["appraisal_currency"] = account.currency
        end
      else
        answer.delete("appraisal_saved_at")
        answer.delete("appraisal_currency")
      end
      %w[rent_entry_id sale_entry_id].each do |key|
        next unless answer[key]

        ids = answer[key].split(/[\s,]+/).map(&:downcase).uniq
        raise ArgumentError if ids.size > 100 || ids.any? { |id| !id.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/) }
        answer[key] = ids.join(", ").presence
      end
      answer
    end
end
