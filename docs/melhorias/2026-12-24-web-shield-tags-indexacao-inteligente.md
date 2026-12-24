# Proteção de Tela na Web, Chips de Tags Compactos e Indexação Inteligente

## Objetivo
Corrigir o bloqueio indevido de tela na versão web ao interagir com PDFs ou anexar arquivos, ajustar o tamanho exagerado dos chips de tags na interface e tornar a indexação pesquisável de PDFs, imagens e anexos automática e incremental.

## Contexto
1. Na web, o `PrivacyShield` ativava o overlay "Conteúdo protegido" em qualquer estado diferente de `AppLifecycleState.resumed`, inclusive `inactive` (que no Flutter Web corresponde a `window.blur`). Ao clicar em um PDF embutido em `<iframe>` ou abrir o seletor de arquivos nativo do navegador, a tela inteira era coberta.
2. Os chips de tags na barra lateral (`Sidebar`) e no cabeçalho do editor (`EditorHeader`) continham botões internos de `44x44` pixels, inflando visualmente cada pílula de tag para mais de 52px de altura.
3. A busca por conteúdo em imagens, PDFs e anexos frequentemente exigia acionar manualmente "Reindexar PDFs e imagens" devido a blobs baixados sob demanda (lazy cache) não dispararem indexação, falhas transitórias de OCR serem marcadas como `'unsupported'` permanentes, resultados vazios de dispositivos menos capazes (ex.: web sem PDFium) bloquearem extração local após sincronização e anexos de texto puro não serem extraídos.

## Problema Resolvido
- **Web Privacy Shield:** remoção de falsos positivos de `window.blur` (`inactive`) na web mantendo proteção real quando a aba fica oculta (`hidden`/`paused`/`detached`) com `scheduleForcedFrame()` para garantir a pintura antes da suspensão de frames.
- **Layout de Tags:** redução dos chips de tags e do botão `+` para altura proporcional (~26–29px), mantendo os `Tooltip`s e o gesto de toque longo para remoção.
- **Indexação Automática Inteligente:** criação de pipeline reativo e incremental sem reprocessar o que já foi indexado (`done`).

## Solução Aplicada
- **`lib/security/macos_keychain_storage.dart`, `lib/data/database_key_store.dart` e `lib/security/vault_storage.dart`:** fallback automático no macOS do Data Protection Keychain (`usesDataProtectionKeychain: true`) para o Login Keychain padrão (`usesDataProtectionKeychain: false`) quando o Data Protection Keychain falha (ex.: `errSecMissingEntitlement` / `-34018`) ou não contém uma chave legada.
- **`lib/data/database_maintenance_io.dart`, `lib/main.dart` e `lib/features/vault/vault_gate.dart`:** exibição de resumo seguro da causa do erro (sem expor SQL ou chaves) mesmo em builds Release e botão de recuperação **"Recriar banco local"** com confirmação explícita que arquiva o arquivo `.sqlite` atual em uma cópia datada `.recovery-<timestamp>` antes de recriar o banco limpo para restauração de backup.
- **`lib/features/vault/privacy_shield.dart`:** desativa cobertura em `AppLifecycleState.inactive` quando `kIsWeb` é verdadeiro (preservando comportamento nativo no mobile/desktop) e chama `scheduleForcedFrame()` quando `framesEnabled` já foi desativado em `hidden`/`paused`.
- **`lib/features/notes/note_editor_header.dart` e `lib/features/shell/sidebar.dart`:** dimensões proporcionais para os chips de tags (`20x20` / `18x18` no botão de remover e `24x24` / `26x26` no botão de adicionar tag).
- **`lib/services/search/attachment_text_extractor.dart` e `lib/services/search/ocr_service.dart`:** extração UTF-8 para anexos de texto (`.txt`, `.md`, `.csv`, `.json`, `.xml`, `.yaml`, `.log`) e propagação de exceções de OCR para registrar `status = 'failed'` (retentável) em vez de `'unsupported'`.
- **`lib/services/search/pdf_text_extractor.dart`:** erros de OCR em uma página não descartam texto nativo das demais páginas; se nenhum texto for extraído e o OCR falhou, a exceção é propagada para retentativa automática.
- **`lib/services/search/search_index_service.dart`:** adicionado `syncIndex()` incremental (cria linhas faltantes de anexos e imagens inline, limpa imagens inline removidas, repara entradas FTS faltantes, retenta falhas com cooldown e teto por sessão) e upgrade único por versão do extrator (`extractorVersion = 2`) que reprocessa apenas itens vazios `failed`/`unsupported`.
- **`lib/features/search/search_index_scope.dart` e `lib/app.dart`:** escopo reativo que observa apenas tabelas fonte (`notes`, `attachments`, `media_blobs`) com debounce de 2s (sem risco de loop), adia durante operações longas (`operationInProgressProvider`), reage ao desbloqueio, ao retorno do app (`resumed`) e ao início de buscas.
- **`lib/services/sync/snapshot_merge_service.dart` e `lib/features/backup/backup_controller.dart`:** resultados remotos vazios com `status != 'done'` não sobrescrevem nem bloqueiam a extração local, e o sync dispara `syncIndex()`.

## Impactos
- **Segurança:** na web, a aba continua sendo coberta ao trocar de aba ou minimizar (`hidden`); em Android/iOS/macOS, `inactive` e `FLAG_SECURE` permanecem inalterados.
- **Performance:** `SearchIndexScope` escuta apenas tabelas fonte com debounce e nunca baixa blobs remotos da nuvem durante indexação; o upgrade de versão preserva integralmente linhas já indexadas (`done`).
- **Riscos:** mínimo; `maxSessionRetriesPerItem` (2) e `retryCooldown` (5 min) impedem ciclos de OCR/PDF em arquivos genuinamente corrompidos.

## Plano de Testes
- `test/privacy_shield_test.dart`: valida modo nativo (`inactive` cobre) e modo web (`inactive` não cobre, `hidden`/`paused` cobrem).
- `test/note_editor_layout_test.dart`: valida altura compacta (`<= 32px`) dos chips de tags no cabeçalho do editor e na barra lateral.
- `test/attachment_text_extractor_test.dart`: valida extração de anexos de texto e marcação de erro de OCR como `'failed'`.
- `test/search_index_test.dart`: valida `syncIndex()`, blobs lazy baixados sob demanda, limpeza de imagens removidas, retry com cooldown e upgrade de `extractorVersion`.
- `test/search_index_scope_test.dart`: valida indexação automática reativa, adiamento durante `operationInProgressProvider` e retry no `resumed`.
- `test/snapshot_merge_test.dart`: valida que `failed`/`unsupported` vazio remoto não bloqueia extração local.
- Validação completa com `fvm dart format --set-exit-if-changed lib test integration_test`, `fvm flutter analyze --no-pub` e `fvm flutter test --no-pub`.
