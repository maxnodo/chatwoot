class Conversations::WhatsappHistoryReply
  ATTRIBUTE = 'nodo_whatsapp_history_reply'.freeze
  CONVERSATION_KEYS = %i[id account_id inbox_id contact_id].freeze
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i
  MESSAGE_LENGTH_LIMIT = 4_096
  ATTEMPT_CONFIRMATION_TIMEOUT = 2.minutes

  class InvalidIntent < StandardError; end
  class IntentConflict < StandardError; end
  class OutsideWindow < StandardError; end

  def self.projected?(message)
    attributes = message.additional_attributes
    attributes.is_a?(Hash) && attributes.key?(ATTRIBUTE)
  end

  def self.marker(message)
    return unless projected?(message)

    marker = message.additional_attributes[ATTRIBUTE]
    marker if marker.is_a?(Hash) && UUID.match?(marker['request_id'].to_s) && marker['binding'].is_a?(String)
  end

  def self.state(message)
    marker = marker(message)
    return 'failed' unless marker
    return 'failed' if message.failed? && !marker['unconfirmed']
    return 'accepted' if message.source_id.present?
    return 'unconfirmed' if marker['unconfirmed'] || attempt_expired?(marker['attempted_at'])

    'queued'
  end

  def self.attempt_expired?(attempted_at)
    attempted_at.is_a?(Integer) && attempted_at <= ATTEMPT_CONFIRMATION_TIMEOUT.ago.to_i
  end

  def initialize(user:, destination:, projection:)
    @user = user
    @destination = destination
    @projection = projection
  end

  def authorized?
    @projection.available_for?(@destination) && can_access?(@destination) && can_access?(source)
  end

  def can_send?
    intact_source? && contact_available?(source) && contact_available?(@destination) && source.can_reply?
  end

  def resume_assistant!
    return unless authorized?

    source.with_lock do
      next unless source.open? && source.inbox.respond_to?(:captain_assistant) && source.inbox.captain_assistant.present?
      next if source.assignee_id.present? && source.assignee_id != @user.id

      source.update!(status: :pending, assignee: nil)
    end
  rescue ActiveRecord::RecordNotFound
    # The source can disappear independently of the destination.
    nil
  end

  def submit!(request_id, content)
    raise Pundit::NotAuthorizedError unless authorized?
    raise InvalidIntent unless valid_intent?(request_id, content)

    authorized_binding = checked_binding
    source.with_lock do
      raise OutsideWindow unless checked_binding == authorized_binding

      record_reply(request_id.downcase, content, authorized_binding)
    end
  end

  def original_message?(message)
    message.account_id == source.account_id && message.inbox_id == source.inbox_id && message.conversation_id == source.id &&
      message.additional_attributes.dig(ATTRIBUTE, 'binding') == binding
  end

  private

  def source
    @projection.source_conversation
  end

  def can_access?(conversation)
    account = conversation.account
    membership = account.account_users.find_by(user_id: @user.id)
    return false unless account.active? && membership

    ConversationPolicy.new({ user: @user, account: account, account_user: membership }, conversation).show?
  end

  def intact_source?
    contact_inbox = source.contact_inbox
    contact_inbox&.source_id.present? && contact_inbox.values_at(:inbox_id, :contact_id) == source.values_at(:inbox_id, :contact_id) &&
      source_inbox_valid?
  end

  def source_inbox_valid?
    inbox = source.inbox
    channel = inbox&.channel
    channel.is_a?(Channel::Whatsapp) && channel.provider == 'whatsapp_cloud' &&
      inbox.account_id == source.account_id && channel.account_id == source.account_id
  end

  def checked_binding
    raise OutsideWindow unless intact_source?

    binding
  end

  def contact_available?(conversation)
    contact = conversation.contact
    contact&.account_id == conversation.account_id && !contact.blocked?
  end

  def valid_intent?(request_id, content)
    request_id.is_a?(String) && UUID.match?(request_id) && content.is_a?(String) && content.present? && content.length <= MESSAGE_LENGTH_LIMIT
  end

  def record_reply(request_id, content, authorized_binding)
    existing = existing_reply(request_id)
    if existing
      raise IntentConflict unless existing.content == content && existing.additional_attributes.dig(ATTRIBUTE, 'binding') == authorized_binding

      return existing
    end

    raise OutsideWindow unless can_send?

    marker = { request_id: request_id, binding: authorized_binding }
    source.messages.create!(account_id: source.account_id, inbox_id: source.inbox_id, sender: @user, message_type: :outgoing, content: content,
                            additional_attributes: { ATTRIBUTE => marker })
  end

  def existing_reply(request_id)
    attributes = Message.arel_table[:additional_attributes]
    metadata = Arel::Nodes::InfixOperation.new('->', attributes, Arel::Nodes.build_quoted(ATTRIBUTE))
    nonce = Arel::Nodes::InfixOperation.new('->>', metadata, Arel::Nodes.build_quoted('request_id'))
    source.messages.where(account_id: source.account_id, inbox_id: source.inbox_id, sender: @user, message_type: :outgoing, private: false)
          .where(nonce.eq(request_id)).reorder(nil).take
  end

  # Keep routing IDs and the recipient address out of the stored marker.
  def binding
    contact_inbox = source.contact_inbox
    channel = source.inbox.channel
    Digest::SHA256.hexdigest([
      @destination.slice(*CONVERSATION_KEYS), source.slice(*CONVERSATION_KEYS), contact_inbox.id, contact_inbox.source_id,
      channel.id, channel.provider_config['phone_number_id']
    ].to_json)
  end
end
