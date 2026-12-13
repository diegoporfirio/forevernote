# Segurança e modelo de ameaças

O ForeverNote foi desenhado para que o Google Drive guarde apenas dados cifrados. Este documento descreve o que é protegido, como as chaves funcionam e o que fica fora do escopo.

## Objetivos

- Backups e snapshots ilegíveis para o Google, para provedores de nuvem e para qualquer servidor intermediário.
- Nenhuma senha ou chave mestra sai do aparelho em texto claro.
- Restauração em um aparelho novo sem servidor de recuperação.
- Funcionamento offline e busca local.

## Não objetivos (nesta versão)

- Proteger contra um aparelho comprometido, malware, keylogger ou build adulterado.
- Esconder metadados observáveis pelo Google Drive: datas, tamanho dos arquivos e a existência da pasta `ForeverNote`.
- Busca no servidor. Como o conteúdo é cifrado no cliente, toda busca é local.
- Compartilhamento entre pessoas com troca de chaves. O compartilhamento ainda não existe.

## Hierarquia de chaves

```
senha do usuário ──Argon2id──► KEK
                                 │
                                 ├── AES-256-GCM ──► MK embrulhada (passwordKey)
                                 │
chave de recuperação ──HKDF──────┘

MK (256 bits, aleatória, só em memória)
 ├── AES-256-GCM ──► snapshot comprimido (.fnec)
 └── AES-256-GCM ──► anexos embutidos no snapshot
```

- **MK (master key)**: gerada com `Random.secure` no aparelho, 32 bytes. Nunca é gravada em texto claro.
- **Chave do banco local no web**: derivada da MK com HKDF-SHA256 (`forevernote:web-database-key:v1`). Não é persistida em lugar nenhum; só existe em memória depois do desbloqueio.
- **KEK**: derivada da senha com **Argon2id** (`memory = 64 MiB`, `iterations = 3`, `parallelism = 1`, `hashLength = 32`) e salt aleatório de 16 bytes por cofre.
- **Embrulho da MK**: AES-256-GCM com nonce de 12 bytes e AAD que amarra o embrulho ao `vaultId` e ao tipo de chave. Isso impede trocar embrulhos entre cofres.
- **Chave de recuperação**: 32 bytes aleatórios (256 bits), exibidos em Crockford Base32 com hífens, além de QR code. A MK é embrulhada também por uma chave HKDF-SHA256 derivada dela.
- **Troca de senha**: apenas re-deriva a KEK e re-embrulha a MK. Os backups antigos continuam válidos porque a MK não muda.
- **Nova chave de recuperação**: gera 32 bytes novos e re-embrulha a MK. A chave anterior deixa de abrir o cofre.

## Formato do backup `.fnec`

```
"FNEC" (4 bytes) | versão (1) | tamanho do cabeçalho (uint32 BE)
cabeçalho JSON (metadados do cofre)
payload: nonce (12) + ciphertext + tag GCM (16)
```

- O payload é o JSON do snapshot comprimido com gzip.
- O AAD é `forevernote:snapshot:v1:<sha256(header JSON) em base64>`. Alterar o cabeçalho, o payload ou a tag invalida a autenticação.
- O cabeçalho é público de propósito: permite descobrir o `vaultId` e os parâmetros do KDF antes de pedir a senha, e possibilita restaurar em um aparelho novo.
- `vault.json` no Drive contém os mesmos metadados públicos e é atualizado a cada backup.

## Armazenamento local

- Metadados do cofre e a MK em cache (quando o desbloqueio rápido está ativado) ficam no `flutter_secure_storage`: Keychain no iOS/macOS, Keystore/EncryptedSharedPreferences no Android, DPAPI no Windows e WebCrypto no navegador.
- Em builds macOS **sem assinatura** (ou sem o entitlement Keychain Sharing), o sistema nega o Keychain com `-34018`. Nesse caso os metadados públicos do cofre (chaves já embrulhadas) vão para `SharedPreferences` e o cache da MK é desativado; a senha continua necessária para abrir o cofre. Builds assinados de distribuição devem reativar o entitlement Keychain Sharing.
- O cache da MK permite desbloqueio por biometria/Windows Hello. Desativar o recurso apaga o cache; a senha continua funcionando.
- No **nativo**, o banco SQLite é cifrado com SQLCipher. A chave é aleatória (256 bits) e fica no armazenamento seguro do sistema (Keychain/Keystore/DPAPI). Ela não é derivada da senha do cofre; protege o banco em repouso, mas um app comprometido com acesso ao armazenamento seguro ainda pode abri-lo.
- Em builds macOS sem assinatura, o Keychain nega acesso (`-34018`) e a chave do banco cai para SharedPreferences em builds de desenvolvimento. Em builds release, a ausência de armazenamento seguro gera erro em vez de gravar a chave em texto claro; distribuição deve ser assinada.
- No **web**, o banco local usa SQLite3MultipleCiphers (WASM) e só abre depois que o cofre é desbloqueado. A chave é derivada da MK e mantida apenas em memória; nenhuma chave do banco é gravada em IndexedDB ou localStorage. Instalações antigas com chave aleatória são recifradas uma única vez e a chave antiga é apagada.
- Um banco cifrado com a chave errada **nunca** é apagado: a migração de texto claro só acontece quando o cabeçalho do arquivo é realmente o cabeçalho SQLite.
- A migração do web cria o banco cifrado com outro nome (`forevernote.encrypted`), restaura e verifica tudo antes de apagar o banco antigo em texto claro. Se algo falhar, o original permanece intacto.
- No nativo, se a migração for interrompida, o arquivo `.plaintext.bak` volta a ser o banco principal na próxima abertura e a migração é refeita. O backup só é apagado depois do sucesso.
- Bancos antigos em texto claro são migrados automaticamente para SQLCipher no primeiro uso da versão 0.4.0; se a migração falhar, o arquivo original é restaurado.
- No Android, o backup automático do sistema foi desativado (`allowBackup=false`) para evitar que o banco local fosse enviado a serviços de backup sem criptografia.
- O bloqueio automático (padrão: 10 minutos sem atividade e ao minimizar o app) remove a chave mestra da memória e volta para a tela de desbloqueio. A conexão SQLite já aberta mantém a chave do banco até o aplicativo ser encerrado; para proteção total contra despejo de memória, feche o app. O tempo pode ser ajustado ou desativado em Configurações.

