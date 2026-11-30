class MoveNodoApiCampaignFeatureFlag < ActiveRecord::Migration[7.1]
  OLD_MASK = 1 << 7
  NEW_MASK = 1 << 18

  def up
    move_flag(OLD_MASK, NEW_MASK)
  end

  def down
    move_flag(NEW_MASK, OLD_MASK)
  end

  private

  def move_flag(from, to)
    execute <<~SQL
      UPDATE accounts
      SET feature_flags_ext_1 = (feature_flags_ext_1 & ~#{from}) | #{to}
      WHERE (feature_flags_ext_1 & #{from}) <> 0
    SQL
  end
end
