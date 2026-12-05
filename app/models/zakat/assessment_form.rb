class Zakat::AssessmentForm
  include ActiveModel::Model
  include ActiveModel::Attributes

  attribute :assessment_date, :date, default: -> { Date.current }
  attribute :currency, :string
  attribute :policy, :string, default: "cash_preview"
  attribute :gold_mode, :string, default: "provider"
  attribute :gold_price, :string
  attribute :gold_unit, :string, default: "gram"
  attribute :gold_date, :date
  attribute :gold_source, :string
  attribute :history_start_date, :date
  attribute :history_confirmed, :boolean, default: false
  attribute :hawl_confirmed, :boolean, default: false
  attribute :ownership, default: -> { {} }
  attribute :eligibility, default: -> { {} }

  validates :assessment_date, presence: true
  validates :assessment_date, comparison: { less_than_or_equal_to: -> { Date.current }, greater_than_or_equal_to: -> { Entry.min_supported_date } }, allow_nil: true
  validates :history_start_date, comparison: { less_than_or_equal_to: :assessment_date, greater_than_or_equal_to: Date.new(1900, 1, 1) }, allow_nil: true, if: -> { assessment_date.present? }
  validates :policy, inclusion: { in: [ Zakat::Policies::CashPreview::ID, *Zakat::Policies::CashPreview::SCHOOLS ] }
  validates :gold_mode, inclusion: { in: %w[manual provider] }
  validates :gold_unit, inclusion: { in: %w[gram troy_ounce] }
  validates :gold_source, length: { maximum: 300 }
  validate :known_currency
  validate :valid_choices
  validate :valid_manual_quote

  def self.saved_settings(preferences, date = nil)
    latest = preferences.to_h.fetch("cash_zakat_v1", {})
    return latest if date.nil? || latest["assessment_date"] == date.to_s

    preferences.to_h.dig("cash_zakat_by_date", date.to_s) ||
      latest.merge("assessment_date" => date.to_s, "history_confirmed" => false)
  end

  def self.save_settings(preferences, settings)
    latest = preferences.fetch("cash_zakat_v1", {})
    dates = preferences["cash_zakat_by_date"] ||= {}
    dates[latest["assessment_date"]] = latest if latest["assessment_date"].present?
    preferences["cash_zakat_v1"] = settings
  end

  def self.decimal(value)
    number = BigDecimal(value.to_s, exception: false)
    number if number&.finite?
  end

  def settings
    attributes.merge("automatic_market_data_version" => 2, "assessment_date" => assessment_date&.iso8601, "gold_date" => gold_date&.iso8601, "history_start_date" => history_start_date&.iso8601)
  end

  private
    def known_currency
      errors.add(:currency, :inclusion) unless Money::Currency.all_instances.any? { |c| c.iso_code == currency }
    end

    def valid_choices
      unless ownership.is_a?(Hash) && eligibility.is_a?(Hash)
        errors.add(:base, I18n.t("zakat.errors.choices"))
        return
      end

      ownership.each_value do |value|
        next if value.blank?
        percentage = self.class.decimal(value)
        errors.add(:base, I18n.t("zakat.errors.ownership")) unless percentage && percentage.between?(0, 100)
      end
      errors.add(:base, I18n.t("zakat.errors.choices")) unless eligibility.values.all? { |v| %w[review include exclude].include?(v) }
    end

    def valid_manual_quote
      return unless gold_mode == "manual"
      return if gold_price.blank? && gold_date.blank? && gold_source.blank?

      price = self.class.decimal(gold_price)
      errors.add(:gold_price, :greater_than, count: 0) unless price&.positive?
      errors.add(:gold_date, :invalid) unless gold_date && assessment_date && gold_date <= assessment_date && gold_date >= assessment_date - 5
      errors.add(:gold_source, :blank) if gold_source.blank?
    end
end
