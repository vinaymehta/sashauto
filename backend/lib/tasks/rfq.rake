# RFQ access (the RFQs page): only the people the SOP names, admins included only when given it. The first ones are
# given it here; in the app only the access managers (User::ACCESS_MANAGER_EMAILS) see and tick it in Users → Permissions.
#
#   bin/rails "rfq:grant[sajal@example.com,neeraj@example.com]"
#   bin/rails "rfq:revoke[someone@example.com]"
#   bin/rails rfq:list
namespace :rfq do
  desc "Give RFQ access to users (emails)"
  task :grant, [ :emails ] => :environment do |_, args|
    change_rfq_access(args.to_a, true)
  end

  desc "Take RFQ access from users (emails)"
  task :revoke, [ :emails ] => :environment do |_, args|
    change_rfq_access(args.to_a, false)
  end

  desc "List the users with RFQ access"
  task list: :environment do
    users = User.where(rfq_access: true, deleted_at: nil).order(:name)
    puts users.any? ? users.map { |u| "#{u.name} <#{u.email}> #{u.role}#{u.active ? '' : ' (inactive)'}" } : "Nobody has RFQ access."
  end

  def change_rfq_access(emails, value)
    abort "Give the users' emails, e.g. bin/rails \"rfq:grant[name@example.com]\"" if emails.empty?

    emails.map { |e| e.to_s.strip.downcase }.reject(&:empty?).each do |email|
      user = User.find_by(email: email, deleted_at: nil)
      next puts("#{email}: no such user") unless user

      user.update_columns(rfq_access: value, updated_at: Time.current)
      AuditLog.record(value ? "user.rfq_access_granted" : "user.rfq_access_revoked", subject: user, email: user.email, source: "rake")
      puts "#{user.name} <#{email}>: RFQ access #{value ? 'given' : 'taken away'}"
    end
  end
end
