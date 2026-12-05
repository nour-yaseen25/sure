class Zakat::Reservation < ApplicationRecord
  self.table_name = "zakat_reservations"
  belongs_to :pocket, class_name: "Zakat::Pocket", inverse_of: :reservations
  validates :amount, numericality: { greater_than: 0, less_than: 10**14 }
  validates :reserved_on, presence: true
  validates :request_key, format: { with: /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i }
  validates :request_key, presence: true, uniqueness: { scope: :pocket_id }
  validates :note, length: { maximum: 500 }
  validate :matching_currency
  validate :valid_date
  validate :decimal_precision

  private
    def matching_currency
      errors.add(:currency, :invalid) unless pocket && currency == pocket.currency
    end

    def valid_date
      errors.add(:reserved_on, :invalid) if reserved_on && !reserved_on.between?(Date.new(1900, 1, 1), Date.current)
    end

    def decimal_precision
      precision = pocket && Money::Currency.all_instances.find { |currency| currency.iso_code == pocket.currency }&.default_precision
      parsed = Zakat::AssessmentForm.decimal(amount_before_type_cast)
      errors.add(:amount, :invalid) unless parsed && precision && parsed == parsed.round([ precision, 4 ].min)
    end
end
