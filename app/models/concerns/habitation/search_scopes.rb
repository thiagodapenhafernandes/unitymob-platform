module Habitation::SearchScopes
  extend ActiveSupport::Concern

  UNIQUE_FEATURES_ARRAY_SQL = "CASE " \
                              "WHEN pg_typeof(habitations.caracteristica_unica)::text = 'text[]' " \
                              "THEN COALESCE(habitations.caracteristica_unica::text[], ARRAY[]::text[]) " \
                              "ELSE string_to_array(COALESCE(habitations.caracteristica_unica::text, ''), ',') " \
                              "END".freeze
  CHARACTERISTIC_VALUES_SQL = <<~SQL.squish.freeze
    SELECT value FROM jsonb_each_text(
      CASE WHEN jsonb_typeof(habitations.caracteristicas) = 'object'
      THEN habitations.caracteristicas ELSE '{}'::jsonb END
    )
    UNION ALL
    SELECT value FROM jsonb_array_elements_text(
      CASE WHEN jsonb_typeof(habitations.caracteristicas) = 'array'
      THEN habitations.caracteristicas ELSE '[]'::jsonb END
    )
  SQL
  LOCATION_CITY_SQL = "COALESCE(NULLIF(TRIM(addresses.cidade), ''), NULLIF(TRIM(habitations.cidade), ''))".freeze
  LOCATION_NEIGHBORHOOD_SQL = "COALESCE(NULLIF(TRIM(addresses.bairro_comercial), ''), NULLIF(TRIM(habitations.bairro_comercial), ''), NULLIF(TRIM(addresses.bairro), ''), NULLIF(TRIM(habitations.bairro), ''))".freeze
  LOCATION_CITY_NORM_SQL = "LOWER(unaccent(#{LOCATION_CITY_SQL}))".freeze
  LOCATION_NEIGHBORHOOD_NORM_SQL = "LOWER(unaccent(#{LOCATION_NEIGHBORHOOD_SQL}))".freeze
  LOCATION_LABEL_NORM_SQL = "LOWER(unaccent(CONCAT_WS(' - ', #{LOCATION_NEIGHBORHOOD_SQL}, #{LOCATION_CITY_SQL})))".freeze
  
  included do
    # Scopes básicos de visibilidade
    # IMPORTANTE: Apenas imóveis com status válido para exibição pública
    scope :publicly_listable, -> {
      where(exibir_no_site_flag: true)
        .where(status: Habitation::PUBLIC_STATUSES)
    }
    scope :inactive_commercial_statuses, -> {
      where("LOWER(unaccent(COALESCE(habitations.status, ''))) ~ ?", Habitation::INACTIVE_COMMERCIAL_STATUS_REGEX)
    }
    scope :commercially_publishable, -> {
      where("NOT (LOWER(unaccent(COALESCE(habitations.status, ''))) ~ ?)", Habitation::INACTIVE_COMMERCIAL_STATUS_REGEX)
    }
    scope :shareable_commercial_selection, -> {
      where(status: Habitation::PUBLIC_STATUSES)
        .commercially_publishable
    }
    scope :public_filterable_locations, -> {
      publicly_listable
        .without_developments
        .where("habitations.valor_venda_cents > 0 OR habitations.valor_locacao_cents > 0")
    }
    scope :public_property_listable, -> {
      publicly_listable
        .without_developments
        .with_public_property_photos
        .with_public_listing_price
    }
    scope :active, -> {
      publicly_listable
        .with_photos
        .where(
          "(habitations.tipo = 'Empreendimento' AND EXISTS (" \
          "SELECT 1 FROM habitations units " \
          "WHERE units.codigo_empreendimento = habitations.codigo " \
          "AND units.tenant_id = habitations.tenant_id " \
          "AND units.exibir_no_site_flag = TRUE " \
          "AND units.status IN (?) " \
          "AND (units.valor_venda_cents > 0 OR units.valor_locacao_cents > 0) " \
          "AND (" \
          "  (jsonb_typeof(units.pictures) = 'array' AND jsonb_array_length(units.pictures) > 0) OR " \
          "  (jsonb_typeof(units.fotos_empreendimento) = 'array' AND jsonb_array_length(units.fotos_empreendimento) > 0) OR " \
          "  EXISTS (SELECT 1 FROM active_storage_attachments WHERE active_storage_attachments.record_id = units.id AND active_storage_attachments.record_type = 'Habitation')" \
          ")" \
          ")) OR " \
          "(COALESCE(habitations.tipo, '') <> 'Empreendimento' AND (habitations.valor_venda_cents > 0 OR habitations.valor_locacao_cents > 0))",
          Habitation::PUBLIC_STATUSES
        )
    }
    scope :without_developments, -> {
      where(
        "COALESCE(habitations.tipo, '') <> 'Empreendimento' " \
        "AND COALESCE(habitations.imovel_dwv, '') <> 'Sim'"
      )
    }
    scope :featured, -> { where(destaque_web_flag: true) }
    scope :home_corporate, -> {
      where(home_corporate_flag: true)
        .order(Arel.sql("COALESCE(home_corporate_position, 9999) ASC"), updated_at: :desc)
    }
    scope :lancamento, -> {
      where(
        "lancamento_flag = true OR EXISTS (" \
        "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
        "WHERE unaccent(feature) ILIKE unaccent('%lançamento%')" \
        ")"
      )
    }
    scope :na_planta, -> {
      where(
        "EXISTS (" \
        "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
        "WHERE unaccent(feature) ILIKE unaccent('%planta%')" \
        ")"
      )
    }
    scope :pronto, -> {
      where(
        "EXISTS (" \
        "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
        "WHERE unaccent(feature) ILIKE unaccent('%pronto%')" \
        ")"
      )
    }
    scope :em_construcao, -> {
      where(
        "EXISTS (" \
        "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
        "WHERE unaccent(feature) ILIKE unaccent('%construção%')" \
        ")"
      )
    }
    
    # Scope para imóveis com fotos públicas. Unidades vinculadas contam fotos
    # próprias e fotos do empreendimento para refletir a galeria pública.
    scope :with_photos, -> { 
      where(
        "((COALESCE(habitations.tipo, '') = 'Empreendimento' AND (" \
        "  (jsonb_typeof(pictures) = 'array' AND jsonb_array_length(pictures) > 0) OR " \
        "  (jsonb_typeof(fotos_empreendimento) = 'array' AND jsonb_array_length(fotos_empreendimento) > 0) OR " \
        "  EXISTS (SELECT 1 FROM active_storage_attachments WHERE active_storage_attachments.record_id = habitations.id AND active_storage_attachments.record_type = 'Habitation' AND active_storage_attachments.name = 'photos')" \
        ")) OR (COALESCE(habitations.tipo, '') <> 'Empreendimento' AND (" \
        "  (jsonb_typeof(pictures) = 'array' AND jsonb_array_length(pictures) > 0) OR " \
        "  (habitations.use_development_photos_flag IS TRUE AND NULLIF(BTRIM(habitations.codigo_empreendimento), '') IS NOT NULL AND jsonb_typeof(fotos_empreendimento) = 'array' AND jsonb_array_length(fotos_empreendimento) > 0) OR " \
        "  (habitations.use_development_photos_flag IS TRUE AND EXISTS (" \
        "    SELECT 1 FROM habitations developments " \
        "    WHERE developments.codigo = habitations.codigo_empreendimento " \
        "      AND developments.tenant_id = habitations.tenant_id " \
        "      AND COALESCE(developments.tipo, '') = 'Empreendimento' " \
        "      AND (" \
        "        (jsonb_typeof(developments.pictures) = 'array' AND jsonb_array_length(developments.pictures) > 0) OR " \
        "        (jsonb_typeof(developments.fotos_empreendimento) = 'array' AND jsonb_array_length(developments.fotos_empreendimento) > 0) OR " \
        "        EXISTS (SELECT 1 FROM active_storage_attachments dev_attachments WHERE dev_attachments.record_id = developments.id AND dev_attachments.record_type = 'Habitation' AND dev_attachments.name = 'photos')" \
        "      )" \
        "  )) OR " \
        "  EXISTS (SELECT 1 FROM active_storage_attachments WHERE active_storage_attachments.record_id = habitations.id AND active_storage_attachments.record_type = 'Habitation' AND active_storage_attachments.name = 'photos')" \
        ")))"
      ) 
    }
    scope :with_public_property_photos, -> {
      where(
        "(" \
        "  (jsonb_typeof(pictures) = 'array' AND jsonb_array_length(pictures) > 0) OR " \
        "  (habitations.use_development_photos_flag IS TRUE AND NULLIF(BTRIM(habitations.codigo_empreendimento), '') IS NOT NULL AND jsonb_typeof(fotos_empreendimento) = 'array' AND jsonb_array_length(fotos_empreendimento) > 0) OR " \
        "  (habitations.use_development_photos_flag IS TRUE AND EXISTS (" \
        "    SELECT 1 FROM habitations developments " \
        "    WHERE developments.codigo = habitations.codigo_empreendimento " \
        "      AND developments.tenant_id = habitations.tenant_id " \
        "      AND COALESCE(developments.tipo, '') = 'Empreendimento' " \
        "      AND (" \
        "        (jsonb_typeof(developments.pictures) = 'array' AND jsonb_array_length(developments.pictures) > 0) OR " \
        "        (jsonb_typeof(developments.fotos_empreendimento) = 'array' AND jsonb_array_length(developments.fotos_empreendimento) > 0) OR " \
        "        EXISTS (SELECT 1 FROM active_storage_attachments dev_attachments WHERE dev_attachments.record_id = developments.id AND dev_attachments.record_type = 'Habitation' AND dev_attachments.name = 'photos')" \
        "      )" \
        "  )) OR " \
        "  EXISTS (SELECT 1 FROM active_storage_attachments WHERE active_storage_attachments.record_id = habitations.id AND active_storage_attachments.record_type = 'Habitation' AND active_storage_attachments.name = 'photos')" \
        ")"
      )
    }
    
    # Scope para imóveis com preço (venda ou locação)
    scope :with_price, -> { where("valor_venda_cents > 0 OR valor_locacao_cents > 0") }
    scope :with_public_listing_price, -> { where("valor_venda_cents > 0 OR valor_locacao_cents > 0") }
    
    # Scopes por tipo de transação (baseado em preço)
    scope :for_sale, -> { where("valor_venda_cents > 0") }
    scope :for_daily_rental, -> { where(status: "Diária").or(where(status: "Aluguel", intake_modalidade: "locacao_diaria")) }
    scope :for_rent, -> { where("valor_locacao_cents > 0") }

    # Imóveis do corretor: vínculo direto ou captador nas atribuições
    # (mesma união do corretor exibido no imóvel).
    scope :by_broker, ->(broker) {
      where(admin_user_id: broker.id).or(
        where(id: HabitationBrokerAssignment.captador.where(admin_user_id: broker.id).select(:habitation_id))
      )
    }
    
    # Scopes por categoria (com unaccent)
    scope :by_category, ->(category) { 
      if category.is_a?(Array)
        clean = category.reject(&:blank?).map { |item| item.to_s.strip }
        if clean.any?
          relation = none
          regular_categories = clean

          if clean.any? { |item| item.casecmp("Empreendimento").zero? }
            relation = relation.or(where(tipo: "Empreendimento"))
            regular_categories = regular_categories.reject { |item| item.casecmp("Empreendimento").zero? }
          end

          if clean.any? { |item| item.casecmp("Garden").zero? }
            relation = relation.or(garden)
            regular_categories = regular_categories.reject { |item| item.casecmp("Garden").zero? }
          end

          if clean.any? { |item| item.casecmp("Diferenciado").zero? }
            relation = relation.or(diferenciado)
            regular_categories = regular_categories.reject { |item| item.casecmp("Diferenciado").zero? }
          end

          if regular_categories.any?
            relation.or(where("unaccent(categoria) IN (SELECT unaccent(n) FROM unnest(ARRAY[?]) AS n)", regular_categories))
          else
            relation
          end
        else
          all
        end
      elsif category.present?
        if category.to_s.casecmp("Empreendimento").zero?
          where(tipo: "Empreendimento")
        elsif category.to_s.casecmp("Garden").zero?
          garden
        elsif category.to_s.casecmp("Diferenciado").zero?
          diferenciado
        else
          where("unaccent(categoria) ILIKE unaccent(?)", category)
        end
      else
        all
      end
    }
    scope :apartamentos, -> { where("unaccent(categoria) ILIKE unaccent(?)", "%apartamento%") }
    scope :casas, -> { where("unaccent(categoria) ILIKE unaccent(?)", "%casa%") }
    scope :terrenos, -> { where("unaccent(categoria) ILIKE unaccent(?)", "%terreno%") }
    scope :comerciais, -> { where("unaccent(categoria) ILIKE unaccent(?)", "%comercial%") }
    
    # Scopes por localização (com unaccent e busca flexível)
    scope :by_city, ->(city) { 
      if city.is_a?(Array)
        clean = normalize_location_values(city)
        if clean.any?
          left_outer_joins(:address).where("#{LOCATION_CITY_NORM_SQL} IN (?)", clean)
        else
          all
        end
      elsif city.present?
        left_outer_joins(:address).where("#{LOCATION_CITY_NORM_SQL} ILIKE ?", "%#{normalize_location_value(city)}%")
      else
        all
      end
    }
    scope :by_neighborhood, ->(neighborhood) { 
      if neighborhood.is_a?(Array)
        neighborhood_clean = normalize_location_values(neighborhood)
        if neighborhood_clean.any?
          left_outer_joins(:address).where("#{LOCATION_NEIGHBORHOOD_NORM_SQL} IN (?) OR #{LOCATION_LABEL_NORM_SQL} IN (?)", neighborhood_clean, neighborhood_clean)
        else
          all
        end
      elsif neighborhood.present?
        normalized = normalize_location_value(neighborhood)
        left_outer_joins(:address).where("#{LOCATION_NEIGHBORHOOD_NORM_SQL} ILIKE ? OR #{LOCATION_LABEL_NORM_SQL} ILIKE ?", "%#{normalized}%", "%#{normalized}%")
      else
        all
      end
    }
    scope :by_public_locations, ->(locations) {
      normalized_locations = normalize_location_values(locations)
      if normalized_locations.any?
        left_outer_joins(:address).where(
          "#{LOCATION_CITY_NORM_SQL} IN (:locations) OR " \
          "#{LOCATION_NEIGHBORHOOD_NORM_SQL} IN (:locations) OR " \
          "#{LOCATION_LABEL_NORM_SQL} IN (:locations)",
          locations: normalized_locations
        )
      else
        all
      end
    }
    # Construtora pelo nome exato (sem diferenciar caixa/acento), como aparece
    # no catálogo do menu (PublicSite::CatalogNavigation).
    scope :by_constructor, ->(names) {
      values = Array(names).map { |name| name.to_s.strip }.reject(&:empty?)
      next all if values.empty?

      where("unaccent(LOWER(TRIM(habitations.construtora))) IN (#{(['unaccent(LOWER(?))'] * values.size).join(', ')})", *values)
    }

    scope :by_development, ->(development) {
      terms = normalize_location_values(development)

      if terms.any?
        values = []
        conditions = terms.map do |term|
          pattern = "%#{term}%"
          values.concat([pattern, pattern, pattern, pattern, pattern])

          "LOWER(unaccent(COALESCE(habitations.nome_empreendimento, ''))) ILIKE ? OR " \
            "LOWER(unaccent(COALESCE(habitations.codigo_empreendimento, ''))) ILIKE ? OR " \
            "EXISTS (" \
            "SELECT 1 FROM habitations developments " \
            "WHERE developments.codigo = habitations.codigo_empreendimento " \
            "AND developments.tenant_id = habitations.tenant_id " \
            "AND COALESCE(developments.tipo, '') = 'Empreendimento' " \
            "AND (" \
            "LOWER(unaccent(COALESCE(developments.nome_empreendimento, ''))) ILIKE ? OR " \
            "LOWER(unaccent(COALESCE(developments.titulo_anuncio, ''))) ILIKE ? OR " \
            "LOWER(unaccent(COALESCE(developments.codigo, ''))) ILIKE ?" \
            ")" \
            ")"
        end.join(" OR ")

        where(conditions, *values)
      else
        all
      end
    }
    scope :by_state, ->(state) { left_outer_joins(:address).where("COALESCE(addresses.uf, habitations.uf) = ?", state) if state.present? }
    
    # Scopes por características
    scope :with_min_bedrooms, ->(count) { where("dormitorios_qtd >= ?", count) if count.present? }
    scope :with_min_suites, ->(count) { where("suites_qtd >= ?", count) if count.present? }
    scope :with_min_bathrooms, ->(count) { where("banheiros_qtd >= ?", count) if count.present? }
    scope :with_min_parking, ->(count) { where("vagas_qtd >= ?", count) if count.present? }
    scope :with_bedrooms, ->(count) { where(dormitorios_qtd: Array(count).map(&:to_i)) if Array(count).compact_blank.present? }
    scope :with_suites, ->(count) { where(suites_qtd: Array(count).map(&:to_i)) if Array(count).compact_blank.present? }
    scope :with_parking, ->(count) { where(vagas_qtd: Array(count).map(&:to_i)) if Array(count).compact_blank.present? }
    scope :with_bathrooms, ->(count) { where(banheiros_qtd: Array(count).map(&:to_i)) if Array(count).compact_blank.present? }
    
    # Scopes por área
    scope :with_min_area, ->(area) { where("area_total_m2 >= ?", area) if area.present? }
    scope :with_max_area, ->(area) { where("area_total_m2 <= ?", area) if area.present? }
    scope :by_area_range, ->(min, max) {
      query = all
      query = query.where("area_total_m2 >= ?", min) if min.present?
      query = query.where("area_total_m2 <= ?", max) if max.present?
      query
    }
    
    # Scopes por preço
    scope :with_min_price, ->(price) {
      return unless price.present?
      # Remove pontos de formatação antes de converter
      price_cents = price.to_s.gsub(/[^\d]/, '').to_i * 100
      where("valor_venda_cents >= ? OR valor_locacao_cents >= ?", price_cents, price_cents)
    }
    scope :with_max_price, ->(price) {
      return unless price.present?
      # Remove pontos de formatação antes de converter
      price_cents = price.to_s.gsub(/[^\d]/, '').to_i * 100
      where("valor_venda_cents <= ? OR valor_locacao_cents <= ?", price_cents, price_cents)
    }
    scope :by_price_range, ->(min, max) {
      query = all
      if min.present?
        # Remove pontos de formatação antes de converter
        min_cents = min.to_s.gsub(/[^\d]/, '').to_i * 100
        query = query.where("valor_venda_cents >= ? OR valor_locacao_cents >= ?", min_cents, min_cents)
      end
      if max.present?
        # Remove pontos de formatação antes de converter
        max_cents = max.to_s.gsub(/[^\d]/, '').to_i * 100
        query = query.where("valor_venda_cents <= ? OR valor_locacao_cents <= ?", max_cents, max_cents)
      end
      query
    }
    
    # Scopes por flags
    scope :mobiliado, -> { where("mobiliado_flag = true OR caracteristicas ? 'mobiliado'") }
    scope :aceita_permuta, -> { where(aceita_permuta_flag: true) }
    scope :aceita_financiamento, -> { where(aceita_financiamento_flag: true) }
    
    # Scope para busca de texto robusta (com unaccent)
    scope :search_text, ->(query) {
      if query.present?
        sanitized = query.strip
        left_outer_joins(:address).where(
          "unaccent(titulo_anuncio) ILIKE unaccent(:q) OR " \
          "unaccent(descricao_web) ILIKE unaccent(:q) OR " \
          "unaccent(COALESCE(addresses.logradouro, habitations.endereco)) ILIKE unaccent(:q) OR " \
          "unaccent(#{LOCATION_NEIGHBORHOOD_SQL}) ILIKE unaccent(:q) OR " \
          "unaccent(COALESCE(addresses.cidade, habitations.cidade)) ILIKE unaccent(:q) OR " \
          "unaccent(nome_empreendimento) ILIKE unaccent(:q) OR " \
          "EXISTS (" \
          "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
          "WHERE unaccent(feature) ILIKE unaccent(:q)" \
          ") OR " \
          "codigo ILIKE :q",
          q: "%#{sanitized}%"
        )
      end
    }

    scope :admin_search_text, ->(query) {
      sanitized = query.to_s.squish
      if sanitized.present?
        phrase = "%#{sanitize_sql_like(sanitized)}%"
        terms = sanitized
          .split(/\s+/)
          .map { |term| term.strip }
          .reject(&:blank?)
          .uniq
          .first(6)

        searchable_text_sql = <<~SQL.squish
          CONCAT_WS(' ',
            habitations.codigo,
            habitations.codigo_empreendimento,
            habitations.titulo_anuncio,
            habitations.descricao_web,
            habitations.nome_empreendimento,
            COALESCE(NULLIF(TRIM(addresses.tipo_endereco), ''), NULLIF(TRIM(habitations.tipo_endereco), '')),
            COALESCE(NULLIF(TRIM(addresses.logradouro), ''), NULLIF(TRIM(habitations.endereco), '')),
            COALESCE(NULLIF(TRIM(addresses.numero), ''), NULLIF(TRIM(habitations.numero), '')),
            COALESCE(NULLIF(TRIM(addresses.cep), ''), NULLIF(TRIM(habitations.cep), '')),
            COALESCE(NULLIF(TRIM(addresses.bairro), ''), NULLIF(TRIM(habitations.bairro), '')),
            COALESCE(NULLIF(TRIM(addresses.bairro_comercial), ''), NULLIF(TRIM(habitations.bairro_comercial), '')),
            COALESCE(NULLIF(TRIM(addresses.cidade), ''), NULLIF(TRIM(habitations.cidade), '')),
            COALESCE((
              SELECT developments.nome_empreendimento
              FROM habitations developments
              WHERE developments.codigo = habitations.codigo_empreendimento
                AND developments.tenant_id = habitations.tenant_id
              LIMIT 1
            ), '')
          )
        SQL

        bindings = { admin_search_phrase: phrase }
        term_conditions = terms.each_with_index.map do |term, index|
          key = :"admin_search_term_#{index}"
          bindings[key] = "%#{sanitize_sql_like(term)}%"
          "unaccent(#{searchable_text_sql}) ILIKE unaccent(:#{key})"
        end

        token_condition = term_conditions.any? ? " OR (#{term_conditions.join(' AND ')})" : ""

        left_outer_joins(:address).where(
          "unaccent(#{searchable_text_sql}) ILIKE unaccent(:admin_search_phrase)#{token_condition}",
          bindings
        )
      else
        all
      end
    }
    
    # Busca em características JSONB (frente mar, quadra mar, varanda, etc)
    scope :search_characteristics, ->(query) {
      if query.present?
        sanitized = query.strip.downcase
        where(
          "EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE unaccent(?))",
          "%#{sanitized}%"
        )
      end
    }
    
    # Busca em infraestrutura JSONB
    scope :search_infrastructure, ->(query) {
      if query.present?
        sanitized = query.strip.downcase
        where(
          "jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ILIKE unaccent(?))",
          "%#{sanitized}%"
        )
      end
    }
    
    # Características de localização precisam ser explícitas, sem inferir pela descrição.
    scope :with_exact_location_characteristic, ->(labels) {
      where(<<~SQL.squish, labels)
        EXISTS (
          SELECT 1 FROM (
            #{CHARACTERISTIC_VALUES_SQL}
            UNION ALL
            SELECT key AS value FROM jsonb_each_text(
              CASE WHEN jsonb_typeof(habitations.caracteristicas) = 'object'
              THEN habitations.caracteristicas ELSE '{}'::jsonb END
            ) WHERE lower(value) IN ('true', '1', 'sim')
            UNION ALL
            SELECT unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS value
          ) AS location_features
          WHERE regexp_replace(lower(unaccent(value)), '[^a-z0-9]', '', 'g') IN (?)
        )
      SQL
    }

    # Frente Mar = primeira linha; vista para o mar não comprova essa localização.
    scope :frente_mar, -> {
      where("frente_mar_avenida_atlantica_flag = true")
        .or(with_exact_location_characteristic(%w[frentemar frenteaomar frenteparaomar frentemaravenidaatlantica]))
    }

    # Vista Mar = Vista para o mar (qualquer posição)
    scope :vista_mar, lambda {
      where("caracteristicas ? 'vista_mar' OR vista_mar_flag = true")
    }

    scope :quadra_mar, -> {
      where("quadra_mar_flag = true")
        .or(with_exact_location_characteristic(%w[quadramar quadradomar]))
    }

    # Sacada
    scope :sacada, lambda {
      where("caracteristicas ? 'sacada' OR varanda_gourmet_flag = true")
    }

    # Decorado
    scope :decorado, lambda {
      where("decorado_flag = true OR caracteristicas ? 'decorado'")
    }

    # Garden
    scope :garden, lambda {
      where(garden_flag: true)
    }

    scope :diferenciado, lambda {
      where(
        "unaccent(categoria) ILIKE unaccent('Diferenciado') OR " \
        "caracteristicas ? 'Diferenciado' OR " \
        "EXISTS (" \
        "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
        "WHERE unaccent(feature) ILIKE unaccent('Diferenciado')" \
        ")"
      )
    }

    # Super destaque
    scope :festival, lambda {
      where(Habitation.physical_column_name(:festival_flag) => true)
    }

    # Compatibilidade para filtros antigos da publicação comercial.
    scope :exibir_site_portal, lambda {
      where(exibir_no_site_flag: true)
    }

    # Oportunidade (Preço Reduzido)
    scope :opportunity, lambda {
      where(
        "(COALESCE(valor_venda_anterior_cents, 0) > COALESCE(valor_venda_cents, 0) AND COALESCE(valor_venda_cents, 0) > 0) OR " \
        "(COALESCE(valor_locacao_anterior_cents, 0) > COALESCE(valor_locacao_cents, 0) AND COALESCE(valor_locacao_cents, 0) > 0)"
      )
    }
    
    scope :varanda, -> { 
      where("caracteristicas->> 'varanda' = 'true' OR " \
            "varanda_gourmet_flag = true OR " \
            "EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%varanda%')")
    }
    
    # Outras características via JSONB
    scope :churrasqueira, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%churrasqueira%') OR " \
            "(jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ILIKE '%churrasqueira%'))")
    }

    scope :cozinha_gourmet_churrasqueira, -> {
      where(
        "(" \
        "searchable_features LIKE '%cozinha%churrasqueir%' OR " \
        "searchable_features LIKE '%cozinha%gourmet%churrasqueir%' OR " \
        "((searchable_features LIKE '%cozinha%gourmet%' OR searchable_features LIKE '%gourmet%') " \
        "AND searchable_features LIKE '%churrasqueir%')" \
        ")"
      )
    }
    
    scope :sacada, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%sacada%')")
    }
    
    scope :decorado, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%decorado%')")
    }
    
    scope :vista_mar, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%vista%mar%')")
    }
    
    scope :closet, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%closet%')")
    }
    
    scope :semi_mobiliado, -> {
      where(
        "LOWER(unaccent(COALESCE(habitations.searchable_features, ''))) LIKE '%semi%mobiliad%' OR " \
        "(jsonb_typeof(habitations.caracteristicas) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(habitations.caracteristicas) value WHERE LOWER(unaccent(value)) LIKE '%semi%mobiliad%')) OR " \
        "(jsonb_typeof(habitations.caracteristicas) = 'object' AND EXISTS (SELECT 1 FROM jsonb_each_text(habitations.caracteristicas) kv WHERE LOWER(unaccent(CONCAT_WS(' ', kv.key, kv.value))) LIKE '%semi%mobiliad%')) OR " \
        "EXISTS (SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature WHERE LOWER(unaccent(feature)) LIKE '%semi%mobiliad%')"
      )
    }
    
    scope :lavabo, -> {
      where("lavabo_flag = true OR " \
            "EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%lavabo%')")
    }
    
    scope :lavanderia, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%lavanderia%')")
    }

    scope :sol_manha, -> {
      where(
        "unaccent(lower(COALESCE(face, ''))) IN ('leste', 'nordeste', 'sudeste') OR " \
        "EXISTS (SELECT 1 FROM jsonb_each_text(CASE WHEN jsonb_typeof(caracteristicas) = 'object' THEN caracteristicas ELSE '{}'::jsonb END) kv WHERE unaccent(lower(kv.key)) ILIKE unaccent('%sol%manha%') OR unaccent(lower(kv.value)) ILIKE unaccent('%sol%manha%') OR unaccent(lower(kv.key)) ILIKE unaccent('%sol%matinal%') OR unaccent(lower(kv.value)) ILIKE unaccent('%sol%matinal%')) OR " \
        "unaccent(lower(COALESCE(descricao_web, ''))) ILIKE unaccent('%sol%manha%')"
      )
    }

    scope :sol_tarde, -> {
      where(
        "unaccent(lower(COALESCE(face, ''))) IN ('oeste', 'noroeste', 'sudoeste') OR " \
        "EXISTS (SELECT 1 FROM jsonb_each_text(CASE WHEN jsonb_typeof(caracteristicas) = 'object' THEN caracteristicas ELSE '{}'::jsonb END) kv WHERE unaccent(lower(kv.key)) ILIKE unaccent('%sol%tarde%') OR unaccent(lower(kv.value)) ILIKE unaccent('%sol%tarde%')) OR " \
        "unaccent(lower(COALESCE(descricao_web, ''))) ILIKE unaccent('%sol%tarde%')"
      )
    }

    scope :sol_dia_todo, -> {
      where(
        "unaccent(lower(COALESCE(face, ''))) = 'norte' OR " \
        "EXISTS (SELECT 1 FROM jsonb_each_text(CASE WHEN jsonb_typeof(caracteristicas) = 'object' THEN caracteristicas ELSE '{}'::jsonb END) kv WHERE unaccent(lower(kv.key)) ILIKE unaccent('%sol%dia%todo%') OR unaccent(lower(kv.value)) ILIKE unaccent('%sol%dia%todo%') OR unaccent(lower(kv.key)) ILIKE unaccent('%sol%manha%tarde%') OR unaccent(lower(kv.value)) ILIKE unaccent('%sol%manha%tarde%')) OR " \
        "unaccent(lower(COALESCE(descricao_web, ''))) ILIKE unaccent('%sol%dia%todo%') OR " \
        "unaccent(lower(COALESCE(descricao_web, ''))) ILIKE unaccent('%sol%manha%tarde%')"
      )
    }

    scope :dependencia_empregada, -> {
      where(
        "EXISTS (" \
        "SELECT 1 FROM jsonb_each_text(CASE WHEN jsonb_typeof(caracteristicas) = 'object' THEN caracteristicas ELSE '{}'::jsonb END) kv " \
        "WHERE unaccent(lower(kv.key)) ILIKE unaccent('%depend%empreg%') " \
        "OR unaccent(lower(kv.value)) ILIKE unaccent('%depend%empreg%') " \
        "OR unaccent(lower(kv.key)) ILIKE unaccent('%dep%empreg%') " \
        "OR unaccent(lower(kv.value)) ILIKE unaccent('%dep%empreg%') " \
        "OR unaccent(lower(kv.key)) ILIKE unaccent('%quarto%empreg%') " \
        "OR unaccent(lower(kv.value)) ILIKE unaccent('%quarto%empreg%')" \
        ")"
      )
    }
    
    scope :hidromassagem, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%hidromassagem%') OR " \
            "(jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ILIKE '%hidromassagem%'))")
    }
    
    scope :piscina, -> {
      where("piscina_flag = true OR " \
            "EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%piscina%') OR " \
            "(jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ILIKE '%piscina%'))")
    }
    
    # Recarga de carro elétrico quase nunca vem marcada como característica;
    # aparece no texto ("tomada para carro elétrico na garagem"), então a busca
    # olha características, infraestrutura e as descrições do imóvel (coluna
    # importada e o rich text descricao_web) e do empreendimento.
    ELECTRIC_CAR_PATTERN = "(carro|veiculo)s? eletric|wallbox|eletroposto".freeze
    scope :carro_eletrico, -> {
      where("EXISTS (SELECT 1 FROM jsonb_each_text(CASE WHEN jsonb_typeof(caracteristicas) = 'object' THEN caracteristicas ELSE '{}'::jsonb END) WHERE unaccent(lower(value)) ~ :pattern) OR " \
            "(jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ~ :pattern)) OR " \
            "unaccent(lower(COALESCE(descricao_web, ''))) ~ :pattern OR " \
            "unaccent(lower(COALESCE(descricao_empreendimento, ''))) ~ :pattern OR " \
            "EXISTS (SELECT 1 FROM action_text_rich_texts rt WHERE rt.record_type = 'Habitation' AND rt.record_id = habitations.id " \
            "AND rt.name = 'descricao_web' AND unaccent(lower(rt.body)) ~ :pattern)",
            pattern: ELECTRIC_CAR_PATTERN)
    }

    scope :sala_estar, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%sala%estar%')")
    }
    
    scope :sala_jantar, -> {
      where("EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE '%sala%jantar%')")
    }
    
    # Scopes de ordenação
    scope :newest_first, -> { order(data_atualizacao_crm: :desc, created_at: :desc) }
    scope :oldest_first, -> { order(data_atualizacao_crm: :asc, created_at: :asc) }
    scope :price_asc, ->(transaction_type = nil) { order(Arel.sql(public_price_sort_sql("ASC", transaction_type))) }
    scope :price_desc, ->(transaction_type = nil) { order(Arel.sql(public_price_sort_sql("DESC", transaction_type))) }
    scope :area_asc, -> { order(area_total_m2: :asc) }
    scope :area_desc, -> { order(area_total_m2: :desc) }
    
    # Scope para empreendimentos
    scope :empreendimentos, -> { where(tipo: 'Empreendimento') }

    # Empreendimentos publicos com foto e pelo menos 1 unidade disponivel
    scope :empreendimentos_publicos, -> {
      empreendimentos
        .where(exibir_no_site_flag: true)
        .with_development_images
        .with_available_units
    }

    scope :with_development_images, -> {
      where(
        "(jsonb_typeof(fotos_empreendimento) = 'array' AND jsonb_array_length(fotos_empreendimento) > 0) OR " \
        "(jsonb_typeof(pictures) = 'array' AND jsonb_array_length(pictures) > 0)"
      )
    }

    scope :with_available_units, -> {
      where(
        "EXISTS (" \
        "SELECT 1 FROM habitations units " \
        "WHERE units.codigo_empreendimento = habitations.codigo " \
        "AND units.tenant_id = habitations.tenant_id " \
        "AND units.exibir_no_site_flag = TRUE " \
        "AND units.status IN (?) " \
        "AND (units.valor_venda_cents > 0 OR units.valor_locacao_cents > 0) " \
        "AND (" \
        "  (jsonb_typeof(units.pictures) = 'array' AND jsonb_array_length(units.pictures) > 0) OR " \
        "  (jsonb_typeof(units.fotos_empreendimento) = 'array' AND jsonb_array_length(units.fotos_empreendimento) > 0) OR " \
        "  EXISTS (SELECT 1 FROM active_storage_attachments WHERE active_storage_attachments.record_id = units.id AND active_storage_attachments.record_type = 'Habitation')" \
        ")" \
        ")",
        Habitation::PUBLIC_STATUSES
      )
    }
    scope :unidades, -> { where.not(codigo_empreendimento: nil) }
    scope :imoveis_individuais, -> { where(codigo_empreendimento: nil, tipo: 'Unitário').or(where(tipo: nil)) }
  end
  
  class_methods do
    def normalize_location_value(value)
      I18n.transliterate(value.to_s.strip).downcase
    end

    def normalize_location_values(values)
      Array(values).map { |value| normalize_location_value(value) }.reject(&:blank?).uniq
    end

    def public_location_options
      rows = public_filterable_locations
        .left_outer_joins(:address)
        .distinct
        .pluck(Arel.sql("#{LOCATION_CITY_SQL} AS cidade_nome, #{LOCATION_NEIGHBORHOOD_SQL} AS bairro_nome"))

      city_labels = canonical_location_labels(rows.map(&:first))
      neighborhood_labels = canonical_location_labels(rows.filter_map do |city, neighborhood|
        next if city.blank? || neighborhood.blank?

        "#{neighborhood.to_s.strip} - #{city.to_s.strip}"
      end)

      cities = city_labels.map { |label| { type: "city", label: label, value: label } }
      neighborhoods = neighborhood_labels.map { |label| { type: "neighborhood", label: label, value: label } }

      (cities + neighborhoods)
        .uniq { |item| [item[:type], normalize_location_value(item[:value])] }
        .sort_by { |item| [item[:type] == "city" ? 0 : 1, normalize_location_value(item[:label])] }
    end

    # Cidades com mais imóveis públicos e seus bairros mais fortes, para os
    # links "imóveis nesta cidade" do detalhe. Rótulos no mesmo formato de
    # public_location_options, então cada link cai num filtro city[] válido.
    def public_city_link_groups(cities: 3, neighborhoods: 5)
      rows = public_filterable_locations
        .left_outer_joins(:address)
        .group(Arel.sql(LOCATION_CITY_SQL), Arel.sql(LOCATION_NEIGHBORHOOD_SQL))
        .count
        .map { |(city, neighborhood), count| [city.to_s.strip, neighborhood.to_s.strip, count] }
        .reject { |city, _, _| city.empty? }

      rows.group_by { |city, _, _| location_normalize_key(city) }
        .map do |_key, city_rows|
          city_label = titleize_location(most_common_location_label(city_rows.map(&:first)))
          top_neighborhoods = city_rows
            .reject { |_, neighborhood, _| neighborhood.empty? }
            .group_by { |_, neighborhood, _| location_normalize_key(neighborhood) }
            .map { |_nkey, n_rows| [titleize_location(most_common_location_label(n_rows.map { _1[1] })), n_rows.sum(&:last)] }
            .sort_by { |_label, count| -count }
            .first(neighborhoods)
            .map { |label, count| { label: label, value: "#{label} - #{city_label}", count: count } }

          { label: city_label, value: city_label, count: city_rows.sum(&:last), neighborhoods: top_neighborhoods }
        end
        .sort_by { |group| -group[:count] }
        .first(cities)
    end

    def canonical_location_labels(values)
      values
        .map(&:to_s)
        .reject { |value| value.strip.empty? }
        .group_by { |value| location_normalize_key(value) }
        .map { |_key, variants| titleize_location(most_common_location_label(variants)) }
        .uniq
        .sort_by { |label| location_normalize_key(label) }
    end

    def titleize_location(value)
      small_words = %w[de da do das dos e]
      value.to_s.strip.split(/\s+/).each_with_index.map do |word, index|
        downcased_word = word.downcase
        if index.positive? && small_words.include?(downcased_word)
          downcased_word
        else
          downcased_word[0].to_s.upcase + downcased_word[1..].to_s
        end
      end.join(" ")
    end

    def location_normalize_key(value)
      I18n.transliterate(value.to_s).downcase.gsub(/\s+/, " ").strip
    end

    def most_common_location_label(values)
      values
        .map { |value| value.to_s.strip }
        .max_by { |value| [values.count(value), value.length] }
    end

    # Ordenação por preço segue o contexto da busca: na aba de venda ordena
    # pelo valor de venda e na de locação pelo valor de locação. Sem filtro de
    # transação usa a mesma regra do card público (venda primeiro, senão
    # locação) para a ordem bater com o preço exibido. O LEAST anterior
    # colocava imóveis de venda milionários no topo do "Menor valor" por
    # causa de um valor residual de locação.
    def public_price_sort_sql(direction, transaction_type = nil)
      normalized_direction = direction.to_s.upcase == "DESC" ? "DESC" : "ASC"
      price_sql =
        case transaction_type.to_s.downcase
        when "venda"
          "NULLIF(habitations.valor_venda_cents, 0)"
        when "aluguel", "locacao", "locação", "diaria"
          "NULLIF(habitations.valor_locacao_cents, 0)"
        else
          "COALESCE(NULLIF(habitations.valor_venda_cents, 0), NULLIF(habitations.valor_locacao_cents, 0))"
        end

      "#{price_sql} #{normalized_direction} NULLS LAST, habitations.data_atualizacao_crm DESC, habitations.created_at DESC"
    end

    # Busca avançada SUPER DINÂMICA combinando múltiplos filtros
    def advanced_search(params = {}, base_scope: nil, **filters)
      params = params.to_h.merge(filters).with_indifferent_access
      # Multiselects enviam [""] (campo oculto do Rails): sem limpar, `present?` é true e o filtro vazio zera a busca.
      params.keys.each { |key| params[key] = params[key].compact_blank if params[key].is_a?(Array) }
      query = base_scope || active # active já restringe a imóveis públicos com fotos e preço.

      # Busca por código exato ignora a aba Comprar/Alugar: quem digitou o
      # código quer aquele imóvel, seja de venda ou locação.
      exact_code = exact_public_code_in(query, params[:search].presence || params[:q].presence)

      # Tipo de transação
      query = query.for_sale if params[:transaction_type] == 'venda' && !exact_code
      if params[:transaction_type].in?(%w[aluguel locacao]) && !exact_code
        query = query.for_rent.where.not(id: query.for_daily_rental.reselect(:id))
      end
      
      query = query.for_daily_rental if params[:transaction_type] == "diaria" && !exact_code

      # Categoria
      query = query.by_category(params[:category]) if params[:category].present?
      
      # Localização (busca flexível - cidade OU bairro)
      if params[:city].present?
        if params[:city].is_a?(Array)
          query = query.by_public_locations(params[:city])
        else
          city_term = params[:city].to_s.strip
          query = query.left_outer_joins(:address).where(
            "#{LOCATION_CITY_NORM_SQL} ILIKE :term OR " \
            "#{LOCATION_NEIGHBORHOOD_NORM_SQL} ILIKE :term OR " \
            "#{LOCATION_LABEL_NORM_SQL} ILIKE :term OR " \
            "unaccent(nome_empreendimento) ILIKE unaccent(:term)",
            term: "%#{normalize_location_value(city_term)}%"
          )
        end
      end
      
      if params[:neighborhood].present?
        query = query.by_neighborhood(params[:neighborhood])
      end
      query = query.by_development(params[:development]) if params[:development].present?
      query = query.by_constructor(params[:constructor]) if params[:constructor].present?
      query = query.where(codigo: Array(params[:property_codes]).compact_blank.map(&:to_s)) if params[:property_codes].present?
      query = query.by_state(params[:state]) if params[:state].present?
      
      # Características numéricas
      query = query.with_min_bedrooms(params[:min_bedrooms]) if params[:min_bedrooms].present?
      query = query.with_min_suites(params[:min_suites]) if params[:min_suites].present?
      query = query.with_min_bathrooms(params[:min_bathrooms]) if params[:min_bathrooms].present?
      query = query.with_bathrooms(params[:bathrooms]) if params[:bathrooms].present?
      query = query.with_min_parking(params[:min_parking]) if params[:min_parking].present?
      query = query.with_bedrooms(params[:bedrooms]) if params[:bedrooms].present?
      query = query.with_suites(params[:suites]) if params[:suites].present?
      query = query.with_parking(params[:parking]) if params[:parking].present?
      
      # Área
      query = query.by_area_range(params[:min_area], params[:max_area]) if params[:min_area].present? || params[:max_area].present?
      
      # Característica Única (Badge Match)
      if params[:caracteristica_unica].present?
        feature_terms = Array(params[:caracteristica_unica]).reject(&:blank?)
        query = query.where(
          feature_terms.map {
            "EXISTS (" \
            "SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature " \
            "WHERE unaccent(feature) ILIKE unaccent(?)" \
            ")"
          }.join(" OR "),
          *feature_terms.map { |term| "%#{term}%" }
        )
      end

      # Preço Target (Range +/- 20%)
      if params[:target_price].present?
        target_value = params[:target_price].to_s.gsub(/\D/, '').to_i
        if target_value > 0
          min_price = (target_value * 0.8).to_i
          max_price = (target_value * 1.2).to_i
          
          if params[:transaction_type].in?(%w[aluguel diaria])
            query = query.where("valor_locacao_cents BETWEEN ? AND ?", min_price * 100, max_price * 100)
          else
            query = query.where("valor_venda_cents BETWEEN ? AND ?", min_price * 100, max_price * 100)
          end
        end
      end

      # Preço (baseado no tipo de transação)
      if params[:min_price].present? || params[:max_price].present?
        min_cents = params[:min_price].present? ? params[:min_price].to_s.gsub(/[^\d]/, '').to_i * 100 : 0
        max_cents = params[:max_price].present? ? params[:max_price].to_s.gsub(/[^\d]/, '').to_i * 100 : Float::INFINITY
        
        # Se tem tipo de transação específico, filtra apenas esse
        if params[:transaction_type] == 'venda'
          if min_cents > 0 && max_cents < Float::INFINITY
            query = query.where("valor_venda_cents BETWEEN ? AND ?", min_cents, max_cents)
          elsif min_cents > 0
            query = query.where("valor_venda_cents >= ?", min_cents)
          elsif max_cents < Float::INFINITY
            query = query.where("valor_venda_cents <= ?", max_cents)
          end
        elsif params[:transaction_type].in?(%w[aluguel diaria])
          # No site, o filtro de locação considera apenas o aluguel base.
          # Taxas como condomínio, IPTU e valor_total_aluguel_cents não entram nesta faixa.
          if min_cents > 0 && max_cents < Float::INFINITY
            query = query.where("valor_locacao_cents BETWEEN ? AND ?", min_cents, max_cents)
          elsif min_cents > 0
            query = query.where("valor_locacao_cents >= ?", min_cents)
          elsif max_cents < Float::INFINITY
            query = query.where("valor_locacao_cents <= ?", max_cents)
          end
        else
          # Se não especificou tipo, busca em ambos (venda OU locação dentro do range)
          if min_cents > 0 && max_cents < Float::INFINITY
            query = query.where(
              "(valor_venda_cents BETWEEN ? AND ?) OR (valor_locacao_cents BETWEEN ? AND ?)",
              min_cents, max_cents, min_cents, max_cents
            )
          elsif min_cents > 0
            query = query.where("valor_venda_cents >= ? OR valor_locacao_cents >= ?", min_cents, min_cents)
          elsif max_cents < Float::INFINITY
            query = query.where("valor_venda_cents <= ? OR valor_locacao_cents <= ?", max_cents, max_cents)
          end
        end
      end
      
      # Flags
      query = query.mobiliado if params[:furnished] == '1' || params[:furnished] == true
      query = query.aceita_permuta if params[:accepts_exchange] == '1' || params[:accepts_exchange] == true
      query = query.aceita_financiamento if params[:accepts_financing] == '1' || params[:accepts_financing] == true
      
      # Características específicas
      query = query.frente_mar if params[:frente_mar] == '1' || params[:frente_mar] == true
      query = query.quadra_mar if params[:quadra_mar] == '1' || params[:quadra_mar] == true
      query = query.varanda if params[:varanda] == '1' || params[:varanda] == true
      
      # Características via array (agora com lógica OU para ser aditivo)
      if params[:characteristics].present?
        characteristics = params[:characteristics].is_a?(Array) ? params[:characteristics] : [params[:characteristics]]
        characteristic_scopes = characteristics.filter_map { |characteristic| characteristic_scope_for(characteristic) }

        if characteristic_scopes.one?
          query = query.public_send(characteristic_scopes.first)
        elsif characteristic_scopes.any?
          char_conditions = Habitation.none
          characteristic_scopes.each do |scope_name|
            char_conditions = char_conditions.or(Habitation.public_send(scope_name))
          end

          # Mantém o contrato atual: múltiplas características são aditivas por OR.
          query = query.where(id: char_conditions.select(:id))
        end
      end
      
      # Busca textual geral (título, descrição, endereço, código)
      search_value = exact_code.presence || params[:search].presence || params[:q].presence
      if search_value.present?
        search_term = search_value.to_s.strip
        
        # Busca em campos principais
        query = query.left_outer_joins(:address).where(
          "unaccent(titulo_anuncio) ILIKE unaccent(:q) OR " \
          "unaccent(descricao_web) ILIKE unaccent(:q) OR " \
          "unaccent(COALESCE(addresses.logradouro, habitations.endereco)) ILIKE unaccent(:q) OR " \
          "unaccent(#{LOCATION_NEIGHBORHOOD_SQL}) ILIKE unaccent(:q) OR " \
          "unaccent(COALESCE(addresses.cidade, habitations.cidade)) ILIKE unaccent(:q) OR " \
          "unaccent(nome_empreendimento) ILIKE unaccent(:q) OR " \
          "codigo ILIKE :q OR " \
          "EXISTS (SELECT 1 FROM unnest((#{UNIQUE_FEATURES_ARRAY_SQL})) AS feature WHERE unaccent(feature) ILIKE unaccent(:q)) OR " \
          "EXISTS (SELECT 1 FROM (#{CHARACTERISTIC_VALUES_SQL}) AS characteristic_values WHERE unaccent(lower(value)) ILIKE unaccent(:q)) OR " \
          "(jsonb_typeof(infra_estrutura) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(infra_estrutura) WHERE unaccent(lower(value)) ILIKE unaccent(:q)))",
          q: "%#{search_term}%"
        )
      end
      
      # Ordenação
      query = apply_sorting(query, params[:sort], params[:transaction_type])
      
      query
    end

    def public_property_search(params = {})
      advanced_search(params, base_scope: public_property_listable)
    end

    # Código exato ("9729", "REF 9729", "#9729") que existe na base pública.
    # Retorna o código normalizado ou nil. Termo sem correspondência exata
    # mantém o comportamento atual.
    def exact_public_code_in(scope, value)
      code = normalize_public_code_search(value)
      return nil if code.blank?
      return nil unless scope.where("codigo ILIKE ?", code).exists?

      code
    rescue StandardError
      nil
    end

    # Imóvel da base pública pelo código exato (para redirect direto).
    def find_public_code_in(scope, value)
      code = normalize_public_code_search(value)
      return nil if code.blank?

      scope.where("codigo ILIKE ?", code).first
    rescue StandardError
      nil
    end

    def normalize_public_code_search(value)
      value.to_s.strip.sub(/\A#/, "").strip
        .sub(/\A(?:ref\.?|c[oó]digo)(?=[\s.]|$)/i, "").strip.presence
    end

    def characteristic_scope_for(value)
      {
        "featured" => :featured,
        "frente_mar" => :frente_mar,
        "quadra_mar" => :quadra_mar,
        "vista_mar" => :vista_mar,
        "churrasqueira" => :churrasqueira,
        "cozinha_gourmet_churrasqueira" => :cozinha_gourmet_churrasqueira,
        "mobiliado" => :mobiliado,
        "sacada" => :sacada,
        "decorado" => :decorado,
        "closet" => :closet,
        "semi_mobiliado" => :semi_mobiliado,
        "lavabo" => :lavabo,
        "lavanderia" => :lavanderia,
        "dependencia_empregada" => :dependencia_empregada,
        "sol_manha" => :sol_manha,
        "sol_tarde" => :sol_tarde,
        "sol_dia_todo" => :sol_dia_todo,
        "hidromassagem" => :hidromassagem,
        "piscina" => :piscina,
        "sala_estar" => :sala_estar,
        "sala_jantar" => :sala_jantar,
        "varanda" => :varanda,
        "carro_eletrico" => :carro_eletrico,
        "lancamento_flag" => :lancamento,
        "aceita_permuta_flag" => :aceita_permuta,
        "aceita_financiamento_flag" => :aceita_financiamento,
        "garden_flag" => :garden,
        "festival_flag" => :festival,
        "exibir_no_site_flag" => :exibir_site_portal,
        "exibir_no_site_portal_flag" => :exibir_site_portal,
        "opportunity" => :opportunity,
        "na_planta" => :na_planta,
        "lancamento" => :lancamento,
        "pronto" => :pronto,
        "em_construcao" => :em_construcao
      }[value.to_s]
    end
    
    # Aplica ordenação baseada em parâmetro
    def apply_sorting(query, sort_param, transaction_type = nil)
      case sort_param.to_s
      when 'price_asc'
        query.price_asc(transaction_type)
      when 'price_desc'
        query.price_desc(transaction_type)
      when 'area_asc'
        query.area_asc
      when 'area_desc'
        query.area_desc
      when 'oldest'
        query.oldest_first
      else
        query.newest_first
      end
    end
  end
end
