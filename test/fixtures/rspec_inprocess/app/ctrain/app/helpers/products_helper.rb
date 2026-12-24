module ProductsHelper
  def product_name(product)
    Cybertrain::Html.tag("b", { title: product_path_of(product) }, product.name)
  end

  # Rails' own body, left as it was: a view that calls it fails.
  def product_status(product)
    tag.span(product.status)
  end

  def product_path_of(product)
    "#{notices_path}/#{product.name.downcase}"
  end
end
