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
    masks = from | to
    execute <<~SQL.squish
      UPDATE accounts
      SET feature_flags_ext_1 = (feature_flags_ext_1 & ~#{masks})
        | CASE WHEN (feature_flags_ext_1 & #{from}) <> 0 THEN #{to} ELSE 0 END
      WHERE (feature_flags_ext_1 & #{masks}) <> 0
    SQL
  end
end
