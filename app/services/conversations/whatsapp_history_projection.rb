class Conversations::WhatsappHistoryProjection
  CONFIG_NAME = 'NODO_WHATSAPP_HISTORY_PROJECTION'.freeze
  IDENTITY_FIELDS = %w[account_id inbox_id conversation_id contact_id].freeze
  ATTACHMENT_TYPES = %i[audio image video file].freeze

  def self.configuration
    settings = InstallationConfig.find_by(name: CONFIG_NAME, locked: true)&.value
    return unless settings.is_a?(Hash) && settings['after'].is_a?(String) && valid_viewers?(settings['user_ids'])
    return unless valid_mapping?(settings['source'], settings['destination'])

    settings.merge('after' => Time.iso8601(settings['after']))
  rescue ArgumentError
    nil
  end

  def self.valid_mapping?(source, destination)
    valid_identity?(source) && valid_identity?(destination) && source['account_id'] != destination['account_id']
  end

  def self.valid_identity?(identity)
    identity.is_a?(Hash) && IDENTITY_FIELDS.all? { |key| identity[key].is_a?(Integer) && identity[key].positive? }
  end

  def self.valid_viewers?(user_ids)
    user_ids.is_a?(Array) && user_ids.size == 2 && user_ids.uniq.size == 2 && user_ids.all? { |id| id.is_a?(Integer) && id.positive? }
  end

  def self.for_preview(user)
    new(user: user, configuration: preview_configuration)
  end

  def self.preview_configuration
    Rails.cache.fetch("#{CONFIG_NAME}:preview", expires_in: 30.seconds) { configuration }
  end

  def self.clear_preview
    Rails.cache.delete("#{CONFIG_NAME}:preview")
  end

  def initialize(user:, configuration: self.class.configuration)
    @user = user
    @configuration = configuration
  end

  def available_for?(conversation)
    return false unless @configuration && @user.is_a?(User) && @configuration.fetch('user_ids').include?(@user.id)

    @configuration.fetch('destination').slice(*IDENTITY_FIELDS) == {
      'account_id' => conversation.account_id,
      'inbox_id' => conversation.inbox_id,
      'conversation_id' => conversation.id,
      'contact_id' => conversation.contact_id
    }
  end

  def messages
    source = source_conversation
    scope = source.messages.where(account_id: source.account_id, inbox_id: source.inbox_id, private: false, message_type: [:incoming, :outgoing])
                  .where(Message.arel_table[:created_at].gt(@configuration.fetch('after')))
    verify_provider_time = @configuration['reopened_from_provider'] == true ||
                           Conversations::WhatsappHistoryLifecycle.source_contact_inbox_id(@configuration)
    return scope unless verify_provider_time

    messages_since_provider_cutoff(scope)
  end

  def source_conversation
    @source_conversation ||= mapped_conversation('source').tap do |source|
      raise ActiveRecord::RecordNotFound unless source.inbox&.whatsapp? && source.inbox.channel&.provider == 'whatsapp_cloud'
    end
  end

  def destination_conversation
    mapped_conversation('destination')
  end

  def attachments
    Attachment.where(account_id: @configuration.fetch('source').fetch('account_id'), file_type: ATTACHMENT_TYPES)
              .joins(:file_attachment).includes(file_attachment: :blob)
  end

  private

  def messages_since_provider_cutoff(scope)
    table = Message.arel_table
    key = Arel::Nodes.build_quoted(Conversations::WhatsappHistoryLifecycle::PROVIDER_TIME_KEY)
    provider_time = Arel::Nodes::InfixOperation.new('->>', table[:additional_attributes], key)
    unmarked = provider_time.eq(nil)
    native_reply = unmarked.and(native_reply_condition(table))
    visible = provider_time.gt(@configuration.fetch('after').utc.iso8601(6)).or(native_reply)
    legacy = current_legacy_message_ids
    visible = visible.or(unmarked.and(table[:id].in(legacy))) if legacy.present?
    scope.where(visible)
  end

  def native_reply_condition(table)
    external_echo = Arel::Nodes::InfixOperation.new('->>', table[:content_attributes], Arel::Nodes.build_quoted('external_echo'))
    table[:message_type].eq(Message.message_types[:outgoing]).and(external_echo.eq(nil))
  end

  def current_legacy_message_ids
    return if @configuration['reopened_from_provider'] == true

    ids = @configuration.dig(Conversations::WhatsappHistoryLifecycle::OPTION_KEY, 'legacy_message_ids')
    return unless ids.is_a?(Array) && ids.size <= 25

    ids.select { |id| id.is_a?(Integer) && id.positive? }
  end

  def mapped_conversation(key)
    identity = @configuration&.fetch(key)
    raise ActiveRecord::RecordNotFound unless identity

    Conversation.find_by!(id: identity.fetch('conversation_id'), account_id: identity.fetch('account_id'),
                          inbox_id: identity.fetch('inbox_id'), contact_id: identity.fetch('contact_id'))
  end
end
