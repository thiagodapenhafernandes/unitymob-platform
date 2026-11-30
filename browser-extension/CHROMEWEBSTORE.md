# Chrome Web Store Listing — Unitymob para WhatsApp

> Last Updated: 2026-11-26

## Store Listing

**Extension Name**
Unitymob para WhatsApp

**Short Description**
Consulte leads, registre notas, agende tarefas e envie imóveis durante atendimentos no WhatsApp Web.

**Detailed Description**
Unitymob para WhatsApp conecta o atendimento no WhatsApp Web à operação comercial da Unitymob.

A extensão permite localizar ou criar leads durante a conversa, registrar observações, tarefas, etiquetas, histórico de contato e compartilhar imóveis compatíveis sem sair do WhatsApp Web.

Para usar, abra o WhatsApp Web, clique no ícone da extensão e conecte sua conta Unitymob. A extensão identifica a conversa ativa e mostra as ações disponíveis para o lead selecionado.

A extensão acessa apenas o WhatsApp Web e os domínios Unitymob necessários para autenticação e registro das ações solicitadas pelo usuário.

**Category**
Productivity

**Single Purpose**
Apoiar o atendimento comercial da Unitymob dentro do WhatsApp Web.

**Primary Language**
Português (Brasil)

## Package

| Version | File | Status |
|---|---|---|
| 0.4.26 | `browser-extension/unitymob-whatsapp-0.4.26-webstore.zip` | Generated; pending browser validation and store upload |
| 0.4.25 | `browser-extension/unitymob-whatsapp-0.4.25-manual.zip` | Packaged for manual validation |
| 0.4.24 | `browser-extension/unitymob-whatsapp-0.4.24-webstore.zip` | Ready |
| 0.4.23 | `browser-extension/unitymob-whatsapp-0.4.23-manual.zip` | Ready for manual validation |
| 0.4.22 | `browser-extension/unitymob-whatsapp-0.4.22-manual.zip` | Ready for manual validation |
| 0.4.21 | `browser-extension/unitymob-whatsapp-0.4.21-manual.zip` | Ready for manual validation |
| 0.4.20 | `browser-extension/unitymob-whatsapp-0.4.20-manual.zip` | Ready for manual validation |
| 0.4.19 | `browser-extension/unitymob-whatsapp-0.4.19-manual.zip` | Ready for manual validation |
| 0.4.18 | `browser-extension/unitymob-whatsapp-0.4.18-manual.zip` | Ready for manual validation |
| 0.4.17 | `browser-extension/unitymob-whatsapp-0.4.17-manual.zip` | Ready for manual validation |
| 0.4.16 | `browser-extension/unitymob-whatsapp-0.4.16-webstore.zip` | Ready |
| 0.4.15 | `browser-extension/unitymob-whatsapp-0.4.15-webstore.zip` | Ready |
| 0.4.14 | `browser-extension/unitymob-whatsapp-0.4.14-webstore.zip` | Ready |
| 0.4.13 | `browser-extension/unitymob-whatsapp-0.4.13-webstore.zip` | Ready |
| 0.4.13 | `browser-extension/releases/0.4.13.zip` | Ready |

The upload ZIP contains `manifest.json` at the ZIP root and does not include a manifest `key` field.

## Graphics & Assets

| Asset | Dimensions | Status | Filename |
|-------|------------|--------|----------|
| Store Icon | 128×128 PNG | Ready | `icons/icon-128.png` |
| Screenshot 1 | 1280×800 or 640×400 | Needs update | |

## Permissions Justification

| Permission | Type | Justification |
|------------|------|---------------|
| `sidePanel` | permissions | Opens the Unitymob panel beside WhatsApp Web so the user can manage the lead during the conversation. |
| `storage` | permissions | Saves the user's authenticated session, selected account, local drafts, and safe retry metadata. |
| `scripting` | permissions | Loads the Unitymob content script on WhatsApp Web to identify the active conversation and support user-confirmed actions. |
| `identity` | permissions | Completes the Chrome extension authentication callback with Unitymob. |
| `https://web.whatsapp.com/*` | host_permissions | Restricts the extension panel and conversation detection to WhatsApp Web. |
| `https://daliegpkkjjfjjlilajomonpkgdmgiaj.chromiumapp.org/*` | host_permissions | Allows the Chrome identity callback for the published Web Store item. |
| `https://webhooks.unitymob.com.br/*` | host_permissions | Allows account discovery and secure connection with Unitymob services. |
| `https://*/*` | optional_host_permissions | Requested only when the user chooses to prepare and share property images from approved external property/photo URLs. |

## Privacy & Data Use

**Does the extension collect user data?** Yes

| Data Type | Collected? | Transmitted Off-Device? | Purpose | Shared with Third Parties? |
|-----------|------------|-------------------------|---------|----------------------------|
| Personally identifiable info | Yes | Yes, to Unitymob | Associate the active lead/contact with the user's Unitymob account. | No |
| Authentication info | Yes | Yes, to Unitymob | Authenticate the user and keep the session active. | No |
| Personal communications | Limited | Yes, to Unitymob when the user confirms an action | Register notes, history, tasks, labels, and lead actions requested by the user. | No |
| Website content | Limited | Yes, to Unitymob when needed for confirmed actions | Identify the active WhatsApp conversation and prepare selected property sharing actions. | No |
| Web history | No | No | Not collected. | No |
| Location | No | No | Not collected. | No |
| Financial info | No | No | Not collected. | No |
| Health info | No | No | Not collected. | No |

### Data Use Certification

- [x] Data is NOT sold to third parties
- [x] Data is NOT used for purposes unrelated to the extension's core functionality
- [x] Data is NOT used for creditworthiness or lending purposes

