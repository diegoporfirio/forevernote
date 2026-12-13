# Sincronização entre aparelhos (v2 — incremental)

A sincronização usa o Google Drive como transporte e o mesmo formato `.fnec` do backup, mas agora envia **deltas**: cada aparelho publica apenas o que mudou desde o último sync. O botão **Sincronizar agora** continua disponível e, por padrão, o app também sincroniza ao abrir/retomar quando o Drive já está conectado.

## Fluxo

1. Se o aparelho nunca sincronizou, baixa o snapshot completo mais recente de `ForeverNote/snapshots` para se alinhar ao cofre.
2. Lista os deltas em `ForeverNote/deltas`, ignora os próprios e os já aplicados, baixa e decifra cada um com a chave mestra.
3. Mescla cada delta no banco local:
   - cadernos e tags são criados/atualizados;
   - notas novas são importadas com anexos e tags;
   - notas existentes usam `updatedAt` como critério de versão;
   - se os dois lados mudaram a mesma nota desde o último sync, a versão local é preservada como uma cópia com "conflito" no título;
   - lápides de exclusão movem a nota para a lixeira local (o conteúdo não é apagado) e impedem que ela ressuscite;
   - anexos são mesclados por nome/hash e nunca são apagados por um snapshot remoto incompleto.
4. Captura um delta com o que mudou desde o último sync (com 2s de sobreposição para não perder edições no mesmo segundo) e o envia como `<deviceId>_<timestamp>.fnec`.
5. Se não existe snapshot completo ou o último tem mais de 24h, envia um snapshot completo e atualiza o `vault.json`.
6. Registra `lastSyncAt` e a lista de deltas aplicados localmente.
7. Aplica a retenção configurada aos snapshots completos (padrão: últimos 20).

Antes de aplicar qualquer snapshot/delta, o app grava um **ponto de recuperação** local (snapshot completo compactado dentro do banco cifrado). Os últimos 5 ficam em Configurações → Dados e podem ser restaurados. Restaurações de backup também criam um ponto antes de substituir os dados.

## Automatismo e retenção

- A opção **Sincronizar ao abrir** fica em Configurações → Dados e é ativada por padrão.
- A sincronização automática só roda com o cofre desbloqueado, Drive conectado e sem operação em andamento; falhas ficam silenciosas até o próximo resume.
- **Manter backups** define quantos snapshots completos ficam no Drive (5, 10, 20, 50, 100 ou nunca apagar). Deltas não são apagados nesta versão.

## Vantagens

- O tráfego normal é proporcional ao que mudou, não ao tamanho do cofre.
- Vários aparelhos podem publicar deltas sem um lock central; os arquivos são append-only.
- A mesclagem continua preservando conflitos e lápides.

## Identidades estáveis

Cada nota, caderno e tag recebe um UUID em `syncIds`, mapeado para o ID inteiro local. O snapshot inclui esse mapa. As notas de boas-vindas e o caderno padrão usam UUIDs fixos, então uma instalação nova não duplica esses itens no primeiro sync.

## Conflitos

- Os dois lados editaram: uma cópia é criada com sufixo `(conflito local …)` ou `(conflito remoto …)`.
- A exclusão permanente vence uma edição mais antiga; uma edição mais nova que a lápide "ressuscita" a nota.
- Uma lápide remota não destrói o conteúdo: a nota vai para a lixeira local e continua restaurável.
- Edição e exclusão no mesmo segundo: a edição local é preservada como cópia antes de a original ir para a lixeira.
- A detecção de "mudou desde o último sync" usa uma margem de 2 segundos, porque o SQLite guarda timestamps com precisão de segundos. Isso evita perder uma edição feita no mesmo segundo do sync anterior.
- Modelos de nota são mesclados por nome: modelos de outro aparelho são adicionados sem sobrescrever os locais.
- Tags não têm timestamp: o nome local vence nesta versão. Renomear tags em um aparelho não propaga.

## Integridade

- O upload recusa qualquer conteúdo que não seja um `.fnec` selado (magic `FNEC` + cabeçalho válido).
- O tamanho informado pelo Drive é conferido após o upload; downloads conferem o tamanho esperado.
- O payload é autenticado com AES-256-GCM (AAD amarrado ao cabeçalho), então truncamento ou alteração falham antes da mesclagem.

## Limitações conhecidas

- Não há sincronização em segundo plano nem push.
- Deltas antigos não são removidos automaticamente; o snapshot completo diário mantém a restauração garantida.
- Dois aparelhos sincronizando ao mesmo tempo podem gerar conflitos; não há lock distribuído.
- Mudanças apenas em tags/modelos sem alteração de nota/caderno podem não gerar delta até a próxima alteração.
- Backups v1 continuam restauráveis; a mesclagem exige snapshots v2+.

## Testes

`test/snapshot_merge_test.dart` cobre:
- merge inicial de notas, cadernos, tags e anexos;
- conflito quando os dois aparelhos editam a mesma nota;
- snapshot remoto parcial que não apaga notas locais;
- anexos preservados quando o snapshot remoto não os traz;
- propagação de exclusão permanente por lápide (nota vai para a lixeira).

`test/recovery_point_service_test.dart` cobre captura, restauração, rotação e sobrevivência dos pontos de recuperação.
