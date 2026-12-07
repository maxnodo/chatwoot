class Api::V1::Accounts::Conversations::WhatsappHistoriesController < Api::V1::Accounts::Conversations::BaseController
  include ActiveStorage::Streaming

  PAGE_SIZE = 25
  AUDIO_RANGE_LIMIT = 1.megabyte
  DASHBOARD_AUTH_HEADERS = %w[access-token client uid].freeze

  prepend_before_action :authenticate_media_session, only: :attachment
  before_action :require_projection
  before_action :validate_cursor, only: :show

  def show
    rows = message_page
    has_more = rows.length > PAGE_SIZE
    rows = rows.first(PAGE_SIZE)
    rows.reverse! unless @after_id
    attachments = @projection.attachments.where(message_id: rows.map(&:id)).group_by(&:message_id)

    meta = history_metadata(has_more)
    render json: { payload: rows.map { |message| message_payload(message, attachments.fetch(message.id, [])) }, meta: meta }
  end

  def create
    return head :forbidden if authenticate_by_access_token?

    message = reply.submit!(params[:request_id], params[:content])
    render json: { id: message.id, state: Conversations::WhatsappHistoryReply.state(message) }, status: :accepted
  rescue Pundit::NotAuthorizedError
    head :forbidden
  rescue Conversations::WhatsappHistoryReply::InvalidIntent
    render json: { code: 'invalid_reply' }, status: :unprocessable_entity
  rescue Conversations::WhatsappHistoryReply::OutsideWindow
    render json: { code: 'reply_unavailable' }, status: :unprocessable_entity
  rescue Conversations::WhatsappHistoryReply::IntentConflict
    render json: { code: 'reply_conflict' }, status: :conflict
  end

  def attachment
    source_messages = @projection.messages.reorder(nil).select(:id)
    attachment = @projection.attachments.where(message_id: source_messages).find(params[:attachment_id])
    blob = attachment.file.blob
    disposition = attachment.audio? ? 'inline' : 'attachment'
    response.headers['Accept-Ranges'] = 'bytes'
    range_header = request.headers['Range']
    return stream_attachment(blob, disposition) if range_header.blank?

    range = bounded_byte_range(blob, range_header)
    return head :range_not_satisfiable unless range

    send_blob_byte_range_data(blob, range, disposition: disposition)
  end

  private

  # Native media elements use the same dashboard session cookie as Axios.
  # Accept it only for same-origin media requests and run the usual token check.
  def authenticate_media_session
    return unless request.headers['Sec-Fetch-Site'] == 'same-origin'
    return if request.headers['access-token'].present? || request.headers['Authorization'].present? || authenticate_by_access_token?

    media_session_headers.each { |key, value| request.headers[key] = value }
  end

  def media_session_headers
    credentials = JSON.parse(cookies['cw_d_session_info'].to_s)
    return {} unless credentials.is_a?(Hash) && DASHBOARD_AUTH_HEADERS.all? { |key| credentials[key].is_a?(String) }

    credentials.slice(*DASHBOARD_AUTH_HEADERS)
  rescue JSON::ParserError
    {}
  end

  def require_projection
    no_store
    @projection = Conversations::WhatsappHistoryProjection.new(user: Current.user)
    raise ActiveRecord::RecordNotFound unless @projection.available_for?(@conversation)
  end

  def reply
    @reply ||= Conversations::WhatsappHistoryReply.new(user: Current.user, destination: @conversation, projection: @projection)
  end

  def history_metadata(has_more)
    meta = { has_more: has_more }
    meta[:reply] = { can_send: reply.can_send? } if !authenticate_by_access_token? && reply.authorized?
    meta[:reply_states] = reply_states if params[:reply_ids].present?
    meta
  end

  def reply_states
    ids = params[:reply_ids]
    return [] unless ids.is_a?(Array) && ids.size <= PAGE_SIZE && ids.all? { |id| valid_cursor?(id) }

    messages = @projection.messages.where(message_type: :outgoing, id: ids).select(:id, :source_id, :status, :additional_attributes)
    messages.filter_map do |message|
      { id: message.id, state: Conversations::WhatsappHistoryReply.state(message) } if Conversations::WhatsappHistoryReply.projected?(message)
    end
  end

  def validate_cursor
    cursor_keys = params.keys.intersection(%w[before after])
    return if cursor_keys.empty?
    return render_invalid_cursor unless cursor_keys.one?

    key = cursor_keys.first
    value = params[key]
    return render_invalid_cursor unless valid_cursor?(value)

    key == 'before' ? @before_id = value.to_i : @after_id = value.to_i
  end

  def valid_cursor?(value)
    value.is_a?(String) && value.match?(/\A[1-9]\d{0,9}\z/) && value.to_i <= MessageFinder::MESSAGE_ID_MAX
  end

  def render_invalid_cursor
    render json: { error: 'Use one positive message cursor' }, status: :unprocessable_entity
  end

  def message_page
    messages = @projection.messages
    message_id = Message.arel_table[:id]
    messages = messages.where(message_id.lt(@before_id)) if @before_id
    messages = messages.where(message_id.gt(@after_id)) if @after_id
    messages.reorder(id: @after_id ? :asc : :desc).limit(PAGE_SIZE + 1).to_a
  end

  def message_payload(message, attachments)
    payload = {
      id: message.id,
      content: message.content,
      created_at: message.created_at.iso8601(6),
      direction: message.message_type,
      sender: sender_type(message),
      attachments: attachments.map do |attachment|
        { id: attachment.id, file_type: attachment.file_type, filename: attachment.file.filename.to_s }
      end
    }
    payload[:reply_state] = Conversations::WhatsappHistoryReply.state(message) if Conversations::WhatsappHistoryReply.projected?(message)
    payload
  end

  def sender_type(message)
    return 'contact' if message.incoming?
    return 'agent' if message.sender_type == 'User'
    return 'assistant' if message.sender_type == 'Captain::Assistant'

    'business'
  end

  def stream_attachment(blob, disposition)
    response.headers['Content-Length'] = blob.byte_size.to_s
    response.headers['Last-Modified'] = blob.created_at.httpdate
    send_blob_stream(blob, disposition: disposition)
  end

  def bounded_byte_range(blob, range_header)
    ranges = Rack::Utils.get_byte_ranges(range_header, blob.byte_size)
    return unless ranges&.one?

    range = ranges.first
    last_byte = [range.end, range.begin + AUDIO_RANGE_LIMIT - 1].min
    "bytes=#{range.begin}-#{last_byte}"
  end
end
