class Conversations::ListPayloadPreloader
  def initialize(conversations, account:)
    @conversations = conversations.index_by(&:id)
    @account = account
    @messages = Message.where(account_id: account.id, conversation_id: @conversations.keys)
  end

  def perform
    references = message_references
    records = load_messages(references)
    preload_unread_counts

    {
      last_messages: references.to_h { |id, latest_id, _| [id, records[latest_id]] },
      last_non_activity_messages: references.to_h { |id, _, non_activity_id| [id, records[non_activity_id]] }
    }
  end

  private

  def message_references
    message_table = Message.arel_table
    related_messages = @messages.where(message_table[:conversation_id].eq(Conversation.arel_table[:id]))
    latest = latest_message_id(related_messages, message_table[:id])
    non_activity = latest_message_id(related_messages.where.not(message_type: :activity), message_table[:created_at])

    @account.conversations.where(id: @conversations.keys).pluck(:id, latest, non_activity)
  end

  # Select IDs first to avoid sorting and retrieving full emails twice when
  # both previews refer to the same message.
  def latest_message_id(messages, sort_column)
    query = messages.select(:id).reorder(sort_column.desc).limit(1)
    Arel::Nodes::Grouping.new(query.arel.ast)
  end

  def load_messages(references)
    ids = references.flat_map { |_, latest_id, non_activity_id| [latest_id, non_activity_id] }.compact.uniq
    messages = Message.where(account_id: @account.id, id: ids).reorder(nil).with_rendering_associations
    messages.each_with_object({}) do |message, records|
      conversation = @conversations[message.conversation_id]
      next unless conversation

      message.association(:conversation).target = conversation
      records[message.id] = message
    end
  end

  def preload_unread_counts
    unread_counts = @messages.where(message_type: :incoming)
                             .joins(:conversation)
                             .where('conversations.agent_last_seen_at IS NULL OR messages.created_at > conversations.agent_last_seen_at')
                             .reorder(nil)
                             .group(:conversation_id)
                             .count

    @conversations.each_value do |conversation|
      conversation.nodo_precomputed_unread_count = [unread_counts.fetch(conversation.id, 0), 10].min
    end
  end
end
