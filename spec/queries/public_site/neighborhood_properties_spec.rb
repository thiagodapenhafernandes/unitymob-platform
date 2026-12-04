require "rails_helper"

RSpec.describe PublicSite::NeighborhoodProperties do
  let(:tenant) { new_tenant }
  let(:store) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(store) }

  def new_tenant
    Tenant.create!(name: "Recomendações", slug: "recomendacoes-#{SecureRandom.hex(4)}")
  end

  def query(excluded_ids: [], price_column: :valor_venda_cents, account: tenant)
    described_class.new(tenant: account, city: "Balneário Camboriú", neighborhood: "Centro",
      price_column: price_column, excluded_ids: excluded_ids).call
  end

  def original(excluded_ids: [], price_column: :valor_venda_cents)
    tenant.habitations.public_property_listable.by_public_locations(["Centro - Balneário Camboriú"])
      .where(price_column => 1..).where.not(id: excluded_ids).newest_first.limit(6).pluck(:id)
  end

  it "preserva os seis imóveis e a ordem, repondo os relacionados excluídos" do
    properties = 14.times.map { |i| create(:habitation, tenant: tenant, data_atualizacao_crm: i.minutes.ago) }
    excluded = properties.first(7).map(&:id)
    expect(query(excluded_ids: excluded).pluck(:id)).to eq(original(excluded_ids: excluded))
    expect(query(excluded_ids: excluded).count).to eq(6)
  end

  it "reaproveita candidatos entre imóveis sem repetir a busca por localização" do
    first = create(:habitation, tenant: tenant)
    second = create(:habitation, tenant: tenant)
    query(excluded_ids: [first.id]).to_a
    statements = []
    callback = ->(*args) { statements << args.last[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      expect(query(excluded_ids: [second.id]).map(&:id)).to eq([first.id])
    end
    expect(statements.grep(/unaccent/i)).to be_empty
  end

  it "isola conta, finalidade e disponibilidade, inclusive após mudar preço/status" do
    sale = create(:habitation, tenant: tenant)
    rental = create(:habitation, tenant: tenant, status: "Aluguel", valor_venda_cents: 0, valor_locacao_cents: 500_000)
    foreign = create(:habitation, tenant: new_tenant)
    create(:habitation, tenant: tenant, exibir_no_site_flag: false)
    expect(query.map(&:id)).to eq([sale.id])
    expect(query(price_column: :valor_locacao_cents).map(&:id)).to eq([rental.id])
    expect(query(account: foreign.tenant).map(&:id)).to eq([foreign.id])

    sale.update!(exibir_no_site_flag: false)
    expect(query).to be_empty
    rental.update!(valor_venda_cents: 100_000, status: "Venda e Aluguel")
    expect(query.map(&:id)).to eq([rental.id])
    rental.destroy!
    expect(query).to be_empty
  end

  it "mantém o comportamento sem cache quando a versão não está disponível" do
    create(:habitation, tenant: tenant)
    allow(PublicSite::PageVersion).to receive(:current).with(tenant.id).and_return(nil)
    expect(query.pluck(:id)).to eq(original)
  end

  it "renova os candidatos ao alterar o bairro diretamente no endereço" do
    property = create(:habitation, tenant: tenant)
    expect(query.map(&:id)).to eq([property.id])
    property.address.update!(bairro: "Outro bairro")
    expect(query).to be_empty
    property.address.update!(bairro: "Centro")
    expect(query.map(&:id)).to eq([property.id])
    property.address.update!(bairro_comercial: "Outro bairro")
    expect(query).to be_empty
    property.address.update!(bairro_comercial: nil)
    expect(query.map(&:id)).to eq([property.id])
    property.address.destroy!
    expect(query).to be_empty
  end

  it "rejeita colunas que não pertencem ao preço" do
    expect { query(price_column: :tenant_id) }.to raise_error(ArgumentError)
  end
end
