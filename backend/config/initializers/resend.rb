# Resend API delivery (ActionMailer delivery method :resend), the only way emails are sent.
# The API key: Admin Settings → Email first, else RESEND_API_KEY in .env (AppConfig.resend_api_key). It is set again
# before every email (ResendKey), so a key changed in Admin Settings is used without a restart. In development without a
# key in .env, emails go to tmp/mails.
Resend.api_key = ENV["RESEND_API_KEY"].presence

module ResendKey
  def self.delivering_email(_message)
    key = AppConfig.resend_api_key
    Resend.api_key = key if key
  end
end

ActiveSupport.on_load(:action_mailer) { register_interceptor(ResendKey) }
