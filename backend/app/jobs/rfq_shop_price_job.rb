# The online price of an RFQ's parts from the Deere shop (Rfqs::ShopPrice), for its working sheet (SOP Part D). Only by
# hand: "Look up prices" on the working sheet (`all`: re-price every part, else only parts without a price yet). A headless
# browser sets the SOP dealer (zip 60191, first dealer) and reads each part's price; a public page, no Deere sign-in.
class RfqShopPriceJob < ApplicationJob
  queue_as :default

  def perform(rfq_id, all = false)
    rfq = Rfq.find_by(id: rfq_id) or return
    Rfqs::ShopPrice.call(rfq.lines.listed.order(:quote_number).to_a, all: all)
  end
end
