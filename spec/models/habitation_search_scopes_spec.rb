require "rails_helper"

RSpec.describe Habitation::SearchScopes, type: :model do
  describe "localização em relação ao mar" do
    { "frente_mar" => :frente_mar_avenida_atlantica_flag, "quadra_mar" => :quadra_mar_flag }.each do |filter, flag|
      it "filtra #{filter} por marcações explícitas, preservando a conta" do
        tenant = Tenant.default
        label = filter.tr('_', ' ').titleize
        flagged = create(:habitation, tenant:, flag => true)
        listed = create(:habitation, tenant:)
        listed.update_columns(caracteristicas: [label])
        mapped = create(:habitation, tenant:)
        mapped.update_columns(caracteristicas: { filter => true })
        named = create(:habitation, tenant:)
        named.update_columns(caracteristicas: { "localizacao" => label })
        unique = create(:habitation, tenant:)
        unique.update_columns(caracteristica_unica: [label])
        false_flag = create(:habitation, tenant:)
        false_flag.update_columns(caracteristicas: { filter => false })
        nearby = create(:habitation, tenant:, vista_frente_mar_flag: true,
          descricao_web: "Próximo a imóveis frente mar, a duas quadras do mar",
          searchable_features: "Vista mar, duas quadras do mar")
        nearby.update_columns(caracteristicas: ["Vista frente mar", "Duas quadras do mar"])
        foreign = create(:habitation, tenant: Tenant.create!(name: "Outra conta", slug: "outra-conta-#{SecureRandom.hex(4)}"), flag => true)

        result = tenant.habitations.public_property_search(characteristics: [filter])

        expect(result).to contain_exactly(flagged, listed, mapped, named, unique)
        expect(result).not_to include(false_flag, nearby, foreign)
      end
    end
  end

  describe "busca por diária" do
    it "usa o preço de locação nos limites, no valor aproximado e na ordenação" do
      tenant = Tenant.default
      cheap = create(:habitation, tenant:, status: "Diária", valor_locacao_cents: 30_000, valor_venda_cents: 90_000_000)
      expensive = create(:habitation, tenant:, status: "Aluguel", intake_modalidade: "locacao_diaria", valor_locacao_cents: 60_000, valor_venda_cents: 80_000_000)
      monthly = create(:habitation, tenant:, status: "Aluguel", valor_locacao_cents: 30_000)
      base = tenant.habitations.active
      expect(Habitation.advanced_search({ transaction_type: "diaria", min_price: 250, max_price: 450 }, base_scope: base)).to contain_exactly(cheap)
      expect(Habitation.advanced_search({ transaction_type: "diaria", target_price: 300 }, base_scope: base)).to contain_exactly(cheap)
      expect(Habitation.advanced_search({ transaction_type: "diaria", sort: "price_asc" }, base_scope: base)).to eq([cheap, expensive])
      %w[aluguel locacao].each do |transaction_type|
        expect(Habitation.advanced_search({ transaction_type: }, base_scope: base)).to contain_exactly(monthly)
      end
      expect(Habitation.advanced_search({ transaction_type: "venda" }, base_scope: base)).to include(cheap, expensive)
    end
  end

  describe ".public_property_types" do
    it "includes fixed public type options even without published records" do
      expect(Habitation.public_property_types).to include("Diferenciado", "Garden")
    end
  end

  describe "busca textual com características importadas" do
    it "busca em listas e objetos sem falhar com formatos JSON diferentes" do
      listed = create(:habitation, caracteristicas: ["Sauna privativa"])
      mapped = create(:habitation, caracteristicas: { "lazer" => "Sauna privativa" })
      unrelated = create(:habitation, caracteristicas: ["Academia"])
      listed.update_columns(caracteristicas: ["Sauna privativa"])
      unrelated.update_columns(caracteristicas: ["Academia"])

      expect(Habitation.public_property_search(search: "sauna")).to contain_exactly(listed, mapped)
      expect(Habitation.public_property_search(search: "academia")).to contain_exactly(unrelated)
    end

    it "aplica filtros de características a listas importadas e mantém o escopo da conta" do
      tenant = Tenant.default
      matching = create(:habitation, tenant: tenant)
      matching.update_columns(caracteristicas: ["Closet", "Churrasqueira", "Piscina", "Lavanderia"])
      create(:habitation, tenant: tenant)
      other_tenant = Tenant.create!(name: "Outra busca", slug: "outra-busca-#{SecureRandom.hex(4)}")
      foreign = create(:habitation, tenant: other_tenant)
      foreign.update_columns(caracteristicas: ["Closet", "Churrasqueira", "Piscina", "Lavanderia"])

      %w[closet churrasqueira piscina lavanderia].each do |characteristic|
        expect(tenant.habitations.public_property_search(characteristics: [characteristic])).to contain_exactly(matching)
      end
    end
  end

  describe ".public_location_options" do
    it "deduplicates city and neighborhood options ignoring accents and casing" do
      first = create(:habitation, cidade: nil, bairro: nil)
      first.create_address!(
        logradouro: "Rua 1000",
        numero: "10",
        bairro: "Centro",
        cidade: "Balneário Camboriú",
        uf: "SC"
      )
      second = create(:habitation, cidade: nil, bairro: nil)
      second.create_address!(
        logradouro: "Rua 1100",
        numero: "20",
        bairro: "centro",
        cidade: "Balneario Camboriu",
        uf: "SC"
      )

      options = Habitation.public_location_options
      city_keys = options.select { |item| item[:type] == "city" }.map { |item| Habitation.normalize_location_value(item[:value]) }
      neighborhood_keys = options.select { |item| item[:type] == "neighborhood" }.map { |item| Habitation.normalize_location_value(item[:value]) }

      expect(city_keys.count("balneario camboriu")).to eq(1)
      expect(neighborhood_keys.count("centro - balneario camboriu")).to eq(1)
    end

    it "normalizes city and neighborhood labels to pt-BR title case" do
      habitation = create(:habitation, cidade: nil, bairro: nil)
      habitation.create_address!(
        logradouro: "Rua 1200",
        numero: "30",
        bairro: "praia brava de itajaí",
        cidade: "BALNEÁRIO CAMBORIÚ",
        uf: "SC"
      )

      options = Habitation.public_location_options

      expect(options).to include(hash_including(type: "city", label: "Balneário Camboriú"))
      expect(options).to include(hash_including(type: "neighborhood", label: "Praia Brava de Itajaí - Balneário Camboriú"))
    end

    it "uses commercial neighborhood for public neighborhood options when present" do
      habitation = create(:habitation, cidade: nil, bairro: "Centro", bairro_comercial: "Barra Sul")
      habitation.address.update!(
        bairro: "Centro",
        bairro_comercial: "Barra Sul",
        cidade: "Cidade Comercial Única",
        uf: "SC"
      )

      options = Habitation.public_location_options
      neighborhood_labels = options.select { |item| item[:type] == "neighborhood" }.map { |item| item[:label] }

      expect(neighborhood_labels).to include("Barra Sul - Cidade Comercial Única")
      expect(neighborhood_labels).not_to include("Centro - Cidade Comercial Única")
    end

    it "uses lightweight public listing filters without requiring photo checks" do
      visible_without_photo = create(
        :habitation,
        cidade: "Cidade Sem Foto",
        bairro: "Centro",
        pictures: []
      )
      without_price = create(
        :habitation,
        cidade: "Cidade Sem Preço",
        bairro: "Centro",
        valor_venda_cents: 0,
        valor_locacao_cents: 0
      )
      dwv = create(
        :habitation,
        cidade: "Cidade DWV",
        bairro: "Centro",
        imovel_dwv: "Sim"
      )
      unavailable = create(
        :habitation,
        :unavailable,
        cidade: "Cidade Indisponível",
        bairro: "Centro"
      )

      [
        [visible_without_photo, "Cidade Sem Foto"],
        [without_price, "Cidade Sem Preço"],
        [dwv, "Cidade DWV"],
        [unavailable, "Cidade Indisponível"]
      ].each do |habitation, city|
        habitation.address.update!(cidade: city, bairro: "Centro")
      end

      options = Habitation.public_location_options
      city_labels = options.select { |item| item[:type] == "city" }.map { |item| item[:label] }

      expect(city_labels).to include("Cidade Sem Foto")
      expect(city_labels).not_to include("Cidade Sem Preço")
      expect(city_labels).not_to include("Cidade DWV")
      expect(city_labels).not_to include("Cidade Indisponível")
    end
  end

  describe "price sorting" do
    it "sorts by the available non-zero public price and keeps empty prices last" do
      rent = create(:habitation, codigo: "PRICE-RENT", valor_venda_cents: 0, valor_locacao_cents: 3_000_00)
      sale = create(:habitation, codigo: "PRICE-SALE", valor_venda_cents: 900_000_00, valor_locacao_cents: 0)
      empty = create(:habitation, codigo: "PRICE-EMPTY", valor_venda_cents: 0, valor_locacao_cents: 0)

      expect(Habitation.where(id: [rent.id, sale.id, empty.id]).price_asc.to_a).to eq([rent, sale, empty])
      expect(Habitation.where(id: [rent.id, sale.id, empty.id]).price_desc.to_a).to eq([sale, rent, empty])
    end

    it "sorts by sale price when filtering by sale, ignoring residual rent values" do
      cheap = create(:habitation, codigo: "PRICE-SALE-CHEAP", valor_venda_cents: 500_000_00, valor_locacao_cents: 0)
      mixed = create(:habitation, codigo: "PRICE-SALE-MIXED", valor_venda_cents: 800_000_00, valor_locacao_cents: 3_000_00)

      result = Habitation.advanced_search(
        { sort: "price_asc", transaction_type: "venda" },
        base_scope: Habitation.where(id: [cheap.id, mixed.id])
      )

      expect(result.to_a).to eq([cheap, mixed])
    end

    it "sorts by rent price when filtering by rent, ignoring sale values" do
      cheap = create(:habitation, codigo: "PRICE-RENT-CHEAP", valor_venda_cents: 0, valor_locacao_cents: 2_000_00)
      mixed = create(:habitation, codigo: "PRICE-RENT-MIXED", valor_venda_cents: 100_000_00, valor_locacao_cents: 5_000_00)

      result = Habitation.advanced_search(
        { sort: "price_asc", transaction_type: "aluguel" },
        base_scope: Habitation.where(id: [cheap.id, mixed.id])
      )

      expect(result.to_a).to eq([cheap, mixed])
    end

    it "prefers the sale price without transaction filter, like the public card" do
      cheap = create(:habitation, codigo: "PRICE-NOFILTER-CHEAP", valor_venda_cents: 500_000_00, valor_locacao_cents: 0)
      mixed = create(:habitation, codigo: "PRICE-NOFILTER-MIXED", valor_venda_cents: 800_000_00, valor_locacao_cents: 3_000_00)

      result = Habitation.advanced_search(
        { sort: "price_asc" },
        base_scope: Habitation.where(id: [cheap.id, mixed.id])
      )

      expect(result.to_a).to eq([cheap, mixed])
    end

    it "sorts price_desc by the transaction price" do
      cheap = create(:habitation, codigo: "PRICE-DESC-CHEAP", valor_venda_cents: 500_000_00, valor_locacao_cents: 0)
      mixed = create(:habitation, codigo: "PRICE-DESC-MIXED", valor_venda_cents: 800_000_00, valor_locacao_cents: 3_000_00)

      result = Habitation.advanced_search(
        { sort: "price_desc", transaction_type: "venda" },
        base_scope: Habitation.where(id: [cheap.id, mixed.id])
      )

      expect(result.to_a).to eq([mixed, cheap])
    end
  end

  describe ".with_photos" do
    it "does not treat development photos as public photos for regular units" do
      unit_without_public_photo = create(
        :habitation,
        tipo: "Unitário",
        pictures: [],
        fotos_empreendimento: [{ "url" => "https://example.com/development.jpg" }]
      )

      result = Habitation.with_photos

      expect(result).not_to include(unit_without_public_photo)
    end

    it "does not include unit development payload photos unless the fallback is enabled" do
      development = create(:habitation, codigo: "DEV-PAYLOAD", tipo: "Empreendimento")
      unit = create(
        :habitation,
        tipo: "Unitário",
        codigo_empreendimento: development.codigo,
        pictures: [],
        fotos_empreendimento: [{ "url" => "https://example.com/development-payload.jpg" }]
      )
      unit.update_column(:use_development_photos_flag, false)

      expect(Habitation.with_photos).not_to include(unit)
    end

    it "includes unit development payload photos when the fallback is enabled" do
      development = create(:habitation, codigo: "DEV-PAYLOAD-FALLBACK", tipo: "Empreendimento")
      unit = create(
        :habitation,
        tipo: "Unitário",
        codigo_empreendimento: development.codigo,
        pictures: [],
        fotos_empreendimento: [{ "url" => "https://example.com/development-payload.jpg" }],
        use_development_photos_flag: true
      )

      expect(Habitation.with_photos).to include(unit)
    end

    it "allows development photos for developments" do
      development = create(
        :habitation,
        tipo: "Empreendimento",
        pictures: [],
        fotos_empreendimento: [{ "url" => "https://example.com/development.jpg" }]
      )

      expect(Habitation.with_photos).to include(development)
    end

    it "does not include units from linked development photos unless the fallback is enabled" do
      development = create(
        :habitation,
        codigo: "DEV-WITH-PHOTO",
        tipo: "Empreendimento",
        pictures: [{ "url" => "https://example.com/development.jpg" }]
      )
      unit = create(
        :habitation,
        codigo: "UNIT-NO-FALLBACK",
        codigo_empreendimento: development.codigo,
        pictures: [],
        fotos_empreendimento: []
      )
      unit.update_column(:use_development_photos_flag, false)

      expect(Habitation.with_photos).not_to include(unit)
    end

    it "includes units from linked development photos when the fallback is enabled" do
      development = create(
        :habitation,
        codigo: "DEV-FALLBACK-PHOTO",
        tipo: "Empreendimento",
        pictures: [{ "url" => "https://example.com/development.jpg" }]
      )
      unit = create(
        :habitation,
        codigo: "UNIT-FALLBACK",
        codigo_empreendimento: development.codigo,
        pictures: [],
        fotos_empreendimento: [],
        use_development_photos_flag: true
      )

      expect(Habitation.with_photos).to include(unit)
    end

    it "does not inherit photos from non-development parent records" do
      parent = create(
        :habitation,
        codigo: "UNIT-PARENT-PHOTO",
        tipo: "Unitário",
        pictures: [{ "url" => "https://example.com/parent.jpg" }]
      )
      unit = create(
        :habitation,
        codigo: "UNIT-WITH-NON-DEV-PARENT",
        pictures: [],
        fotos_empreendimento: [],
        use_development_photos_flag: false
      )
      unit.update_columns(codigo_empreendimento: parent.codigo, use_development_photos_flag: true)

      expect(Habitation.with_photos).not_to include(unit)
      expect(Habitation.public_property_search).not_to include(unit)
    end
  end

  describe ".admin_search_text" do
    it "matches developments and linked units by development name without accents or exact casing" do
      development = create(
        :habitation,
        tipo: "Empreendimento",
        codigo: "DEV-LABELLE",
        nome_empreendimento: "La Belle Tour Résidence",
        titulo_anuncio: "Lançamento no Centro"
      )
      unit = create(
        :habitation,
        codigo: "UNIT-LABELLE",
        codigo_empreendimento: development.codigo,
        nome_empreendimento: nil,
        titulo_anuncio: "Apartamento 2 suítes"
      )
      other = create(:habitation, codigo: "OTHER-RESIDENCE", nome_empreendimento: "Outro Residencial")

      result = Habitation.admin_search_text("belle la")

      expect(result).to include(development, unit)
      expect(result).not_to include(other)
    end

    it "matches address fields by street, number, zip code and neighborhood" do
      matching = create(:habitation, codigo: "ADDR-MATCH", endereco: nil, numero: nil, cep: nil, bairro: nil)
      Address.create!(
        addressable: matching,
        tipo_endereco: "Rua",
        logradouro: "2000",
        numero: "120",
        bairro: "Centro",
        cidade: "Balneário Camboriú",
        uf: "SC",
        cep: "88330-590"
      )
      other = create(:habitation, codigo: "ADDR-OTHER", endereco: "Rua 1000", numero: "80", cep: "88330-000", bairro: "Barra Sul")

      result = Habitation.admin_search_text("rua 2000 120 88330-590 centro")

      expect(result).to include(matching)
      expect(result).not_to include(other)
    end
  end

  describe ".dependencia_empregada" do
    it "matches Vista characteristics for dependencia de empregada" do
      matching = create(:habitation, caracteristicas: ["Dependência de Empregada"])
      create(:habitation, caracteristicas: ["Lavabo"])

      expect(Habitation.dependencia_empregada).to contain_exactly(matching)
    end
  end

  describe ".semi_mobiliado" do
    it "matches semi furnished records across imported feature fields" do
      object_feature = create(:habitation, caracteristicas: { "Semi mobiliado" => "Semi mobiliado" })
      array_feature = create(:habitation, caracteristicas: ["Semi-mobiliado"])
      unique_feature = create(:habitation, caracteristica_unica: ["Semi mobiliada"])
      create(:habitation, mobiliado_flag: true, caracteristicas: ["Mobiliado"])

      expect(Habitation.semi_mobiliado).to contain_exactly(object_feature, array_feature, unique_feature)
    end
  end

  describe ".advanced_search" do
    it "filtra carro elétrico pela característica ou pela menção na descrição" do
      by_feature = create(:habitation, caracteristicas: { "recarga" => "Ponto de recarga para veículo elétrico" })
      by_description = create(:habitation, descricao_web: "Garagem com tomada para carro elétrico.")
      by_development = create(:habitation, descricao_empreendimento: "Wallbox em todas as vagas")
      unrelated = create(:habitation, descricao_web: "Aquecimento elétrico e energia elétrica trifásica.")

      result = Habitation.advanced_search(characteristics: ["carro_eletrico"])

      expect(result).to include(by_feature, by_description, by_development)
      expect(result).not_to include(unrelated)
    end

    it "filtra quantidade exata de quartos, suítes e vagas e mantém o mínimo para 4+" do
      two = create(:habitation, dormitorios_qtd: 2, suites_qtd: 1, vagas_qtd: 2)
      three = create(:habitation, dormitorios_qtd: 3, suites_qtd: 2, vagas_qtd: 1)
      five = create(:habitation, dormitorios_qtd: 5, suites_qtd: 4, vagas_qtd: 4)

      expect(Habitation.advanced_search(bedrooms: "2")).to contain_exactly(two)
      expect(Habitation.advanced_search(suites: "2")).to contain_exactly(three)
      expect(Habitation.advanced_search(parking: "1")).to contain_exactly(three)
      expect(Habitation.advanced_search(min_bedrooms: "4")).to contain_exactly(five)
      expect(Habitation.advanced_search(min_bedrooms: "2")).to contain_exactly(two, three, five)
    end

    it "filters by dependencia de empregada characteristic" do
      matching = create(:habitation, caracteristicas: ["Dep. Empregada"])
      non_matching = create(:habitation, caracteristicas: ["Lavanderia"])

      result = Habitation.advanced_search(characteristics: ["dependencia_empregada"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters by semi furnished characteristic without matching furnished only records" do
      matching = create(:habitation, caracteristicas: { "Semi mobiliado" => "Semi mobiliado" })
      non_matching = create(:habitation, mobiliado_flag: true, caracteristicas: ["Mobiliado"])

      result = Habitation.advanced_search(characteristics: ["semi_mobiliado"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "applies a single characteristic directly without an id subquery" do
      relation = Habitation.advanced_search(characteristics: ["frente_mar"])

      expect(relation.to_sql).to include("frente_mar_avenida_atlantica_flag = true")
      expect(relation.to_sql).not_to match(/"habitations"\."id" IN \(SELECT/i)
    end

    it "keeps multiple characteristics additive with OR semantics" do
      front_sea = create(:habitation, frente_mar_avenida_atlantica_flag: true)
      furnished = create(:habitation, mobiliado_flag: true)
      non_matching = create(:habitation, frente_mar_avenida_atlantica_flag: false, mobiliado_flag: false)

      result = Habitation.advanced_search(characteristics: ["frente_mar", "mobiliado"])

      expect(result).to include(front_sea, furnished)
      expect(result).not_to include(non_matching)
      expect(result.to_sql).to match(/"habitations"\."id" IN \(SELECT/i)
    end

    it "filters by gourmet kitchen with barbecue" do
      matching = create(:habitation, caracteristicas: ["Cozinha Gourmet"], infra_estrutura: ["Churrasqueira"])
      non_matching = create(:habitation, caracteristicas: ["Cozinha Planejada"], infra_estrutura: ["Piscina"])

      result = Habitation.advanced_search(characteristics: ["cozinha_gourmet_churrasqueira"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters by morning sun using face" do
      matching = create(:habitation, face: "Leste")
      non_matching = create(:habitation, face: "Oeste")

      result = Habitation.advanced_search(characteristics: ["sol_manha"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters by afternoon sun using face" do
      matching = create(:habitation, face: "Oeste")
      non_matching = create(:habitation, face: "Leste")

      result = Habitation.advanced_search(characteristics: ["sol_tarde"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters by all day sun using face" do
      matching = create(:habitation, face: "Norte")
      non_matching = create(:habitation, face: "Sul")

      result = Habitation.advanced_search(characteristics: ["sol_dia_todo"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "keeps filtering regular public types by category" do
      matching = create(:habitation, categoria: "Apartamento")
      non_matching = create(:habitation, categoria: "Casa")

      result = Habitation.advanced_search(category: ["Apartamento"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters Garden selected as a public type by the garden flag" do
      matching = create(:habitation, garden_flag: true, categoria: "Apartamento")
      non_matching = create(:habitation, garden_flag: false, categoria: "Apartamento")

      result = Habitation.advanced_search(category: ["Garden"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters Diferenciado selected as a public type by its unique feature" do
      matching = create(:habitation, caracteristica_unica: ["Diferenciado"], categoria: "Apartamento")
      non_matching = create(:habitation, caracteristica_unica: ["Decorado"], categoria: "Apartamento")

      result = Habitation.advanced_search(category: ["Diferenciado"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "filters sale minimum price without sending infinity to PostgreSQL" do
      relation = Habitation.advanced_search(transaction_type: "venda", min_price: "10000000")

      expect(relation.to_sql).to include("valor_venda_cents >= 1000000000")
      expect(relation.to_sql).not_to include("Infinity")
      expect { relation.count }.not_to raise_error
    end

    it "filters rent minimum price without sending infinity to PostgreSQL" do
      relation = Habitation.advanced_search(transaction_type: "aluguel", min_price: "10000")

      expect(relation.to_sql).to include("valor_locacao_cents >= 1000000")
      expect(relation.to_sql).not_to include("Infinity")
      expect { relation.count }.not_to raise_error
    end
  end

  describe ".public_property_search" do
    it "combina apartamento, aluguel, um dormitório e mobiliado" do
      matching = create(:habitation, categoria: "Apartamento", status: "Aluguel", dormitorios_qtd: 1,
        valor_venda_cents: 0, valor_locacao_cents: 350_000, mobiliado_flag: true)
      two_bedrooms = create(:habitation, categoria: "Apartamento", status: "Aluguel", dormitorios_qtd: 2,
        valor_venda_cents: 0, valor_locacao_cents: 350_000, mobiliado_flag: true)
      sale = create(:habitation, categoria: "Apartamento", status: "Venda", dormitorios_qtd: 1,
        valor_venda_cents: 350_000_000, valor_locacao_cents: 0, mobiliado_flag: true)
      result = Habitation.public_property_search(transaction_type: "aluguel", category: ["Apartamento"],
        bedrooms: ["1"], characteristics: ["mobiliado"])
      expect(result).to include(matching)
      expect(result).not_to include(two_bedrooms, sale)
    end

    it "uses the public property base without development availability predicates" do
      relation = Habitation.public_property_search(transaction_type: "venda", category: ["Apartamento"])

      expect(relation.to_sql).to include("COALESCE(habitations.tipo, '') <> 'Empreendimento'")
      expect(relation.to_sql).to include("valor_venda_cents > 0")
      expect(relation.to_sql).not_to include("SELECT 1 FROM habitations units")
      expect(relation.to_sql).not_to include("COALESCE(habitations.tipo, '') = 'Empreendimento'")
    end

    it "keeps advanced filters for public property listings" do
      matching = create(:habitation, categoria: "Apartamento", valor_venda_cents: 800_000_00, valor_locacao_cents: 0)
      non_matching = create(:habitation, categoria: "Casa", valor_venda_cents: 800_000_00, valor_locacao_cents: 0)

      result = Habitation.public_property_search(transaction_type: "venda", category: ["Apartamento"])

      expect(result).to include(matching)
      expect(result).not_to include(non_matching)
    end

    it "encontra código exato de locação mesmo na aba venda" do
      rental = create(:habitation, codigo: "972901", status: "Aluguel",
        valor_venda_cents: 0, valor_locacao_cents: 890_200,
        titulo_anuncio: "Apartamento locação código")

      expect(Habitation.public_property_search(transaction_type: "venda", search: "972901")).to include(rental)
      expect(Habitation.public_property_search(transaction_type: "aluguel", search: "972901")).to include(rental)
    end

    it "aceita prefixos comuns no código exato" do
      rental = create(:habitation, codigo: "972902", status: "Aluguel",
        valor_venda_cents: 0, valor_locacao_cents: 890_200,
        titulo_anuncio: "Apartamento locação prefixo")

      expect(Habitation.public_property_search(transaction_type: "venda", search: "REF 972902")).to include(rental)
      expect(Habitation.public_property_search(transaction_type: "venda", search: "#972902")).to include(rental)
    end

    it "localiza imóvel público pelo código exato com prefixos" do
      rental = create(:habitation, codigo: "972903", status: "Aluguel",
        valor_venda_cents: 0, valor_locacao_cents: 890_200)
      scope = Habitation.public_property_listable

      expect(Habitation.find_public_code_in(scope, "972903")).to eq(rental)
      expect(Habitation.find_public_code_in(scope, "REF 972903")).to eq(rental)
      expect(Habitation.find_public_code_in(scope, "#972903")).to eq(rental)
      expect(Habitation.find_public_code_in(scope, "000000")).to be_nil
      expect(Habitation.find_public_code_in(scope, " ")).to be_nil
    end

    it "mantém o filtro de transação para texto livre e número sem código" do
      rental = create(:habitation, codigo: "LOC-TXT-1", status: "Aluguel",
        valor_venda_cents: 0, valor_locacao_cents: 890_200,
        titulo_anuncio: "Apartamento mobiliado centro")

      expect(Habitation.public_property_search(transaction_type: "venda", search: "mobiliado")).not_to include(rental)
      expect(Habitation.public_property_search(transaction_type: "venda", search: "999888777")).not_to include(rental)
      expect(Habitation.public_property_search(transaction_type: "aluguel", search: "mobiliado")).to include(rental)
    end

    it "filters public neighborhood by commercial neighborhood before physical neighborhood" do
      matching = create(
        :habitation,
        codigo: "PUBLIC-COMMERCIAL-NEIGHBORHOOD-MATCH",
        cidade: "Balneário Camboriú",
        bairro: "Centro",
        bairro_comercial: "Barra Sul"
      )
      matching.address.update!(cidade: "Balneário Camboriú", bairro: "Centro", bairro_comercial: "Barra Sul")
      physical_only = create(
        :habitation,
        codigo: "PUBLIC-COMMERCIAL-NEIGHBORHOOD-OUT",
        cidade: "Balneário Camboriú",
        bairro: "Barra Sul",
        bairro_comercial: "Centro"
      )
      physical_only.address.update!(cidade: "Balneário Camboriú", bairro: "Barra Sul", bairro_comercial: "Centro")

      result = Habitation.public_property_search(neighborhood: "Barra Sul")

      expect(result).to include(matching)
      expect(result).not_to include(physical_only)
    end
  end

  describe ".by_broker" do
    it "une vínculo direto e captador, ignorando outros papéis e corretores" do
      broker = create(:admin_user)
      direct = create(:habitation, codigo: "BROKER-DIRECT", admin_user: broker)
      assigned = create(:habitation, codigo: "BROKER-CAPTADOR")
      HabitationBrokerAssignment.create!(habitation: assigned, admin_user: broker, role: :captador)
      promoter = create(:habitation, codigo: "BROKER-PROMOTOR")
      HabitationBrokerAssignment.create!(habitation: promoter, admin_user: broker, role: :promotor)
      other = create(:habitation, codigo: "BROKER-OTHER")

      expect(Habitation.by_broker(broker)).to contain_exactly(direct, assigned)
      expect(Habitation.by_broker(broker)).not_to include(promoter, other)
    end
  end
end