## Modelo de ameaças

| Ameaça | Protegido? | Observação |
|---|---|---|
| Google ou funcionário lendo backups | Sim | Apenas ciphertext AES-GCM; chaves nunca são enviadas. |
| Interceptação de rede | Sim | TLS + payload cifrado; a tag GCM detecta alterações. |
| Roubo do arquivo `.fnec` | Sim | Precisa da senha ou da chave de recuperação. |
| Adivinhação de senha offline | Parcial | Argon2id com 64 MiB e 3 iterações encarece o ataque; use senha longa. |
| Aparelho desbloqueado nas mãos de outra pessoa | Não | O cofre pode estar desbloqueado em memória; use o botão “Trancar” e bloqueio do sistema. |
| Malware/keylogger no aparelho | Não | Comprometimento do endpoint está fora do escopo. |
| Roubo do arquivo do banco local | Sim | SQLCipher no nativo; SQLite3MultipleCiphers no web. No web a chave só existe depois do desbloqueio. |
| Build malicioso do app | Não | Verifique a origem dos binários e assine releases. |
| XSS no web | Não totalmente | O banco e o backup são cifrados, mas uma página comprometida pode ler a chave em memória enquanto o cofre está desbloqueado. |
| Perda da senha e da chave de recuperação | Não | Não há recuperação por design. Guarde a chave fora do Drive. |

## Boas práticas para o usuário

- Use uma senha longa e exclusiva para o cofre.
- Guarde a chave de recuperação impressa ou em um gerenciador de senhas separado.
- Ative biometria só em aparelhos confiáveis.
- Faça backups regulares; um snapshot substitui o anterior na restauração, então mantenha mais de um no Drive.
- Em caso de troca de senha ou da chave de recuperação, faça um novo backup para atualizar o `vault.json`.

## Rotação e ciclo de vida

- **Senha comprometida**: altere a senha no app e gere um novo backup. Backups antigos que você ainda guardar continuam abrindo com a senha antiga ou com a chave de recuperação atual (a MK não muda); apague os antigos se isso for um risco.
- **Chave de recuperação comprometida**: gere uma nova imediatamente e faça um backup.
- **Perda do aparelho**: a MK só existe no aparelho e no cache seguro. Sem a senha ou a chave de recuperação, nem o backup em `.fnec` abre.
- **Perda da chave do banco local** (Keychain/Keystore/SharedPreferences): o banco local não abre, mesmo com a senha do cofre. Restaure um backup `.fnec` com a senha ou a chave de recuperação.

## Sincronização

- A sincronização usa arquivos `.fnec` de delta cifrados: cada aparelho publica apenas as mudanças desde o último sync; os outros baixam, decifram em memória e mesclam. Um snapshot completo cifrado é mantido a cada 24h para restauração.
- As lápides de exclusão e os identificadores estáveis (`syncIds`) viajam dentro do snapshot cifrado; o Google não vê quais notas foram editadas ou apagadas.
- Exclusões vindas de outro aparelho movem a nota para a lixeira local em vez de apagar o conteúdo. Anexos são mesclados e nunca removidos por um snapshot remoto incompleto.
- Antes de sincronizar ou restaurar, o app grava um **ponto de recuperação** cifrado dentro do banco (últimos 5), disponível em Configurações → Dados.
- O upload é recusado se o conteúdo não for um `.fnec` selado, e o tamanho recebido pelo Drive é conferido. O download confere o tamanho esperado e a autenticação GCM antes de qualquer mesclagem.
- O Google vê apenas nomes de arquivos com data/hora e tamanho dos snapshots.
- Conflitos entre aparelhos são preservados como cópias de nota. Nenhuma edição é descartada silenciosamente.
- A sincronização pode ser automática ao abrir/retomar. Dois aparelhos sincronizando exatamente ao mesmo tempo podem gerar uma cópia de conflito; o algoritmo é otimista e não usa bloqueio distribuído.

## Roadmap de segurança

- Detecção de rollback no manifesto de sincronização.
- Limpeza automática de deltas antigos.
- Compartilhamento com envelopes de chave por destinatário.
- Testes com vetores formais e auditoria externa antes de uso em larga escala.
