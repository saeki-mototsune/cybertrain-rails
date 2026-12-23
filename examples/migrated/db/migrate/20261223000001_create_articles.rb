class CreateArticles < ActiveRecord::Migration[8.1]
  def change
    create_table :articles do |t|
      t.string :title, null: false
      t.text :body
      t.string :status, null: false, default: "draft"
      t.integer :views, null: false, default: 0
      t.date :published_on

      t.timestamps
    end
  end
end
