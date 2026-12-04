module PublicSite
  class NeighborhoodProperties
    LIMIT = 6
    PRICE_COLUMNS = %i[valor_venda_cents valor_locacao_cents].freeze

    def initialize(tenant:, city:, neighborhood:, price_column:, excluded_ids:)
      raise ArgumentError, "Coluna de preço inválida" unless PRICE_COLUMNS.include?(price_column)

      @tenant, @location, @price_column = tenant, "#{neighborhood} - #{city}", price_column
      @excluded_ids = excluded_ids.map(&:to_i).uniq
    end

    def call
      version = PublicSite::PageVersion.current(tenant.id)
      # Mais candidatos que exclusões preserva os mesmos seis resultados por imóvel.
      count = LIMIT + excluded_ids.size
      key = ["public_neighborhood_candidates/v1", tenant.id, version, location, price_column, count]
      ids = if version.present?
        Rails.cache.fetch(key, expires_in: 10.minutes) { candidate_ids(count) }
      else
        candidate_ids(count)
      end

      tenant.habitations.public_property_listable.where(price_column => 1..)
        .where(id: (ids - excluded_ids).first(LIMIT)).newest_first
    end

    private

    attr_reader :tenant, :location, :price_column, :excluded_ids

    def candidate_ids(count)
      tenant.habitations.public_property_listable.by_public_locations([location])
        .where(price_column => 1..).newest_first.limit(count).pluck(:id)
    end
  end
end
