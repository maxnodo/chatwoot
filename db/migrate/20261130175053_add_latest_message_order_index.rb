class AddLatestMessageOrderIndex < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    add_index :messages, [:conversation_id, :account_id, :id],
              order: { id: :desc },
              name: 'index_messages_on_conv_account_message_id_desc',
              algorithm: :concurrently
  end
end
