class ZakatMarketDataRefreshJob < ApplicationJob
  self.enqueue_after_transaction_commit = false

  queue_as :low_priority

  def perform(kind, from, to, date, timezone = "UTC")
    Time.use_zone(ActiveSupport::TimeZone[timezone] || "UTC") do
      Zakat::MarketData.refresh(kind, from, to, Date.iso8601(date))
    end
  end
end
