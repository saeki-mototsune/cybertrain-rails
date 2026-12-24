class ArticlesController < ApplicationController
  before_action :set_article, only: [:show, :edit, :update, :destroy]

  # GET /articles
  def index
    articles = Article.newest_first
    articles = articles.published if params[:status] == "published"
    @articles = articles.to_a
  end

  # GET /articles/1
  def show
    session[:last_article_id] = @article.id.to_s
    @comment = Comment.new
  end

  # GET /articles/new
  def new_action
    @article = Article.new
  end

  # GET /articles/1/edit
  def edit
  end

  # POST /articles
  def create
    @article = Article.new(article_params)

    if @article.save
      flash[:notice] = "Article was successfully created."
      redirect_to article_path(@article), status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  # PATCH/PUT /articles/1
  def update
    if @article.update(article_params)
      flash[:notice] = "Article was successfully updated."
      redirect_to article_path(@article), status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  # DELETE /articles/1
  def destroy
    @article.destroy
    flash[:notice] = "Article was successfully destroyed."
    redirect_to articles_path, status: :see_other
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_article
    @article = Article.find(params[:id])
  end

  # Only allow a list of trusted parameters through.
  def article_params
    params.expect(article: [:title, :body, :status, :views, :published_on])
  end
end
