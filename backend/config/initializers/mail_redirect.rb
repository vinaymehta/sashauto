# Local copy safety: the development database is a copy of the server's, so its users, vendors and alert lists hold real
# addresses. When MAIL_REDIRECT_TO is set (development and test only, never production), every email goes to that one
# address instead: To, Cc and Bcc are replaced, and the subject starts with the addresses it was meant for.
if !Rails.env.production? && (redirect_to = ENV["MAIL_REDIRECT_TO"].to_s.strip).present?
  module MailRedirect
    def self.delivering_email(message)
      meant_for = [ message.to, message.cc, message.bcc ].flatten.compact.uniq
      message.to = ENV.fetch("MAIL_REDIRECT_TO").strip
      message.cc = nil
      message.bcc = nil
      message.subject = "[local, meant for: #{meant_for.join(', ').presence || 'nobody'}] #{message.subject}"
    end
  end

  ActiveSupport.on_load(:action_mailer) { register_interceptor(MailRedirect) }
  Rails.logger&.info("MailRedirect: every email goes to #{redirect_to}")
end
