class Api::V1::Accounts::Contacts::ConversationsController < Api::V1::Accounts::Contacts::BaseController
  RESULTS_PER_PAGE = 25

  # Scoped to a conversation, this returns it with the ones created around it: the in-thread
  # navigation walks the whole history and never needs more than that.
  def index
    return render json: { payload: navigation_previews } if params[:conversation_id].present? && params[:preview] == 'true'

    @conversations = if params[:conversation_id].present?
                       conversation_with_neighbours(params[:conversation_id])
                     else
                       permitted_conversations.order(last_activity_at: :desc, id: :desc).limit(RESULTS_PER_PAGE)
                     end
  end

  private

  def permitted_conversations
    conversation_scope.includes(:assignee, :contact, :taggings, :contact_inbox).preload(
      inbox: :channel,
      ai_assignee: { avatar_attachment: [:blob] }
    )
  end

  def conversation_scope
    Conversations::PermissionFilterService.new(
      Current.account.conversations.where(contact_id: @contact.id),
      Current.user,
      Current.account
    ).perform
  end

  def conversation_with_neighbours(display_id, scope: permitted_conversations)
    conversation = scope.find_by!(display_id: display_id)

    [neighbour(scope, conversation, :older), conversation, neighbour(scope, conversation, :newer)].compact
  end

  def navigation_previews
    scope = conversation_scope.select(:id, :display_id, :created_at)
    current_display_id = params[:conversation_id].to_i
    conversations = conversation_with_neighbours(current_display_id, scope: scope)
    conversations.map do |conversation|
      {
        id: conversation.display_id,
        created_at: conversation.created_at.to_i,
        meta: { sender: { name: @contact.name } },
        messages: conversation.display_id == current_display_id ? [] : [message_preview(conversation.id)].compact
      }
    end
  end

  def message_preview(conversation_id)
    messages = Current.account.messages.where(conversation_id: conversation_id)
                      .select(:id, :content, :content_type, :message_type, :created_at,
                              "content_attributes -> 'email' ->> 'subject' AS preview_subject")
                      .reorder(created_at: :desc, id: :desc)
    message = messages.where.not(message_type: :activity).first || messages.first
    return unless message

    preview = {
      id: message.id,
      content: message.content,
      content_type: message.content_type,
      message_type: message.message_type_before_type_cast,
      created_at: message.created_at.to_i,
      content_attributes: { email: { subject: message[:preview_subject] } }
    }
    attachments = message.attachments.pluck(:file_type)
    preview[:attachments] = attachments.map { |file_type| { file_type: file_type } } if attachments.any?
    preview
  end

  def neighbour(scope, conversation, direction)
    comparison = direction == :older ? '<' : '>'
    order = direction == :older ? :desc : :asc

    scope.where("(conversations.created_at, conversations.id) #{comparison} (?, ?)", conversation.created_at, conversation.id)
         .order(created_at: order, id: order)
         .first
  end
end
