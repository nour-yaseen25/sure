class AssetZakatsController < ApplicationController
  before_action :set_date

  def show
    dates = saved_dates
    @saved = dates.fetch(@date.iso8601, {})
    @assessment = AssetZakat::Assessment.new(user: Current.user, date: @date, answers: applicable_answers(dates))
  end

  def update
    accounts = AssetZakat::Assessment.accounts_for(Current.user)
    Current.user.with_locked_preferences do |preferences|
      dates = preferences["asset_zakat"] ||= {}
      answers = dates.fetch(@date.iso8601, {}).deep_dup
      effective = applicable_answers(dates)
      if params[:bulk] == "1" || params[:bulk_purpose].present? || params[:bulk_full] == "1"
        apply_bulk(accounts, answers, effective)
      else
        account = accounts.find(params[:account_id])
        answers[account.id] = individual_answer(account, effective.fetch(account.id, {}))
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

    def applicable_answers(dates)
      earlier = dates.keys.filter_map { |key| AssetZakat.parse_date(key) }.select { |date| date < @date }.sort
      carried = earlier.each_with_object({}) do |date, answers|
        dates.fetch(date.iso8601).each do |id, answer|
          stable = answer.slice("purpose", "ownership_percent", "acquisition")
          if stable["purpose"] == "resale" && stable["acquisition"] == "exchange" && !%w[changed sold].include?(answer["trade_state"])
            stable.merge!(answer.slice("hawl_started_on", "hawl_due_on"))
          end
          answers[id] = stable
        end
      end
      carried.merge(dates.fetch(@date.iso8601, {}))
    end

    def apply_bulk(accounts, answers, effective)
      purpose = params[:bulk_purpose].presence
      raise ArgumentError if (purpose && !AssetZakat::PURPOSES.include?(purpose)) || (!purpose && params[:bulk_full] != "1")

      accounts.pluck(:id).each do |id|
        previous = effective.fetch(id, {})
        additions = {}
        additions["purpose"] = purpose if purpose && previous["purpose"].blank?
        additions["ownership_percent"] = "100" if params[:bulk_full] == "1" && previous["ownership_percent"].blank?
        answers[id] = previous.merge(additions) if additions.any?
      end
    end

    def individual_answer(account, previous)
      input = params.require(:answer).permit(:purpose, :ownership_percent, :acquisition, :trade_state,
        :hawl_started_on, :use_purchase_date, :appraisal_amount, :rent_entry_id, :sale_entry_id)
      if input.delete(:use_purchase_date) == "1" && input[:hawl_started_on].blank?
        input[:hawl_started_on] = account.opening_anchor_date&.iso8601 if account.has_opening_anchor?
      end
      input.delete(:hawl_started_on) if input[:hawl_started_on].blank? && previous["hawl_due_on"].present?
      answer = previous.merge(input.to_h.transform_values { |value| value.to_s.strip.presence }).compact

      { "purpose" => AssetZakat::PURPOSES, "acquisition" => AssetZakat::ACQUISITIONS, "trade_state" => AssetZakat::TRADE_STATES }.each do |key, options|
        raise ArgumentError if answer[key] && !options.include?(answer[key])
      end
      if answer["ownership_percent"]
        share = AssetZakat.decimal(answer["ownership_percent"])
        raise ArgumentError unless share&.positive? && share <= 100
      end
      if answer["hawl_started_on"]
        start = AssetZakat.parse_date(answer["hawl_started_on"])
        raise ArgumentError unless start && start.between?(Entry.min_supported_date, @date)
        answer.delete("hawl_due_on")
      end
      if answer["purpose"] != "resale" || answer["acquisition"] != "exchange" || %w[changed sold].include?(answer["trade_state"])
        answer.except!("hawl_started_on", "hawl_due_on")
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
