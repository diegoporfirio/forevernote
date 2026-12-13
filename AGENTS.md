# Instruções do projeto ForeverNote

## Testes

- **Toda funcionalidade precisa de testes unitários.** Uma feature, correção ou mudança de comportamento só é considerada concluída com testes cobrindo o caminho principal e os casos de erro relevantes.
- Se alterar código existente sem testes, adicione a cobertura na mesma alteração.
- Integrações externas (Google Drive/OAuth, plugins de plataforma, armazenamento seguro) devem ser isoladas com fakes/mocks quando possível; o que não for automatizável deve ser documentado como verificação manual/integração.
- Rodar antes de concluir:

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test integration_test/app_test.dart -d macos   # quando houver mudança de fluxo/UI
```

## Ambiente

- Flutter 3.47.9 via FVM (`.fvmrc`).
- Banco local nativo cifrado com SQLCipher; no web usa SQLite WASM sem cifra nesta versão.
- Não apagar nem alterar o cofre real do usuário em testes: use namespaces de teste (`VaultStorage(namespace: 'forevernote.test.vault')`) e bancos em memória.
- Nunca commitar sem antes perguntar a versão/issue ao usuário.

## Comandos úteis

```bash
fvm flutter run -d macos
fvm flutter run -d chrome
fvm flutter build macos --debug
fvm flutter build apk --debug
fvm flutter build ios --debug --no-codesign
fvm flutter build web --release
fvm dart run build_runner build   # após mudar tabelas Drift
```
