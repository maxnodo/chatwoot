class Conversations::WhatsappHistoryLifecycle
  class DeletionInProgress < StandardError; end

  Projection = Conversations::WhatsappHistoryProjection
  PROVIDER_TIME_KEY = 'nodo_whatsapp_provider_time'.freeze
  OPTION_KEY = 'reopen_on_incoming'.freeze
  PENDING_KEY = 'reopen_after_deletion'.freeze
  ACTIVITY_EVENT = 'conversation.whatsapp_history_activity'.freeze

  def self.provider_timestamp(value)
    return unless value.is_a?(String) && value.match?(/\A[1-9]\d{0,9}\z/)

    Time.at(value.to_i).utc
  end

  def self.source_matches?(settings, conversation)
    contact_inbox_id = source_contact_inbox_id(settings)
    return false unless contact_inbox_id && conversation

    settings['source'] == identity(conversation) && conversation.contact_inbox_id == contact_inbox_id
  end

  def self.source_contact_inbox_id(settings)
    option = settings&.[](OPTION_KEY)
    return unless option.is_a?(Hash)

    id = option['source_contact_inbox_id']
    id if id.is_a?(Integer) && id.positive?
  end

  def self.identity(conversation)
    conversation.slice(:account_id, :inbox_id, :contact_id).merge('conversation_id' => conversation.id)
  end

  def self.for_deletion(contact)
    preview = Projection.preview_configuration
    return unless source_contact_inbox_id(preview) && preview.dig('destination', 'account_id') == contact.account_id

    locked_instance&.for_contact(contact)
  end

  def self.locked_instance
    config = InstallationConfig.where(name: Projection::CONFIG_NAME, locked: true).lock.take
    settings = config&.value
    return unless settings.is_a?(Hash) && source_contact_inbox_id(settings) &&
                  Projection.valid_mapping?(settings['source'], settings['destination']) && Projection.valid_viewers?(settings['user_ids'])

    new(config, settings)
  end

  def self.record_incoming(message_id)
    message = Message.incoming.find_by(id: message_id, private: false)
    return unless message && message.source_id.to_s.start_with?('wamid.')

    activity_at = inbound_provider_time(message.additional_attributes)
    return unless activity_at

    updated = Conversation.transaction do
      locked_instance&.record_activity(message, activity_at)
    end
    return unless updated

    destination, readers, binding_changed = updated
    notify(destination, readers, binding_changed: binding_changed)
  end

  def self.inbound_provider_time(attributes)
    return unless attributes.is_a?(Hash) && attributes[PROVIDER_TIME_KEY].present?

    Time.iso8601(attributes[PROVIDER_TIME_KEY])
  rescue ArgumentError, TypeError
    nil
  end

  def self.notify(destination, readers, binding_changed:)
    Projection.clear_preview if binding_changed
    tokens = readers.map(&:pubsub_token)
    ActionCableBroadcastJob.perform_later(tokens, ACTIVITY_EVENT, { id: destination.display_id, account_id: destination.account_id })
  end

  def initialize(config, settings)
    @config = config
    @settings = settings
  end

  def for_contact(contact)
    destination = @settings.fetch('destination')
    self if destination.values_at('account_id', 'contact_id') == contact.values_at(:account_id, :id)
  end

  def record_deletion
    save!(@settings.merge(PENDING_KEY => { 'after' => Time.current.utc.iso8601(6) }))
  end

  def record_activity(message, activity_at)
    return unless valid_source?(message)
    return unless within_scope?(message, activity_at, @settings['after'])

    pending = @settings[PENDING_KEY]
    return advance_destination(activity_at) unless pending
    return unless pending.is_a?(Hash) && within_scope?(message, activity_at, pending['after'])

    reopen_destination(message, pending.fetch('after'), activity_at)
  end

  private

  def within_scope?(message, activity_at, cutoff)
    return false unless cutoff.is_a?(String)

    boundary = Time.iso8601(cutoff)
    activity_at > boundary && message.created_at > boundary
  end

  def reopen_destination(message, cutoff, activity_at)
    builder = Conversations::WhatsappHistoryDestinationBuilder.new(destination: @settings.fetch('destination'), sender: message.sender,
                                                                   cutoff: Time.iso8601(cutoff), activity_at: activity_at)
    inbox = builder.inbox
    return unless inbox

    readers = authorized_readers(Conversation.new(account: inbox.account, inbox: inbox))
    return if readers.empty?

    destination = build_destination(builder)
    return unless destination

    save!(@settings.except(PENDING_KEY).merge('destination' => self.class.identity(destination), 'after' => cutoff, 'reopened_from_provider' => true))
    [destination, readers, true]
  end

  def build_destination(builder)
    Conversation.transaction(requires_new: true) do
      replacement = builder.perform
      raise ActiveRecord::Rollback unless replacement

      replacement
    end
  end

  def advance_destination(activity_at)
    identity = @settings.fetch('destination')
    destination = Conversation.lock.find_by(id: identity.fetch('conversation_id'), **identity.except('conversation_id'))
    return unless valid_destination?(destination)

    updates = {}
    updates[:last_activity_at] = activity_at if destination.last_activity_at < activity_at
    updates[:last_message_at] = activity_at if destination.last_message_at.nil? || destination.last_message_at < activity_at
    return if updates.empty?

    readers = authorized_readers(destination)
    return if readers.empty?

    destination.update_columns(updates.merge(updated_at: Time.current)) # rubocop:disable Rails/SkipsModelValidations
    [destination, readers]
  end

  def valid_destination?(destination)
    destination&.account&.active? && matching_channel?(destination, Channel::Api) && valid_contact_link?(destination)
  end

  def valid_source?(message)
    source = message.conversation
    return false unless self.class.source_matches?(@settings, source) && source.account.active?
    return false unless matching_channel?(source, Channel::Whatsapp) && source.inbox.channel.provider == 'whatsapp_cloud'

    valid_contact_link?(source) &&
      message.values_at(:account_id, :inbox_id, :sender_type, :sender_id) == [source.account_id, source.inbox_id, 'Contact', source.contact_id]
  end

  def matching_channel?(conversation, type)
    inbox = conversation.inbox
    channel = inbox&.channel
    channel.is_a?(type) && inbox.account_id == conversation.account_id && channel.account_id == conversation.account_id
  end

  def valid_contact_link?(conversation)
    contact = conversation.contact
    link = conversation.contact_inbox
    contact&.account_id == conversation.account_id && !contact.blocked? &&
      link&.values_at(:contact_id, :inbox_id) == conversation.values_at(:contact_id, :inbox_id)
  end

  def authorized_readers(destination)
    account = destination.account
    memberships = account.account_users.where(user_id: @settings.fetch('user_ids')).includes(:user)
    memberships.filter_map do |membership|
      user = membership.user
      user if ConversationPolicy.new({ user: user, account: account, account_user: membership }, destination).show?
    end
  end

  def save!(settings)
    @config.value = settings
    @config.update_columns(serialized_value: @config.serialized_value, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end
end