## Privacy Policy

**Privacy Policy URL**
TBD before final submission if the dashboard requires a public URL update.

## Distribution

**Visibility**: Public
**Regions**: All regions

## Developer Info

**Publisher Name**
unitymob.apps

**Support URL / Email**
TBD

## Version History

| Version | Date | Changes | Status |
|---------|------|---------|--------|
| 0.4.24 | 2026-09-23 | Keeps property sharing active when photo permission or photo URL validation fails. | Ready |
| 0.4.23 | 2026-09-22 | Sends property links even when thumbnail preparation fails. | Ready for manual validation |
| 0.4.22 | 2026-09-22 | Accepts confirmed Brazilian mobile contacts when WhatsApp and CRM differ only by the ninth digit. | Ready for manual validation |
| 0.4.21 | 2026-09-22 | Restores compact filter/sort CSS and spaces property sends to avoid WhatsApp sequence failures. | Ready for manual validation |
| 0.4.20 | 2026-09-22 | Restores the compact property catalog CSS in the WhatsApp side panel. | Ready for manual validation |
| 0.4.19 | 2026-09-22 | Allows confirmed CRM saves when WhatsApp changes the internal chat id but the account and phone stay the same. | Ready for manual validation |
| 0.4.18 | 2026-09-22 | Shows an explicit reason when a create/save action is blocked before reaching the CRM. | Ready for manual validation |
| 0.4.17 | 2026-09-22 | Opens the create-lead form automatically when no accessible lead is found, avoiding confusion with the disclosure header. | Ready for manual validation |
| 0.4.16 | 2026-09-22 | Aligns the Web Store callback host with the published extension ID used during login. | Ready |
| 0.4.15 | 2026-09-22 | Adds CRM notes fields to appointments and tasks; fixes silent failure when creating tasks or appointments with invalid local date values. | Ready |
| 0.4.14 | 2026-09-22 | Prepares package after task and appointment validation fixes. | Ready |
| 0.4.13 | 2026-09-11 | Store-ready package without manifest key in ZIP. | Ready |
| 0.4.11 | 2026-09-11 | Current published package shown in dashboard. | Published |

## Review Notes

### Upload fix — 2026-09-11

The failed upload happened because a release ZIP contained the manifest inside a version folder and included a manifest `key` field. The 0.4.13 store ZIP now has `manifest.json` at the ZIP root, excludes `key`, excludes macOS metadata files, and keeps the published extension callback host `anpohhipfkehheinckhpgbphcibifocm.chromiumapp.org`.

## 0.4.25 — 2026-10-08

Sincroniza a foto de perfil disponível do contato individual aberto com o atendimento permitido na conta conectada. A imagem é armazenada no CRM e exibida na lista e no cabeçalho, com iniciais quando indisponível. Não importa agenda nem mensagens. Requer aceite atualizado dos termos e permissão de gerenciar o inbox. Sem novas permissões de navegador.

A declaração de privacidade deve incluir a foto de perfil do contato entre os dados pessoais transmitidos e armazenados pela imobiliária. Validar a captura no WhatsApp Web real antes da publicação na loja.

### Pacote manual 0.4.25 — 2026-10-09

Gerado ZIP para instalação descompactada no Chrome, mantendo a descoberta de imobiliária pelo Gateway e os estilos compactos do catálogo. Manifesto e assets locais conferidos; 114 testes passaram. Não publicado na Chrome Web Store. Conferir os screenshots do catálogo antes de uma nova publicação na loja.

## 0.4.26 — 2026-11-26

Novo pacote para a Chrome Web Store, incluindo os estilos compactos do catálogo já presentes no código: busca, filtros, contadores e miniaturas com dimensões limitadas. Mantém descoberta de contas pelo Gateway e permissões existentes. Inclui as funcionalidades da 0.4.25 e sua declaração de privacidade sobre fotos de contato. Não enviado à loja; validação autenticada no WhatsApp Web e atualização dos screenshots permanecem pendentes.

Validação do pacote 0.4.26: build concluído, 114 testes passaram; referências locais do painel, regras de miniaturas/busca, manifesto na raiz sem key e integridade do ZIP conferidos.

### Instalação manual 0.4.26

`unitymob-whatsapp-0.4.26-manual.zip`: pacote com chave pública de desenvolvimento, ID estável `hokkkaibgfilkmgaohfblcigmhlppdhl` e descoberta pelo Gateway. O ZIP webstore omite key por exigência da loja; carregá-lo descompactado pode gerar outro ID, recusado na autorização com HTTP 400. Pacote manual gerado e integridade verificada; conexão real depende do ID permitido no servidor.

## 0.4.27 — 2026-11-26 — modo desenvolvedor

Pacote `unitymob-whatsapp-0.4.27-desenvolvedor.zip`, contendo pasta de mesmo nome para Carregar sem compactação. Manifesto com chave pública de desenvolvimento e ID fixo `hokkkaibgfilkmgaohfblcigmhlppdhl`; callback correspondente e descoberta multi-conta pelo Gateway preservados. Inclui estilos compactos do catálogo. 114 testes passaram; chave no ZIP, callback, referências locais e integridade conferidos. Não é pacote para envio à loja. Conexão autenticada no computador do usuário permanece pendente.

### Preparação para deploy — 30/11/2026

Build `dist-webstore` regenerado como 0.4.27 para alinhar manifesto e package.json, mantendo descoberta pelo Gateway e ID da loja. 114 testes da extensão passaram. Pacote manual antigo 0.4.25 removido do repositório; cópias de instalação locais ficam fora do commit. A publicação na Chrome Web Store e a validação autenticada no WhatsApp continuam pendentes.
