ENV["RAILS_ENV"] ||= "test"
# Redis of their own (database 15): the development Redis holds the running sync's status, the Deere lock and Sidekiq's
# queue, which a test must never touch.
ENV["REDIS_URL"] = "redis://localhost:6379/15"
require_relative "../config/environment"
require "rails/test_help"

# Tests run only on this machine, on their own empty database (order_tracker_test): nothing in them may reach Deere,
# JDSN, the Deere shop, the VPN or any other outside service. Any attempt fails the test at once.
module NoOutsideCalls
  class Blocked < StandardError; end

  module NoBrowser
    def for(*)
      raise NoOutsideCalls::Blocked, "a test tried to open a browser (Deere / JDSN / shop)"
    end
  end

  module NoHttp
    LOCAL = %w[localhost 127.0.0.1 ::1].freeze

    def start(*)
      raise NoOutsideCalls::Blocked, "a test tried to reach #{address}" unless LOCAL.include?(address.to_s)

      super
    end
  end

  # Sidekiq's queue is the development one (the local Sidekiq would run the job on the development database).
  module NoSidekiq
    def push(*)
      raise NoOutsideCalls::Blocked, "a test tried to queue a job in Sidekiq"
    end
  end
end
Selenium::WebDriver.singleton_class.prepend(NoOutsideCalls::NoBrowser)
Sidekiq::Client.prepend(NoOutsideCalls::NoSidekiq)
Net::HTTP.prepend(NoOutsideCalls::NoHttp)
VpnSplitRouter.define_singleton_method(:with_vpn) { |*| raise NoOutsideCalls::Blocked, "a test tried to start the VPN" }

ActionMailer::Base.delivery_method = :test

module ActiveSupport
  class TestCase
    include ActiveJob::TestHelper
    include ActionMailer::TestHelper

    # Each test starts with the tests' own Redis empty (database 15 only: the sync status, the lock, the comment run).
    setup do
      raise "tests must use Redis database 15" unless AppConfig.redis_url.end_with?("/15")

      REDIS_POOL.with(&:flushdb)
      ActionMailer::Base.deliveries.clear
    end

    # Small builders for the RFQ tests.
    def make_rfq(number: "700001", entity: "inc", due: Date.new(2027, 1, 20), **attrs)
      Rfq.create!(entity: entity, rfq_number: number, due_date: due, open: true, part_numbers: [], **attrs)
    end

    def make_line(rfq, quote: "4000001", part: "JXN182059", **attrs)
      rfq.lines.create!(quote_number: quote, part_number: part, description: "SWEEP", drawing_status: "found", listed: true, **attrs)
    end

    def attach_pdf(record, name, filename:, body: "%PDF-1.4 test")
      record.public_send(name).attach(io: StringIO.new(body), filename: filename, content_type: "application/pdf")
    end

    def make_drawing(line, filename: "jxn182059_A.pdf", sanitised: nil, **attrs)
      drawing = line.drawings.create!(filename: filename, checksum: "c1", byte_size: 10, downloaded_at: 2.days.ago, **attrs)
      attach_pdf(drawing, :file, filename: filename)
      if sanitised
        attach_pdf(drawing, :sanitised_file, filename: sanitised, body: "%PDF-1.4 clean")
        drawing.update!(sanitise_status: "ready", sanitised_filename: sanitised, sanitised_at: 1.day.ago)
      end
      drawing
    end

    def make_user(email: "tester@example.invalid")
      User.create!(name: "Tester", email: email, role: "admin", password: "Long-enough-pass-123", must_change_password: false,
                   active: true, rfq_access: true)
    end

    def make_product(part, sash_part, **attrs)
      Product.new(part_number: part, sash_part: sash_part, source: "manual", **attrs).tap { |p| p.save!(validate: false) }
    end
  end
end
