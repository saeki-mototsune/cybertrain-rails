require 'rails_helper'

RSpec.describe "Articles", type: :system do
  it "writes an article and comments on it" do
    visit root_path
    click_on "New article"
    click_on "Create Article"
    expect(page).to have_text("1 error prohibited this article from being saved")
    expect(page).to have_text("Title can't be blank")

    fill_in "Title", with: "Hello <world>"
    fill_in "Body", with: "The body"
    click_on "Create Article"
    expect(page).to have_text("Article was successfully created.")
    expect(page).to have_css("div#article_#{Article.last.id}", text: "Hello <world>")

    fill_in "Author", with: "Ann"
    fill_in "Comment", with: "Well said"
    click_on "Add comment"
    within("#comments") { expect(page).to have_text("Ann") }

    click_on "Delete comment"
    expect(page).to have_text("Comment was successfully destroyed.")
    expect(page).to have_no_text("Well said")
  end

  it "edits and destroys an article" do
    article = create(:article, title: "Old")
    visit article_path(article)
    click_on "Edit this article"
    expect(page).to have_field("Title", with: "Old")
    fill_in "Title", with: "New"
    click_on "Update Article"
    expect(page).to have_text("Article was successfully updated.")
    expect(article.reload.title).to eq("New")

    click_on "Destroy this article"
    expect(page).to have_current_path(articles_path)
    expect(Article.count).to eq(0)
  end

  it "lists the published articles" do
    create(:article, title: "A draft")
    create(:article, :published, title: "A published one")
    visit articles_path(status: "published")
    expect(page).to have_text("A published one")
    expect(page).to have_no_text("A draft")
  end
end
