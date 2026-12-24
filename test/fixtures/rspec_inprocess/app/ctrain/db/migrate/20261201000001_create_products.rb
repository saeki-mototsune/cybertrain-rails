# What the blog has no example of: a has_one, a belongs_to by hand, and a
# rule of each kind.
class CreateProducts < Cybertrain::Migration::Base
  def change
    create_table "products" do |t|
      t.string "name"
      t.string "status"
      t.integer "quantity"
      t.integer "article_id"
      t.timestamps
    end
    create_table "labels" do |t|
      t.string "text"
      t.references :product
      t.timestamps
    end
  end
end
