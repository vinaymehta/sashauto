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
  PRICE_RETRIES = 4
  # A money amount on the page: "$1,234.56".
  PRICE_RE = /\$\s?(\d[\d,]*\.\d{2})/

  # SOP Part D step 2: RDO Equipment, a John Deere dealer, chosen on shop.deere.com itself (near Fargo, ND).
  RDO_ZIP = "58102".freeze
  RDO_DEALER = /RDO Equipment/i

  # `zip`/`dealer`: the dealer to price with (default the SOP's step 1: zip 60191, first dealer; step 2: RDO_ZIP and
  # RDO_DEALER).
  def self.session(zip: ZIP, dealer: nil, &block)
    new.session(zip:, dealer:, &block)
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
    def price_for(part_number)
      item = DeereShopImages.new.find(part_number)
      url = item && item["url"].presence
      return nil unless url

      driver.navigate.to(url.start_with?("http") ? url : "#{DeereShopPrices::SHOP}#{url}")
      sleep DeereShopPrices::PAUSE
      # On a busy box the price can show a few seconds after the pause; give it a little longer before "not stocked".
      amount = read_price
      DeereShopPrices::PRICE_RETRIES.times do
        break if amount

        sleep 3
        amount = read_price
      end
      amount && { price: amount, currency: "USD" }
    end

    private

    # Only a price element of the product page: the first "$x.xx" anywhere on the page could be a cart total, a shipping
    # banner or another item's price, so a page without one gives no price (the part goes to the next step).
    def read_price
      text = price_from_elements
      return nil unless text

      BigDecimal(text.delete(","))
    rescue ArgumentError
      nil
    end

    def price_from_elements
      driver.find_elements(css: "[itemprop=price], [data-testid*=price i], [class*=price i]").each do |element|
        match = element_text(element).match(DeereShopPrices::PRICE_RE)
        return match[1] if match
      end
      nil
    end

    def element_text(element)
      element.text.to_s
    rescue Selenium::WebDriver::Error::WebDriverError
      ""
    end
  end
end
