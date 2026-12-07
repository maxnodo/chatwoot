class Conversations::WhatsappHistoryDestinationBuilder
  def initialize(destination:, sender:, cutoff:, activity_at:)
    @destination = destination
    @sender = sender
    @cutoff = cutoff
    @activity_at = activity_at
  end

  def inbox
    @inbox ||= Inbox.find_by(id: @destination.fetch('inbox_id'), account_id: @destination.fetch('account_id'))
    channel = @inbox&.channel
    @inbox if channel.is_a?(Channel::Api) && @inbox.account.active? && channel.account_id == @inbox.account_id
  end

  def perform
    assert_old_destination_gone!
    phone = @sender.phone_number
    return if phone.blank?

    contact = find_or_create_contact(phone)
    return unless contact

    association = find_or_create_association(contact)
    create_conversation(contact, association) if association
  end

  private

  def assert_old_destination_gone!
    return unless inbox.account.contacts.exists?(id: @destination.fetch('contact_id')) ||
                  inbox.conversations.exists?(id: @destination.fetch('conversation_id'))

    raise Conversations::WhatsappHistoryLifecycle::DeletionInProgress
  end

  def find_or_create_contact(phone)
    contacts = inbox.account.contacts.where(phone_number: phone).limit(2).to_a
    return if contacts.size > 1
    return create_contact(phone) if contacts.empty?

    contact = contacts.first
    contact if contact.created_at > @cutoff && !contact.blocked?
  end

  def create_contact(phone)
    attributes = { account_id: inbox.account_id, name: @sender.name, phone_number: phone, contact_type: :lead }
    insert_without_events(Contact, attributes)
  end

  def find_or_create_association(contact)
    links = inbox.contact_inboxes.where(contact_id: contact.id).limit(2).to_a
    return if links.size > 1
    return links.first if links.one?

    attributes = { contact_id: contact.id, inbox_id: inbox.id, source_id: SecureRandom.uuid, hmac_verified: false,
                   pubsub_token: ContactInbox.generate_unique_secure_token }
    insert_without_events(ContactInbox, attributes)
  end

  def create_conversation(contact, association)
    # Leave existing threads created by other paths after the deletion alone.
    return if inbox.conversations.where(contact_id: contact.id).where(Conversation.arel_table[:created_at].gt(@cutoff)).exists?

    attributes = {
      account_id: inbox.account_id, inbox_id: inbox.id, contact_id: contact.id, contact_inbox_id: association.id,
      status: :open, created_at: Time.current, status_changed_at: Time.current,
      waiting_since: @activity_at, last_activity_at: @activity_at, last_message_at: @activity_at
    }
    insert_without_events(Conversation, attributes)
  end

  def insert_without_events(model, attributes)
    draft = model.new(attributes)
    return unless draft.valid?

    # Model validation has run. Skip callbacks that would emit API webhooks or
    # respond a second time to the original Meta message.
    validated = draft.attributes.slice(*attributes.keys.map(&:to_s))
    id = model.insert_all!([validated], returning: [:id]).rows.sole.sole # rubocop:disable Rails/SkipsModelValidations
    model.find(id)
  end
end
