class Whatsapp::ProjectedReplyDelivery
  ATTRIBUTE = Conversations::WhatsappHistoryReply::ATTRIBUTE

  def initialize(message)
    @message = message
  end

  def perform
    return unless claim_attempt

    deliver
  end

  private

  def claim_attempt
    @message.with_lock do
      marker = Conversations::WhatsappHistoryReply.marker(@message)
      unless marker
        @message.update!(status: :failed)
        next false
      end
      next false if marker['attempted_at'] || @message.source_id.present?

      update_marker(marker.merge('attempted_at' => Time.current.to_i))
      true
    end
  end

  def permitted_destination?
    actor = @message.sender
    return false unless agent_text?(actor)

    projection = Conversations::WhatsappHistoryProjection.new(user: actor)
    reply = Conversations::WhatsappHistoryReply.new(user: actor, destination: projection.destination_conversation, projection: projection)
    return false unless reply.authorized? && reply.original_message?(@message) && reply.can_send?

    # Use the same verified conversation and recipient when the channel delivers.
    @message.association(:conversation).target = projection.source_conversation
    true
  rescue ActiveRecord::RecordNotFound
    false
  end

  def agent_text?(actor)
    actor.is_a?(User) && actor.active_for_authentication? && @message.outgoing? && !@message.private? && @message.text? &&
      !@message.content_attributes['deleted']
  end

  def deliver
    unless permitted_destination?
      @message.update!(status: :failed)
      return
    end

    Whatsapp::SendOnWhatsappService.new(message: @message).perform
  rescue StandardError
    # The provider may already have accepted the send. Keep the claim through a retry.
    mark_unconfirmed
    raise
  else
    mark_unconfirmed if @message.source_id.blank? && !@message.failed?
  end

  def mark_unconfirmed
    update_marker(@message.additional_attributes.fetch(ATTRIBUTE).merge('unconfirmed' => true), status: :failed)
  end

  def update_marker(marker, **attributes)
    @message.update!(additional_attributes: @message.additional_attributes.merge(ATTRIBUTE => marker), **attributes)
  end
end
