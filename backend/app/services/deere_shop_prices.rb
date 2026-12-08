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
  PAUSE = DeereShopImages::PAUSE # seconds between page loads, to go easy on the shop
  WAIT_SECONDS = 20
  # A money amount on the page: "$1,234.56".
  PRICE_RE = /\$\s?(\d[\d,]*\.\d{2})/

  def self.session(&block)
    new.session(&block)
  end

  # Opens one browser, sets the SOP dealer once, yields a finder, and always quits the browser.
  def session
    setup = WebdriverSetup.new
    driver = setup.driver
    begin
      set_dealer(driver)
      yield Finder.new(driver)
    ensure
      begin
        driver.quit
      rescue StandardError
        nil
      end
    end
  end

  private

  # The shop's dealer flow: Select Dealer -> enter the zip -> pick the first dealer. After this the session shows prices.
  def set_dealer(driver)
    wait = Selenium::WebDriver::Wait.new(timeout: WAIT_SECONDS)
    driver.navigate.to("#{SHOP}/")
    click(driver, wait.until { driver.find_element(css: "[data-testid=select-dealer-button]") })
    location = wait.until { driver.find_element(css: "input[placeholder='Enter Your Location']") }
    location.send_keys(ZIP)
    location.send_keys(:return)
    first = wait.until { first_dealer_button(driver) }
    click(driver, first)
    sleep PAUSE
  rescue Selenium::WebDriver::Error::WebDriverError => e
    raise Error, "Could not set the Deere shop dealer (zip #{ZIP}): #{e.message.lines.first&.strip}"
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
  Finder = Struct.new(:driver) do
    def price_for(part_number)
      item = DeereShopImages.new.find(part_number)
      url = item && item["url"].presence
      return nil unless url

      driver.navigate.to(url.start_with?("http") ? url : "#{DeereShopPrices::SHOP}#{url}")
      sleep DeereShopPrices::PAUSE
      amount = read_price
      amount && { price: amount, currency: "USD" }
    end

    private

    def read_price
      text = price_from_elements || price_from_body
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

    def price_from_body
      driver.find_element(css: "body").text.to_s.match(DeereShopPrices::PRICE_RE)&.[](1)
    rescue Selenium::WebDriver::Error::WebDriverError
      nil
    end

    def element_text(element)
      element.text.to_s
    rescue Selenium::WebDriver::Error::WebDriverError
      ""
    end
  end
end
