# The Deere shop link, description and photo of an RFQ's parts (Rfqs::ShopLookup), for its working sheet. Only by hand:
# "Look up images and links" on the working sheet (`all`: every part again, else only parts not looked up yet). Plain
# web requests to the shop's search (the same search as Products' images), 3 seconds apart; no Deere sign-in.
class RfqShopLookupJob < ApplicationJob
  queue_as :default

  def perform(rfq_id, all = false)
    rfq = Rfq.find_by(id: rfq_id) or return
    lines = rfq.lines.listed.order(:quote_number)
    lines = lines.where(shop_checked_at: nil) unless all
    Rfqs::ShopLookup.call(lines.to_a)
  end
end
