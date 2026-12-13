# Configurar o Google Drive

O ForeverNote usa o escopo **`drive.file`**, que é não sensível: o app só vê e altera os arquivos que ele mesmo criou, dentro de uma pasta visível `ForeverNote`. Não é necessário pedir acesso amplo ao Drive nem passar por auditoria de segurança.

## 1. Criar o projeto no Google Cloud

1. Acesse <https://console.cloud.google.com/> e crie um projeto (ex.: `ForeverNote`).
2. Em **APIs e serviços → Biblioteca**, ative **Google Drive API**.
3. Em **APIs e serviços → Tela de consentimento OAuth**:
   - Tipo de usuário: **Externo**.
   - Nome do app: `ForeverNote`.
   - E-mail de suporte e dados do desenvolvedor.
   - Escopos: adicione apenas `https://www.googleapis.com/auth/drive.file` (`.../auth/drive.file`).
   - Usuários de teste: inclua sua conta enquanto estiver testando.
4. Quando estiver pronto, publique o app em **Produção**. Em modo **Teste**, o refresh token do Google expira em 7 dias; em produção ele permanece válido. Como o escopo é não sensível, a verificação é básica e não exige auditoria de segurança.

## 2. Criar os clientes OAuth

Crie um cliente para cada plataforma em **APIs e serviços → Credenciais → Criar credenciais → ID do cliente OAuth**.

### Web

- Tipo: **Aplicativo da Web**.
- Origens JavaScript autorizadas:
  - `http://localhost:8080` (e a porta que você usar no `flutter run -d chrome`);
  - o domínio de produção, ex.: `https://app.seudominio.com`.
- Não precisa de URI de redirecionamento.
- O ID vai em `GOOGLE_WEB_CLIENT_ID`.

### Android

- Tipo: **Android**.
- Nome do pacote: `br.com.forevernote.forevernote`.
- SHA-1 do certificado de debug e do certificado de release (Play App Signing).
- Opcionalmente, informe o `GOOGLE_ANDROID_CLIENT_ID`. Se você usar `google-services.json`, o plugin pode descobrir o cliente pelo pacote/assinatura.

### iOS

- Tipo: **iOS**.
- Bundle ID: `br.com.forevernote.forevernote`.
- O ID vai em `GOOGLE_IOS_CLIENT_ID`.
- No Xcode, em **Info → URL Types**, adicione o esquema invertido do client ID:
  `com.googleusercontent.apps.XXXX` (o mesmo valor do client ID sem o sufixo `.apps.googleusercontent.com`).
- Adicione também no `Info.plist`:
  ```xml
  <key>GIDClientID</key>
  <string>SEU_CLIENT_ID_IOS</string>
  ```
- O URL scheme invertido é obrigatório para o retorno do navegador.

### macOS

- Tipo: **iOS** (o plugin macOS reaproveita o cliente iOS) ou **Desktop**, conforme a sua configuração.
- Bundle ID: o definido em `macos/Runner/Configs/AppInfo.xcconfig` (`br.com.forevernote.forevernote`).
- O ID vai em `GOOGLE_MACOS_CLIENT_ID`.
- Adicione o esquema invertido em **URL Types** no `Info.plist`.
- Os entitlements de rede e arquivos escolhidos pelo usuário já estão configurados. Para o Keychain funcionar em builds de distribuição, assine o app com seu time de desenvolvimento e reative o entitlement **Keychain Sharing** (`keychain-access-groups`) nos arquivos `macos/Runner/*.entitlements`. Sem assinatura, o ForeverNote usa um fallback para os metadados públicos e desativa o desbloqueio rápido.

### Windows (desktop)

- Tipo: **App para computador (Desktop)**.
- O fluxo usa o navegador com redirect loopback (`http://localhost:<porta>`), sem depender do plugin `google_sign_in`.
- Copie **Client ID** e **Client Secret** para `GOOGLE_DESKTOP_CLIENT_ID` e `GOOGLE_DESKTOP_CLIENT_SECRET`.
- O client secret de um app instalado não é confidencial; ele apenas identifica o cliente OAuth.

## 3. Preencher os dart-defines

Copie o exemplo:

```bash
cp dart_defines.example.json dart_defines.json
```

Preencha os valores e rode:

```bash
fvm flutter run -d macos --dart-define-from-file=dart_defines.json
```

Para builds:

```bash
fvm flutter build apk --release --dart-define-from-file=dart_defines.json
fvm flutter build ipa --release --dart-define-from-file=dart_defines.json
fvm flutter build macos --release --dart-define-from-file=dart_defines.json
fvm flutter build windows --release --dart-define-from-file=dart_defines.json
fvm flutter build web --release --dart-define-from-file=dart_defines.json
```

## 4. Como o backup funciona

- O app cria a pasta `ForeverNote/` e a subpasta `snapshots/` na raiz do Drive do usuário.
- `vault.json` contém os metadados públicos do cofre (parâmetros Argon2id e chave mestra embrulhada).
- Cada backup é um arquivo `forevernote-AAAAMMDD-HHMMSS.fnec`, com cabeçalho autenticado e payload comprimido e selado com AES-256-GCM.
- A lista de backups é feita por `files.list` na pasta de snapshots. Nada mais do Drive é acessível ao app.

## 5. Problemas comuns

| Sintoma | Causa provável |
|---|---|
| “O Google Drive ainda não foi configurado neste build” | Faltam os dart-defines ou o build foi feito sem eles. |
| `redirect_uri_mismatch` no Windows | O cliente OAuth não é do tipo Desktop ou a porta loopback foi bloqueada. |
| Refresh token expira em 7 dias | A tela de consentimento ainda está em **Teste**. Publique em produção. |
| “Use o botão do Google para entrar” no web | O login no navegador precisa ser iniciado pelo botão oficial do Google Identity Services, e depois o Drive deve ser autorizado. |
| Aviso “app não verificado” | Normal enquanto a verificação básica não é concluída; o escopo `drive.file` não exige auditoria de segurança. |
| Lista vazia no Drive em outra conta | Cada conta tem a própria pasta `ForeverNote`; o backup pertence à conta que o criou. |
| Login no macOS não abre | Confira o URL scheme invertido e o entitlement de Keychain. |
