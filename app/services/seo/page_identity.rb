require "digest"
require "uri"

module Seo
  class PageIdentity
    TRACKED_PROPERTY_FILTERS = %w[
      transaction_type finalidade category tipo city cidade neighborhood bairro state
      min_bedrooms min_suites min_bathrooms min_parking bedrooms suites parking min_area max_area min_price max_price
      price_range furnished accepts_exchange accepts_financing characteristics search
    ].freeze
    INDEXABLE_PROPERTY_FILTERS = %w[transaction_type category tipo city cidade neighborhood bairro characteristics price_range].freeze
    INDEXABLE_DEVELOPMENT_FILTERS = %w[city cidade neighborhood bairro characteristics].freeze

    TRACKING_PARAMS = /\A(utm_(source|medium|campaign|term|content|id)|fbclid|gclid|msclkid|_gl|gbraid|wbraid|gad_source|gad_campaignid|ttclid)\z/

    IGNORED_PARAMS = Regexp.union(TRACKING_PARAMS, /\A(utm_.*|commit|authenticity_token|controller|action|class|style|v|ig_ref)\z/, /\Adata(?:\[|\z)/)

    # Mesma normalização para descoberta, registros antigos e HTML sem descoberta.
    def self.sanitize_path(value)
      return if value.blank?

      value = value.to_s
      return value if value.start_with?("/") && !value.include?("?") && !value.include?("#")

      uri = URI.parse(value.start_with?("http") ? value : "https://example.com#{value.start_with?("/") ? value : "/#{value}"}")
      path = uri.path.presence || "/"
      pairs = URI.decode_www_form(uri.query.to_s).filter_map do |key, val|
        clean_key = key.delete_suffix("[]")
        next if clean_key.match?(IGNORED_PARAMS) || val.blank?

        [clean_key, val.strip]
      end.sort
      pairs = pairs.group_by(&:first).flat_map do |key, values|
        values = values.uniq
        values.map { |_, val| [values.size > 1 ? "#{key}[]" : key, val] }
      end
      query = pairs.any? ? "?#{URI.encode_www_form(pairs)}" : ""
      "#{path}#{query}"
    rescue URI::InvalidURIError, ArgumentError
      value.to_s.split(/[?#]/).first.presence || "/"
    end

    def self.property_listing_key(filters)
      normalized = normalize_hash(filters.to_h.stringify_keys.slice(*TRACKED_PROPERTY_FILTERS))
      return "imoveis" if normalized.empty?

      "properties_index:#{Digest::SHA1.hexdigest(normalized.to_json)[0, 12]}"
    end

    attr_reader :controller

    def initialize(controller)
      @controller = controller
    end

    def to_h
      if habitations_index?
        property_listing_identity
      elsif developments_index?
        developments_listing_identity
      elsif habitation_show?
        property_show_identity
      else
        generic_identity
      end
    end

    private

    def request
      controller.request
    end

    def params
      controller.params
    end

    def habitations_index?
      controller.controller_name == "habitations" && controller.action_name == "index"
    end

    def developments_index?
      controller.controller_name == "empreendimentos" && controller.action_name == "index"
    end

    def habitation_show?
      controller.controller_name == "habitations" && controller.action_name.in?(%w[show shared]) && controller.instance_variable_get(:@habitation).present?
    end

    def property_listing_identity
      return strategic_property_listing_identity if strategic_property_page.present?

      normalized = normalized_property_filters
      digest = Digest::SHA1.hexdigest(normalized.to_json)[0, 12]
      page_name = normalized.any? ? "imoveis:#{digest}" : "imoveis"
      canonical_key = self.class.property_listing_key(normalized)
      noindex = controller.instance_variable_get(:@habitations).try(:total_entries).to_i.zero?
      indexable = !noindex && self.class.indexable_property_filters?(normalized)

      {
        canonical_key: canonical_key,
        page_name: page_name,
        page_type: "property_listing",
        canonical_path: canonical_path("/imoveis", normalized),
        normalized_params: normalized,
        robots_index: indexable,
        robots_follow: true,
        title_fallback: controller.instance_variable_get(:@page_title),
        description_fallback: controller.instance_variable_get(:@page_description),
        keywords_fallback: controller.instance_variable_get(:@page_keywords)
      }
    end

    def developments_listing_identity
      return strategic_development_listing_identity if strategic_development_page.present?

      normalized = normalized_development_filters
      digest = Digest::SHA1.hexdigest(normalized.to_json)[0, 12]
      page_name = normalized.any? ? "empreendimentos:#{digest}" : "empreendimentos"
      canonical_key = normalized.any? ? "developments_index:#{digest}" : "empreendimentos"
      noindex = controller.instance_variable_get(:@empreendimentos).try(:total_entries).to_i.zero?
      indexable = !noindex && self.class.indexable_development_filters?(normalized)

      {
        canonical_key: canonical_key,
        page_name: page_name,
        page_type: "developments_index",
        canonical_path: canonical_path("/empreendimentos", normalized),
        normalized_params: normalized,
        robots_index: indexable,
        robots_follow: true,
        title_fallback: controller.instance_variable_get(:@page_title),
        description_fallback: controller.instance_variable_get(:@page_description),
        keywords_fallback: controller.instance_variable_get(:@page_keywords)
      }
    end

    def strategic_property_listing_identity
      slug = params[:seo_slug].to_s
      landing = strategic_property_page
      noindex = controller.instance_variable_get(:@habitations).try(:total_entries).to_i.zero?

      {
        canonical_key: "properties_landing:#{slug}",
        page_name: "imoveis:#{slug}",
        page_type: "property_landing",
        canonical_path: "/imoveis/#{slug}",
        normalized_params: landing[:params],
        robots_index: !noindex,
        robots_follow: true,
        title_fallback: landing[:title],
        description_fallback: landing[:description],
        keywords_fallback: landing[:label],
        intro_fallback: Seo::StrategicLanding.property_intro(landing)
      }
    end

    def strategic_development_listing_identity
      slug = params[:seo_slug].to_s
      landing = strategic_development_page
      noindex = controller.instance_variable_get(:@empreendimentos).try(:total_entries).to_i.zero?

      {
        canonical_key: "developments_landing:#{slug}",
        page_name: "empreendimentos:#{slug}",
        page_type: "development_landing",
        canonical_path: "/empreendimentos/#{slug}",
        normalized_params: landing[:params],
        robots_index: !noindex,
        robots_follow: true,
        title_fallback: landing[:title],
        description_fallback: landing[:description],
        keywords_fallback: landing[:label],
        intro_fallback: Seo::StrategicLanding.development_intro(landing)
      }
    end

    def property_show_identity
      habitation = controller.instance_variable_get(:@habitation)
      metadata = Seo::PropertyMetadataBuilder.new(habitation, development_units: controller.instance_variable_get(:@development_units)).attributes

      metadata.merge(
        normalized_params: {},
        robots_index: true,
        robots_follow: true,
        title_fallback: metadata[:meta_title],
        description_fallback: metadata[:meta_description],
        keywords_fallback: metadata[:meta_keywords],
        og_title_fallback: metadata[:og_title],
        og_description_fallback: metadata[:og_description],
        refresh_public_metadata: true
      )
    end

    def generic_identity
      normalized = normalized_generic_params
      path = request.path.presence || "/"
      digest_source = [controller.controller_name, controller.action_name, path, normalized].to_json
      digest = Digest::SHA1.hexdigest(digest_source)[0, 12]
      page_type = "#{controller.controller_name}_#{controller.action_name}"
      canonical_key = path == "/" ? "home" : "#{page_type}:#{digest}"

      {
        canonical_key: canonical_key,
        page_name: path == "/" ? "home" : "#{page_type}:#{digest}",
        page_type: page_type,
        canonical_path: canonical_path(path, normalized),
        normalized_params: normalized,
        robots_index: true,
        robots_follow: true,
        title_fallback: controller.instance_variable_get(:@page_title),
        description_fallback: controller.instance_variable_get(:@page_description),
        keywords_fallback: controller.instance_variable_get(:@page_keywords)
      }
    end

    def normalized_property_filters
      raw = params.to_unsafe_h.slice(*TRACKED_PROPERTY_FILTERS)
      self.class.normalize_hash(raw)
    end

    def normalized_development_filters
      self.class.normalize_hash(params.to_unsafe_h.slice("q", "city", "cidade", "neighborhood", "bairro", "characteristics"))
    end

    def normalized_generic_params
      self.class.normalize_hash(params.to_unsafe_h.except("id", "page", *request.path_parameters.keys.map(&:to_s)).reject { |key, _| key.to_s.match?(IGNORED_PARAMS) })
    end

    def self.normalize_hash(hash)
      hash.each_with_object({}) do |(key, value), result|
        next if key.to_s.match?(IGNORED_PARAMS)

        normalized = normalize_value(value)
        next if normalized.blank?

        result[key.to_s] = normalized
      end.sort.to_h
    end

    def self.normalize_value(value)
      case value
      when Array
        value.flat_map { |item| normalize_value(item) }.reject(&:blank?).map(&:to_s).map(&:strip).sort.uniq
      when Hash, ActionController::Parameters
        normalize_hash(value.to_h)
      else
        value.to_s.strip
      end
    end

    def canonical_path(path, normalized)
      return path if normalized.blank?

      pairs = normalized.flat_map do |key, value|
        Array(value).map { |item| [Array(value).size > 1 ? "#{key}[]" : key, item] }
      end
      query = URI.encode_www_form(pairs)
      "#{path}?#{query}"
    end

    def strategic_property_page
      @strategic_property_page ||= Seo::StrategicLanding.property(params[:seo_slug])
    end

    def strategic_development_page
      @strategic_development_page ||= Seo::StrategicLanding.development(params[:seo_slug])
    end

    def self.indexable_property_filters?(normalized)
      return true if normalized.blank?
      return false if normalized.key?("search")
      return false if (normalized.keys - INDEXABLE_PROPERTY_FILTERS).any?
      return false if normalized.keys.size > 3

      normalized.key?("city") || normalized.key?("cidade") ||
        normalized.key?("neighborhood") || normalized.key?("bairro") ||
        normalized.key?("characteristics") || normalized.key?("category") ||
        normalized.key?("tipo")
    end

    def self.indexable_development_filters?(normalized)
      return true if normalized.blank?
      return false if normalized.key?("q")
      return false if (normalized.keys - INDEXABLE_DEVELOPMENT_FILTERS).any?
      return false if normalized.keys.size > 2

      normalized.key?("city") || normalized.key?("cidade") ||
        normalized.key?("neighborhood") || normalized.key?("bairro") ||
        normalized.key?("characteristics")
    end

  end
end
