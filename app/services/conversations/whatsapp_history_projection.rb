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
    settings = Rails.cache.fetch("#{CONFIG_NAME}:preview", expires_in: 30.seconds) { configuration }
    new(user: user, configuration: settings)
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
    source = @configuration.fetch('source')
    conversation = Conversation.find_by!(
      id: source.fetch('conversation_id'), account_id: source.fetch('account_id'),
      inbox_id: source.fetch('inbox_id'), contact_id: source.fetch('contact_id')
    )
    raise ActiveRecord::RecordNotFound unless conversation.inbox.whatsapp? && conversation.inbox.channel.provider == 'whatsapp_cloud'

    conversation.messages.where(account_id: conversation.account_id, inbox_id: conversation.inbox_id, private: false,
                                message_type: [:incoming, :outgoing])
                .where(Message.arel_table[:created_at].gt(@configuration.fetch('after')))
  end

  def attachments
    Attachment.where(account_id: @configuration.fetch('source').fetch('account_id'), file_type: ATTACHMENT_TYPES)
              .joins(:file_attachment).includes(file_attachment: :blob)
  end
end
