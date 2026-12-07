require 'rails_helper'

describe MessageFinder do
  subject(:message_finder) { described_class.new(conversation, params) }

  let!(:account) { create(:account) }
  let!(:user) { create(:user, account: account) }
  let!(:inbox) { create(:inbox, account: account) }
  let!(:contact) { create(:contact, email: nil) }
  let!(:conversation) do
    create(:conversation, account: account, inbox: inbox, assignee: user, contact: contact)
  end

  before do
    create(:message, account: account, inbox: inbox, conversation: conversation)
    create(:message, message_type: 'activity', account: account, inbox: inbox, conversation: conversation)
    create(:message, message_type: 'activity', account: account, inbox: inbox, conversation: conversation)
    # this outgoing message creates 2 additional messages because of the email hook execution service
    create(:message, message_type: 'outgoing', account: account, inbox: inbox, conversation: conversation)
  end

  describe '#perform' do
    context 'with file attachments in the message history' do
      let(:params) { {} }

      it 'provides attached files without extra storage queries during serialization' do
        2.times do |index|
          message = create(:message, account: account, inbox: inbox, conversation: conversation)
          attachment = message.attachments.build(account: account, file_type: :file)
          attachment.file.attach(io: StringIO.new('PDF content'), filename: "document-#{index}.pdf", content_type: 'application/pdf')
          attachment.save!
        end

        attachments = message_finder.perform.flat_map(&:attachments)
        storage_queries = []
        track_storage = lambda do |*args|
          sql = args.last[:sql].to_s
          storage_queries << sql if sql.match?(/FROM "active_storage_(?:attachments|blobs)"/)
        end
        filenames = ActiveSupport::Notifications.subscribed(track_storage, 'sql.active_record') do
          attachments.map { |attachment| attachment.file.blob.filename.to_s }
        end

        expect(filenames).to contain_exactly('document-0.pdf', 'document-1.pdf')
        expect(storage_queries).to be_empty
      end
    end

    context 'with filter_internal_messages false' do
      let(:params) { { filter_internal_messages: false } }

      it 'filter conversations by status' do
        result = message_finder.perform
        expect(result.count).to be 6
      end
    end

    context 'with filter_internal_messages true' do
      let(:params) { { filter_internal_messages: true } }

      it 'filter conversations by status' do
        result = message_finder.perform
        expect(result.count).to be 4
      end
    end

    context 'with before attribute' do
      let!(:outgoing) { create(:message, message_type: 'outgoing', account: account, inbox: inbox, conversation: conversation) }
      let(:params) { { before: outgoing.id } }

      it 'filter conversations by status' do
        result = message_finder.perform
        expect(result.count).to be 6
      end
    end

    context 'with a before cursor and messages created out of chronological order' do
      let!(:later_message) { create(:message, account: account, inbox: inbox, conversation: conversation, created_at: 1.day.ago) }
      let!(:earlier_message) { create(:message, account: account, inbox: inbox, conversation: conversation, created_at: 2.days.ago) }
      let!(:cursor_message) { create(:message, account: account, inbox: inbox, conversation: conversation, created_at: 3.days.ago) }
      let(:params) { { before: cursor_message.id } }

      it 'reads a chronological page scoped to its conversation and account' do
        message_queries = []
        track_messages = lambda do |*args|
          sql = args.last[:sql].to_s
          message_queries << sql if sql.start_with?('SELECT "messages".* FROM "messages"')
        end
        result = ActiveSupport::Notifications.subscribed(track_messages, 'sql.active_record') do
          message_finder.perform
        end

        expect(result).to start_with(earlier_message, later_message)
        expect(result).not_to include(cursor_message)
        expect(message_queries).to contain_exactly(a_string_including('"messages"."conversation_id" =', '"messages"."account_id" ='))
      end
    end

    context 'with a before attribute above the message id range' do
      let!(:max_id_message) do
        create(:message, id: described_class::MESSAGE_ID_MAX, account: account, inbox: inbox, conversation: conversation)
      end
      let(:params) { { before: 4_611_686_018_427_387_903 } }

      it 'includes the maximum valid message id without overflowing the database column' do
        expect(message_finder.perform).to include(max_id_message)
      end
    end

    context 'with after attribute' do
      let(:params) { { after: conversation.messages.first.id } }

      it 'filter conversations by status' do
        result = message_finder.perform
        expect(result.count).to be 5
        expect(result.first.id).to be conversation.messages.second.id
        expect(result.last.message_type).to eq 'outgoing'
      end
    end

    context 'with an after attribute above the message id range' do
      let(:params) { { after: 881_965_304_328 } }

      it 'returns no messages without overflowing the database column' do
        expect(message_finder.perform).to be_empty
      end
    end

    context 'with after and before attribute' do
      let(:params) do
        {
          after: conversation.messages.first.id,
          before: conversation.messages.last.id
        }
      end

      it 'filter conversations by status' do
        result = message_finder.perform
        expect(result.count).to be 5
        expect(result.last.id).to be conversation.messages[-2].id
      end
    end

    context 'with after and before attributes above the message id range' do
      let!(:max_id_message) do
        create(:message, id: described_class::MESSAGE_ID_MAX, account: account, inbox: inbox, conversation: conversation)
      end
      let(:params) do
        {
          after: 881_965_304_328,
          before: 4_611_686_018_427_387_903
        }
      end

      it 'returns no messages' do
        result = message_finder.perform

        expect(result).to be_empty
        expect(result).not_to include(max_id_message)
      end
    end
  end
end
