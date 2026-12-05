class Zakat::Pocket < ApplicationRecord
  self.table_name = "zakat_pockets"
  belongs_to :user
  has_many :reservations, class_name: "Zakat::Reservation", dependent: :destroy, inverse_of: :pocket
  validates :user_id, uniqueness: true
  validates :frequency, inclusion: { in: %w[weekly monthly] }
  validates :status, inclusion: { in: %w[active paused] }
  validates :date_source, inclusion: { in: %w[personal hawl] }
  validates :target_date, presence: true
  validate :valid_currency
  validate :currency_stable
  validate :valid_target_date

  def reserved
    reservations.where(removed_at: nil).sum(:amount)
  end

  def remaining(target)
    target && [ target - reserved, BigDecimal("0") ].max
  end

  def progress(target)
    return BigDecimal("0") unless target&.positive?
    [ reserved * 100 / target, BigDecimal("100") ].min
  end

  def periods(today: Date.current)
    return 0 unless target_date && target_date > today
    return ((target_date - today).to_f / 7).ceil if frequency == "weekly"
    count = 1
    count += 1 while today.advance(months: count) < target_date
    count
  end

  def suggested(target, today: Date.current)
    amount = remaining(target)
    return unless amount && status == "active" && target_date
    count = periods(today: today)
    return amount if count.zero?
    (amount / count).ceil([ Money::Currency.new(currency).default_precision, 4 ].min)
  end

  def observe!(target)
    return if target.nil?
    with_lock do
      update!(previous_target: last_target, last_target: target) if last_target != target
    end
  end

  private
    def valid_currency
      errors.add(:currency, :invalid) unless Money::Currency.all_instances.any? { |c| c.iso_code == currency }
    end

    def currency_stable
      errors.add(:currency, :invalid) if persisted? && currency_changed?
    end

    def valid_target_date
      errors.add(:target_date, :invalid) if target_date && !target_date.between?(Date.new(1900, 1, 1), Date.current + 100.years)
    end
end
