require 'stringio'

abort 'Expected an empty canary database' unless ActiveRecord::Base.connection_db_config.database == 'nodo_reply_image_canary' && !Account.exists?

source_account = Account.create!(id: 611, name: 'Synthetic source', locale: :es)
destination_account = Account.create!(id: 827, name: 'Synthetic destination', locale: :es)
cloud = Channel::Whatsapp.new(account: source_account, phone_number: '+15555550115', provider: 'whatsapp_cloud',
                              provider_config: { 'source' => 'embedded_signup', 'api_key' => 'synthetic-only', 'app_secret' => 'canary-incoming-only',
                                                 'phone_number_id' => '71321', 'business_account_id' => '81217' })
cloud.define_singleton_method(:sync_templates) { nil }
cloud.define_singleton_method(:validate_provider_config) { nil }
cloud.save!
# Reproduce the existing manual channel paired with an installation-wide Meta key.
cloud.update_columns(provider_config: cloud.provider_config.except('source', 'app_secret'))
global_whatsapp = InstallationConfig.find_or_initialize_by(name: 'WHATSAPP_APP_SECRET')
global_whatsapp.value = 'canary-incoming-only'
global_whatsapp.save!
GlobalConfig.clear_cache
abort 'Expected manual channel with global HMAC' unless cloud.reload.app_secret_pending? &&
                                                        GlobalConfigService.load('WHATSAPP_APP_SECRET', nil) == 'canary-incoming-only'
source_inbox = Inbox.create!(id: 670, account: source_account, channel: cloud, name: 'Synthetic Cloud')
destination_inbox = Inbox.create!(id: 921, account: destination_account, channel: Channel::Api.create!(account: destination_account),
                                  name: 'Synthetic archive')

actors = { writer: 3201, reader: 3202, outsider: 3203 }
actors.each do |role, id|
  user = User.new(id: id, name: "Canary #{role}", email: "canary-#{role}@example.test", password: 'LocalFixtureReply58!')
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: destination_account, user: user, role: :administrator)
  InboxMember.create!(inbox: destination_inbox, user: user)
  AccountUser.create!(account: source_account, user: user, role: :administrator) if role == :writer
end

def conversation(account, inbox, id:, display_id:, address:)
  contact = Contact.create!(account: account, name: 'Synthetic person', phone_number: '+15555550123')
  link = ContactInbox.create!(contact: contact, inbox: inbox, source_id: address)
  Conversation.create!(id: id, account: account, inbox: inbox, contact: contact, contact_inbox: link, status: :open).tap do |row|
    row.update_columns(display_id: display_id)
  end
end

source = conversation(source_account, source_inbox, id: 45_007, display_id: 73, address: '15555550123')
destination = conversation(destination_account, destination_inbox, id: 72_009, display_id: 17, address: 'synthetic-local')
cutoff = Time.current - 3.days

def message_row(chat, created_at, content, source_id, message_type: :incoming, private_note: false)
  { account_id: chat.account_id, inbox_id: chat.inbox_id, conversation_id: chat.id, sender_type: 'Contact', sender_id: chat.contact_id,
    created_at: created_at, updated_at: created_at, content: content, message_type: message_type, private: private_note, source_id: source_id }
end

local = (1..222).map do |number|
  message_row(destination, cutoff - 1.hour + number.seconds, "Synthetic local #{number}", "local.#{number}")
end
cloud_rows = (1..46).map do |number|
  message_row(source, 1.hour.ago + number.seconds, "Synthetic WhatsApp #{number}", "wamid.canary.incoming.#{number}")
end
cloud_rows << message_row(source, cutoff, 'Synthetic cutoff exclusion', 'wamid.canary.cutoff')
cloud_rows << message_row(source, 30.minutes.ago, 'Synthetic private exclusion', 'wamid.canary.private', message_type: :outgoing, private_note: true)
Message.insert_all!(local + cloud_rows)

wave = 'RIFF'.b + [1636].pack('V') + 'WAVEfmt '.b + [16, 1, 1, 8000, 16000, 2, 16].pack('VvvVVvv') + 'data'.b + [1600].pack('V') + ("\0" * 1600)
message = source.messages.find_by!(source_id: 'wamid.canary.incoming.46')
attachment = message.attachments.build(account: source_account, file_type: :audio)
attachment.file.attach(io: StringIO.new(wave), filename: 'synthetic.wav', content_type: 'audio/wav')
attachment.save!

CustomFilter.create!(id: 57, account: destination_account, user_id: 3201, name: 'Synthetic saved view', filter_type: :conversation,
                     query: { payload: [{ attribute_key: 'status', filter_operator: 'equal_to', values: ['open'] }] })
settings = { 'source' => { 'account_id' => 611, 'inbox_id' => 670, 'conversation_id' => 45_007, 'contact_id' => source.contact_id },
             'destination' => { 'account_id' => 827, 'inbox_id' => 921, 'conversation_id' => 72_009, 'contact_id' => destination.contact_id },
             'user_ids' => [3201, 3202], 'after' => cutoff.iso8601(6),
             'reopen_on_incoming' => { 'source_contact_inbox_id' => source.contact_inbox_id,
                                       'legacy_message_ids' => source.messages.where(source_id: %w[wamid.canary.incoming.45 wamid.canary.incoming.46]).reorder(:id).pluck(:id) } }
# The manual recovery marker also exists on installations that opt in after a repair.
settings['nodo_relink_v1'] = { 'active' => true, 'destination' => settings.fetch('destination').dup }
InstallationConfig.create!(name: 'NODO_WHATSAPP_HISTORY_PROJECTION', locked: true, value: settings)
abort 'Expected temporal and membership fixture' unless source.reload.can_reply? && source_account.users.pluck(:id) == [3201]
abort 'Expected isolated Redis' unless ENV['REDIS_URL'] == 'redis://redis:6379'
Redis::Alfred.delete(Redis::Alfred::CHATWOOT_INSTALLATION_ONBOARDING)
abort 'Synthetic installation is still in onboarding' if Redis::Alfred.get(Redis::Alfred::CHATWOOT_INSTALLATION_ONBOARDING)
puts 'Synthetic archive, three roles and audio ready'
