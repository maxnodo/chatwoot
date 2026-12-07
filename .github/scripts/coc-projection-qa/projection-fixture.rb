require 'digest'
require 'json'
require 'stringio'
require 'time'

database = ActiveRecord::Base.connection_db_config.database
abort 'Expected isolated projection database' unless database.start_with?('coc_dec07_hist2_') || database == 'chatwoot_image_canary'
cutoff = Time.iso8601('2024-06-15T10:15:30.123456Z')
label = 'HIST2'

def create_user(id:, account:, inbox:, name:, email:, role: :agent)
  user = User.new(id: id, name: name, email: email, password: 'LocalFixtures3!',
                  ui_settings: { 'is_contact_sidebar_open' => true })
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: account, user: user, role: role)
  InboxMember.create!(inbox: inbox, user: user)
  user
end

def seed_row(thread, time, content, source_id:, type: :incoming, private_note: false, sender: thread.contact)
  {
    account_id: thread.account_id, inbox_id: thread.inbox_id, conversation_id: thread.id,
    sender_type: sender&.class&.name, sender_id: sender&.id, created_at: time, updated_at: time,
    content: content, processed_message_content: content, source_id: source_id, message_type: type, private: private_note
  }
end

def attach_wave(message, filename, amplitude)
  samples = Array.new(800, amplitude).pack('s<*')
  wave = 'RIFF'.b + [36 + samples.bytesize].pack('V') + 'WAVEfmt '.b +
         [16, 1, 1, 8000, 16000, 2, 16].pack('VvvVVvv') + 'data'.b + [samples.bytesize].pack('V') + samples
  attached = message.attachments.build(account: message.account, file_type: :audio)
  attached.file.attach(io: StringIO.new(wave), filename: filename, content_type: 'audio/wav')
  attached.save!
  [attached.id, Digest::SHA256.hexdigest(wave), wave.bytesize]
end

if ENV['HIST2_PROJECTION_FUTURE'] == '1'
  source = Conversation.find_by!(id: 7101, account_id: 71, inbox_id: 701)
  abort 'Future fixture already inserted' if source.messages.exists?(source_id: 'wamid.HIST2-projection-future')
  row = seed_row(source, cutoff + 1.hour, "#{label} Archivo futuro", source_id: 'wamid.HIST2-projection-future')
  added = Message.insert_all!([row], returning: %w[id]).rows.dig(0, 0)
  puts "HIST2_FUTURE=#{added}"
  exit
end

abort 'Projection fixture expects an empty database' unless Account.none? && User.none? && Message.none?
source_account = Account.create!(id: 71, name: 'COC Historial origen sintético', locale: :es)
target_account = Account.create!(id: 82, name: 'COC Historial destino sintético', locale: :es)
target_account.enable_features!(:crm)

cloud = Channel::Whatsapp.new(account: source_account, phone_number: '+12025550131', provider: 'whatsapp_cloud',
                              provider_config: { 'source' => 'embedded_signup', 'api_key' => 'fixture-only',
                                                 'phone_number_id' => '11', 'business_account_id' => '12' })
cloud.define_singleton_method(:sync_templates) { nil }
cloud.define_singleton_method(:validate_provider_config) { nil }
cloud.save!
source_inbox = Inbox.create!(id: 701, account: source_account, channel: cloud, name: 'HIST2 origen Cloud')
primary_api = Channel::Api.create!(account: target_account)
other_api = Channel::Api.create!(account: target_account)
target_inbox = Inbox.create!(id: 802, account: target_account, channel: primary_api, name: 'HIST2 WhatsApp actual')
other_inbox = Inbox.create!(id: 803, account: target_account, channel: other_api, name: 'HIST2 otra bandeja')

agent_one = create_user(id: 731, account: target_account, inbox: target_inbox, name: 'Historial una',
                        email: 'hist2.allowed-one@example.test')
agent_two = create_user(id: 742, account: target_account, inbox: target_inbox, name: 'Historial dos',
                        email: 'hist2.allowed-two@example.test')
third = create_user(id: 50, account: target_account, inbox: target_inbox, name: 'Historial sin permiso adicional',
                     email: 'hist2.other-agent@example.test', role: :administrator)
source_user = create_user(id: 60, account: source_account, inbox: source_inbox, name: 'Origen sintético',
                           email: 'hist2.source-agent@example.test')
raise 'Fixture agents unexpectedly have source access' if source_account.users.where(id: [agent_one.id, agent_two.id]).exists?
InboxMember.create!(inbox: other_inbox, user: agent_one)

source_contact = Contact.create!(id: 551, account: source_account, name: 'HIST2 teléfono origen',
                                 email: 'hist2.source.contact@example.test', phone_number: '+12025550132')
target_contact = Contact.create!(id: 552, account: target_account, name: 'HIST2 teléfono destino',
                                 email: 'hist2.target.contact@example.test', phone_number: '+12025550132')
source_contact_inbox = ContactInbox.create!(contact: source_contact, inbox: source_inbox, source_id: '12025550132')
target_contact_inbox = ContactInbox.create!(contact: target_contact, inbox: target_inbox, source_id: 'hist2-destination')
other_target_link = ContactInbox.create!(contact: target_contact, inbox: other_inbox, source_id: 'hist2-other-inbox')

