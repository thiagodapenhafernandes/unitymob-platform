# Webhook de disparo aceito pela Meta

Em Integrações > Webhooks > Saída, selecione **Disparo de WhatsApp aceito pela Meta** no destino desejado. O evento é opcional e vem desmarcado nas configurações existentes. Os filtros de formulários não limitam esse evento.

`event_name` é `whatsapp_campaign_accepted`. `source.name` e `data.origin` são `Disparo de WhatsApp`. `data` contém os dados disponíveis do contato, `campaign_id`, `campaign_name`, `campaign_message_id`, `recipient_id`, `message` (corpo com variáveis preenchidas), `meta_message_id` e `accepted_at`. Contatos de planilha podem não ter `lead_id`; o disparo não cria um lead nem altera sua origem histórica.

O aceite da Meta não confirma entrega, leitura, resposta ou interesse. Testes de template não geram esse evento. Rejeições de envio também não geram o evento; uma falha posterior de entrega não apaga o aceite já registrado.

Cada mensagem/destino tem um registro persistido, com URL e payload congelados. O worker tenta até cinco vezes com espera progressiva e ignora entregas concluídas. O mesmo `event_id` permanece em todas as tentativas e em todos os destinos da mensagem; o receptor deve deduplicar por esse campo. Como em qualquer webhook HTTP com retry, um timeout após processamento no destino pode causar nova tentativa.

Para recuperar uma falha ao enfileirar ou repetir entregas pendentes, use a conta explicitamente:

```sh
TENANT_ID=123 rvm 3.2.3 do bundle exec rake whatsapp:retry_campaign_webhooks
```

Esse comando usa o payload salvo e não reenvia mensagens WhatsApp. As entregas pendentes continuam usando a configuração original mesmo após sua edição/desativação. Excluir a configuração ou mensagem remove seus registros de entrega.

A migration `20261203150000_create_whatsapp_campaign_webhook_deliveries` deve ser aplicada antes de executar a versão nova. Nenhum destino é ativado automaticamente.

## Títulos de buscas

Em Site Público > Páginas SEO, localize a pesquisa por título, termos dos filtros ou URL (UTMs são ignoradas); também há filtro por tipo de página. A URL é interpretada localmente e não é acessada pela ferramenta. O registro deve existir no inventário, criado pelo acesso público/descoberta quando habilitados.

Edite **Título da aba e dos buscadores** e mantenha **Ativo**, **Usar na página pública** e **Usar metadados personalizados** ligados. O título de compartilhamento é um campo separado. O cabeçalho visível continua descrevendo os filtros da busca. Alternar o modo personalizado também renova o cache público.

O título automático descreve categoria, finalidade e localização. Descontos nos resultados não alteram os metadados; a referência a valor reduzido depende da seleção explícita de `opportunity`. Registros descobertos automaticamente sem geração de IA atualizam seus metadados no próximo processamento da descoberta. Conteúdo aprovado em modo manual e conteúdo salvo por IA são preservados.

O comportamento é compartilhado pelos temas `default`, `saluteimoveis`, `conexaoimobiliaria` e `salute_luxury`, sem mudanças nas respectivas identidades visuais.
