# Auditoria e Hardening Completo do Sistema (v0.22.41)

## Objetivo
Corrigir falhas críticas de desbloqueio e ciclo de vida no Android, eliminar riscos de perda/corrupção de dados em sincronização e edição de notas, corrigir deadlocks no banco Web, ajustar configurações de plataformas (Android/iOS/macOS/Web) e reduzir picos de memória e superfícies de segurança.

## Contexto
Durante o uso em produção no Android, o retorno ao aplicativo após ir para segundo plano frequentemente deixava a tela presa em estado de processamento sem concluir o login. Uma auditoria completa de todos os módulos revelou causas encadeadas no ciclo de vida biométrico/SQLCipher e outros pontos críticos em sincronização, editor, Web SQLite, lembretes e performance.

## Problema Resolvido
1. **Android Login / Lifecycle / OAuth:**
   - `flutter_secure_storage` utilizava `android.hardware.biometrics.BiometricPrompt` com `applicationContext`, `CancellationSignal` não cancelável e botão negativo sem callback.
   - `VaultController._afterUnlock` não aplicava timeouts em `writeCachedMasterKey` nem em `_resumeDatabase`, travando `_unlockInFlight` indefinidamente.
   - `DatabaseLifecycle` enfileirava `close()`/`reopen()` sem timeout e podia deixar `_suspended = false` sobre banco fechado.
   - `PrivacyShield` cobria a `UnlockScreen` quando o `BiometricPrompt` disparava `AppLifecycleState.inactive`.
   - Argon2id (64 MiB) executava na UI thread no nativo; fluxos OAuth e HTTP do Google Drive não possuíam timeouts.
2. **Sync, Google Drive API v3 e Editor:**
   - `api.files.update` enviava `parents` no corpo (erro HTTP 403 `fieldNotWritable` na Google Drive API v3).
   - `syncNote` permitia bypass de manifesto por notas/templates extras, ignorava `syncRestoreWatermarkAt`, não verificava `vault.json` em `_publishNoteDelta` e omitia tombstones de anexos/lembretes.
   - `NoteEditor` perdia edições na janela de 650ms ao trancar o cofre, reutilizava estado sem `ValueKey` em `NoteEditorPage`, marcava notas `fnmedia:` como sujas ao abrir e rotacionava fotos verticais >1600px em `AttachmentService`.
   - Conflitos com anexos evictados (`cached == false`) e replay de tombstones em notas na lixeira falhavam ou duplicavam cópias.
   - `DeleteAllDataService` deixava a sessão Google Drive salva ao apagar somente dados locais e falhava com pastas `"ForeverNote"` duplicadas no Drive.
3. **Web DB, Plataformas, Lembretes e Settings:**
   - `DatabaseKeyGate.lock()` deixava `Completer` órfão (deadlock em `LazyDatabase.close()`), `WasmDatabase.opened` não executava `flush()`/`close()`/`unregisterVirtualFileSystem`, e `WebVaultDatabaseInstaller` ignorava `allowPartial`.
   - Faltava entitlement `com.apple.security.files.bookmarks.app-scope` no macOS e encaminhamento de `forevernote://capture` no `SceneDelegate.swift` do iOS.
   - Lembretes vencidos re-disparavam a cada unlock, toques com cofre trancado se perdiam, e desligar prévia de lembretes não limpava notificações agendadas.
4. **Performance e Segurança:**
   - `enforceBlobCacheLimit` carregava todos os blobs (até 1 GB) em RAM só para medir tamanho; `publishAfterRestore` rebaixava todos os snapshots do Drive.
   - `SafeImageEmbedBuilder` decodificava Base64 em todo rebuild; `SearchIndexService` concorria com fechamento do banco.
   - Exportações não removiam imagens externas/links internos; `UrlPolicy` omitia faixas IPv6 reservadas; `network_security_config.xml` permitia cleartext `localhost` em release; `ChunkedAead` usava lista boxed e não destruía `SecretKey`.

## Solução Aplicada
- **Etapa 1:** Canal nativo Android (`BiometricVaultKeystore.kt` com `androidx.biometric.BiometricPrompt` + `AndroidKeyStore` AES-GCM + cancelamento em `onPause`/`onDestroy`), timeouts em `VaultController` e `DatabaseLifecycle`, `PrivacyShield` ajustado para `VaultStatus.locked`, Argon2id em isolate via `compute()`, timeouts em OAuth/HTTP do Drive e retry silencioso único em 401 no nativo.
- **Etapa 2:** Remoção de `parents` em `files.update`, hardening completo de `syncNote`, correção de conflitos com anexos evictados e tombstones repetidos, exclusão de pastas duplicadas e `disconnect()` no `DeleteAllDataService`, hooks `beforeSuspend` no `DatabaseLifecycle` + `AppLifecycleListener` no `NoteEditor`, `ValueKey` em `NoteEditorPage`, fix de falso-dirty `fnmedia:`, `bakeOrientation` antes do resize e rejeição de SVG, UX clara de anexos offline e limpeza de seleção ao trocar filtros.
- **Etapa 3:** `DatabaseKeyGate.lock()`/`replaceKey()`, `_FlushingWasmDatabase` com VFS único e unregister, `allowPartial` no restore Web, remoção de `AppDatabase.defaults()` e artefatos web mortos, `addRecoveryPoint` atômico, entitlements macOS, `SceneDelegate` + `ITSAppUsesNonExemptEncryption` iOS, correções de lembretes e `SettingsScreen`/`RestoreOnboardingScreen`/`CreateVaultScreen`.
- **Etapa 4:** `enforceBlobCacheLimit` por metadados SQL (sem carregar blobs em RAM), reuso de artefatos autenticados em `publishAfterRestore`, `SafeImageEmbedBuilder` sem Base64 duplicado, `SearchIndexService` resiliente a lock, buffer `Uint8List` + `SecretKey.destroy()` em `ChunkedAead`, validação hex em `PRAGMA key`/`rekey`, faixas IPv6 reservadas e anti-redirect público→loopback, sanitização de exportação/ENEX/conflitos, `UnlockThrottle` em troca de senha/recuperação, `network_security_config.xml` sem cleartext em release e atualização de `sqlite3` para `3.9.4`.

## Impactos
- **Estabilidade:** Elimina travamentos ao retornar ao app no Android e deadlocks no Web/OAuth.
- **Segurança:** Reduz superfície de ataque em rede, exportação/importação, privacidade de notificações e higiene de chaves em memória.
- **Performance:** Redução drástica do pico de RAM em eviction de cache de blobs e abertura/edição de notas com imagens.

## Plano de Testes
- `fvm dart format --set-exit-if-changed lib test integration_test`
- `fvm flutter analyze --no-pub`
- `fvm flutter test --no-pub` (suíte completa de testes unitários e widget tests, incluindo os novos casos adicionados em cada etapa)
