Cybertrain::Schema.define(version: "20261223000002") do |s|
  s.create_table "articles" do |t|
    t.string "title", null: false
    t.text "body"
    t.string "status", null: false, default: "'draft'"
    t.integer "views", null: false, default: "0"
    t.date "published_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  s.create_table "comments" do |t|
    t.integer "article_id", null: false
    t.string "author", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  s.add_index "comments", ["article_id"], name: "index_comments_on_article_id"

  s.add_foreign_key "comments", "articles", column: "article_id"
end
