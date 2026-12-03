module Seo
  class InventoryQuery
    def self.call(scope, query: nil, page_type: nil)
      scope = scope.where(page_type: page_type) if page_type.present?
      term = query.to_s.strip
      return scope if term.blank?

      if term.start_with?("/", "http://", "https://")
        path = PageIdentity.sanitize_path(term)
        key = listing_key(path, scope)
        return scope.where(canonical_key: key) if key

        # Friendly search URLs keep their original path in the inventory.
        if !path.include?("?") && path.start_with?("/imoveis/", "/empreendimentos/")
          scope.where("canonical_path = :path OR split_part(last_generated_from_path, '?', 1) = :path", path: path)
        else
          scope.where(canonical_path: path)
        end
      else
        pattern = "%#{SeoSetting.sanitize_sql_like(term)}%"
        scope.where("page_name ILIKE :q OR meta_title ILIKE :q OR og_title ILIKE :q OR canonical_path ILIKE :q OR normalized_params::text ILIKE :q", q: pattern)
      end
    end

    def self.listing_key(path, scope)
      uri = URI.parse(path)
      route = Rails.application.routes.recognize_path(uri.path, method: :get).with_indifferent_access
      return unless route[:controller] == "habitations" && route[:action] == "index"
      return if route[:seo_slug].present?

      filters = Rack::Utils.parse_nested_query(uri.query.to_s).with_indifferent_access
      tenant_id = scope.where_values_hash["tenant_id"]
      tenant = Tenant.find_by(id: tenant_id)
      return unless tenant

      parsed = if route[:listing_transaction].present?
        PublicSearch::ListingUrl.new(tenant: tenant).params_for(route[:listing_transaction], route[:listing_filters])
      elsif route[:friendly_transaction].present?
        PublicSearch::FriendlyUrl.new(tenant: tenant).params_for(route)
      else
        {}
      end
      return if parsed.nil?

      PageIdentity.property_listing_key(filters.merge(parsed))
    rescue ActionController::RoutingError, URI::InvalidURIError, ArgumentError, Rack::QueryParser::ParameterTypeError
      nil
    end
    private_class_method :listing_key
  end
end
