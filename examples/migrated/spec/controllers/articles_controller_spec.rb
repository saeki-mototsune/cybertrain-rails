require 'rails_helper'

RSpec.describe ArticlesController, type: :controller do
  describe "GET #index" do
    it "assigns the articles, newest first" do
      first = create(:article)
      second = create(:article)
      get :index
      expect(assigns(:articles)).to eq([second, first])
      expect(response).to render_template(:index)
    end

    it "assigns only the published ones when asked to" do
      create(:article)
      published = create(:article, :published)
      get :index, params: { status: "published" }
      expect(assigns(:articles)).to eq([published])
    end
  end

  describe "GET #show" do
    it "assigns the article and remembers it" do
      article = create(:article)
      get :show, params: { id: article.id }
      expect(response).to have_http_status(:ok)
      expect(assigns(:article)).to eq(article)
      expect(session[:last_article_id]).to eq(article.id)
    end

    it "raises for a missing article" do
      expect { get :show, params: { id: 0 } }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "GET #new" do
    it "assigns a new article" do
      get :new
      expect(assigns(:article)).to be_a_new(Article)
      expect(response).to render_template("new")
    end
  end

  describe "POST #create" do
    it "saves the article" do
      expect { post :create, params: { article: attributes_for(:article, title: "Hi") } }.to change(Article, :count).by(1)
      expect(response).to redirect_to(Article.last)
      expect(flash[:notice]).to eq("Article was successfully created.")
    end

    it "renders the form again" do
      post :create, params: { article: { title: "" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response).to render_template(:new)
      expect(assigns(:article).errors[:title]).to include("can't be blank")
    end

    it "takes only the permitted attributes" do
      post :create, params: { article: { title: "Hi", id: 4242 } }
      expect(Article.last.id).not_to eq(4242)
    end

    it "answers 400 without an article" do
      expect { post :create, params: {} }.to raise_error(ActionController::ParameterMissing)
    end
  end

  describe "PATCH #update" do
    it "renders the form when the record does not save" do
      article = create(:article)
      allow_any_instance_of(Article).to receive(:update).and_return(false)
      patch :update, params: { id: article.id, article: { title: "New" } }
      expect(response).to render_template(:edit)
    end
  end

  describe "DELETE #destroy" do
    it "deletes the article" do
      article = create(:article, :with_comments)
      expect { delete :destroy, params: { id: article.id } }.to change(Article, :count).by(-1)
      expect(response).to redirect_to(articles_path)
      expect(Comment.count).to eq(0)
    end
  end
end