source = Conversation.create!(id: 7101, account: source_account, inbox: source_inbox, contact: source_contact,
                              contact_inbox: source_contact_inbox, status: :open, created_at: cutoff - 2.days, assignee: source_user)
source.update_columns(display_id: 87)
wrong_source = Conversation.create!(id: 7102, account: source_account, inbox: source_inbox, contact: source_contact,
                                    contact_inbox: source_contact_inbox, status: :open, created_at: cutoff + 3.hours)
target = Conversation.create!(id: 8201, account: target_account, inbox: target_inbox, contact: target_contact,
                              contact_inbox: target_contact_inbox, status: :open, assignee: agent_one, created_at: cutoff - 2.days)
other_thread = Conversation.create!(id: 8202, account: target_account, inbox: target_inbox, contact: target_contact,
                                    contact_inbox: target_contact_inbox, status: :open)
other_inbox_thread = Conversation.create!(id: 8203, account: target_account, inbox: other_inbox, contact: target_contact,
                                          contact_inbox: other_target_link, status: :open)
abort 'Expected destination display ID 1' unless target.reload.display_id == 1
target.update_columns(agent_last_seen_at: 5.minutes.ago, assignee_last_seen_at: 5.minutes.ago, last_activity_at: cutoff - 1.minute)

local_rows = (1..222).map do |number|
  seed_row(target, cutoff - 1.hour + number.seconds, format('HIST2 Local %03d', number), source_id: "wamid.HIST2-local-#{number}")
end
local_ids = Message.insert_all!(local_rows, returning: %w[id]).rows.flatten
historical_rows = [
  seed_row(source, cutoff - Rational(1, 1_000_000), "#{label} Antes del corte", source_id: 'wamid.HIST2-before-cutoff'),
  seed_row(source, cutoff, "#{label} Igual al corte", source_id: 'wamid.HIST2-at-cutoff'),
  seed_row(source, cutoff + 5.seconds, "#{label} Nota privada", source_id: 'wamid.HIST2-private',
           type: :outgoing, private_note: true, sender: source_user),
  seed_row(source, cutoff + 10.seconds, "#{label} Actividad", source_id: nil, type: :activity, sender: nil),
  seed_row(wrong_source, cutoff + 11.seconds, "#{label} Otro hilo origen", source_id: 'wamid.HIST2-wrong-thread')
]
historical_rows.concat((1..46).map do |number|
  time = number == 1 ? cutoff + Rational(1, 1_000_000) : cutoff + number.seconds
  type = number.even? ? :outgoing : :incoming
  seed_row(source, time, format('HIST2 Archivo %02d', number), source_id: "wamid.HIST2-projection-#{number}",
           type: type, sender: (type == :outgoing ? source_user : source_contact))
end)
by_content = Message.insert_all!(historical_rows, returning: %w[id content]).rows.to_h { |id, content| [content, id] }
public_ids = (1..46).map { |number| by_content.fetch(format('HIST2 Archivo %02d', number)) }
public_audio_id, digest, bytes = attach_wave(Message.find(public_ids.fetch(45)), 'hist2-permitido.wav', 0)
private_audio_id = attach_wave(Message.find(by_content.fetch("#{label} Nota privada")), 'hist2-privado.wav', 1).first
outside_audio_id = attach_wave(Message.find(by_content.fetch("#{label} Otro hilo origen")), 'hist2-otro-hilo.wav', 2).first
before_audio_id = attach_wave(Message.find(by_content.fetch("#{label} Antes del corte")), 'hist2-antes.wav', 3).first

view = target_account.custom_filters.create!(
  id: 813, user: agent_one, name: 'HIST2 proyección guardada', filter_type: :conversation,
  query: { payload: [{ attribute_key: 'status', filter_operator: 'equal_to', values: ['open'] }] }
)
if ENV['HIST2_CONFIG_KEY'].present? && ENV['HIST2_CONFIG_VALUE'].present?
  configuration = InstallationConfig.find_or_initialize_by(name: ENV.fetch('HIST2_CONFIG_KEY'))
  configuration.assign_attributes(locked: true, value: JSON.parse(ENV.fetch('HIST2_CONFIG_VALUE')))
  configuration.save!
end
puts "HIST2_PROJECTION_FIXTURE=#{{
  target_account: target_account.id, target_inbox: target_inbox.id, target_pk: target.id, target_display_id: target.display_id,
  wrong_thread: other_thread.display_id, wrong_inbox_thread: other_inbox_thread.display_id, view: view.id,
  source_account: source_account.id, source_inbox: source_inbox.id, source_pk: source.id, source_display_id: source.display_id,
  agents: [agent_one.id, agent_two.id], third: third.id, cutoff: cutoff.iso8601(6),
  public_ids: public_ids, local_ids: local_ids, audio: { allowed: public_audio_id, private: private_audio_id,
    wrong_source: outside_audio_id, before_cutoff: before_audio_id, digest: digest, bytes: bytes }
}.to_json}"
