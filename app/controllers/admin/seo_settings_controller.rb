class Admin::SeoSettingsController < Admin::BaseController
  requires_permission :manage, :site_publico
  before_action :set_seo_setting, only: [:edit, :update, :destroy, :generate_ai, :toggle]
  before_action :load_editor_helpers, only: [:edit]

  def index
    seo_inventory = current_tenant.seo_settings.public_inventory
    @query = params[:q].to_s.strip
    @page_type = params[:page_type].to_s
    @page_types = seo_inventory.distinct.pluck(:page_type).compact.sort
    @seo_settings = Seo::InventoryQuery.call(seo_inventory, query: @query, page_type: @page_type)
                    .order(last_accessed_at: :desc, access_count: :desc, page_name: :asc)
                    .paginate(page: params[:page], per_page: 10)
    @auto_inventory_enabled = Seo::PageTracker.enabled?(tenant: current_tenant)
    @auto_apply_enabled = Seo::PageTracker.auto_apply?(tenant: current_tenant)
    @auto_ai_enabled = Seo::PageTracker.auto_ai?(tenant: current_tenant)
    @seo_discovery_status = Seo::DiscoveryService.status(tenant: current_tenant)
    @seo_discovery_enabled = Seo::DiscoveryService.enabled?(tenant: current_tenant)
    @stats = {
      total: seo_inventory.count,
      active: seo_inventory.where(active: true).count,
      public: seo_inventory.where(apply_to_public: true).count,
      generated: seo_inventory.where(ai_status: "generated").count
    }
  end

  def new
    @seo_setting = current_tenant.seo_settings.new
  end

  def create
    @seo_setting = current_tenant.seo_settings.new(seo_setting_params)
    if @seo_setting.save
      @seo_setting.sync_focus_keywords!(params[:seo_setting][:focus_keyword_list])
      redirect_to admin_seo_settings_path, notice: 'SEO criado com sucesso!'
    else
      load_editor_helpers
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @seo_setting.update(seo_setting_params)
      @seo_setting.sync_focus_keywords!(params[:seo_setting][:focus_keyword_list])
      redirect_to edit_admin_seo_setting_path(@seo_setting), notice: 'SEO atualizado!'
    else
      load_editor_helpers
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @seo_setting.destroy
    redirect_to admin_seo_settings_path, notice: 'SEO removido!'
  end

  def discover
    SeoDiscoveryJob.perform_later(generate_ai: params[:generate_ai] != "0")
    redirect_to admin_seo_settings_path, notice: "Descoberta SEO iniciada em segundo plano."
  end

  def generate_ai
    unless Ai::SeoContentService.connected?(tenant: current_tenant)
      return render_generate_ai_response(
        alert: "Configure o token da #{Ai::ModuleConfiguration.new(:seo, tenant: current_tenant).provider.label} em Integrações > IA antes de gerar SEO.",
        status: :unprocessable_entity
      )
    end

    Ai::SeoContentService.new(@seo_setting).generate!
    @seo_setting.reload
    @seo_setting.sync_focus_keywords!(@seo_setting.meta_keywords)

    render_generate_ai_response(notice: "SEO gerado com IA, aplicado aos campos e salvo.")
  rescue => e
    @seo_setting.reload
    render_generate_ai_response(
      alert: "Não foi possível gerar o SEO com IA: #{e.message}",
      status: :unprocessable_entity
    )
  end

  def toggle
    field = params[:field].to_s
    allowed = %w[active apply_to_public manual_mode robots_index robots_follow]
    return redirect_to admin_seo_settings_path, alert: "Campo inválido." unless allowed.include?(field)

    @seo_setting.update!(field => !@seo_setting.public_send("#{field}?"))
    redirect_to admin_seo_settings_path, notice: "Configuração atualizada."
  end

  private

  def set_seo_setting
    @seo_setting = current_tenant.seo_settings.public_inventory.find(params[:id])
  end

  def load_editor_helpers
    @readability = Seo::ReadabilityAnalyzer.new(@seo_setting).call
    @internal_link_suggestions = Seo::InternalLinkSuggestionService.new(@seo_setting).call
    @change_logs = @seo_setting.change_logs.includes(:admin_user).limit(8)
  end

  def seo_setting_params
    params.require(:seo_setting).permit(
      :page_name,
      :meta_title,
      :meta_description,
      :meta_keywords,
      :og_image,
      :canonical_url,
      :og_image_file,
      :canonical_key,
      :page_type,
      :canonical_path,
      :og_title,
      :og_description,
      :intro_text,
      :robots_index,
      :robots_follow,
      :active,
      :apply_to_public,
      :manual_mode,
      :ai_insights,
      :focus_keyword_list
    )
  end

  def render_generate_ai_response(notice: nil, alert: nil, status: :ok)
    message = notice || alert
    message_type = notice.present? ? "success" : "danger"

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace(
          "seo-setting-form",
          partial: "admin/seo_settings/form",
          locals: {
            seo_setting: @seo_setting,
            ai_message: message,
            ai_message_type: message_type,
            readability: Seo::ReadabilityAnalyzer.new(@seo_setting).call,
            internal_link_suggestions: Seo::InternalLinkSuggestionService.new(@seo_setting).call,
            change_logs: @seo_setting.change_logs.includes(:admin_user).limit(8)
          }
        ), status: status
      end

      format.html do
        if notice.present?
          redirect_to edit_admin_seo_setting_path(@seo_setting), notice: notice
        else
          redirect_to edit_admin_seo_setting_path(@seo_setting), alert: alert
        end
      end
    end
  end
end
