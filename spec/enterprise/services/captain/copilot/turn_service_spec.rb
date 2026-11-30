require 'rails_helper'

RSpec.describe Captain::Copilot::TurnService do
  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:thread) { create(:captain_copilot_thread, account: account, user: user) }
  let(:message) { create(:captain_copilot_message, account: account, copilot_thread: thread) }
  let(:run) { CopilotRun::Turn.create!(account: account, user: user, copilot_thread: thread, copilot_message: message) }
  let(:service) { described_class.new(run, run.claim) }
  let(:steps) { thread.copilot_messages.assistant_thinking.order(:id).map { |step| step.message.slice('content', 'status') } }

  before do
    InstallationConfig.find_or_create_by(name: 'CAPTAIN_OPEN_AI_API_KEY') { |config| config.value = 'test-key' }
  end

  it 'answers with its own prompt, which names the business and leaves out the old prompt' do
    thread.assistant.update!(config: thread.assistant.config.merge('product_name' => 'Acme Travel', 'feature_citation' => true))
    prompt = service.instance_variable_get(:@messages).first[:content]

    expect(prompt).to start_with('You are Copilot').and include('support the customers of Acme Travel')
    expect(prompt).not_to include('[Identity]')
  end

  it 'sends account problems to Chatwoot support only on Cloud, and to the installation administrator when self-hosted' do
    allow(ChatwootApp).to receive(:chatwoot_cloud?).and_return(true)
    cloud = described_class.new(run, run.claim).instance_variable_get(:@messages).first[:content]
    allow(ChatwootApp).to receive(:chatwoot_cloud?).and_return(false)
    self_hosted = described_class.new(run, run.claim).instance_variable_get(:@messages).first[:content]

    expect(cloud).to include("suggest Chatwoot support or the account's administrator, who can.")
    expect(self_hosted).to include('suggest the administrator of this Chatwoot installation, who can.')
    expect(self_hosted).not_to include('Chatwoot support')
  end

  it 'offers the Chatwoot docs search only when its URL is set, and tells Copilot to use it' do
    allow(GlobalConfig).to receive(:get_value).and_call_original
    allow(GlobalConfig).to receive(:get_value).with('CAPTAIN_CHATWOOT_DOCS_URL').and_return('https://docs.example.com/hc/user-guide')
    with_docs = described_class.new(run, run.claim)
    allow(GlobalConfig).to receive(:get_value).with('CAPTAIN_CHATWOOT_DOCS_URL').and_return('')
    without_docs = described_class.new(run, run.claim)

    expect(with_docs.instance_variable_get(:@tools).map(&:name)).to include('search_chatwoot_docs')
    expect(with_docs.instance_variable_get(:@messages).first[:content]).to include('call search_chatwoot_docs first')
    expect(without_docs.instance_variable_get(:@tools).map(&:name)).not_to include('search_chatwoot_docs')
    expect(without_docs.instance_variable_get(:@messages).first[:content]).to include("you cannot check Chatwoot's documentation")
    expect(without_docs.instance_variable_get(:@messages).first[:content]).not_to include('search_chatwoot_docs')
  end

  it 'keeps Nodo scheduling and campaign tools scoped to the open conversation' do
    inbox = create(:channel_api, account: account).inbox
    conversation = create(:conversation, account: account, inbox: inbox)
    run.update!(conversation_id: conversation.display_id)
    params = [{ 'name' => 'conversation_id', 'type' => 'integer', 'description' => 'Open conversation ID' }]
    create(:captain_custom_tool, account: account, assistant: thread.assistant, slug: 'create_weekly_recurring_message', param_schema: params)
    create(:captain_custom_tool, account: account, assistant: thread.assistant, slug: 'approve_campaign_draft', param_schema: params)
    allow(SafeFetch).to receive(:fetch).and_yield(Struct.new(:tempfile).new(StringIO.new('[]')))

    tools = service.instance_variable_get(:@tools).index_by(&:name)
    expect(tools.keys).to include('approve_campaign_draft', 'create_weekly_recurring_message')
    tool = tools.fetch('create_weekly_recurring_message')
    arguments = { conversation_id: conversation.display_id }
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'nodo-ok', name: tool.name, arguments: arguments))

    expect(tool.call(**arguments)).to eq('[]')
    expect(SafeFetch).to have_received(:fetch).with(
      'https://api.example.com/endpoint',
      hash_including(headers: hash_including('X-Chatwoot-Conversation-Display-Id' => conversation.display_id.to_s))
    ).once

    other_conversation = { conversation_id: conversation.display_id + 1 }
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'nodo-denied', name: tool.name, arguments: other_conversation))
    expect(tool.call(**other_conversation)).to include(:error)
    expect(SafeFetch).to have_received(:fetch).once
  end

  it 'retains approved external lookup tools without requiring a conversation' do
    create(:captain_custom_tool, account: account, assistant: thread.assistant, slug: 'custom_consultar_escucha_activa')
    create(:captain_custom_tool, account: account, assistant: thread.assistant, slug: 'disabled_external_tool', enabled: false)
    params = [{ 'name' => 'conversation_id', 'type' => 'integer', 'description' => 'Open conversation ID' }]
    create(:captain_custom_tool, account: account, assistant: thread.assistant, slug: 'approve_campaign_draft', param_schema: params)

    tool_names = service.instance_variable_get(:@tools).map(&:name)
    expect(tool_names).to include('custom_consultar_escucha_activa')
    expect(tool_names).not_to include('approve_campaign_draft', 'disabled_external_tool')
  end

  # RubyLLM calls these around every tool call.
  it 'writes one plain line per step, marks a failed step, and adds a warning line for a failed tool without a step line' do
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'call-1', name: 'search_contacts', arguments: {}))
    service.send(:finish_tool_call, { contacts: [] })
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'call-2', name: 'get_contact', arguments: { contact_id: 1 }))
    service.send(:finish_tool_call, { error: 'Contact not found' })
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'call-3', name: 'act', arguments: {}))
    service.send(:finish_tool_call, { error: 'There are no records to change' })

    expect(steps).to eq([{ 'content' => 'Searching contacts' }, { 'content' => 'Looking up a contact', 'status' => 'failed' },
                         { 'content' => "Couldn't finish this step", 'status' => 'failed' }])
  end

  it 'logs the numbers no tool result supports without asking the model again' do
    run.tool_calls.create!(call_id: 'call-1', name: 'get_data', status: :completed, result: { groups: [{ value: 10 }, { value: 20 }] })
    draft = RubyLLM::Message.new(role: :assistant, content: { content: 'Email takes 10 hours, chat 20, and 15 on average.' }.to_json)
    llm = instance_double(RubyLLM::Chat, messages: [draft], complete?: true)
    allow(Rails.logger).to receive(:info)

    expect(service.send(:complete_with_number_check, llm)).to eq(:complete)
    expect(Rails.logger).to have_received(:info).with("[Copilot] run #{run.id} number check found 1 unsupported numbers: 15")
  end

  it 'keeps the links a tool returned and removes the links it made up' do
    guide = 'https://help.example.com/hc/docs/articles/refunds?lang=en&ref=copilot'
    run.tool_calls.create!(call_id: 'call-1', name: 'get_data', status: :completed,
                           result: { rows: [{ url: '/app/accounts/1/conversations/5' }], article: guide })
    answer = "See [#5](/app/accounts/1/conversations/5), [the guide](#{guide}) and [pricing](https://example.com/pricing)."
    llm = instance_double(RubyLLM::Chat, messages: [RubyLLM::Message.new(role: :assistant, content: { content: answer }.to_json)])

    service.send(:finish, llm)

    expect(thread.copilot_messages.assistant.last.message['content'])
      .to eq("See [#5](/app/accounts/1/conversations/5), [the guide](#{guide}) and pricing.")
  end

  it 'writes no line for a review, which shows its own card, or while the turn waits for it' do
    service.send(:start_tool_call, RubyLLM::ToolCall.new(id: 'call-1', name: 'review_conversations', arguments: {}))
    service.send(:wait_for_background_run)

    expect(steps).to be_empty
    expect(run.reload).to be_awaiting_background_run
  end
end
