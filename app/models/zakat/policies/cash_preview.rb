class Zakat::Policies::CashPreview
  ID = "cash_preview"
  VERSION = "1"
  GOLD_GRAMS = BigDecimal("85")
  RATE = BigDecimal("0.025")
  SCHOOLS = %w[hanafi maliki shafii hanbali].freeze

  def self.supported?(id)
    id == ID
  end

  def self.nisab(price_per_gram)
    GOLD_GRAMS * price_per_gram
  end

  def self.estimate(wealth)
    wealth * RATE
  end
end
