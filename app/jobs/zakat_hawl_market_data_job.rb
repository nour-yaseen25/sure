class ZakatHawlMarketDataJob < ApplicationJob
  self.enqueue_after_transaction_commit = false
  queue_as :low_priority

  def perform(kind, currency, from, through, timezone = "UTC")
    Time.use_zone(ActiveSupport::TimeZone[timezone] || "UTC") do
      Zakat::HistoricalMarketData.refresh(kind, currency, Date.iso8601(from), Date.iso8601(through))
    end
  end
end
