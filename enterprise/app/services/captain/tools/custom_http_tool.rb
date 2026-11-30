class Captain::Tools::CustomHttpTool < Captain::Tools::BaseTool
  # Verified parameters are filled by PublicHttpTool from the conversation, just as in the assistant.
  def self.model_fills_verified_values?
    false
  end

  attr_reader :custom_tool

  def initialize(assistant, custom_tool, conversation: nil)
    @custom_tool = custom_tool
    @conversation = conversation
    super(assistant)
  end

  def active?
    @custom_tool.enabled?
  end

  def execute(**params)
    if params.key?(:conversation_display_id) && params[:conversation_display_id].to_s != @conversation.display_id.to_s
      return { error: 'Select the conversation before using its scheduled messages.' }
    end

    http_tool = Captain::Tools::PublicHttpTool.new(assistant, @custom_tool)
    http_tool.perform(build_tool_context, **params)
  end

  private

  def build_tool_context
    state = { account_id: assistant.account_id, assistant_id: assistant.id }
    add_conversation_state(state) if @conversation
    OpenStruct.new(state: state)
  end

  def add_conversation_state(state)
    state[:conversation] = { id: @conversation.id, display_id: @conversation.display_id }
    state[:contact] = slice_record_attrs(@conversation.contact, :id, :email, :phone_number)
    state[:contact_inbox] = slice_record_attrs(@conversation.contact_inbox, :id, :hmac_verified)
  end

  def slice_record_attrs(record, *keys)
    record&.attributes&.symbolize_keys&.slice(*keys)
  end
end
