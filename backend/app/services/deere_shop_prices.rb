require "selenium-webdriver"
require "bigdecimal"

# The online price of a part from John Deere's shop (shop.deere.com), for the RFQ working sheet (SOP Part D, price source
# "deere_shop"). The shop shows no price until a dealer is chosen, so one headless browser is opened, the SOP's dealer is
# set once (zip 60191, first dealer), and then each part's product page is read for its price. A public page: no sign-in,
# no Deere SMS code — never any OTP. Slower than a plain web request (a real browser, a few seconds per part), so it is
# run by hand, one part at a time.
#
# The browser is the mockable seam: Rfqs::ShopPrice drives this through `session`/`price_for`, and a test can pass its own
# finder (any object with `price_for(part_number)`) instead.
#
#   DeereShopPrices.session do |finder|
#     finder.price_for("JXAL117012")   # => { price: BigDecimal, currency: "USD" } or nil (the dealer does not stock it)
#   end
class DeereShopPrices
  class Error < StandardError; end

  SHOP = "https://shop.deere.com".freeze
  # SOP Part D: shop.deere.com with zip 60191 and the first dealer it offers.
  ZIP = "60191".freeze
  # Seconds between page loads, to go easy on the shop: slower than the photo lookups (DeereShopImages::PAUSE), as about
  # 300 quick lookups got the server's own address blocked for good (CloudFront 403, Dec 2026). Runs through the RFQ
  # sync's VPN (RfqSyncJob#prices).
  PAUSE = 6
  # The shop is a React page: on this small, often busy box and through the VPN it can take most of a minute before its
  # buttons respond (Dec 2026: "timed out after 20 seconds" on the dealer box; seen taking over a minute under load).
  WAIT_SECONDS = 180
  # While the page hydrates a click on "Select Dealer" is lost, so it is clicked again after this many seconds.
  CLICK_RETRY_SECONDS = 8
  # A product page with no price yet is read again this many times, 3 seconds apart, before the part counts as not stocked.
  # Dec 2026: 4 tries (12 s) left parts without a price that the shop does show (RFQ 727145): the price can come later
  # than that on a page that also loads an "Alternatives" block.
  PRICE_RETRIES = 8
  # A money amount on the page: "$1,234.56".
  PRICE_RE = /\$\s?(\d[\d,]*\.\d{2})/
  # Headings of the shop's blocks of other parts, below the part's own price: never read past them.
  OTHER_PARTS_RE = /\A(you may also|related|recommended|customers also|people also|frequently bought|recently viewed|similar)\b/i
  # The shop's cheaper stand-ins for a part ("Alternatives $4.83", or an "Alternatives" heading over a list): their prices
  # are not the part's. "Original" is the part's own tier, where its price is.
  ALTERNATIVES_RE = /\A(alternatives?|alternate)\b/i
  ORIGINAL_RE = /\Aoriginal\b/i
  # Lines with an amount that is not the part's price: shipping offers, savings, totals, taxes, core charges.
  NOT_PRICE_RE = /shipping|orders? over|subtotal|\bsave\b|savings?|\bwas\b|\btax|core charge|deposit|\boff\b/i
  # What the price is read from: the product's name (h1) and the page's visible text, in reading order.
  PAGE_JS = "const h = document.querySelector('h1'); return { title: h ? h.innerText : null, text: document.body ? document.body.innerText : '' };".freeze

  # SOP Part D step 2: RDO Equipment, a John Deere dealer, chosen on shop.deere.com itself (near Fargo, ND).
  RDO_ZIP = "58102".freeze
  # Any RDO dealer: the shop renamed it (28 Dec 2026 it lists "RDO Construction Eq Co MW" near 58102, no "RDO
  # Equipment"), so the old exact name matched none and step 2 failed for every part (feedback 25 Dec, point 3).
  RDO_DEALER = /\bRDO\b/i

  # `zip`/`dealer`: the dealer to price with (default the SOP's step 1: zip 60191, first dealer; step 2: RDO_ZIP and
  # RDO_DEALER).
  def self.session(zip: ZIP, dealer: nil, &block)
    new.session(zip:, dealer:, &block)
  end

  # The part's own price in a product page's visible text (`title`: the page's h1, the product's name), or nil. Read from
  # the product's name down to the first block of other parts; the "Alternatives" tier is skipped (its price is a
  # stand-in part's) and the "Original" tier taken; shipping offers, savings and a $0.00 (an empty cart) are never a
  # price. A plain method on text, so it can be checked without a browser:
  #
  #   DeereShopPrices.price_in("Hex Nut\nN283800\nAlternatives $4.83\n$10.76", title: "Hex Nut")   # => 10.76
  def self.price_in(text, title: nil)
    # A price split over elements ("$" "15" ".51") can come out on separate lines: joined first.
    lines = text.to_s.gsub(/\$\s+(?=\d)/, "$").gsub(/(\$\d[\d,]*)\s+(\.\d{2})\b/, '\1\2').lines.map(&:squish).reject(&:empty?)
    name = title.to_s.lines.map(&:squish).find(&:present?)
    # From the product's name: the header's cart and banners above it are not the part's.
    start = name && lines.index { |line| line.casecmp?(name) }
    alternatives = false
    lines.drop(start || 0).each do |line|
      break if line.match?(OTHER_PARTS_RE)

      if line.match?(ORIGINAL_RE)
        alternatives = false
      elsif line.match?(ALTERNATIVES_RE)
        # A one-line "Alternatives $4.83" link is skipped alone; a heading starts a block of stand-ins, up to "Original".
        alternatives = !line.match?(PRICE_RE)
        next
      end
      next if alternatives || line.match?(NOT_PRICE_RE)

      amount = line.scan(PRICE_RE).flatten.map { |value| BigDecimal(value.delete(",")) }.find(&:positive?)
      return amount if amount
    end
    nil
  end

  # Opens one browser, sets the dealer once, yields a finder, and always quits the browser.
  def session(zip: ZIP, dealer: nil)
    setup = WebdriverSetup.new
    driver = setup.driver
    begin
      yield Finder.new(driver, set_dealer(driver, zip, dealer))
    ensure
      begin
        driver.quit
      rescue StandardError
        nil
      end
    end
  end

  private

  # The shop's dealer box (since Dec 2026 "Confirm Your Local Dealer"): Select Dealer -> the zip in "Showing results
  # near" -> Update -> the first dealer card's Select, or the card whose name matches `dealer`. The page redraws itself
  # while it loads, so everything is clicked through JavaScript.
  def set_dealer(driver, zip, dealer)
    driver.navigate.to("#{SHOP}/")
    wait = Selenium::WebDriver::Wait.new(timeout: WAIT_SECONDS, ignore: Selenium::WebDriver::Error::StaleElementReferenceError)
    # The button is in the page before its script runs, so a click can do nothing: click until the zip box shows.
    input = wait.until do
      driver.execute_script("document.querySelector('[data-testid=select-dealer-button]')?.click()")
      zip_input(driver, CLICK_RETRY_SECONDS)
    end
    # The box first lists the dealers near the browser's own address (the VPN's, New York): wait for that list, and after
    # Update for a different one, so a slow Update never prices with a dealer near the wrong zip.
    near_vpn = wait.until { dealer_names(driver).presence }
    input.clear
    input.send_keys(zip)
    wait.until { driver.execute_script("const b=[...document.querySelectorAll('button')].find(b => b.innerText.trim() === 'Update'); if(b){b.click(); return true} return false") }
    sleep PAUSE
    names = wait.until { (list = dealer_names(driver)).presence && list != near_vpn && list }
    index = dealer ? names.index { |name| name.match?(dealer) } : 0
    raise Error, "No dealer matching #{dealer.inspect} near #{zip} (#{names.join(', ')})" unless index

    driver.execute_script("[...document.querySelectorAll('button')].filter(b => b.innerText.trim() === 'Select' && b.offsetParent)[arguments[0]].click()", index)
    sleep PAUSE
    Rails.logger.info("[rfq_shop_price] dealer: #{names[index]} (zip #{zip})")
    names[index] # the dealer whose prices are read (shown with each price on the working sheet)
  rescue Selenium::WebDriver::Error::WebDriverError => e
    raise Error, "Could not set the Deere shop dealer (zip #{zip}): #{e.message.lines.first&.strip}"
  end

  # The names on the dealer box's cards, in order (each card has a "Select" button).
  def dealer_names(driver)
    driver.execute_script(<<~JS)
      return [...document.querySelectorAll('button')].filter(b => b.innerText.trim() === 'Select' && b.offsetParent).map(b => {
        let e = b; for (let i = 0; i < 5; i++) { e = e.parentElement; if (e.innerText.split('\\n').length > 4) break; }
        return e.innerText.split('\\n')[0];
      });
    JS
  end

  # The dealer box's zip field (not the shop's search box), waited for up to `seconds`; nil if it does not show.
  def zip_input(driver, seconds)
    Selenium::WebDriver::Wait.new(timeout: seconds, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
      driver.find_elements(css: "input[type=text], input:not([type])").find { |i| visible?(i) && i.attribute("data-testid") != "searchInputCIO" }
    end
  rescue Selenium::WebDriver::Error::TimeoutError
    nil
  end

  def first_dealer_button(driver)
    driver.find_elements(css: "[data-testid=makeMyDealerButton]").find { |button| visible?(button) }
  end

  def click(driver, element)
    driver.execute_script("arguments[0].click()", element)
  end

  def visible?(element)
    element.displayed?
  rescue Selenium::WebDriver::Error::WebDriverError
    false
  end

  # Reads one part's price from its product page (the dealer is already set on this driver).
  # `dealer`: the name of the dealer chosen in set_dealer, whose prices this finder reads.
  Finder = Struct.new(:driver, :dealer) do
    # The weight on the product page price_for last opened ({ value:, unit: } or nil, Rfqs::ShopWeight.in_page) and that
    # page's address: read from the page already open for the price, whether it showed a price or not (point 1, 25 Dec).
    attr_reader :last_weight, :last_url

    def price_for(part_number)
      @last_weight = @last_url = nil
      search = DeereShopImages.new
      item = search.find(part_number)
      url = item && item["url"].presence
      # Not in the shop's search, which misses some parts the shop sells: the shop's own address for a part
      # (shop.deere.com/us/p/AH150219), read only if that page shows the part number (not a "not found" page).
      term = search.search_term(part_number) unless url
      url ||= "/us/p/#{ERB::Util.url_encode(term)}"

      driver.navigate.to(url.start_with?("http") ? url : "#{DeereShopPrices::SHOP}#{url}")
      sleep DeereShopPrices::PAUSE
      # On a busy box the price can show a few seconds after the pause; give it a little longer before "not stocked".
      amount = read_price(term)
      DeereShopPrices::PRICE_RETRIES.times do
        break if amount

        sleep 3
        amount = read_price(term)
      end
      log_no_price(part_number, url) unless amount
      read_weight(term)
      amount && { price: amount, currency: "USD" }
    end

    private

    # Only the part's own price (DeereShopPrices.price_in): the first "$x.xx" anywhere on the page could be the cart, a
    # shipping banner or an alternative part's price, so a page without one gives no price (the part goes to the next step).
    # `term`: a part number the page must show (a guessed address).
    def read_price(term = nil)
      page = driver.execute_script(DeereShopPrices::PAGE_JS) || {}
      return nil if term && !page["text"].to_s.upcase.include?(term)

      DeereShopPrices.price_in(page["text"], title: page["title"])
    rescue Selenium::WebDriver::Error::WebDriverError, ArgumentError
      nil
    end

    # The part's weight on the open page (a guessed address only when it shows the part number), and the page's address.
    def read_weight(term = nil)
      page = driver.execute_script(DeereShopPrices::PAGE_JS) || {}
      return if term && !page["text"].to_s.upcase.include?(term)

      @last_weight = Rfqs::ShopWeight.in_page(page["text"])
      @last_url = driver.current_url if @last_weight
    rescue Selenium::WebDriver::Error::WebDriverError
      nil
    end

    # What the page showed instead of a price, for the log (the part's name and the start of the text under it).
    def log_no_price(part_number, url)
      page = driver.execute_script(DeereShopPrices::PAGE_JS) || {}
      text = page["text"].to_s.squish
      name = page["title"].to_s.squish
      text = text[(text.index(name) || 0), 300] if name.present?
      Rails.logger.info("[rfq_shop_price] #{part_number}: no price on #{url} (#{dealer}): #{text.to_s.first(300)}")
    rescue Selenium::WebDriver::Error::WebDriverError
      nil
    end
  end
end
