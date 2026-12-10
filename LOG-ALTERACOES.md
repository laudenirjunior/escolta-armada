# Log de Alterações

Ordem cronológica inversa. Cada entrada registra o que mudou, por quê, e como foi verificado.

Plano de referência: `~/.claude/plans/fa-a-um-planejamento-detalhado-greedy-wirth.md`
Projeto Supabase: `qthoyxujyzskydulvcfy` (escolta-armada, us-east-2)
Branch de trabalho: `master` (producao serve master; ver a entrada de 19/08 sobre por que isso importa)

---

## 2026-12-10 - Ninguém redefine a própria senha pela tela Usuários

Branch `fix/bloquear-autorredefinicao-senha`. Pedido de Peçanha em 10/12/2026. Migration `225_bloquear_autorredefinicao_senha.sql` (e `_reverter`) **já aplicada em produção** em 10/12/2026.

### Causa

Um gestor redefiniu a própria senha para a provisória pela tela Usuários, sem informar a senha atual, e deixou de entrar com a senha que conhecia. A função `redefinir_senha_usuario` liberava o próprio usuário como alvo.

### O que mudou

1. Banco: `redefinir_senha_usuario` recusa `p_usuario_id = auth.uid()` (e nulo) com a mensagem "Para trocar a sua própria senha, use a opção Trocar senha.". Gestor segue sem redefinir senha de outro gestor.
2. Tela Usuários: os três botões de redefinir passam por `abrirReset`, que mostra a mesma mensagem quando o alvo é o próprio usuário, sem abrir o diálogo.

### Verificação

Função conferida no banco depois da migration (texto da 225 presente; EXECUTE para `authenticated` mantido). `tsc --noEmit` no PR.

---

## 2026-11-13 - Criar escolta dava erro: numeração que nunca repete e criação atômica

Branch `fix/numeracao-escolta`, sobre a master `81ba7ea` (já com a 223). Pedido de Peçanha em 13/11/2026 (pelo Grokbot): ao criar escolta nova, o app dava erro. Migration `224_numeracao_escolta.sql` (e `_reverter`) criada e **não aplicada em produção**. Depois da 223 (depende só da 195 e da 221).

### Causa

1. O código `ESC-AAAA-NNNN` vem da trigger `tr_gerar_codigo_escolta` (`public.gerar_codigo_escolta`, versão de produção na 195): MAX do número do ano + 1.
2. A função era SECURITY INVOKER: o MAX rodava com a RLS de quem cria e só enxergava as escoltas visíveis para ele.
3. A 221 esconde as excluídas de todos os perfis (`escoltas_excluida_oculta`, RESTRICTIVE). Com a escolta de maior número do ano excluída (ex.: ESC-2026-0010 e 0011), o MAX devolvia um número já gravado e o INSERT colidia com `escoltas_codigo_escolta_key` (23505). O mesmo já acontecia antes da 221 para o supervisor quando a maior estava arquivada (`escoltas_arquivada_so_admin`).
4. Duas criações ao mesmo tempo também calculavam o mesmo número (nenhuma trava).
5. A tela (`app/dashboard/escoltas/nova/page.tsx`) gravava escolta, viaturas e equipe com INSERTs separados do navegador e trocava o erro do banco por "Erro ao criar a escolta.". Uma falha na viatura ou na equipe deixava a escolta pela metade.

Reproduzido na homologação antes da correção: gestor, maior ESC excluída, INSERT recusado com 23505 em `escoltas_codigo_escolta_key`.

### O que mudou

1. **Contador próprio** `lote_interno.escolta_codigo_contador (ano, ultimo)`, carregado com o maior número gravado de cada ano em TODAS as escoltas; RLS ligada e sem acesso para anon e authenticated.
2. **`gerar_codigo_escolta` SECURITY DEFINER**: lê o maior código sem a RLS e reserva o número com `INSERT ... ON CONFLICT DO UPDATE` no contador (a linha do ano fica travada até o fim da transação; a segunda criação simultânea espera e sai com o número seguinte). Número = maior entre contador e maior código gravado, mais um. Número de escolta excluída nunca volta. Transação desfeita devolve o número (sem buraco). Formato e ano iguais aos de antes; código informado no INSERT continua respeitado.
3. **RPC `criar_escolta(p_campos, p_viaturas)`**: escolta, viaturas e equipe numa transação (tudo ou nada). SECURITY INVOKER de propósito: valem as mesmas policies e triggers do INSERT direto (`escoltas_insert`, `escolta_veiculos_escrita`, `escolta_efetivo_escrita`), nenhuma permissão nova. Lista fechada de campos (a da `editar_escolta`), status, data da solicitação, checklist pendente e autor definidos no servidor; valida cliente, data, endereços, coordenadas, viatura obrigatória, veículo e vigilante repetidos e comandante em viatura com gente. Colisão do código: tenta de novo até 5 vezes dentro da transação.
4. **Tela de criação**: chama a `criar_escolta` (`lib/criar-escolta.ts`), com nova tentativa no cliente se a colisão escapar (até 3); valida os passos 1 e 2 de novo antes do envio e a data e hora de partida; trava síncrona contra o duplo clique (o estado `salvando` só valia no render seguinte); mostra a mensagem real do banco (texto, detalhe e código), nunca a genérica. Sem a 224 no banco, cai no caminho antigo (INSERT direto), agora com a mensagem real e dizendo qual escolta ficou incompleta se a viatura ou a equipe falhar. A edição continua pela `editar_escolta`, agora também com a mensagem real.
5. **Varredura (mesmo risco, corrigidos)**: `cadastros/page.tsx` salvar veículo, excluir veículo e excluir vigilante ignoravam o erro e a recusa silenciosa da RLS (fechavam como salvo); `campo/page.tsx` `uploadFoto` subia o arquivo e engolia a falha da linha em `fotos` (o registro seguia sem foto). Todos passam a avisar com o texto do banco.

### Varredura: o que ficou listado (sem correção nesta branch)

1. Nenhum outro gerador "maior + 1" no banco (funções de `public` e `lote_interno` da homologação) nem no código. Os outros MAX são de data (último registro, último check-in).
2. `cadastrar_operador` gera login com sufixo por `WHILE EXISTS` (SECURITY DEFINER, enxerga tudo): duas criações simultâneas com o mesmo nome podem colidir em `usuarios_email_key`; a mensagem real já chega à tela (`setErroVigilante(error.message)`). Risco baixo.
3. `notificacoes/page.tsx` `enviarMensagem`: insert em `chat_mensagens` sem ler o erro (mensagem some sem aviso). Risco baixo, fora do fluxo de escolta.
4. `usuarios/page.tsx` excluir usuário: o DELETE em `usuarios` falha sem aviso para quem tem histórico (34 chaves estrangeiras sem cascata) e o acesso de login é apagado mesmo assim; o cadastro fica sem login e sem mensagem. Não mexido: na prática é assim que a tela tira o acesso de quem tem histórico, e mudar exige decisão (sugestão: avisar "acesso removido; o cadastro fica pelo histórico" e marcar o usuário como inativo).
5. `escoltas/[id]/page.tsx` e `campo/page.tsx` têm outros `catch` silenciosos de leitura (presença, Realtime, endereço aproximado), intencionais e comentados.

### Como aplicar

1. SQL Editor: `224_numeracao_escolta.sql` (idempotente). Conferir com as 4 consultas do fim do arquivo (gerar_codigo_escolta com prosecdef true; criar_escolta false; contador com o ano corrente no maior número gravado; anon sem EXECUTE).
2. Deploy do código (merge da branch). A ordem importa pouco: sem a 224 a tela usa o caminho antigo; mas o erro só some com a 224 aplicada.
3. Homologação: `database/testes/07_numeracao_escolta.sql` (só PASSOU e BLOQUEADO CORRETAMENTE) e `database/testes/07_numeracao_escolta_concorrencia.mjs` (duas sessões).
4. Reversão: `224_numeracao_escolta_reverter.sql` (volta a 195; o contador fica, explicado no arquivo) e git revert.

### Como foi verificado

Homologação local (Supabase da VPS, 127.0.0.1:54322, com a 221, a 222 e a 223 aplicadas antes): `07_numeracao_escolta.sql` 20/20 (estrutura e privilégios, gestor com a maior excluída, INSERT direto também corrigido, supervisor com a maior arquivada, tudo ou nada com falha na segunda viatura, validações, operador e central recusados, criação desfeita sem consumir número); com a reversão aplicada o mesmo teste falha (prova de que cobre a causa) e a 224 reaplicada duas vezes (idempotente) volta a passar. `07_numeracao_escolta_concorrencia.mjs` 6/6 (segunda criação espera a trava, números diferentes e seguidos, número devolvido na criação desfeita, colisão real com código gravado por outra transação tratada pela nova tentativa, limpeza). E2E com o app desta branch (build de produção, porta local) e Chromium: gestor cria com a maior ESC excluída, duplo clique gera uma escolta só, viatura e comandante gravados juntos, mensagem real do banco na recusa, nada pela metade, botão volta a ficar disponível. `node --test tests/*.test.ts` 115/115 (11 novos em `tests/criar-escolta.test.ts`); tsc 0 erros; lint 0 erros e 25 avisos (os mesmos da master); `npm run build` ok. Nada aplicado em produção.

## 2026-11-12 - Concorrência na mesma escolta (conflito claro, tempo real, presença e duplicada)

Branch `feat/concorrencia`, sobre a master `d42a35f` (já com a 222). Pedido de Peçanha em 12/11/2026: gestão, central, supervisor e operador mexem na mesma escolta ao mesmo tempo; a tela precisa dizer quem alterou, se atualizar sozinha, mostrar quem mais está olhando e avisar escolta lançada duas vezes. Migration `223_concorrencia.sql` (e `_reverter`) criada e **não aplicada**. Depois da 222. Só leitura e configuração: nenhuma RPC existente mudou de corpo e nenhuma política RLS mudou.

### O que mudou

1. **(a) Mensagem clara de conflito.** Onde a ação era recusada porque outra pessoa alterou a escolta antes (ERRO_SEM_TRANSICAO da `registrar_etapa_escolta`, "outra tela" da reconferência, "mudou desde a prévia" de voltar e zerar, "mudaram desde a conferência" do lançamento retroativo, "já está cancelada/arquivada"), a tela agora diz, por exemplo: "Esta escolta foi alterada por Fulano (Gestor) às 14h32: etapa avançada para Trânsito p/ Destino. Nenhum registro seu foi gravado. A tela foi atualizada; confira e tente de novo." Horário de Brasília ("às 14h32" no mesmo dia, "em 11/11 às 14h32" em outro). Quando quem alterou foi o próprio usuário em outra aba: "por você, em outra tela ou aparelho". Sem informação: texto genérico seguro. Telas: detalhe (avançar etapa, pontos de etapa, reconferência, cancelar, reagendar, finalizar e conflito da fila do aparelho), Campo (reconferência e transição recusada), Ações da gestão (voltar, zerar, concluir, arquivar, recuperar) e lançamento retroativo. ERRO_SEM_TRANSICAO com o status do servidor igual ao da tela não é concorrência (regra do banco): fica o texto de antes.
   - **Fonte da última alteração:** RPC nova `ultima_alteracao_escolta(p_escolta_id)` (223), SECURITY DEFINER, só leitura: a mais recente entre `logs_auditoria` (ações da gestão e do mural) e `escolta_status_historico` (toda mudança de status), pelo horário do servidor (`registrado_em` da 222 quando houver); empate da mesma transação fica com a auditoria. `escoltas.atualizado_por` não é usada (não é preenchida de forma confiável). Recorte de leitura igual ao de `escoltas_select` sem a exceção do mural (gestão, supervisão, central ou efetivo; arquivada só administrador e gestor; excluída ninguém); fora disso devolve NULL. Índice `logs_auditoria (registro_id, data_hora DESC)`.
   - **Antes da 223:** a tela lê a última linha do histórico direto (com o nome do autor se a RLS de `usuarios` deixar), e sem isso usa o texto genérico.
   - As RPCs de conflito **não** foram alteradas para mandar quem/quando no DETAIL: seria recriar o corpo de `registrar_etapa_escolta`, `executar_reset` e `lancar_escolta_retroativa` por um texto que a leitura logo depois da recusa já entrega.
2. **(c) Tempo real na página de detalhe.** A assinatura que já existia (escolta e pontos das viaturas) foi estendida com `escolta_status_historico` (`escolta_id=eq.<id>`, em canal à parte para não derrubar a assinatura antiga antes da 223). Os eventos são agrupados (600 ms depois do último, no máximo 3 s numa rajada). Gravação desta aba em andamento: ignora (ela relê ao terminar). Janela de ação, diálogo da gestão ou assistente de partida em uso: não relê por baixo; mostra "Esta escolta foi atualizada por X às HHhMM: o quê. Os dados na tela ainda são os de antes." com "Atualizar agora", e relê sozinha quando a janela fecha. Sem nada aberto: relê em silêncio e, se quem alterou foi outra pessoa nos últimos 5 minutos, mostra o aviso informativo. Assinaturas limpas no unmount. A 223 põe `escoltas`, `escolta_status_historico` e `pontos_controle` na publicação `supabase_realtime` se ainda não estiverem; as políticas de SELECT dessas tabelas já entregam só a gestão, supervisão, central e efetivo; nada foi afrouxado.
3. **(d) Barra de presença.** Na página de detalhe, "Também com esta escolta aberta:" com avatar de iniciais, nome e perfil de quem mais está com a escolta aberta, e a marca "editando" para quem está com uma janela de ação aberta. Supabase Realtime Presence no canal `escolta:<id>` (sem migration); abas do mesmo usuário viram uma; o próprio usuário não aparece; sai do canal no unmount, ao esconder a aba e ao fechar, e volta ao ficar visível (`components/escolta/presenca-escolta.tsx`).
4. **(e) Alerta de escolta duplicada.** Na revisão final da criação (`/dashboard/escoltas/nova`, passo 3, não na edição), aviso "Já existe escolta parecida" com código (link em nova aba), status, horário de Brasília, rota e o motivo, e o botão "Desistir e voltar à lista". **Só aviso:** o botão de criar continua liberado. Critério (`lib/duplicidade-escolta.ts`): mesmo cliente, mesmo dia previsto em Brasília e mesma rota (origem e destino: endereço igual depois de normalizar acento, caixa, pontuação e espaços, ou coordenadas a até 300 m); ou mesma viatura no mesmo dia, de qualquer cliente (motivo mais fraco). Canceladas e arquivadas fora; excluídas a RLS não devolve. Rota invertida (a volta) não conta. Consulta direta com a RLS de quem cria, sem migration.
5. Lógica pura em `lib/concorrencia.ts` (reconhecer o conflito, montar a mensagem, fuso de Brasília, decidir reler ou avisar, agrupador, presença) e `lib/duplicidade-escolta.ts`; testes em `tests/concorrencia.test.ts` (22) e `tests/duplicidade-escolta.test.ts` (10). Teste SQL `database/testes/06_concorrencia.sql` e conferência `database/testes/06_concorrencia_conferencia.sql`.

### Como aplicar

1. Deploy do código (funciona sem a 223: mensagem pelo histórico ou genérica, presença e duplicada já valem; o tempo real do histórico só chega depois da 223 se a tabela ainda não estiver na publicação).
2. SQL Editor: `223_concorrencia.sql`. Conferir com `database/testes/06_concorrencia_conferencia.sql` (tudo true; `realtime` depende de a publicação existir).
3. Homologação: `database/testes/06_concorrencia.sql` (só PASSOU e BLOQUEADO CORRETAMENTE).
4. Reversão: `223_concorrencia_reverter.sql` (pode ser antes ou depois do git revert; a publicação do Realtime fica, explicado no arquivo).

### Como foi verificado

node --test 104/104 (72 anteriores e 32 novos); tsc 0 erros; lint 0 erros e 25 avisos (os mesmos da master; nenhum nos arquivos novos ou nas linhas alteradas). Build não rodado (fica com Peçanha, com as variáveis de ambiente). A SQL da 223 não foi executada (sem servidor Postgres neste ambiente e sem acesso ao banco, por regra): revisada contra os corpos da 207, 213, 218, 219, 221 e 222. Realtime e Presence não foram testados com o Supabase de verdade.

## 2026-11-12 - Lançamento retroativo de escolta (gestor e administrador)

Branch `feat/lancamento-retroativo`, sobre a master `07aac1b`. Pedido de Peçanha em 12/11/2026: a escolta aconteceu, mas não foi registrada na hora (sem sinal, celular sem bateria, esquecimento); a gestão lança depois, com os horários reais, sem falsificar nada e com a marca de retroativo. Migration `222_lancamento_retroativo.sql` (e `_reverter`) criada e **não aplicada**. Depende da 221.

### O que mudou

1. **RPC própria** `lancar_escolta_retroativa(p_escolta_id, p_etapas, p_motivo, p_previa, p_resumo)`, SECURITY DEFINER, só gestor e administrador (`lote_interno.exigir_gestao(false)`), motivo de 10 a 1000 caracteres. Não chama nem altera `concluir_escolta_antecipada`. Prévia (`p_previa = true`) e confirmação com o resumo da prévia (versão, status, último registro e hash das etapas), como em `voltar_etapa_escolta`.
2. **Validações no servidor.** Partida de Agendada até Na Base (nunca rascunho, finalizada, cancelada, arquivada ou excluída); sem emergência aberta; etapas na ordem de `lote_interno.sequencia_status()`, sem pular nem repetir, **sempre até Finalizada**; horários com fuso explícito, estritamente crescentes, no máximo 5 minutos no futuro, no máximo 30 dias atrás e depois do último registro de campo válido (o planejamento, histórico de rascunho e agendada, não conta).
3. **Dois horários.** Coluna nova `registrado_em` (now() do servidor, forçado por trigger) em `escolta_status_historico`, `pontos_controle` e `fotos`; o horário operacional fica em `data_hora` e `data_hora_captura`. Linhas antigas ficam com `registrado_em` nulo (não se inventa horário de registro). Também `retroativo` e `motivo_retroativo` nas três tabelas e `lancamento_retroativo`, `retroativo_por`, `retroativo_em`, `retroativo_motivo` em `escoltas`. As colunas só mudam pela RPC (trava `tr_travar_colunas_retroativo`, dupla guarda da 213).
4. **Sem GPS falso.** Ponto retroativo sem latitude e longitude (CHECK `pontos_retroativo_sem_gps`); foto da galeria (input sem `capture`, sem carimbo, sem GPS do aparelho) com `origem = 'galeria'` e `origem_localizacao = 'nenhuma'` (CHECK `fotos_galeria_sem_gps_do_aparelho`). EXIF não é lido nesta versão. Foto obrigatória ao vivo e ausente: aceita, com aviso na prévia, "sem foto" no histórico e `sem_foto` no JSON do ponto.
5. **data_finalizacao = horário da última etapa** (Finalizada), não now(). Não existe coluna `data_inicio`: o início fica no histórico e no ponto de Saída da Base, com o horário informado.
6. **Um único aviso.** `_enfileirar_aviso` e `lote_interno.notificar` ficam em silêncio com a variável `escolta.lancamento_retroativo` ligada (só a RPC liga); no fim, um resumo pela `lote_interno.avisar_acao_gestao` (central de avisos da supervisão e da equipe e chat central do Telegram): código, "Lançamento retroativo", etapas com horário de Brasília, fotos, quem lançou e quando, motivo. Auditoria `LANCAMENTO_RETROATIVO` com antes e depois. Pedidos de substituição pendentes são invalidados.
7. **Tela.** Item "Lançamento retroativo" em Ações da gestão (só gestor e administrador, de Agendada até Na Base), diálogo com as etapas que faltam (data e hora de Brasília convertidas para ISO com o fuso certo, observação, fotos da galeria), motivo com contador, Conferir e Confirmar lançamento (`components/escolta/lancamento-retroativo.tsx`). Selo "Retroativo" no cabeçalho, na linha do tempo, no detalhe do evento e na impressão, com "Ocorrido em X · registrado em Y"; ponto sem GPS como "Sem localização (galeria)". A leitura das marcas é à parte e tolerante: sem a 222, a tela segue como antes.
8. Lógica pura em `lib/lancamento-retroativo.ts`, testes em `tests/lancamento-retroativo.test.ts`, teste SQL em `database/testes/05_lancamento_retroativo.sql` e conferência de uma linha em `database/testes/05_lancamento_retroativo_conferencia.sql`. Tipos em `types/index.ts` e `types/supabase.ts`.

### Como aplicar

1. Deploy do código (a tela funciona sem a 222; o item do menu mostra "depende da migration 222" se for usado antes).
2. SQL Editor: `222_lancamento_retroativo.sql`. Conferir com `database/testes/05_lancamento_retroativo_conferencia.sql` (tudo true).
3. Homologação: `database/testes/05_lancamento_retroativo.sql` (só PASSOU e BLOQUEADO CORRETAMENTE).
4. Reversão: git revert e deploy, depois `222_lancamento_retroativo_reverter.sql` (as colunas ficam, documentado no arquivo).

### Como foi verificado

node --test 72/72 (18 novos); tsc 0 erros; lint 0 erros e 25 avisos (os mesmos da master, nenhum nos arquivos novos); build: "Compiled successfully" (tipos e lint do build ok), mas a geração das páginas estáticas parou em `/auth/login` por falta de `NEXT_PUBLIC_SUPABASE_URL` e da chave neste ambiente (sem `.env.local`); não foi repetido com valores fictícios. A SQL da 222 não foi executada (sem Postgres neste ambiente e sem acesso ao banco, por regra): revisada contra os corpos da 202, 211, 213, 214, 218, 219 e 221.

## 2026-11-12 - Controle total da gestão (gestor e administrador)

Branch `feat/gestao-controle-total`, sobre a master `fa3ea0b`. Pedido de Peçanha em 12/11/2026: gestor e administrador com controle total de todas as escoltas, em todos os estados; supervisor, central e operador sem mudança. Migration `221_controle_total_gestao.sql` (e `_reverter`) criada e **não aplicada**.

### O que mudou

1. **Cancelar em qualquer estado.** Antes de finalizada: como sempre (supervisor, gestor e administrador; não depende da 221). Finalizada: só gestor e administrador, pela RPC `cancelar_escolta_gestao` (221). Arquivada: recuperar antes, ou excluir. Regra da tela em `lib/controle-total.ts` (`modoCancelamento`).
2. **Excluir (exclusão lógica).** RPC `excluir_escolta` (221): motivo obrigatório, auditoria `EXCLUIR_ESCOLTA`, aviso à supervisão; escolta em andamento é cancelada na mesma transação; sempre arquivada junto (CHECK), então todos os filtros de arquivada já existentes valem; RLS esconde a excluída de todos os perfis. Nada é apagado. Tela: duas etapas (aviso + motivo + "entendi"; depois digitar o código). Lista e desfazer em `/dashboard/escoltas/excluidas` (RPCs `listar_escoltas_excluidas` e `restaurar_escolta_excluida`).
3. **Arquivadas para o gestor.** `PODE_VER_ARQUIVADAS` com gestor; RLS `escoltas_arquivada_so_admin` e `recuperar_escolta` aceitam gestor na 221.
4. **Abrir no Campo** no detalhe para gestor e administrador (escolta do pré-início à base).
5. Testes `tests/controle-total.test.ts` (node --test).

### Como foi verificado

node --test 16/16; tsc 0 erros; lint 0 erros e 25 avisos (os mesmos da master); build sem erro. A SQL da 221 não foi executada (sem servidor Postgres neste ambiente e sem acesso ao banco, por regra): revisada contra os corpos da 214 e da 218.

## 2026-11-07 - Onda O (experiência): correções do teste de uso de 07/11

Branch `melhoria/2026-11-onda-o-experiencia`, sobre a master `90d37ad` (onda M publicada). Fonte: teste de uso de 07/11 pelo navegador (nota "2026-11-07 Registro - Diagnostico de uso Escolta Armada" no cofre). Executada pelo Claude Code da VPS pelo comando de 07/11/2026, 13h, com revisão cruzada do Codex. Sem migration e sem nada no banco de produção.

### O que mudou

1. **A1, gravar sem parecer travado.** Faixa de andamento (`components/ui/faixa-andamento.tsx`) com o passo real: Lendo o GPS, Guardando no aparelho, Enviando foto k de n, Gravando no sistema, Atualizando a tela. Fotos em paralelo de no máximo 3 (fila do aparelho, caminho direto, pré-início e finalização; `emParalelo` em `lib/offline/envio.ts`). A tela espera só o próprio registro (`aoConcluirRegistro`), não o resto da fila nem o Telegram, por até 15 s; depois libera como guardado no aparelho. Finalização grava as respostas do checklist de entrega num insert só e não finaliza se ele falhar.
2. **A2, GPS sem travar.** Leitor contínuo em `lib/gps.ts` (watchPosition, leitura de até 60 s, Confirmar livre em até 3 s com a melhor leitura, leitura melhor troca o ponto; endereço depois). Liga na primeira janela de campo ou no assistente de partida (detalhe) e com escolta em andamento (Campo).
3. **A3, janela sem pulo.** `QuadroLocalizacao` com altura fixa de 72 px nas janelas de etapa, saída e chegada, check-in e parada.
4. **A4, Checklist pendente.** Regra única `mostrarChecklistPendente` em `lib/fluxo-escolta.ts`: nunca em finalizada ou cancelada; depois do início, só sem checklist de materiais e de viatura.
5. **A5, busca de endereço.** Locais salvos que combinam com o texto aparecem antes da Mapbox (no máximo 3, aguardando conferência marcados). A medição v5, v6 e Search Box não foi feita (docs/12, 7.1); fica a v5.
6. **A6, PDF** em aba nova que imprime sozinha (`?imprimir=1`); iframe só se a aba for bloqueada.
7. **M1 a M10.** Mensagens do detalhe coerentes (designação só sem comandante, "Agendada para dd/mm hh:mm", Voltar ao Painel Guiado só para o operador ou vindo do Painel); nomes Check-in, Registrar parada e Avisos (rótulo antigo lido como Check-in); Iniciar retorno em um toque no detalhe (duas transições pelas gravações de sempre); observação do Passo 2 preenchida; comandante automático com um vigilante; diária do cadastro na edição; miniaturas de até 160 px que ampliam; Indicadores com regra única escrita na tela e consultas em uma onda; erro junto do botão com rolagem até o campo; menu em seções recolhíveis.
8. **B1 a B3.** Aba Financeiro sem emoji; Recuperar com a mesma janela do Arquivar; ocorrência pela gestão na aba Ocorrências.
9. **Revisão cruzada (Codex):** 1 alto e 2 médios, corrigidos (segunda espera no retorno, viatura arbitrária na ocorrência da gestão, finalização com checklist de entrega falho).

### Como foi verificado

1. type-check 0 erros; lint 0 erros e 25 avisos (os mesmos da master); build sem erro.
2. Homologação (Supabase local, 127.0.0.1:3100): `e2e/o_experiencia.js` com um caso por item (A1, A2, A3, A4, A5 com Mapbox falsa, A6, M1, M3, M5, M6, M9) e `o_gps.test.mjs`; suíte completa da homologação (jornadas por perfil, ondas A a M, L1 a L9). As janelas "bloco 1 com a master 2b3fff9" saíram da suíte: a produção já está na 90d37ad e a onda O não tem migration.
3. Medição lado a lado (`e2e/o_medir.js`, master 90d37ad na 3101 e branch na 3100, GPS simulado de 12 s e rede de 1,5 Mbps de subida).

### Medição antes e depois

| Medida | Master 90d37ad | Onda O |
|---|---|---|
| Confirmar e iniciar escolta (7 fotos) | 23,4 s, parado em "Iniciando..." | 9,7 s, maior trecho sem texto novo 3,3 s |
| Etapa (abrir, foto, confirmar) | 16,7 a 18,2 s | 5,6 a 7,0 s |
| No destino até Retornando | 2 etapas, 33,6 s | 1 toque, 7,8 s |
| Finalizar operação | 21,2 s | 6,7 s |
| Deslocamento do Confirmar quando o GPS chega | 8 px | 0 px |
| Painel (homologação) | 1,5 s, 20 consultas | 1,5 s, 20 consultas |
| Indicadores (homologação) | 1,5 s, 26 consultas em 4 ondas | 1,3 s, 25 consultas em 2 ondas |

O banco da homologação é pequeno: o ganho do Painel e dos Indicadores em produção (5 s e 9 s no teste) precisa ser medido depois da publicação (docs/12, 7.3).

---

## 2026-11-06 - Onda M (leveza): fotos leves, login do operador, sugestões de texto e endereço depois do envio

Branch `melhoria/2026-11-onda-m-leveza`, sobre a onda L (`2bc7724`). Não vai para a `master` sem o Peçanha (roteiro em `/opt/operacao/escolta-1106/ENTREGA/ROTEIRO-PARA-SUBIR.md` e no cofre). Executada pelo Claude Code da VPS, com o Codex em paralelo (branch `melhoria/2026-11-onda-m-codex`, mesclada depois de revisada), pelo comando de 06/11/2026 do Peçanha.

### Decisões (06/11/2026, 21h17, em nome do Peçanha)

D1 pacote único (ondas A a L mais a M); D2 check-in periódico desligado; D3 escoltas antigas sem mexer (SQL opcional à parte); D4 locais salvos por supervisor ou acima, sem carga automática de coordenada; D5 Mapbox v5 com pino até uma medição mostrar ganho; D6 combustível só real; D7 fotos reduzidas, 1 a 3 por ponto; D8 login do operador mais simples e entrada direta no Painel Guiado; D9 sugestões por toque; D10 tarefas antigas do ClickUp absorvidas.

### O que mudou

1. **Fotos (D7).** `lib/carimbo-foto.ts` (Codex) reduz na mesma passagem do canvas: lado maior de 1600 px, JPEG 0,7, orientação EXIF, carimbo proporcional; falha continua declarada. Ligado em todos os caminhos: Campo e Painel Guiado (já usavam o carimbo), seletor de arquivo e vídeo ao vivo da tela de detalhe (`reduzirECarimbarImagem`), e a fila sem internet (guarda o arquivo já reduzido). `FOTOS_POR_PONTO` passou de 1 a 5 para 1 a 3. As 5 fotos da viatura no pré-início e na entrega continuam, reduzidas. A foto do painel do Passo 2 já era a do ponto de saída (onda H).
2. **`carimbo_aplicado` verdadeiro na tela de detalhe** (docs/12, 2.1): o CameraInput marca o arquivo que saiu do carimbo (`lib/foto-captura.ts`) e o upload grava o resultado real.
3. **Endereço depois do envio.** Migration `220_endereco_pos_envio` (bloco 1, compatível com a master): `preencher_endereco_ponto` grava uma única vez o endereço de ponto que chegou sem ele, só para o autor ou a gestão, só com o campo vazio. Rota `/api/pontos/endereco` (sessão e limite por usuário) faz a geocodificação reversa no servidor; o aparelho chama ao terminar a fila e no check-in em que a Mapbox não respondeu. `MAPBOX_TOKEN` e `MAPBOX_API_BASE` (só servidor) existem para a homologação usar uma Mapbox falsa.
4. **GPS impreciso** (`lib/gps.ts`): leitura pior que 100 m tenta de novo por até 10 s e fica a melhor; a precisão aparece ao operador.
5. **Login (D8).** Último usuário lembrado no aparelho (nunca a senha), campo sem maiúscula e sem correção, botão de ver a senha, mensagens claras e botões maiores (Codex). `/dashboard` manda o operador direto ao Campo (Painel Guiado), sem carregar o painel da gestão.
6. **Sugestões (D9).** `components/ui/sugestoes-texto.tsx` e as listas de `lib/textos-padrao.ts` (Codex), ligadas no wizard, parada, cancelamento, reagendamento e relatório final; categoria da ocorrência como prefixo que não conta como relato; categoria opcional da emergência, sem atrasar o CONFIRMAR.
7. **Revisão adversarial da onda L** (Codex): achados 4 (sem IndexedDB, fotos agora sobem antes do envelope) e 6 (URLs de foto liberadas) corrigidos; 1 (baixo, não alcançável pela API), 2, 3 e 5 em docs/12, seção 6.
8. **Redundâncias conferidas:** Telegram e avisos saem por reserva no banco (uma mensagem por evento); histórico de status só pela RPC (209); Campo do operador lê só as escoltas do próprio efetivo.

### Como foi verificado

1. Código: type-check 0 erros; lint 0 erros e 25 avisos (base 26); build sem erro (homologação, 127.0.0.1:3100). Preview da Vercel de `30dc790`: success.
2. Banco: `220` em testar-migration.sh (aplicar, reaplicar, reverter com esquema idêntico, aplicar); `04_lote_2026_10_m.sql` 15/15. Banco recriado do zero na ordem dos blocos (220 no fim do bloco 1): 01 e 02 corretos, 04 de a a m com 394 PASSOU ou BLOQUEADO CORRETAMENTE e 0 FALHOU. PACOTE aplicado pelos três arquivos do roteiro (consulta prévia, bloco 1, bloco 2) num banco zerado, sem erro, conferências no valor esperado.
3. Funcional (suíte fase4-e2e.sh completa, mais `m_fotos_endereco` e `m_login_sugestoes`): jornadas pelo Painel e pela tela de detalhe finalizadas (14 pontos, 9 históricos, 0 erros de página); L1 a L9 passaram (L5 ajustado para 3 fotos por check-in). Novos: foto de 12 MP reduzida a cerca de 200 KB, 1600 x 1200, com carimbo legível; ponto recusa a 4ª foto; fila sem rede com 40 fotos reduzidas sobe uma vez (14 registros, 40 objetos); endereço preenchido depois do envio nos 14 pontos, uma geocodificação por ponto, rota sem sessão recusada (401); campo de usuário sem maiúscula e sem correção, usuário lembrado, senha nunca guardada, operador direto no Campo, 1 toque para entrar e 3 do Painel ao primeiro registro; categoria da ocorrência não libera o registro sem relato; sugestão do cancelamento entra por toque, sozinha não cancela e o texto editado é o gravado. Três suítes repetidas isoladas depois de ajustar premissas dos testes (não do código): primeiro login frio depois do reset, h_wizard (comparava o tamanho do arquivo antes do carimbo) e seletores do m_login_sugestoes.
4. Revisões: adversarial da onda L (Codex) e cruzada da onda M (Codex, 1 grave, 6 médios, 1 menor): corrigidos o grave e 5 médios e o menor; pendências em docs/12, seção 6.

### Medição antes e depois

| Medida | Onda L (antes) | Onda M (depois) |
|---|---|---|
| Foto de 12 MP (4000 x 3000) depois do carimbo | 4.849 KB, 4000 x 3000 | cerca de 200 KB, 1600 x 1200 |
| Maior foto no bucket com 40 fotos na fila | 3 a 5 MB | 210 KB |
| First Load JS /dashboard | 176 kB | 176 kB |
| First Load JS /dashboard/campo | 207 kB | 210 kB |
| First Load JS /dashboard/escoltas/[id] | 220 kB | 223 kB |
| Toques do Painel Guiado ao primeiro registro | (não medido) | 3 (mais 1 para entrar, com o usuário lembrado) |

O pacote de JavaScript das telas cresceu 3 kB (sugestões e GPS); a leveza da onda M está nas fotos, que eram o gargalo da fila sem internet.

---

## 2026-09-29 - Modo Guiado do operador (Painel Operacional Guiado), primeira entrega

Branch `modo-guiado-operador`. Não vai para `master` sem aprovação de Pecanha.

### O pedido

Operadores com pouca familiaridade com celular precisavam de uma tela que mostrasse só o que exige ação: qual escolta, em que etapa, o que fazer agora, qual botão, o que está pendente, se o registro deu certo e qual o próximo passo. Sem destruir o fluxo atual: uma camada sobre ele.

### Decisões de Pecanha em 29/09

1. **Caminho 1** na primeira entrega: o modo guiado não cria gravação nova. Unificar os escritores de cada etapa (Caminho 2) fica para depois da validação com operadores reais.
2. **Vínculo com a escolta é o critério** das ações operacionais (pré-início, fotos, KM, check-in, parada, chegadas, ocorrência, emergência, finalização), qualquer que seja o perfil. Criar, editar, cancelar, reagendar e alterar periodicidade continuam por perfil.
3. **Várias viaturas**: qualquer participante registra por qualquer viatura da mesma escolta. Seletor obrigatório, que sugere a viatura do usuário e permite trocar.
4. **Etapa 7** se chama "Saída do Destino". As nove: Escolta Agendada, Pré-início da Escolta, Deslocamento para a Origem, Na Origem, Deslocamento para o Destino, No Destino, Saída do Destino, Retorno à Base, Chegada na Base.
5. **Chave do Modo Guiado, opção B**: nasce ligada e o próprio usuário desliga. A trava por supervisor (opção A) exige migration, porque o usuário consegue gravar a própria linha de `usuarios`; fica preparada no código, sem gravação.
6. **Check-in dentro do modo guiado**, e o alerta de atraso leva à ação.

### O que mudou

**Novos**
- `lib/proximo-passo-operador.ts`: nome, instrução e lugar de execução de cada etapa. Não é máquina de estados nova: ordem, transição e tipo de ponto vêm de `lib/fluxo-escolta.ts`, e o arquivo falha no carregamento se o número de nomes divergir de `JORNADA_ETAPAS`.
- `lib/acesso-escolta.ts`: `podeOperarEscolta(perfil, vinculado)` e `viaturaSugerida`.
- `lib/checkin.ts`: regra única de atraso e gravação única do check-in. Antes eram duas regras divergentes: o alerta global contava qualquer PARADA como check-in e ignorava a escolta sem nenhum; a tela de detalhe media só `reporte_periodico`, a partir da data prevista. Referência agora: último check-in, senão o primeiro ponto da escolta (saída da base), senão a data prevista.
- `hooks/useModoGuiado.tsx`: Context no layout, preferência por usuário no aparelho.
- `components/campo-guiado/painel-guiado.tsx`: o painel. Não grava nada; recebe as funções da tela de Campo por props.
- `database/testes/03_fase0_modo_guiado.sql`: leitura das policies, triggers e funções que decidem se um participante grava por outra viatura. Só leitura.

**Tela de Campo** (`app/dashboard/campo/page.tsx`)
- Vínculo primeiro, para qualquer perfil. Antes o ramo era escolhido pelo perfil, e um supervisor escalado nunca era tratado como membro da equipe.
- **Correção de comboio**: as viaturas passam a ser carregadas também para quem não é gestão. Antes o ramo do operador não preenchia `viaturas`, a regra "a etapa só avança quando todas as viaturas registrarem" era pulada, e o primeiro operador avançava a etapa do comboio inteiro, deixando a outra viatura sem ponto.
- Guarda nova: a mesma viatura não registra a mesma etapa duas vezes. Com qualquer participante podendo registrar por qualquer viatura, dois aparelhos podem mirar a mesma viatura, e o segundo ponto seria permanente (`pontos_controle` não tem DELETE).
- Escoltas agendadas do efetivo em estado próprio, nunca em `escoltaAtiva`: o `PROXIMO_STATUS` local tem `agendada -> em_pre_inicio` e o painel antigo passaria a oferecer esse avanço sem o wizard.
- Com várias escoltas ativas, a que está na rua vem primeiro.
- Atualização sem recarregar: tempo real em `escoltas` e `pontos_controle`, volta do app para a frente e relógio de 60 s. A escolta aberta passa a ser trocada pela versão nova do banco.
- Resultado do registro: no modo guiado, a tela de confirmação só aparece depois que o banco devolveu sucesso; o erro continua no aviso.
- Check-in pelo painel: foto carimbada do Campo, GPS obrigatório, gravação por `lib/checkin.ts`.

**Tela de detalhe** (só o necessário, sem decompor o arquivo)
- Painel de Ações e botão genérico de avanço só para quem pode operar a escolta (vínculo ou gestão).
- "Alterar" periodicidade só para gestão (`PODE_ALTERAR_PERIODICIDADE`). `salvarPeriodicidade` passou a ler o retorno.
- Check-in pela `lib/checkin.ts`, com seletor de viatura. Antes ia sempre para `viaturas[0]`.
- **KM rastreável**: o KM de saída e o de chegada vão também no JSON do ponto de controle da etapa, que já guarda autor, horário, etapa, viatura e foto. A coluna da viatura continua sendo a fonte dos relatórios; é gravada depois do ponto e do status, com checagem de linhas afetadas, e falha vira aviso em vez de erro que levaria a repetir a etapa. No wizard o KM vinha antes de tudo e sem conferência.
- Aberturas de diálogo viraram funções nomeadas (`abrirParada`, `abrirChegadaBase`, `abrirFinalizacao`, `abrirAvancoGenerico`) para o link `?acao=` abrir o mesmo diálogo, com o mesmo reset de estado. O link só abre se a escolta estiver na etapa esperada e quem abriu puder operar; a URL é limpa na hora, para um refresh não reabrir.
- Com `?volta=campo`, concluído o registro (mudança de etapa, exceto a entrada no pré-início, ou parada/check-in novo) a tela volta sozinha ao Painel Guiado. Botão "Voltar ao Painel Guiado" no topo.
- Histórico da finalização dizia "Relatório gerado pelo supervisor" mesmo quando outro participante finalizava. Agora registra quem finalizou.

**Outros**
- `app/dashboard/layout.tsx`: Campo no menu para todos os perfis; barra inferior do operador no modo guiado com três itens (Painel, Escoltas, Avisos). `useAuth` chamado uma vez só.
- `components/checkin-alert-provider.tsx`: regra de `lib/checkin.ts` e botão "Registrar Check-in".
- `lib/permissions.ts`: `PODE_FINALIZAR_ESCOLTA` removida (nunca importada; a finalização nunca teve trava de perfil) e `PODE_ALTERAR_PERIODICIDADE` criada.
- `lib/pontos-controle.ts`: campo `km` no JSON, lido de forma tolerante.

### Revisão adversarial do código, 12 achados, todos tratados

1. **Fotos na etapa ou escolta errada**: com a tela se atualizando sozinha, um registro aberto podia ver a etapa mudar (outro participante registrou antes) e gravar as fotos na etapa seguinte, ou trocar de escolta. Trava nova: se a escolta ou a etapa mudar com o registro aberto, ele fecha, descarta as fotos e avisa. A mudança causada pela própria gravação não dispara a trava.
2. **Botão do alerta sem efeito dentro do Campo**: navegar para a mesma rota não remonta a página. O pedido agora vai por evento quando o usuário já está no Campo.
3. **Etapa travada**: se o ponto foi gravado e o status falhou, a guarda de viatura repetida impedia a nova tentativa. Com todas as viaturas já registradas, o avanço conclui sem novo ponto e sem foto.
4. **Check-in da escolta errada**: o pedido só abre se a escolta pedida estiver entre as que o usuário pode operar e na rua; senão, avisa.
5. **Telegram**: o envio ao Telegram continua pela regra antiga (qualquer PARADA zera o prazo; escolta sem nenhuma não notifica). A regra nova vale para o aviso na tela. Mudar o envio fica para decisão de Pecanha. Limite antigo registrado: cada navegador aberto envia o próprio aviso.
6. **Gestão**: o botão do alerta leva o operador no Modo Guiado ao check-in do painel; os demais perfis vão ao diálogo da tela de detalhe. "Voltar ao Painel Guiado" no detalhe só para quem está na escolta ou veio do painel.
7. **Link perdido**: o detalhe espera o usuário carregar antes de consumir `?acao=`.
8. **Retorno cedo**: a volta automática considera a ação pedida; um check-in no meio da chegada na base não devolve antes da hora.
9. **Chegada na base sem KM na tela completa**: `retornando` saiu do avanço local do Campo; a tela completa ganhou o botão que abre o diálogo com KM, e o aviso de `na_base` ganhou o botão Finalizar Escolta.
10. Check-in do Campo confere se a escolta está na rua.
11. Caminho antigo de saída da base (`handleStartBase`, sem chamador hoje) também leva o KM ao ponto.
12. Recarga sem piscar a tela no caminho "faltam viaturas".

### Verificação

- `tsc --noEmit` sem erro; `next lint` sem aviso novo; `next build` compila (com variáveis públicas fictícias, porque a VPS não tem as do Supabase).
- Capturas do painel em 390 px de largura (tela inicial com check-in atrasado, registro de etapa com duas viaturas, confirmação, escolta agendada), por página temporária com dados fictícios, apagada antes do commit.
- **Não testado com banco real.** O conector do Supabase não alcança o projeto, e a leitura de credenciais pela VPS não foi autorizada. Pendente: migration 193, o SQL de leitura `03_fase0_modo_guiado.sql`, e o teste com credencial real de operador num comboio de duas viaturas.

### Fase 0 no banco, 29/09

Pecanha aplicou a migration 193 e rodou as leituras no SQL Editor. Correção antes: a subconsulta de reparo da 193 abortava o script inteiro quando dois vigilantes livres tinham o mesmo CPF; ganhou `limit 1`, e o `n = 1` já descartava o caso ambíguo.

Resultado da leitura: `escolta_veiculos` (ALL) e `escoltas` (UPDATE) usam `sou_do_efetivo`, a escolta inteira. `pontos_controle` INSERT (`pontos_insert`) usa `sou_do_efetivo_veiculo`, só a própria viatura. Consequência que já existia em produção: numa escolta com duas viaturas, a tela de detalhe grava os pontos das duas num insert só, e para o operador a linha da outra viatura era recusada, derrubando o lote; só a gestão conseguia registrar.

**Migration 194** (`194_ponto_por_qualquer_viatura.sql`), aditiva: `pontos_insert_mesma_escolta` (grava em qualquer viatura de escolta em que o usuário está no efetivo, só com `lancado_por` igual a ele) e `pontos_select_mesma_escolta` (lê os pontos das outras viaturas da mesma escolta; sem isso a conferência "todas as viaturas registraram" nunca fecharia para o operador). Testada num Postgres 17 local com dados sintéticos: antes, outra viatura e lote de duas recusados; depois, os dois passam, e viatura de outra escolta e registro no nome de outra pessoa continuam recusados. **Aplicada por Pecanha no SQL Editor em 29/09**; a conferência listou as cinco policies esperadas.

### Riscos conhecidos

1. Falta o teste com credencial real de operador num comboio de duas viaturas.
2. Wizard de partida, checklist de entrega e parada ainda gravam só na primeira viatura (Caminho 2).
3. Sem internet o registro não acontece, como antes.

---

## 2026-09-21 - Operador sem vínculo de vigilante: reparo e trava (migration 193)

### O problema relatado por Pecanha

Operadores recém-cadastrados não conseguiam colocar foto, fazer checklist nem seguir o fluxo operacional. Diagnóstico: causa única no elo `vigilantes.usuario_id`. Toda a RLS de campo caminha `escolta_efetivo -> vigilantes.usuario_id -> usuarios.auth_user_id = auth.uid()` por `sou_do_efetivo()` e `sou_do_efetivo_veiculo()`. Com `usuario_id` nulo, essas funções devolvem falso e a RLS recusa foto, checklist, ponto e a mudança de status, inclusive a final. A tela de Campo aparece vazia porque ela resolve a escolta ativa pelo mesmo caminho.

É a mesma classe da regressão R2 (migration 152), que corrigiu `criar_usuario_por_login`. A prova está no backup pré-zeramento: o vigilante `BRUNO MOREIRA DE MENDONÇA` aparece como comandante de escolta com `usuario_id` nulo, enquanto existe o usuário operador `Bruno Moreira` com login.

### Descoberta que fecha o pedido de "até o fechamento"

O botão "Finalizar Escolta" da tela de detalhe não tem trava de perfil: aparece só pela condição `status === 'na_base'`, e o operador tem "Escoltas" no menu. `PODE_FINALIZAR_ESCOLTA` é código morto, não importado. Logo, consertado o elo, o operador faz o processo inteiro, do pré-início ao fechamento, sem mudança de código. Nada em `permissions.ts` precisou mudar.

### O que a migration 193 faz, tudo aditivo

1. **View `vw_operador_sem_vinculo`** com `security_invoker = on`, para operador órfão aparecer no lint.
2. **Trava A** (`trg_vincular_vigilante_a_usuario`, BEFORE em `vigilantes`): vigilante que nasce sem vínculo é ligado ao usuário operador de mesmo CPF. Cobre o caminho em que o vigilante nasce depois.
3. **Trava B** (`trg_garantir_vinculo_operador`, AFTER em `usuarios`): usuário que vira operador liga um vigilante livre de mesmo CPF, só quando há exatamente um. Cobre o caminho em que o login nasce depois.
4. **Reparo** dos operadores já cadastrados por CPF normalizado, só quando há um vigilante livre. Idempotente, não apaga, não recria, não toca lançamento.

As duas triggers tornam o vínculo garantido em qualquer caminho de cadastro, presente ou futuro, sem depender do corpo de `cadastrar_operador` nem de `criar_usuario_por_login`. Ambas nascem sob a regra de classe: `REVOKE EXECUTE ... FROM anon, PUBLIC` e `search_path` fixado. Só ligam `usuario_id` nulo com casamento único; nunca sobrescrevem, nunca criam vigilante, nunca apagam.

Armadilha tratada: `usuarios.cpf` é cru e `vigilantes.cpf` é mascarado; o casamento normaliza os dígitos dos dois lados com `regexp_replace(cpf, '\D', '', 'g')`.

### Estado

O SQL está versionado em `database/migrations/193_vinculo_operador.sql`, pronto para colar no SQL Editor (o PostgREST não executa DDL, e o MCP do Supabase não alcança este projeto). **Ainda não aplicado**: depende de rodar no editor. O bloco 0 e o bloco 5 do arquivo mostram antes e depois na mesma execução. Falta validar com credencial real de operador ponta a ponta, incluindo o fechamento.

Opcional em aberto: levar o botão de finalizar para dentro da tela de Campo, hoje decisão pendente marcada em `campo/page.tsx`. É conveniência, não capacidade.

---

## 2026-09-10 - Checklist de materiais e preparação da limpeza de base

### O checklist do Passo 1 gravava um texto diferente do que a tela mostrava

A lista de itens do checklist de materiais existia em dois lugares, e dois dos três rótulos divergiam:

| Tela mostrava | `checklist_respostas` gravava |
|---|---|
| Rádios comunicadores (HT) **operacionais** | Rádios comunicadores (HT) **carregados** |
| Lanternas táticas **com baterias carregadas** | Lanternas táticas **e baterias sobressalentes** |

O operador assinava um texto e o documento guardava outro. Num checklist com valor de prova, isso é defeito, não detalhe.

Agora existe `ITENS_CHECKLIST_MATERIAL` no topo de `app/dashboard/escoltas/[id]/page.tsx`, no mesmo padrão de `ITENS_CHECKLIST_VIATURA`. A tela e o insert leem da mesma constante.

### Três itens novos, a pedido de Pecanha

Armamento, munição e equipamentos de suporte entraram no checklist. Passou de 3 para 6 itens. A contagem que vai ao Telegram já era derivada de `Object.keys(checkMateriais).length` e se ajustou sozinha.

### `obsMateriais` passou a vir preenchido, e o custo disso

**Reversão consciente de uma decisão anterior.** O campo estava em `CAMPOS_SEM_TEXTO_PADRAO`, com a justificativa de que sua única barreira era `if (!obsMateriais.trim())` e que preencher o valor anularia essa barreira.

Pecanha pediu que abrisse preenchido, pela mesma razão que levou o relatório final a vir pronto em 19/08: agilidade de quem está na base prestes a sair. Feito, com `TEXTO_PADRAO_MATERIAIS`.

**Consequência assumida, registrada no próprio `lib/textos-padrao.ts`:** o Passo 1 passou a ser confirmável sem uma linha digitada. **A foto obrigatória dos materiais é agora a única prova de que houve conferência.** Quem tornar a foto opcional transforma o passo inteiro em formalidade.

`npx tsc --noEmit` limpo.

### Zeramento total da base: executado

**O escopo mudou no meio.** O pedido inicial era manter o que Bruno Moreira criou. Depois de ver que ele havia criado uma escolta e nenhum cadastro, Pecanha decidiu zerar tudo: *"pode retirar tudo, deixando apenas os usuários, os logins e as senhas"*.

Executado em 10/09/2026. **355 linhas apagadas e os 72 arquivos do bucket `fotos`.** Bucket em zero, conferido por listagem recursiva da própria API depois da exclusão.

| Sobreviveu | Motivo |
|---|---|
| `usuarios`, 4 linhas | Pedido explícito |
| `usuarios_credenciais`, 1 linha | Pedido explícito. **Não estava no primeiro backup**, lacuna corrigida antes de executar |
| `auth.users` | Nunca foi tocada |
| As 9 tabelas `dom_*` | **Restrição, não escolha.** `usuarios.perfil_id` referencia `dom_perfis`: apagá-la derrubaria os usuários que deviam ficar e o próprio login. As demais são listas fixas que alimentam menu, tipos de ponto, calibres e tipos de foto |

Zeradas: `escoltas` e as 12 tabelas filhas, `clientes`, `veiculos`, `vigilantes`, `armamentos`, `fotos`, `checklists`, `checklist_respostas`, `checklist_modelos`, `checklist_modelo_itens`, `logs_auditoria`, `chat_mensagens`, `notificacoes`.

**Consequência a saber:** os 6 modelos de checklist e seus 35 itens saíram junto. O assistente de pré-início não depende deles, porque usa constantes no código, mas a tela de campo ficaria sem itens. Ver a reposição abaixo.

### Reposto um único modelo de checklist

Pecanha pediu para manter o modelo que estivesse em uso e, se nenhum estivesse, repor um só para a tela não ficar vazia.

**Nenhum estava em uso.** As 11 execuções em `checklists` gravaram `modelo_id` nulo, sem exceção, o que confere com o código: o assistente e a tela de campo inserem com `modelo_id: null`. O vínculo entre modelo e execução nunca existiu.

Reposto do backup, com os ids originais: **Checklist de Material Padrão**, tipo `material`, 8 itens.

Escolhido em vez do de Viatura porque a tela de campo é onde o checklist de material acontece, e porque 5 dos 11 itens do modelo de viatura são "Foto da frente", "Foto da traseira" e afins, já cobertos pelas 5 fotos obrigatórias do assistente.

### O checklist de campo ignorava modelo e tipo

`app/dashboard/campo/page.tsx` carregava `checklist_modelo_itens` filtrando só por `ativo`, sem modelo e sem tipo, com `limit(30)`. Com os 6 modelos que existiam, o operador via os 35 itens de todos eles embaralhados e cortados em 30, misturando conferência de viatura com a de material em qualquer etapa. Um modelo novo somava os itens dele à lista em vez de substituir.

A tela passou a carregar `checklist_modelos` com os itens embutidos e a escolher o modelo pelo tipo que a etapa pede, na maior versão. Três peças novas:

- `tipoChecklistDoStatus(status)`: a regra `em_pre_inicio -> viatura, resto -> material` existia duplicada, na seleção e no insert, e podia divergir. Agora é uma função só.
- `escolherModelo(modelos, tipo)`: maior versão, empate pelo mais recente.
- Um efeito que refaz a lista **apenas quando o id do modelo muda**. A dependência é o id, não o objeto: `escolherModelo` devolve referência nova a cada render, e depender dela apagaria as respostas que o operador acabou de marcar.

**`modelo_id` deixou de ser gravado como null.** Era null em todo insert, aqui e no wizard. A consequência apareceu na limpeza deste mesmo dia: não havia como saber qual modelo cada checklist usara, porque as 11 execuções existentes apontavam para nada.

### Consequência do filtro: faltava modelo de viatura

Encontrada testando a consulta nova contra o banco, não por leitura. `mostrarChecklist` é `['em_pre_inicio', 'na_base']`, então a tela alcança os **dois** tipos. Com apenas o modelo de material reposto, o "Checklist Pré-Saída" abriria vazio.

Reposto do backup **Checklist Viatura - Pré-Saída**, 6 itens, escolhido em vez do "Viatura Padrão" porque o nome corresponde ao rótulo que a tela exibe em `em_pre_inicio` e porque os 5 primeiros itens do Padrão são "Foto da frente", "Foto da traseira" e afins, já cobertos pelas 5 fotos obrigatórias do assistente.

Estado final: um modelo ativo por tipo, `material` com 8 itens e `viatura` com 6.

### A foto da não conformidade chegava ao banco sem GPS

`handleFotoChecklist` chamava `capturarFoto(f)`, que pede a coordenada ao aparelho, e **descartava o retorno**. Na gravação, `salvarChecklist` remontava a captura com `gps: null` e `new Date()`.

Efeito: a foto do item reprovado era a única da tela a chegar em `fotos` com `latitude`, `longitude` e `precisao_metros` nulos, e com o horário da gravação no lugar do horário da captura. Justamente a foto que existe para provar a não conformidade. O operador ainda via o pedido de GPS e o aviso de falha, porque `capturarFoto` rodava inteira: só o resultado ia fora.

O lint acusava havia tempo, como `'captura' is assigned a value but never used`. O aviso descrevia a causa e ninguém tinha lido o que ele significava.

`ChecklistItem` deixou de guardar `foto` e `fotoPreview` soltos e passou a guardar a `captura` inteira. Não há mais como remontar errado, porque não há mais remontagem.

Corrigido no mesmo caminho: o rótulo sobre a miniatura mostrava `new Date()`, o horário do render, que avançava a cada redesenho da tela e nunca correspondia à foto. Agora mostra o horário da captura e a coordenada, ou "sem GPS" quando não houve sinal.

`tsc` limpo, `next lint` sem nenhum aviso no arquivo, `next build` completo.

### O carimbo passou a existir de verdade no Campo

`fotos.carimbo_aplicado` mentia **nos dois sentidos**. O Campo gravava `true` em toda foto e não carimbava nenhuma: usa `<input type="file" capture="environment">`, a câmera nativa, que devolve o arquivo pronto sem passo de desenho. A tela de detalhe grava `false` mesmo quando carimba, no caminho de vídeo ao vivo. A coluna não servia para responder a única pergunta que justifica existir: esta imagem carrega a prova dentro dela.

Novo `lib/carimbo-foto.ts`. Desenha data, hora e coordenada nos pixels, e devolve junto se conseguiu. `capturarFoto` chama depois de obter o GPS, porque é a coordenada que o carimbo escreve. `uploadFoto` grava o valor real em vez de `true` fixo.

Três decisões que valem registro:

- **`imageOrientation: 'from-image'` no `createImageBitmap`.** Sem isso, foto tirada em pé no celular chega deitada no canvas e o carimbo sai girado junto.
- **Falha é declarada, nunca engolida.** Aparelho antigo com foto de 12 MP pode estourar a memória do canvas. Nesse caso a função devolve o arquivo original, o banco recebe `false` e o operador vê um aviso. Foto sem carimbo é aceitável; banco afirmando carimbo que não existe, não.
- **O preview aponta para o arquivo carimbado**, não para o original. A miniatura mostra a mesma imagem que o cliente vai receber.

`formatarCarimbo`, que já existia na tela, passou a delegar para `linhasDoCarimbo`. Enquanto eram duas formatações separadas, o texto da miniatura e o texto desenhado na imagem podiam divergir sem ninguém notar.

**O que o carimbo não promete:** não é assinatura. Quem tiver a imagem pode editar o texto. Ele evita confusão honesta, não fraude deliberada. Se um dia precisar valer contra adulteração, o caminho é hash no upload, não pixel. O metadado no banco continua sendo a fonte precisa; o carimbo serve para quando a imagem sai do sistema, no Telegram, num PDF ou impressa, onde o metadado não vai junto.

`tsc` limpo, `next lint` sem avisos, `next build` compilado.

### O cliente não tinha onde receber notificação

Quatro colunas de `clientes` só podiam ser preenchidas em `app/dashboard/clientes/page.tsx`, uma tela que **nenhum menu alcança**. A aba de Cadastros, que é a alcançável, não as oferecia:

| Coluna | Para que serve |
|---|---|
| `telegram_chat_id` | O grupo do cliente que recebe as notificações. Sem ele, o cliente não recebe nada |
| `valor_padrao_escolta` | Valor cobrado por escolta |
| `km_franquia` | Franquia de quilometragem do contrato |
| `valor_km_excedente` | Valor do km que passar da franquia |

Com a base zerada, o primeiro ato de quem operar é cadastrar cliente. Ia cadastrar sem o chat do Telegram e sem regra de cobrança, e a falha só apareceria na primeira escolta, quando o cliente não recebesse notificação nenhuma.

Os quatro campos foram para a aba de Cadastros, com os mesmos rótulos da tela órfã, para não criar vocabulário novo. `numOuNulo` garante que campo numérico vazio vire `null` e não `0`: zero é um valor, ausência não.

Não havia perda de dado antes disto, porque os dois handlers de edição montavam o formulário campo a campo e o `update` não tocava nas quatro colunas.

### As rotas órfãs não foram apagadas, e o motivo importa

O plano era apagar as quatro rotas sem menu, 1364 linhas. Antes de apagar, comparei campo a campo o que cada uma oferecia contra a aba que a substitui. **A de clientes não era redundante**: era o único lugar com as quatro colunas acima.

Fica registrado como método: rota sem menu não é sinônimo de rota sem função. As três restantes só podem ser apagadas depois da mesma conferência.

### Duas pendências que eu havia inventado

`docs/12` nasceu copiando os "Débitos conhecidos" de `docs/03 - Arquitetura Atual.md` **sem verificar contra o código**. Dois itens já estavam resolvidos havia semanas: as APIs exigem sessão por `lib/api-auth.ts`, e o `middleware.ts` tem matcher real e barra quem não está logado. O documento foi corrigido e ganhou um aviso no topo da seção.

### O projeto passou a ter ferramenta de backup

Os scripts do dia viviam numa pasta temporária de sessão e sumiriam com ela, inclusive o de backup, que hoje é **a única ferramenta de backup que funciona neste projeto**.

`database/ferramentas/` recebeu os dois de leitura, com README:

- `backup.mjs`, exporta as 34 tabelas para JSON, uma por arquivo, mais manifesto com contagem. Sai com erro se qualquer tabela falhar.
- `diagnostico.mjs`, inventário de autoria, escoltas, cadastros e volume.

Nenhum guarda chave: a credencial entra por variável de ambiente.

Os destrutivos, `zerar.mjs` e `repor.mjs`, ficaram junto do backup que precedeu a operação, fora do git. São registro do que foi feito, não ferramenta de uso corrente.

**Armadilha que o README registra:** ao criar tabela nova, é preciso acrescentá-la à lista `TABELAS` do `backup.mjs`. A `usuarios_credenciais` ficou fora do primeiro backup por isso, e a falha só apareceu quando ela virou uma das tabelas que precisavam sobreviver ao zeramento.

### Pendências passaram a ter lugar próprio

Criado `docs/12 - Pendencias Abertas.md`, lista viva do que se sabe que está errado e ainda não foi resolvido, separada do histórico. Inclui o que sobrou de hoje, o que é herdado e o caminho de acesso ao banco para quem retomar, já que o conector do Supabase não enxerga este projeto.

A trigger `tr_gerar_codigo_escolta` deriva de `MAX()` sobre o ano: com a tabela vazia, a próxima escolta nasce `ESC-2026-0001` sozinha. Nenhuma renumeração foi necessária.

Backup em `database/backups/2026-09-10 - Antes do Zeramento Total`: 34 tabelas em JSON, zero falhas. **Os arquivos do Storage não têm cópia.** As 72 imagens foram apagadas em definitivo, e o backup guarda só os metadados: caminho, GPS, data e hora.

### Limpeza parcial: o plano anterior, superado

O plano completo está em `docs/11 - Plano de Limpeza de Base.md`, com o diagnóstico real na seção 11.

Levantamento: dos 6 registros de escolta, **Bruno Moreira criou um só**, a ESC-2026-0006, finalizada em 10/09 às 22h07. Ele não cadastrou nenhum cliente, veículo, vigilante ou armamento. `armamentos`, `checklist_modelos` e `escolta_veiculos` têm `criado_por` nulo em todas as linhas, resíduo da semente de 27/06.

Backup em `database/backups/2026-09-10 - Antes da Limpeza`: 33 tabelas em JSON, 280 KB, zero falhas. `/database/backups/` entrou no `.gitignore`, porque o dump tem GPS, CPF e endereço de cliente.

**Armadilha tratada:** uma foto pode estar referenciada só dentro do JSON de `pontos_controle.observacoes`, sem chave estrangeira. Varredura comum de órfãs apagaria as fotos extras do Bruno. O script usa a mesma leitura de `lib/pontos-controle.ts`.

**Defeito do próprio ensaio, corrigido:** a primeira versão calculava "em uso" sobre o estado atual, então um veículo usado por escolta que ia sair se protegia sozinho e o ensaio subestimava o corte. Passou a simular o estado final em memória.

Ensaio validado: saem 5 escoltas, 23 pontos, 8 checklists, 68 respostas, 27 linhas de histórico, 51 fotos com 51 arquivos no Storage, 5 veículos, 8 vigilantes, 4 clientes e 10 armamentos. A ESC-2026-0006 vira ESC-2026-0001.

**Este plano parcial nunca foi executado.** A tentativa foi recusada pelo classificador de permissões do ambiente e, antes de uma segunda tentativa, Pecanha ampliou o escopo para o zeramento total descrito acima. O script está em `database/backups/2026-09-10 - Antes da Limpeza/limpar.mjs` como registro do que se pretendia, sem uso daqui em diante.

---

## 2026-08-20 - Credenciais visíveis, mural de escoltas e edição

### Antes de tudo: a jornada de 9 etapas rodou inteira em produção

A ESC-2026-0001, criada por Pecanha em 19/08 às 22:56, foi finalizada às 23:53 com **sete pontos de controle**, todos com GPS: `base_saida`, `origem`, `transito_destino`, `destino`, `transito_retorno`, `retorno`, `base_retorno`.

A linha do tempo mostra o deploy acontecendo no meio: ele avançou até `na_origem` às 23:00 e **parou 51 minutos**, porque o site ainda servia o fluxo de 8 etapas. Às 23:51 as cinco etapas restantes saíram em dois minutos. As observações gravadas a partir daí são os textos padrão de `lib/textos-padrao.ts`, o que confirma que o bundle novo estava valendo.

O ponto de `origem` ficou sem foto e a observação dele termina com `Obs: ` órfão: os dois são resíduo do código antigo, gravados às 23:00, antes do deploy.

### Migration 190 - `credencial_visivel_ao_administrador`

**Decisão de Pecanha, reafirmada depois de eu apresentar o limite.**

**O limite é físico, não de permissão.** `auth.users` guarda bcrypt de mão única. As senhas definidas antes desta data não são recuperáveis por ninguém: nem pelo administrador, nem pelo Supabase, nem por mim. Carvalho e Pecanha já haviam trocado as deles, e essas duas estão perdidas para sempre.

O que passou a existir é o registro daqui em diante, em `usuarios_credenciais`. Tabela separada de `usuarios`, e não coluna nela, porque `usuarios` tem leitura ampla entre autenticados (decisão anterior, para o nome do autor aparecer na timeline): guardar a senha lá a exporia a todo mundo.

Proteções: RLS restrita a `administrador`; escrita só pela RPC `registrar_credencial`; leitura só pela RPC `ler_credencial`, que grava cada consulta em `logs_auditoria` com quem consultou e de quem.

**Custo assumido e declarado a Pecanha:** senha em texto num banco significa que um vazamento a entrega pronta, e como as pessoas repetem senha entre sistemas o estrago ultrapassa este aplicativo.

**Detalhe do desenho que veio de uma recusa:** tentei semear as senhas provisórias conhecidas direto no banco e a operação foi barrada por ser gravação de senha em texto. Isso levou a um desenho melhor: enquanto a senha ainda é a provisória, a tela **deriva** de `troca_senha_obrigatoria`, sem guardar nada. Só passa a guardar depois da primeira troca. Menos senha em texto, mesmo resultado.

### Migrations 191 e 192 - mural de escoltas

Decisões de Pecanha: gestão edita tudo enquanto a escolta não começou; qualquer um vê as não iniciadas, com tudo menos o financeiro; o operador pode puxar uma para si, virando comandante, e incluir outro vigilante; sai do mural dos demais ao ser puxada; pode devolver enquanto não começar; quem puxou **não** edita.

"Não começou" é `agendada`. `rascunho` fica fora de propósito: é planejamento incompleto, e oferecer para puxar produziria escolta impossível de executar.

A trava de edição é uma **trigger**, e não revoke por coluna, porque o Postgres ignora revoke de coluna quando o privilégio foi concedido no nível da tabela. Ela deixa o operador mudar status e barra cliente, data e local.

`puxar_escolta` trava a linha com `FOR UPDATE`: sem isso, dois operadores puxam no mesmo instante e os dois viram comandante.

**Defeito meu, corrigido na 192:** `escolta_efetivo` tem `escolta_id` E `escolta_veiculo_id`, os dois NOT NULL, e a versão original preenchia só o segundo. Teria quebrado com 23502 na primeira tentativa real de puxar. Pego ao conferir o schema antes de testar.

**Provado com credencial real de operador:** o mural aparece; puxar funciona; puxar de novo é recusado com "esta escolta já tem equipe designada"; editar é recusado com mensagem explicando o caminho; devolver funciona; depois que a escolta começa não devolve mais; e o mural fica vazio quando a escolta sai de `agendada`.

### Último acesso deixou de mentir

O update de `ultimo_acesso` era promessa solta, sem `await`. O `supabase-js` só dispara a requisição quando a promessa é consumida, então o UPDATE muitas vezes nunca saía. Resultado: **quatro dos cinco usuários já tinham entrado no sistema e a tela dizia "Nunca acessou" para todos eles**.

### Edição de escolta: ela não existia

Ao implementar a decisão "gestão edita tudo enquanto não começou", descobri que **a edição de escolta não existe no sistema**. O botão "Editar" da lista apontava para `?acao=editar`, parâmetro que a tela de detalhe nunca leu. Desde o início do projeto nunca foi possível corrigir cliente, data, endereço, viatura ou vigilante depois de criar.

A tela de criação passou a atender também `?editar=<id>`, em vez de nascer uma segunda tela. Ela já tem o seletor de endereço corrigido, o campo de complemento, as viaturas e o efetivo. Duas telas com os mesmos campos divergem no primeiro ajuste que alguém esquecer de replicar, e este projeto já pagou esse preço.

**O complemento passou a ser guardado também em `metadados`**, além de concatenado na coluna. Separar de volta pela vírgula seria adivinhação: o endereço do Mapbox já vem com vírgulas próprias, e não há como saber qual marca o início do complemento. Escolta criada antes do campo existir abre com o endereço inteiro e complemento vazio, que é o correto.

Travas: a tela recusa abrir para escolta iniciada; o update leva `.in('status', ['rascunho','agendada'])` junto, então se a escolta começar com o formulário aberto nenhuma linha casa e o salvamento para em vez de sobrescrever operação em andamento; viaturas e efetivo são substituídos por inteiro, o que só é seguro porque não há ponto de controle apontando para eles.

**Corrigido junto:** o insert de efetivo engolia erro. A escolta nascia com viatura e sem equipe, e ninguém ficava sabendo até a hora de sair da base.

### Relatório final com modelo

Vem preenchido com os dados reais da escolta: código, cliente, trajeto, horários, equipe, viaturas e contagem de ocorrências. Editável.

**Consequência declarada a Pecanha:** o campo tinha `if (!relatorioFinal.trim())` como única barreira, e vir preenchido faz essa barreira parar de recusar qualquer coisa. Foi escolha dele, pela agilidade de fechar a escolta em campo. É a exceção à regra da entrada de 19/08, que separa campo de rotina de campo com validação.

### Estado da verificação

`tsc` zero erros, `build` verde. Rotas em produção respondendo: públicas 200, dashboard 307 para o login, manifesto 200. A rota `?editar=` responde igual às demais, o que confirma que o limite de Suspense exigido pelo `useSearchParams` não quebrou a pré-renderização.

### Pendências abertas nesta rodada

1. **Nada disso foi visto em tela renderizada.** Continua valendo: o que tem oráculo objetivo eu verifico, o que depende de olhar não.
2. `redefinir_senha_usuario` tem uma armadilha de nome: o parâmetro se chama `p_usuario_id` mas espera o `auth_user_id`. Está comentado nos tipos, mas o certo seria renomear.
3. A senha só é registrada quando o usuário troca ou o administrador redefine. Conta criada e nunca usada mostra a provisória por derivação, sem registro.
4. Ocorrência, emergência e checklist continuam atribuídos à primeira viatura em escolta com comboio.


---

## 2026-08-19 - As cinco frentes relatadas por Pecanha

### A causa do bloqueio: banco e código em versões diferentes

**O quê:** produção servia `origin/master`, com o fluxo antigo de 8 etapas, enquanto o banco já estava no de 9. O botão em "No Destino" mandava `retornando` e o banco só aceitava `em_transito_retorno`, então o PATCH voltava 400 e a escolta não avançava.

**Prova:** log do Postgres em 2026-08-19T14:17:32.494Z com `Transicao de status invalida: no_destino para retornando`, e no mesmo instante o log de borda com `PATCH /rest/v1/escoltas?id=eq.bc0f9212-...`, status 400, referer `https://escolta-armada.vercel.app/`. `git show origin/master:lib/fluxo-escolta.ts` responde que o caminho existe em disco mas não em `origin/master`.

**Por quê aconteceu:** as migrations 100 a 172 foram aplicadas direto em produção ao longo do trabalho, e o código correspondente ficou na branch `fase0-seguranca`, que nunca foi publicada. A combinação "não fazer push sem ordem" mais "aplicar migration em produção" produz exatamente este resultado. **A ordem banco/deploy que o plano declarava por fase não foi seguida na prática, e isso travou a operação de Pecanha por horas.**

**Regra que fica:** migration que muda contrato de fluxo só vai para produção na mesma janela do deploy do código. Se o deploy depende de autorização, a migration espera pela mesma autorização.

### Decisões de Pecanha nesta rodada

| Assunto | Decisão |
|---|---|
| Publicação | Testar no preview antes de publicar em produção |
| GPS sem sinal em campo | **Deixar avançar e marcar o ponto como sem sinal**, em vez de bloquear |
| ESC-2026-0001 | Apagar e começar limpa |

### Migration 180 - `ponto_sem_sinal_gps`

**O quê:** `pontos_controle.latitude` e `longitude` passam a aceitar nulo, nasce `sem_sinal_gps boolean NOT NULL DEFAULT false`, e um CHECK amarra os dois estados.

**Por quê:** decisão de Pecanha. O operador em garagem, subsolo ou trecho sem cobertura precisa conseguir avançar, e a falta de sinal precisa ficar registrada em vez de virar coordenada inventada.

**O CHECK não é zelo excessivo:** sem ele, a combinação "sem coordenada e sem marca" voltaria a existir e o relatório não teria como distinguir ponto sem GPS de ponto mal gravado. Coordenada sentinela 0,0 está proibida por escrito: é uma posição real no golfo da Guiné e sujaria mapa, `fitBounds` e indicador de precisão com dado falso.

`GRANT` explícito para a coluna nova, porque `ALTER DEFAULT PRIVILEGES` cobre tabela nova, não coluna nova de tabela existente.

### Três arquivos de fundação

`lib/fluxo-escolta.ts` ganhou `exigeDialogoDedicado`, que separa as etapas que exigem prova das que não exigem. Os rótulos de `PROXIMO_STATUS` foram alinhados com os do Painel de Ações, porque existiam dois nomes para a mesma ação na mesma tela.

`lib/textos-padrao.ts`, novo, com todas as frases padrão. A divisão em duas famílias é a parte que importa: **campo cuja única barreira é `if (!campo.trim())` recebe o texto como placeholder, nunca como valor**. Pôr frase de fábrica no valor desses campos anularia a validação e liberaria a jornada inteira sem uma linha digitada, justamente no wizard de pré-início, na parada, no cancelamento e no relatório final. Ocorrência, emergência, cancelamento e item de checklist não conforme não recebem sugestão nenhuma: existem para registrar o que fugiu do previsto, e texto pronto ali facilita registro falso.

`lib/pontos-controle.ts`, novo, com a serialização única das observações. Ele já corrigiu um defeito silencioso: **a página de impressão procurava a chave `justificativa` e os pontos gravavam `observacao`**, então o texto do operador sumia do relatório que vai para o cliente. A leitura é tolerante e aceita as três formas encontradas em produção, incluindo texto puro legado.

### Frente 1 - o fluxo travado

- O botão verde do cabeçalho da tela de detalhe **deixa de avançar as sete etapas que produzem ponto de controle**, mais a finalização. Ele mudava o status sem foto, sem GPS e sem gerar ponto, com rótulo quase idêntico ao do botão certo do Painel de Ações. Foi por ele que a ESC-2026-0001 chegou ao destino sem os pontos `transito_destino` e `destino`. Sobram para ele apenas `rascunho -> agendada` e `agendada -> em_pre_inicio`, que não produzem ponto.
- Ordem invertida em oito handlers: **ponto de controle antes do update de status**. O modo de falha muda de "status avançado sem prova, que trava para sempre" para "ponto sem transição, que se resolve conferindo a etapa".
- Precondição `.eq('status', ...)` com `.select('id')` em todos os updates. Sem o `select`, o PostgREST devolve sucesso quando casa zero linhas, e a tela anunciava transição que não aconteceu.
- Conferência da etapa imediatamente antes de gravar o ponto, nas duas telas. O upload das fotos leva segundos, e nesse intervalo outra pessoa pode avançar a escolta. Isso reduz a janela de segundos para milissegundos; **não a elimina**, e só uma RPC transacional fecharia de vez.
- `handleWizardSubmit` recebeu o mesmo tratamento. Ele era o único caminho de avanço sem nenhuma dessas proteções, e ainda bloqueava o operador quando o GPS falhava.

### Frente 2 - textos padrão

Grupo com valor inicial, e o asterisco do rótulo sai junto porque a tela deixa de mentir sobre o que é obrigatório: saída da base, origem, trânsito ao destino, destino, trânsito de retorno, retorno, chegada na base, check-in e avanço genérico. O valor é reaplicado toda vez que o diálogo abre, senão o campo ficaria vazio a partir da segunda etapa.

Grupo com placeholder apenas: os três campos do wizard, parada, cancelamento, reagendamento, relatório final e item de checklist não conforme.

As sugestões por tipo de parada entram por clique, nunca como valor. Quatro tipos ficam sem sugestão nenhuma: manutenção, ocorrência, bloqueio e fiscalização, que são eventos de desvio com valor probatório.

No Telegram, a observação só é enviada quando difere do texto padrão daquela etapa. Sem isso, toda etapa notificaria "sem alterações" ao cliente e a notificação viraria ruído.

### Frente 3 - seletor de endereço

Duas causas, não uma, para o mesmo sintoma que Pecanha descreveu como "por vezes continua aberto".

A primeira: escolher a sugestão preenchia o campo, e o efeito de busca observava o valor do campo, então a escolha disparava uma busca nova que voltava depois e reabria a lista. Resolvido com marcação de pulo e contador de sequência, mais `AbortController` por ciclo.

A segunda, encontrada só na revisão: clicar fora fechava a lista, mas a resposta em voo chegava depois e reabria por cima do formulário. Clicar fora não muda o texto nem desmonta o componente, então nada invalidava aquele ciclo.

Uma terceira, introduzida pela correção e pega pela revisão: a guarda de sequência no `finally` deixava o indicador de carregamento girando para sempre se o usuário apagasse o texto enquanto uma busca estava em voo.

### Frente 4 - instalação na tela do celular

`app/manifest.ts`, `public/sw.js`, `components/instalar-app-provider.tsx` e cinco ícones PNG.

**O service worker não tem cache nenhum, de propósito.** Cache-first é exatamente o que serve página velha depois de um deploy, e sobrevive à limpeza normal do navegador. Este projeto acabou de passar horas com bundle antigo em produção; criar uma segunda forma de isso acontecer, agora do lado do cliente, seria pior. O handler de fetch é vazio e existe apenas para satisfazer o critério de instalabilidade do Chrome no Android.

Os ícones foram gerados por script próprio, com `zlib` puro, porque o projeto não tem `sharp`, `canvas` nem `jimp`. A arte é o mesmo escudo da tela de login. O `maskable` traz o escudo menor, dentro dos 80% centrais, com o fundo sangrando, para sobreviver ao recorte circular do Android. O `apple-icon` de 180x180 existe porque o iOS ignora por completo o array de ícones do manifesto.

O aviso cobre Android e iPhone, que funcionam de formas diferentes: no Android captura `beforeinstallprompt` e oferece botão; no iOS mostra a instrução de Compartilhar e Adicionar à Tela de Início, porque esse evento não existe lá. Não aparece se já estiver instalado, no desktop, ou se tiver sido dispensado há menos de 14 dias.

`viewportFit: 'cover'` veio acompanhado do tratamento de área segura nos quatro eixos. A barra inferior usa `calc(64px + env(safe-area-inset-bottom))`, e não `minHeight: 64px` com padding: com `box-sizing: border-box` global, o padding seria descontado de dentro dos 64px e a área tocável cairia para cerca de 40px no iPhone, abaixo do mínimo de 44px do iOS.

`maximumScale` não foi usado: bloquear o zoom é regressão de acessibilidade num aplicativo de campo.

### Frente 5 - impressão

A impressão era disparada por relógio, 600 ms depois de os dados chegarem, sem esperar imagem nenhuma. Com até 5 fotos por ponto em resolução integral, uma escolta de 8 pontos pede dezenas de megabytes: quem imprimisse pelo celular receberia um PDF com as molduras em branco, sem erro visível, **justamente na seção criada para carregar a prova**. Agora a página espera as imagens decodificarem, com teto de 15 segundos para uma foto travada não impedir o resto.

`utils/print.ts` foi reescrito. Ele chamava `print()` por conta própria 1200 ms depois do load, o que somado ao disparo da própria página produzia **dois diálogos de impressão**. Agora quem decide a hora é a página, que avisa por `postMessage`, e o utilitário só espera para remover o iframe, com rede de segurança de 25 segundos.

O contador de fotos passa a declarar a lacuna. A policy `fotos_select` só dá acesso amplo a administrador, gestor, supervisor e central; para os demais perfis ela alcança apenas a foto escalar de `pontos_controle.foto_id`, e os ids das fotos 2 a 5 vivem no JSON de observações. Sem isso o relatório diria "5 fotos" e mostraria uma, sem explicar. **A correção de fundo é estender a policy, que exige migration e ficou pendente.**

### Documentação corrigida

README, ARQUITETURA e ESTRUTURA prometiam funcionamento offline com IndexedDB, Cache API e Service Workers desde junho, e nada disso existia. Agora que o aplicativo ficou instalável, a promessa ficaria ainda mais enganosa. Os três dizem o que é: instalável na tela de início, **sem funcionamento offline**, com um service worker que não guarda nada.

### Método

Três rodadas de agentes em paralelo, uma por arquivo para não haver conflito de edição, cada uma seguida de um revisor instruído a refutar, não a concordar.

A revisão adversarial se pagou: das cinco frentes implementadas, **as cinco voltaram com defeito**, sendo cinco regressões que o `tsc` não pegaria. As duas mais caras seriam invisíveis até o cliente reclamar: a impressão sem fotos e o endereço do ponto sumindo do mapa.

### As três decisões de Pecanha

Tomadas em 2026-08-19, depois de eu apresentar as opções com o custo de cada uma.

#### 1. Pré-início não acontece pela tela de campo

Ao derivar o mapa de etapas da fonte única, a tela de campo tinha ganhado um caminho de `em_pre_inicio -> em_andamento` que antes não existia: o operador saía da base com uma foto e uma observação, sem conferência de material, sem conferência de viatura, sem as 5 fotos de ângulo e sem o KM de saída. A escolta começava sem registro nenhum do estado da viatura.

Pecanha escolheu exigir o questionário completo. O caminho saiu, e no lugar entrou um aviso dizendo que a saída é liberada pelo supervisor e que o registro dos pontos aparece assim que ele confirmar.

#### 2. Campo separado de complemento de endereço

O comportamento que zera a coordenada ao redigitar existe para a escolta não nascer com o endereço de um lugar e a coordenada de outro, e continua de pé. O efeito colateral era não haver como registrar "apto 302", "portão dos fundos", "doca 2", que é informação operacional real: sem ela a equipe chega no número e descobre o resto por rádio.

Agora há um campo próprio de complemento para origem e para destino. Ele não passa pela busca do Mapbox, não dispara requisição e não toca em coordenada nenhuma. Na gravação, entra concatenado ao endereço escolhido, e aparece já concatenado no passo de revisão, para o usuário ver o que será gravado.

#### 3. Um ponto de controle por viatura

**A decisão mais cara das três, e Pecanha escolheu sabendo.** Antes, `viaturas[0]` aparecia 20 vezes na tela de detalhe: todo ponto era gravado para a primeira viatura e a segunda não aparecia em lugar nenhum. Se ela se separasse do comboio ou atrasasse, nada registrava, e o sistema declarava a escolta conforme.

Agora cada viatura tem o próprio ponto, com fotos e KM próprios, e a placa entra no rótulo para o relatório distinguir os dois pontos da mesma etapa. A validação diz **qual** viatura está faltando foto, pela placa: mensagem genérica ali deixaria o supervisor adivinhando.

**O caso de uma viatura não piorou**, e isso foi requisito explícito: sem cabeçalho extra, sem moldura, sem passo a mais, e o texto "por viatura" só aparece quando há comboio.

**A regra que dá sentido à decisão, na tela de campo:** o status só avança quando **todas** as viaturas tiverem ponto naquela etapa. Sem isso a decisão não se sustentaria ali: o primeiro registro avançaria a etapa, o botão sumiria, e a segunda viatura ficaria para sempre sem o ponto. Cada equipe registra a sua, e a última destrava a jornada. Com uma viatura, a primeira já é a última e nada muda.

Para perfil administrativo com comboio, a tela pede a escolha explícita da viatura, com a placa. A alternativa seria gravar a mesma foto para as duas, o que criaria prova falsa de que ambas foram vistas: quem está no dashboard não está na estrada.

#### O que a revisão pegou nesta rodada

**Insert em lote, não um por viatura.** Um insert por viatura em sequência criava uma janela nova de graça: se o da primeira passasse e o da segunda falhasse, o status não seria tocado, o operador repetiria a etapa e a primeira ficaria com o ponto **duplicado** no relatório do cliente, sem ninguém conseguir apagar, porque `pontos_controle` não tem policy de DELETE. O PostgREST aceita array, e insert com várias linhas é um statement só, portanto atômico.

**Escolta sem viatura vinculada abria um diálogo mudo.** O componente novo iterava sobre uma lista vazia: nenhum botão de câmera, nenhuma explicação, e o confirmar desabilitado para sempre. Antes o operador ao menos clicava e recebia a mensagem. Agora a explicação aparece no lugar da lista.

**Prefixo por placa que não chegava a lugar nenhum.** O componente compunha um nome de arquivo com a placa, mas o caminho no storage é montado em outro lugar, com prefixo único. Prometer no código o que não acontece confunde quem for depurar depois.

Um achado do revisor **não se confirmou**: ele previu que a chave computada de union no update de KM quebraria a compilação, com argumento técnico detalhado sobre como o `postgrest-js` tipa o update. O `tsc` passou limpo. Registrado porque a análise era plausível e mesmo assim errada, o que é exatamente o motivo de verificar antes de aceitar.

#### Prova no banco

Escolta de teste com duas viaturas, criada e apagada:

| Passo | Resultado |
|---|---|
| Só a viatura A registrou | 1 viatura faltando, etapa **não** avança |
| A viatura B também registrou | 0 faltando, etapa **destrava** |
| Lote com uma linha violando o CHECK de GPS | recusado **inteiro** |
| Pontos após o lote recusado | 2, nenhuma linha parcial entrou |
| Base após a limpeza | 0 escoltas, 0 pontos, 0 vínculos |

`tsc` zero erros, `build` verde, `lint` zero erros.

#### Pendências abertas por esta decisão, declaradas

1. **Checklist de entrega da finalização** continua cobrindo apenas a primeira viatura: com comboio, a segunda é entregue sem registro de estado. Há aviso no diálogo dizendo qual placa está sendo registrada.
2. **Checklists de partida do wizard** (materiais e viatura, com as 5 fotos de ângulo) idem. O que o wizard já faz por viatura é o ponto de saída e o KM.
3. **Parada e check-in periódico** continuam num ponto só. O argumento escrito no código: a parada é do comboio inteiro e quem registra está dentro de uma viatura, no acostamento; exigir foto das duas obrigaria o operador a caminhar até a outra viatura no meio da estrada. **Precisa da confirmação de Pecanha.**
4. **Ocorrência, emergência e checklist** continuam atribuídos à primeira viatura quando quem usa é perfil administrativo em escolta com comboio. Não estendi por conta própria: a decisão foi sobre ponto de controle, e o seletor vive no painel de checkpoint.
5. A corrida entre duas pessoas registrando a mesma etapa para viaturas diferentes ficou **mais provável**, porque agora duas pessoas têm motivo legítimo para isso. O tratamento existente responde certo (mensagem de etapa já avançada, com o ponto salvo), mas fechar de vez continua dependendo da RPC transacional.

### Revisão final: o que quase foi para produção

A revisão adversarial do conjunto fechado encontrou quatro coisas que o `tsc` e o `build` não pegariam, sendo uma delas a mais grave do dia inteiro.

#### Migration 181 - `emergencia_sem_gps_e_sem_viatura`

**O botão de emergência não funcionava, e mentia dizendo que sim.**

Três defeitos empilhados em `campo/page.tsx`:

1. `emergencias.latitude` e `longitude` são NOT NULL, e a tela enviava nulo quando não havia sinal. O insert violava `23502`.
2. O retorno do insert **não era lido**. O `supabase-js` nunca lança: devolve `{ data, error }`. O `try/catch` em volta não via nada.
3. Não havia chamada ao Telegram em lugar nenhum de `acionarEmergencia`, nem trigger, nem webhook em `emergencias`.

O resultado somado: o operador em túnel, subsolo ou garagem apertava o botão de pânico, via a confirmação verde escrita **"EMERGÊNCIA ACIONADA! Central notificada"**, e nada tinha sido gravado nem comunicado a ninguém. A central só descobriria se estivesse olhando o contador da tela de indicadores, que também estaria em zero.

`select count(*) from emergencias` devolvia **0**: o botão nunca foi usado em produção, então isto estava armado esperando o primeiro uso real, que por definição seria o pior momento possível.

Correção em três frentes, porque nenhuma sozinha resolve: a migration solta as duas coordenadas e `escolta_veiculo_id` (perfil administrativo aciona sem viatura vinculada) com o mesmo CHECK de coerência da 180; o código passa a ler o erro e a mandar ligar para a central se falhar; e o acionamento passa a disparar o Telegram de verdade, sem `await`, porque o registro já está salvo e esperar a rede atrasaria a confirmação de quem está em emergência. O texto virou "EMERGÊNCIA REGISTRADA! Central acionada", que é o que de fato acontece.

#### A tela de campo finalizava escolta sem nada

Com `finalizada` na lista de etapas sem ponto de controle, a exigência de foto sumia e o botão deixava de travar. Qualquer vigilante escalado tocava "Finalizar Escolta" no celular e a escolta encerrava com **zero foto, zero checklist de entrega, zero relatório final**. O banco aceita: `validar_transicao_status_escolta` não impõe pré-condição em `na_base -> finalizada`.

A mesma transição, pela tela de detalhe, exige 5 fotos de ângulo da viatura, os 5 itens do checklist respondidos, descrição de cada não conformidade e relatório não vazio.

Pior que a diferença de portão: o caminho do campo não gravava `observacao_fechamento` nem `data_finalizacao`, e nenhuma trigger preenche esses campos. A escolta ficava finalizada com `data_finalizacao` nula, o que quebra a duração no impresso e o indicador de tempo médio.

`na_base` saiu do avanço da tela de campo, e no lugar do botão entrou um aviso dizendo onde a finalização acontece. A exceção `finalizada` saiu junto: exceção morta é o que faz alguém reintroduzir o caminho por engano.

#### A finalização era o único passo que ainda travava por GPS

Dez dos onze caminhos já usavam a função que não bloqueia. `handleFinalizacao` continuava com a que lança, e a exceção virava "User denied Geolocation" **depois** de as 5 fotos da viatura já terem subido. O cenário é diário: a viatura é recolhida na garagem coberta da base, que é exatamente onde não há sinal, e cada nova tentativa subia mais 5 fotos órfãs no bucket.

#### O impresso perdia etapas de escolta antiga

O filtro do feed descartava do histórico todas as sete etapas que produzem ponto, na premissa de que a linha equivalente viria dos pontos. A premissa vale para escolta nova e falha para as antigas. A primeira escolta de teste chegou ao destino sem os pontos `transito_destino` e `destino`: o relatório dela deixaria de mostrar essas etapas por caminho nenhum, junto com a observação que o operador digitou na transição, que só existe em `escolta_status_historico`.

A supressão passou a depender da existência do ponto, não do status. Exigiu trazer o código do tipo de ponto na consulta.

#### Menores, corrigidos junto

- As fotos do diálogo de finalização não eram zeradas ao reabrir. O componente de câmera guarda a lista em estado interno e é desmontado ao fechar, então os widgets voltavam vazios enquanto o cabeçalho continuava verde com "OK" e o contador dizia "5 de 5": a tela mostrava uma coisa e o banco recebia os arquivos antigos.
- O wizard de pré-início não passava pela guarda de pré-requisitos. Sessão expirada com o wizard aberto gravava os dois checklists e as 7 fotos, e só então quebrava no insert do ponto, porque `lancado_por` é NOT NULL.
- O botão do check-in era o único dos nove sem a trava de foto mínima: ficava verde e habilitado e só devolvia erro depois do toque.
- `STATUS_ATIVOS` estava importado na tela de campo e nunca usado, enquanto a tela mantinha o próprio array, que exclui `agendada` enquanto o importado a inclui. Import morto de regra compartilhada é pior que nenhum, porque sugere que a regra está unificada.

### Estado da verificação

`npx tsc --noEmit` em zero erros. `npm run build` verde. `npx next lint` com zero erros e 30 avisos, todos de código morto pré-existente.

Servidor de produção subido localmente: as 11 rotas do dashboard devolvem 307 para o login sem sessão, as duas públicas devolvem 200, `/manifest.webmanifest` devolve 200 com `application/manifest+json`, e os cinco ícones respondem. O HTML traz `<link rel="apple-touch-icon">` de 180x180, que é o que o iPhone usa.

### O que continua pendente, declarado

1. **Atomicidade real.** A conferência de etapa antes de gravar o ponto reduziu a janela de segundos para milissegundos. Não a fechou. Só uma RPC transacional, gravando ponto, status e histórico numa transação, elimina o ponto órfão.
2. **Policy `fotos_select`.** Ela só alcança a coluna escalar `pontos_controle.foto_id`, e os ids das fotos 2 a 5 vivem no JSON de observações. Operador e vigilante veem uma foto por ponto no impresso, com o aviso de lacuna. A correção é migration.
3. **`PODE_FINALIZAR_ESCOLTA`** existe em `lib/permissions.ts` restrito a administrador, gestor e supervisor, e não é importado em lugar nenhum. Nem o botão da tela de detalhe o consulta.
4. **Diálogo "Saída da Base" inalcançável.** `setDialogStartBase(true)` não existe no arquivo: são cerca de 150 linhas mortas, incluindo um caminho completo de insert. Já era morto antes desta rodada.
5. **Ponto de controle da tela de campo não grava `tipoLabel` nem `endereco`**, então o mapa não rotula o último ponto da equipe na estrada e a tela de notificações mostra menos contexto. A tela de detalhe grava os dois.
6. **Três decisões de produto** aguardando Pecanha: se o pré-início pode ser vencido pela tela de campo sem o wizard; como complementar endereço com "apto 302" sem perder a coordenada; e para qual viatura vai o ponto quando a escolta tem duas.


---

## 2026-08-19 - Limpeza da base operacional para testes

### Migration 172 - `corrige_escalada_por_update_direto`

**O quê:** reescrita completa de `impedir_autopromocao()`, a trigger de `usuarios`.

**Por quê:** furo de escalada de privilégio, **comprovado ao vivo com JWT real**. O gestor Bruno fez um único `PATCH /rest/v1/usuarios?id=eq.<o proprio id>` com `perfil_id` de administrador, recebeu **HTTP 200**, e o perfil dele passou a `administrador` de fato. O perfil foi restaurado para `gestor` em seguida.

A causa é a primeira linha da trigger que eu mesmo escrevi:

```sql
SELECT public.get_meu_perfil() INTO v_perfil;
IF v_perfil IN ('administrador','gestor') THEN
  RETURN NEW;                 -- libera antes de olhar DE QUEM e a linha
END IF;
```

Ela conferia o perfil do **chamador** e nunca conferia se a linha alterada era a dele. O nome da função prometia impedir autopromoção e era exatamente a autopromoção que passava.

O mesmo defeito tinha um segundo efeito, invertido: com `auth.uid()` nulo (SQL direto, migration, service role), `get_meu_perfil()` devolve NULL, NULL não está na lista, e a função caía no ramo de bloqueio. Ou seja, **liberava o gestor e barrava a via de reparo administrativo**. Foi por isso que o `UPDATE` de restauração do perfil do Bruno falhou na primeira tentativa.

É a terceira ocorrência da mesma classe de defeito neste banco, depois de `criar_usuario_completo` (§1.0 do plano) e `criar_usuario_por_login` (migration 151). A lição não é sobre `NULL NOT IN` desta vez, é sobre **conferir o sujeito e o objeto da operação, não só o sujeito**.

**Regras agora aplicadas:**

| Situação | Comportamento |
|---|---|
| Alterar o próprio `perfil_id` | Recusado para **todos**, inclusive administrador |
| Alterar o próprio `status` | Recusado para todos |
| Alterar `auth_user_id` pela API | Recusado sempre. Trocar o vínculo é sequestro de conta, não edição de cadastro |
| Gestor alterando perfil de terceiro | Permitido, **exceto** conceder ou remover `administrador` |
| Administrador alterando perfil de terceiro | Permitido |
| Perfil não gestor alterando perfil de terceiro | Recusado |
| Sessão sem `auth.uid()` | Passa, declaradamente. É a via de reparo do banco, controlada pela reconciliação detectiva |

A checagem usa `OLD.auth_user_id = v_eu OR NEW.auth_user_id = v_eu`, para o caso de a linha ser reapontada na mesma instrução.

**Verificação, toda com JWT real:**

| # | Ataque ou operação | Antes | Depois |
|---|---|---|---|
| 1 | Gestor se promove a administrador | **200, promovido** | 400 `Voce nao pode alterar o proprio perfil de acesso` |
| 2 | Gestor rebaixa um administrador | 200 | 400 `Somente um administrador concede ou remove o perfil administrador` |
| 3 | Gestor promove terceiro a administrador | 200 | 400, mesma mensagem |
| 4 | Gestor troca o próprio `auth_user_id` | 200 | 400 `O vinculo de autenticacao nao pode ser alterado` |
| 5 | Gestor se inativa | 200 | 400 `Voce nao pode alterar o proprio status` |
| 6 | Administrador altera o próprio perfil | 200 | 400 |
| 7 | Administrador se inativa | 200 | 400 |
| 8 | Gestor edita o próprio telefone | 204 | **204**, continua funcionando |
| 9 | Gestor promove supervisor a central | 204 | **204**, continua funcionando |
| 10 | Administrador promove terceiro a administrador | 204 | **204**, continua funcionando |

O usuário `ALVO TESTE ESCALADA`, criado só para os casos 3, 9 e 10, foi apagado. Estado final conferido: Douglas administrador, Laudenir administrador, Bruno gestor, os três ativos.

**Como o furo foi encontrado:** não foi por advisor nem por leitura de código. Apareceu ao rodar o script `database/testes/02_rls_por_perfil.sql`, cuja verificação 3 acusou `usuarios.usuarios_select` com predicado `true`. Ao conferir se aquilo era mesmo a exceção documentada, olhei o conjunto completo de políticas de `usuarios`, vi que o `UPDATE` dependia de uma trigger, e testei a trigger com um JWT real em vez de acreditar no nome dela.

### Migration 171 - `view_reconciliacao_security_invoker`

**O quê:** `security_invoker = on` em `vw_historico_divergente` e `REVOKE ALL FROM authenticated, anon, PUBLIC`.

**Por quê:** o advisor apontou ERROR de `security_definer_view`. **View no PostgreSQL nasce SECURITY DEFINER por padrão**: ela aplica a RLS de quem a criou, não a de quem consulta. Como a view foi criada com privilégio de `postgres` e `authenticated` tinha grant, qualquer usuário logado enxergava por ela **todas as escoltas do sistema**, contornando exatamente a RLS que as migrations 130 a 136 ligaram. Furo criado por mim ao criar a view de reconciliação nas migrations 162 e 163.

Nenhum código do app consome a view: `grep` em `.ts` e `.tsx` não devolveu nada. Ela é ferramenta de auditoria consultada por SQL direto, então a correção certa é tirá-la da API, não ajustar predicado.

**Verificação:**

| Prova | Antes | Depois |
|---|---|---|
| `reloptions` da view | nulo | `{security_invoker=on}` |
| ACL | inclui `authenticated=arwdDxtm` | só `postgres` e `service_role` |
| `GET /rest/v1/vw_historico_divergente` com JWT de administrador | 200 com dados | **403** `permission denied for view` |
| Mesma chamada sem autenticação | - | **401** |
| `get_advisors` de segurança | 1 ERROR | **0 ERROR**, 11 WARN esperados |

Os 11 WARN restantes são permanentes e conhecidos: 10 funções `SECURITY DEFINER` executáveis por `authenticated`, porque as próprias políticas de RLS chamam os resolvedores de identidade, e 1 de proteção de senha vazada, desligada por decisão, já que a senha provisória é `123456`.

**Lição para o runbook:** toda view nova em `public` precisa de `security_invoker = on` no ato da criação, ou de `REVOKE` se não for para ser consumida pela API. Não basta a RLS estar ligada nas tabelas de origem.

### Migration 170 - `backup_pre_limpeza`

**O quê:** schema `backup_20260819` com cópia integral de 15 tabelas operacionais mais os metadados dos objetos do bucket `fotos`.

**Por quê:** Pecanha pediu a base zerada para começar os testes do fluxo novo de 9 etapas. Exclusão em produção não se faz sem cópia recuperável, conforme a regra do `CLAUDE.md` de `Documents`. Backup em schema, e não em arquivo de texto, porque não passa por serialização e volta com `INSERT INTO ... SELECT`.

**Verificação:** contagem por tabela conferida contra a origem antes de qualquer exclusão. Todas bateram: escoltas 16, escolta_veiculos 18, escolta_efetivo 44, escolta_armamentos 6, pontos_controle 63, fotos 120, checklists 27, checklist_respostas 171, ocorrencias 1, presencas 1, escolta_status_historico 71, storage_objetos 117.

O schema tem `REVOKE ALL ... FROM anon, authenticated, PUBLIC`, então não é alcançável pela API.

### Exclusão dos dados operacionais

**O quê:** `DELETE` em 16 tabelas dentro de uma transação, das folhas para a raiz, e remoção dos 117 objetos do bucket `fotos`.

Apagado: checklist_respostas (171), checklists (27), pontos_controle (63), ocorrencias (1), emergencias (0), presencas (1), rastreamento (0), atualizacoes_status (0), escolta_status_historico (71), notificacoes (0), escolta_armamentos (6), escolta_efetivo (44), escolta_veiculos (18), escoltas (16), fotos (120). Mais 117 arquivos no Storage.

Preservado: usuarios (3), clientes (5), vigilantes (11), veiculos (6), armamentos (10), checklist_modelos (6), checklist_modelo_itens (35), logs_auditoria (10) e as tabelas de domínio.

**Por quê essa fronteira:** sem cliente, viatura e modelo de checklist não é possível criar a primeira escolta, e o pedido era deixar pronto para testar, não para recadastrar. As notificações entraram na exclusão por decisão de Pecanha na confirmação.

**Sobre os arquivos do Storage:** o backup guarda os metadados (id, nome, bucket, data, `metadata`), **não os bytes**. Os 117 arquivos foram removidos definitivamente e não têm cópia. Isso foi declarado a Pecanha antes da execução e a exclusão foi autorizada.

A remoção usou listagem recursiva pela própria API de Storage, não uma lista transcrita, e conferiu o bucket vazio depois. `storage.objects` para o bucket `fotos` ficou em 0.

**Verificação, com JWT real de administrador:**

| Prova | Resultado |
|---|---|
| 15 tabelas operacionais | 0 linhas cada |
| Bucket `fotos` | 0 objetos, no banco e no storage |
| Cadastros base | intactos, todos legíveis com HTTP 200 |
| `vw_historico_divergente` | vazia |
| Listar escoltas, pontos, fotos e checklists com base vazia | HTTP 200, sem erro |
| Criar escolta pela API | HTTP 201 |
| Código gerado | `ESC-2026-0001`, sequência reiniciada corretamente |
| `fluxo_versao` da escolta nova | 2, ou seja, já nasce sob a regra do trânsito de retorno |
| Apagar a escolta de teste | HTTP 200, 1 linha |

A escolta de teste foi removida em seguida, e a base ficou de fato em zero.

**Como restaurar**, se for preciso voltar atrás:

```sql
-- ordem inversa da exclusao: raiz primeiro, folhas depois
insert into public.fotos select * from backup_20260819.fotos;
insert into public.escoltas select * from backup_20260819.escoltas;
insert into public.escolta_veiculos select * from backup_20260819.escolta_veiculos;
insert into public.escolta_efetivo select * from backup_20260819.escolta_efetivo;
insert into public.escolta_armamentos select * from backup_20260819.escolta_armamentos;
insert into public.pontos_controle select * from backup_20260819.pontos_controle;
insert into public.checklists select * from backup_20260819.checklists;
insert into public.checklist_respostas select * from backup_20260819.checklist_respostas;
insert into public.ocorrencias select * from backup_20260819.ocorrencias;
insert into public.presencas select * from backup_20260819.presencas;
insert into public.escolta_status_historico select * from backup_20260819.escolta_status_historico;
```

**Limite da restauração:** ela devolve as linhas, **não as fotos**. Os registros de `fotos` voltariam apontando para caminhos que não existem mais no bucket, e toda galeria mostraria imagem quebrada. Restaurar só faz sentido para recuperar dado operacional (datas, GPS, observações, checklists), não a prova fotográfica.

**Risco assumido:** os 11 vigilantes continuam com `usuario_id` nulo. Nenhum deles tem conta, então **nenhum login de perfil operador enxerga escolta hoje**, porque toda a RLS de campo depende desse vínculo. Para testar o fluxo de campo é preciso criar um operador pela tela de usuários, que cria o vínculo automaticamente.

---

## 2026-08-19 - Fase 0: Guardrails e hotfix de segurança

### Migration 100 - `hotfix_seguranca_security_definer`

**O quê:** guarda `IS NULL OR` em `criar_usuario_completo` e `cadastrar_operador`, mais `REVOKE EXECUTE ... FROM anon, PUBLIC` nas quatro RPCs de cliente e nos quatro resolvedores de identidade.

**Por quê:** as duas funções de criação conferiam permissão com `IF perfil NOT IN ('administrador','gestor')`. Para chamador anônimo, `perfil_usuario_atual()` devolve NULL, e em SQL `NULL NOT IN (...)` é NULL, não `true`, então o `IF` não disparava e a exceção nunca era levantada. Somado ao `EXECUTE` que `anon` possuía, **qualquer pessoa com a chave pública do navegador podia criar uma conta de administrador**. Ligar RLS não resolveria, porque `SECURITY DEFINER` ignora RLS.

**Como foi feito:** o corpo das funções foi preservado. A migration lê `pg_get_functiondef`, substitui só o `IF` e reexecuta a definição, abortando se a guarda esperada não for encontrada. Isso evita transcrever 4145 caracteres à mão.

**Cuidado tomado:** `authenticated` foi **mantido** nos resolvedores `perfil_usuario_atual`, `get_meu_perfil`, `get_meu_usuario_id` e `get_meu_vigilante_id`. Retirar quebraria as 42 políticas de RLS que os chamam.

**Verificação:**

```
POST /rest/v1/rpc/criar_usuario_completo  (chave anon)  -> HTTP 401
  {"code":"42501","message":"permission denied for function criar_usuario_completo"}
POST /rest/v1/rpc/cadastrar_operador      (chave anon)  -> HTTP 401
  {"code":"42501","message":"permission denied for function cadastrar_operador"}
```

Dados conferidos depois do teste: 3 auth.users, 3 usuarios, **0 invasores**, 16 escoltas, 120 fotos, 63 pontos, 11 vigilantes. Nada alterado.

### Migration 101 - `hotfix_escalada_gestor_administrador`

**O quê:** `redefinir_senha_usuario` passa a conferir o perfil do **alvo**, não só o de quem chama.

**Por quê:** a função só validava que o chamador era administrador ou gestor. Um gestor podia redefinir a senha de um administrador e entrar como ele. O sistema tem um gestor (Bruno) e dois administradores.

**Regra nova:** apenas um administrador redefine a senha de outro administrador.

### Migration 102 - `search_path_funcoes`

**O quê:** `SET search_path = public, pg_temp` nas 9 funções que estavam com `proconfig` nulo.

**Por quê:** função com `search_path` mutável pode ser induzida a resolver um nome para um objeto plantado por quem a chama.

### Migration 103 - `revoke_trigger_function_anon`

**O quê:** `REVOKE EXECUTE` de `anon` e `PUBLIC` em `registrar_historico_status_escolta`.

**Por quê:** é `SECURITY DEFINER` e função de trigger. Ninguém precisa chamá-la diretamente. Será removida na Fase 4 junto com a trigger.

### Resultado nos advisors de segurança

| Aviso | Antes | Depois |
|---|---|---|
| `function_search_path_mutable` | 9 | **0** |
| `anon_security_definer_function_executable` | 9 | **0** |
| `authenticated_security_definer_function_executable` | 9 | 9 (esperado: as políticas precisam) |
| `rls_disabled_in_public` | 33 | 33 (Fase 2) |
| `policy_exists_rls_disabled` | 32 | 32 (Fase 2) |
| `auth_leaked_password_protection` | 1 | 1 (Fase 2) |
| **Total** | **93** | **75** |

### Código

| Arquivo | Mudança | Motivo |
|---|---|---|
| `app/dashboard/relatorios/pdf/page.tsx` | Conteúdo movido para `RelatoriosPDFConteudo`, com `export default` envolvendo em `<Suspense>` | `useSearchParams()` sem limite de Suspense fazia `next build` **falhar na pré-renderização**. O build nunca tinha passado: não existia `.next/BUILD_ID` |
| `.eslintrc.json` | Criado (`next/core-web-vitals` + `next/typescript`) | Não existia nenhuma configuração de ESLint, então `npm run lint` não rodava e o gate de verificação era fictício |
| `tsconfig.json` | `exclude` passa a incluir `.claude` e `database/_legado_v1` | A cópia obsoleta em `.claude/worktrees/` estava sendo typecheckada. **`.next` não foi excluído**, porque o `include` depende de `.next/types/**/*.ts` para os tipos de rota do Next 14 e o `exclude` vence o `include` |
| `app/dashboard/page.tsx` | Dois `<a>` para rotas internas viram `<Link>` | Erro de lint `no-html-link-for-pages` |
| `app/dashboard/sistema/telegram/page.tsx` | Aspas escapadas como `&quot;` | Erro de lint `react/no-unescaped-entities` |
| `indicadores`, `mapa`, `relatorios` | `let` para `const` em 3 variáveis nunca reatribuídas | Erro de lint `prefer-const` |
| `components/ui/textarea.tsx` | `interface` vazia vira `type` | Erro de lint `no-empty-object-type` |

**Verificação:** `npx tsc --noEmit` exit 0. `npx next build` **verde**, pela primeira vez no projeto.

Achados confirmados pelo próprio lint, que reforçam o diagnóstico do plano: `CabecalhoLogos` definido e nunca usado, e `paginaAtual`/`totalPaginas` do rodapé declarados e nunca recebidos.

### Pendências da Fase 0

| Item | Situação |
|---|---|
| `SUPABASE_SERVICE_ROLE_KEY` | **Bloqueado.** Precisa ser copiada do painel do Supabase. A Fase 5 depende dela |
| Backup lógico com teste de restauração | A fazer antes da Fase 2 |
| Branch do Supabase para validar RLS | A fazer antes da Fase 2 |
| Regerar `types/supabase.ts` | Fase 1 |

---

## 2026-08-19 - Fases 1, 3, 4 (parcial) e 6.1

### Fase 1 - Reconciliar o banco

- Os 7 arquivos SQL v1 e o seed foram para `database/_legado_v1/`, com um README explicando que descrevem um schema que **nunca existiu** neste banco, e alertando que `007` redefine `auth.uid()` recursivamente e quebraria toda a autenticação se executado.
- `types/supabase.ts` regenerado a partir do banco real: **805 -> 1981 linhas**. Passa a conhecer `chat_mensagens`, que era usada pelo código e não existia nos tipos.

### Fase 3 - Máquina de estados única, com a etapa nova

**Migrations 110, 111 e 112.**

- `escoltas.fluxo_versao SMALLINT NOT NULL DEFAULT 2`, com as 16 escoltas existentes marcadas como `1`. Sem isso, as 3 escoltas em `retornando` travariam para sempre, porque não têm nem podem ter o ponto de trânsito de retorno.
- CHECK de status aceita `em_transito_retorno`.
- `dom_tipos_ponto` ganha `transito_retorno` e `retorno`. O segundo resolve a colisão em que `base_retorno` servia a dois eventos diferentes.
- Trigger de transição reescrita com o mapa completo. Corrige o erro relatado e acrescenta as arestas do retorno. Escolta `fluxo_versao = 1` continua podendo pular as etapas de trânsito.
- Trigger nova `tr_exigir_transito_retorno`: `retornando -> na_base` só passa se existir ponto `transito_retorno`. Vale só para `fluxo_versao = 2`.

**Código.** `lib/fluxo-escolta.ts` passa a ser a fonte única: status, rótulos, classes de badge, transições válidas, próximo status, as 9 etapas e o tipo de ponto por status. Antes havia quatro definições divergentes. A tela de detalhe passou a importar daqui.

Etapa nova na interface: estado, handler `handleIniciarTransitoRetorno`, diálogo com GPS e fotos, e os botões "Iniciar Trânsito de Retorno" e "Confirmar Retorno".

**Teste de fluxo executado no banco:**

| Caso | Resultado |
|---|---|
| `na_origem -> em_transito_destino` (o erro relatado) | PASSOU |
| `no_destino -> em_transito_retorno` (etapa nova) | PASSOU |
| Concluir retorno **sem** o ponto de trânsito | BLOQUEADO |
| Concluir retorno **com** o ponto | PASSOU |
| Transição inválida (`finalizada -> em_andamento`) | BLOQUEADO |
| Escolta antiga (v1) conclui sem o ponto novo | Não travou |
| Dados de teste removidos | OK |

Distribuição das 16 escoltas conferida antes e depois: idêntica.

### Fase 4 (parcial) - Fotos obrigatórias

- Guarda bloqueante nos cinco handlers que rotulavam a foto como obrigatória e aceitavam sem: saída da base, chegada na origem, trânsito ao destino, chegada no destino e chegada na base.
- **`handleChegadaBase` corrigido.** A foto era capturada e descartada: `uploadFoto` nunca era chamado e o insert do ponto não tinha `foto_id`. É a causa dos 12 pontos `base_retorno` sem foto.
- `uploadFotosPonto` novo, respeitando o limite de 5 por ponto.
- Os pontos de retorno passam a gravar `observacoes` como JSON com `foto_ids`, no mesmo formato já usado pelas paradas.

### Fase 6.1 - Os quatro defeitos do relatório PDF

Todos no mesmo arquivo, e precisavam sair juntos: consertar um revelava o próximo.

| # | Defeito | Correção |
|---|---|---|
| 1 | `select` pedia `papel`, coluna inexistente | `papel_na_escolta`, e a interface TypeScript junto |
| 2 | `.in('escolta_id', ...)` sobre `checklists`, que não tem essa coluna | Sem viatura, devolve vazio em vez de consultar |
| 3 | Sub-select de veículos não pedia `id`, `veiculo_id` nem a placa | Acrescentados. `escVeicIds` era sempre vazio e a seção Frota mostrava sempre `—` |
| 4 | `checklist_respostas` sem alias, mas o render lê `c.respostas` | Alias `respostas:` |

**Comprovação por HTTP:**

```
ANTES:  GET .../escoltas?select=id,efetivo:escolta_efetivo(papel)
        HTTP 400  {"code":"42703","message":"column escolta_efetivo_1.papel does not exist"}

DEPOIS: GET .../escoltas?select=...papel_na_escolta...veiculo:veiculos(placa,modelo)
        HTTP 200  dados reais, com placa e efetivo preenchidos
```

### Verificação

`npx tsc --noEmit` exit 0. `npx next build` compilado com sucesso, `.next/BUILD_ID` presente.

---

## 2026-08-19 - Fase 5: Cadastro de usuário e conserto das contas

Feito **sem** a `SUPABASE_SERVICE_ROLE_KEY`. Eu havia tratado a chave como bloqueio e estava errado: o acesso privilegiado ao banco permite corrigir a própria função de criação, o que resolve a causa em vez de contorná-la.

### Diagnóstico comprovado por probe HTTP

Login com senha propositalmente errada, antes de qualquer alteração:

| Conta | HTTP | Leitura |
|---|---|---|
| laudenirjunior@gmail.com | **400** | credencial inválida, conta sadia |
| douglasbraido@... | **500** | GoTrue quebra antes de conferir a senha |
| bruno@grupoesquematiza... | **500** | idem |

O 500 confirma o defeito das colunas de texto nulas. Depois do reparo, as três devolvem 400.

### Migration 120 - reparar as contas

Dois defeitos, ambos presentes:

1. `email_change`, `email_change_token_new` e outras colunas de texto estavam **NULL**. O GoTrue as lê em tipo não anulável e devolve 500. Normalizadas para string vazia, como na conta que funciona. `confirmation_token` e `recovery_token` estavam com hash preenchido e foram zerados.
2. **Sem linha em `auth.identities`.** O login por e-mail resolve o usuário por ela. Criada no formato do provider `email`.

Senha definida como `123456` com troca obrigatória.

**Resultado:** Douglas e Bruno fazem login e recebem token. As três contas agora têm `identities = 1` e `last_sign_in_at` preenchido. Douglas e Bruno nunca tinham conseguido entrar.

### Migration 121 - `criar_usuario_por_login`

Função nova com a assinatura do cadastro reduzido: nome, CPF, telefone e perfil.

- Gera o login `primeiro_ultimo`, sem acento, com desambiguação por sufixo numérico.
- E-mail interno `<login>@operador.local`, invisível ao usuário. A tela de login já completa o domínio quando não há `@`.
- Cria `auth.users` **com todas as colunas de texto preenchidas** e a linha em `auth.identities`. É o que faltava na função antiga.
- Valida CPF (11 dígitos e unicidade), nome e perfil.
- Senha `123456` com `troca_senha_obrigatoria = true`.
- Nasce sob a regra de classe da Fase 0: guarda `IS NULL OR`, `REVOKE` de `anon` e `PUBLIC`, `search_path` fixado.

### Teste de ponta a ponta executado

| Passo | Resultado |
|---|---|
| Admin cria usuário com 4 campos | HTTP 200, login `jose_teste` gerado |
| Login com o login gerado e `123456` | **OK**, token emitido, identities 1 |
| Trocar por senha de 6 caracteres | HTTP 200 |
| Login com a senha nova | **OK** |
| CPF com menos de 11 dígitos | recusado |
| CPF duplicado | recusado |
| Sem nome / sem perfil | recusados |
| Anônimo tenta criar | **HTTP 401** |
| Usuário de teste removido | OK |

### Código

| Arquivo | Mudança |
|---|---|
| `utils/validators.ts` | `validarSenha` passa a exigir só o mínimo de 6, sem complexidade, e proíbe reusar a provisória. Constantes `SENHA_MINIMO` e `SENHA_PROVISORIA` |
| `app/auth/trocar-senha/page.tsx` | Usa `validarSenha` em vez do 8 fixo |
| `app/dashboard/usuarios/page.tsx` | Formulário de 4 campos. Campo de e-mail removido. CPF obrigatório com máscara e validação em tempo real pelo `validarCPF`, que existia e nunca era usado. Telefone com máscara. Mostra o login previsto e a senha provisória antes de salvar. Chama `criar_usuario_por_login` |

### Ressalva registrada

A RPC manipula tabelas internas do GoTrue (`auth.users` e `auth.identities`). Funciona e está testada, mas é acoplada à estrutura interna do Supabase. Quando a `SUPABASE_SERVICE_ROLE_KEY` estiver configurada, o caminho suportado é migrar para uma Route Handler com `auth.admin.createUser()`. A função atual fica como está até lá.

### Verificação

`tsc` exit 0, `next build` compilado, 7 rotas testadas com HTTP 200.

---

## 2026-08-19 - Fase 2 (RLS), Fase 6 (impressão) e Fase 7 (honestidade dos indicadores)

### Fase 2 - RLS: substituir as políticas e ligar, em três lotes

O diagnóstico dizia "políticas criadas porém inertes". Estava incompleto: **33 das 78 políticas tinham predicado `true`**, e como políticas permissivas são combinadas por OU, elas anulavam as restritas na mesma tabela. Ligar RLS sem trocá-las teria zerado os advisors sem proteger nada.

**Defeito estrutural encontrado nas políticas antigas.** Elas escopavam por efetivo com `JOIN usuarios u ON u.id = ee.vigilante_id`, mas `escolta_efetivo.vigilante_id` referencia `vigilantes(id)`, não `usuarios(id)`. Essas políticas nunca casavam nada. Se eu tivesse apenas removido as permissivas, o operador ficaria sem ver a própria escolta. Criei `sou_do_efetivo()` e `sou_do_efetivo_veiculo()` com o caminho correto, passando por `vigilantes.usuario_id`.

| Migration | Lote |
|---|---|
| 130 | Helpers de efetivo |
| 131 | `usuarios` (não tinha política nenhuma) + trigger contra autopromoção |
| 132 | `clientes`, `vigilantes`, `fotos` |
| 133 | `escoltas`, `escolta_veiculos`, `escolta_efetivo`, `escolta_armamentos` |
| 134 | Dados de campo: pontos, checklists, ocorrências, emergências, presenças, histórico, rastreamento |
| 135 | Domínio e sistema: `dom_*`, veículos, armamentos, modelos, auditoria, notificações, chat |
| 136 | Revoke das funções de trigger e da RPC obsoleta |

**Cuidado deliberado em duas tabelas.** `usuarios` precisa permitir a leitura da própria linha, porque `useAuth.ts:17-23` resolve o perfil da sessão com select direto e `layout.tsx:107` bloqueia a renderização se voltar vazio. `dom_perfis` precisa continuar legível por autenticado, porque `layout.tsx:126` filtra todo item de menu por ele. Negar qualquer uma das duas trancaria o operador fora do sistema ou deixaria a navegação vazia.

**Verificação com JWT real de cada perfil**, antes e depois:

| Tabela | anon antes | anon depois | operador depois | admin |
|---|---|---|---|---|
| `usuarios` | 4 | **0** | 1 (a própria) | 4 |
| `clientes` | 5 | **0** | 1 (o da escolta dele) | 5 |
| `vigilantes` | 11 | **0** | 3 (o efetivo dele) | 11 |
| `fotos` | 120 | **0** | 1 | 120 |
| `escoltas` | 16 | **0** | 1 | 16 |
| `pontos_controle` | 63 | **0** | 1 | 63 |

**Testes de violação:**

| Tentativa | Resultado |
|---|---|
| Operador se promove a administrador | **HTTP 400**, "Voce nao pode alterar o proprio perfil de acesso" |
| Operador lê o CPF de outro usuário | `[]` |
| Operador grava ponto na própria escolta | **HTTP 201** |
| Operador grava ponto em escolta alheia | **HTTP 403**, viola a política |
| Operador resolve o próprio perfil (useAuth) | funciona |
| Operador lê `dom_perfis` (menu) | funciona |

**Advisors: 93 -> 14, e nenhum ERROR.** Os 13 WARN restantes são `SECURITY DEFINER` executável por autenticado, o que é necessário: as políticas chamam os resolvedores e as RPCs precisam ser chamáveis. O 14º é a proteção contra senha vazada, que conflita com a senha `123456` decidida.

**33 de 33 tabelas com RLS ligada.** 70 políticas, 52 usando a forma `(select fn())` que vira InitPlan e é avaliada uma vez por consulta em vez de por linha.

### Fase 6 - Impressão

`app/print.css` novo, importado pelo `globals.css`, então vale para **todas** as páginas. Antes só existiam dois blocos inline nas duas telas dedicadas, e imprimir qualquer outra saía com sidebar, topbar e bottom nav.

Cobre: `@page` A4 com margem inferior maior para reservar espaço ao rodapé fixo; variante paisagem por classe; `print-color-adjust` em `*` e não só em `body`; `thead` repetido; `break-inside: avoid` em linha, imagem e card; título com `break-after: avoid` para não ficar órfão; `orphans`/`widows`; expansão de link externo; contêiner com rolagem aberto; animação e sombra desligadas; e numeração de página com `counter(page)`.

Corrigido em `relatorios/pdf`: `@page { margin: 0 }`, que jogava o conteúdo na área não imprimível e fazia o rodapé fixo sobrepor o texto; e `page-break-after: always` em toda seção, que gastava uma folha para uma seção de cinco linhas.

Conferido que as regras chegam ao CSS final do build, e não são descartadas pelo `@import`.

### Fase 7 - Honestidade dos indicadores

| Problema | Correção |
|---|---|
| Setas de tendência eram comparação com limiar (`taxaConclusao >= 80 ? 'up' : 'down'`), lidas como variação de período | Removidas. Sem base de comparação, não se desenha seta |
| "Taxa SLA: 100%" quando não havia nenhuma escolta ativa | Passa a exibir traço e a legenda "nenhuma escolta ativa agora" |
| Badge "LIVE" em dado estático, sem realtime nem polling | Vira "PERÍODO" e "AGORA" |
| Gráfico de 12 meses com fator `* 1.2` na altura, fazendo o mês de pico vazar o trilho | Fator removido |

### Verificação

`tsc` exit 0, `next build` compilado, **18 rotas em HTTP 200 com a RLS ligada**. Dados de teste removidos: 3 usuários, 11 vigilantes, 16 escoltas, 63 pontos, 120 fotos, iguais ao início.

---

## 2026-08-19 - Fechamento: cadastro de vigilante, documentação e testes

### Migration 140 - `cadastrar_operador_com_identity`

`cadastrar_operador`, usada ao cadastrar um vigilante em `/dashboard/cadastros`, tinha **o mesmo defeito** da função de usuário: inseria em `auth.users` sem criar `auth.identities` e sem preencher as colunas de texto do GoTrue. Todo vigilante cadastrado pela tela nasceria sem conseguir entrar.

Corrigida preservando o corpo, com o mesmo método da migration 100: lê a definição, insere só o que falta e aborta se os padrões esperados não forem encontrados.

**Teste de ponta a ponta:** cadastrar vigilante devolveu HTTP 200 com `login: vigilante_prova`, e o login com `123456` funcionou, com `identities: 1`. Dados de teste removidos.

### Verificações estruturais, todas passando

| Verificação | Resultado |
|---|---|
| Tabelas sem RLS | nenhuma |
| `SECURITY DEFINER` executável por `anon` | nenhuma |
| Política com predicado `true` em tabela sensível | nenhuma |
| RPC sem a guarda `IS NULL OR` | nenhuma |
| Conta sem `auth.identities` | nenhuma |

### Documentação

Pasta `docs/` criada, para ser recortada ao final:

| Arquivo | Conteúdo |
|---|---|
| `00 - INDICE.md` | Índice |
| `01 - Design System.md` | Paleta Navy, tokens, e o estado real (duas paletas convivendo, ~1840 hexes inline, CSS morto) |
| `02 - Skills e Metodologia.md` | O ciclo de crítica adversarial e as notas de cada rodada, com os erros que ele pegou |
| `03 - Arquitetura Atual.md` | Schema real, funções, triggers, RLS, storage e os débitos conhecidos |
| `04 - Fluxo Operacional.md` | A jornada de 9 etapas e as regras de foto |
| `05 - Decisoes Tecnicas.md` | Cada decisão com a alternativa descartada e o custo assumido |
| `06 - Guia de Impressao.md` | Como as folhas de impressão funcionam |
| `07 - Runbook.md` | Setup, variáveis, cadastro, recuperação de senha e diagnóstico |

### Testes

`database/testes/` com dois arquivos idempotentes: o fluxo das 9 etapas com as tentativas de violação, e as cinco verificações estruturais da RLS. `database/migrations/README.md` documenta as 17 migrations aplicadas e a regra obrigatória para funções `SECURITY DEFINER` novas.

### O que continua pendente

| Item | Motivo |
|---|---|
| Gráficos nos indicadores | Só as correções de honestidade foram feitas |
| Varredura página a página | Duas paletas, ~1840 hexes inline, acessibilidade |
| Autenticação em `/api/telegram` e `/api/ai/melhorar-texto` | Continuam aceitando chamada sem sessão |
| `middleware.ts` | Continua com `matcher: []` |
| Bucket `fotos` público | Fechar quebraria o `sendPhoto` do Telegram |
| Histórico gravado em dobro | Não corrigido |
| Fila offline | Não existe |

---

## 2026-08-19 - Correção das regressões apontadas na revisão

Uma revisão adversarial da implementação deu **nota 5** e apontou regressões que eu havia introduzido. As bloqueantes foram corrigidas.

### R1 - A tela de Campo travaria toda escolta nova, e falsificava histórico

`campo/page.tsx` mantinha o próprio mapa de status, com `no_destino -> retornando`. A trigger nova só aceita essa aresta para `fluxo_versao = 1`, e o default é 2. **Toda escolta criada a partir de agora travaria em `no_destino` justamente na tela para onde o operador é redirecionado.**

Pior: `:431` fazia `await sb.from('escoltas').update(...)` **sem ler o erro**. A trigger recusava, o código seguia e inseria a linha de histórico afirmando uma transição que não aconteceu. O operador via sucesso, a escolta não andava e o histórico ficava falso.

Corrigido: mapa derivado de `lib/fluxo-escolta.ts`, tipos de ponto `transito_retorno` e `retorno` acrescentados, jornada com 8 passos, e o update passa a ler o erro e a usar precondição de status antes de gravar qualquer coisa.

O upload de foto em `:340` também engolia a falha e deixava o status avançar sem foto. Agora lança.

### R2 - O cadastro novo criava operadores que a RLS trancava

`criar_usuario_por_login` não criava linha em `vigilantes`. Toda a RLS de campo depende de `sou_do_efetivo()`, que caminha `escolta_efetivo -> vigilantes.usuario_id -> usuarios.auth_user_id`. Operador sem vigilante não enxergava escolta nenhuma: tela de Campo permanentemente vazia.

Migration 152: a função passa a criar o vigilante vinculado quando o perfil é operador. Testado, devolve `vigilante_id: CRIADO`.

Registro do que **não** foi resolvido: os 11 vigilantes existentes têm `usuario_id` nulo. Não é backfill possível, porque são pessoas sem conta no sistema (há 3 usuários, todos de gestão). Quando algum deles precisar de acesso, o cadastro tem de ser feito pelo fluxo que cria o vínculo.

### S1 - A escalada gestor para administrador continuava aberta, e por uma porta que eu mesmo abri

A migration 121 aceitava **qualquer** `p_perfil_id`. Como a senha inicial é a constante `123456`, um gestor criava uma conta de administrador e entrava nela. A trigger `impedir_autopromocao` era só de UPDATE, não cobria INSERT.

Migration 151: trigger `BEFORE INSERT` em `usuarios` impedindo criação de perfil administrador por quem não é administrador.

```
GESTOR tenta criar ADMINISTRADOR -> HTTP 400, "Apenas um administrador pode criar outra conta de administrador"
GESTOR cria OPERADOR             -> HTTP 200
```

### S2 - Qualquer usuário logado apagava qualquer foto

As políticas do bucket eram `USING (bucket_id = 'fotos')` para `authenticated`, em DELETE e UPDATE. Em cadeia de custódia isso invalida o acervo: qualquer operador apagava prova de escolta alheia.

Migration 150: apagar e sobrescrever passam a exigir perfil de gestão.

**O bucket continua público para leitura.** Fechar quebraria o `sendPhoto` do Telegram, que busca a URL anonimamente. Continua pendente.

### R3, R4 - Nome do autor sumia da interface para central e operador

A política restrita de `usuarios` fazia todos os embeds `autor:usuarios!fk(nome_completo)` voltarem null, na timeline, nos relatórios e nas notificações, e deixava a lista de contatos do chat vazia. Para o perfil central, que monitora todas as escoltas, é perda direta de função.

Migration 153: leitura ampla entre autenticados. **Trade-off assumido e comentado na própria política:** expõe CPF e telefone entre funcionários. É sistema interno, todos são da mesma empresa, e o estado anterior era qualquer anônimo lendo tudo. A escrita continua restrita e a autopromoção continua bloqueada.

### R5, R6 - Telas fingiam ter salvo

Com RLS ligada, UPDATE ou DELETE negado devolve 204 com zero linhas e **sem erro**. O diálogo fechava, a lista recarregava igual, e o usuário achava que tinha salvo. Corrigido em `cadastros/page.tsx` (cliente) e `usuarios/page.tsx` (bloquear/desbloquear) com `.select('id')` e checagem de linhas afetadas.

### R7 - A etapa nova era invisível para contagem, filtro e mapa

Sobravam **15 arrays de status literais** sem `em_transito_retorno`, em 9 arquivos. A escolta sumia do mapa ao vivo e da lista durante a etapa nova, e o check-in periódico ficava escondido justamente na perna de estrada. Todos corrigidos, nenhum restante.

### Ainda pendente da revisão

| Item | Motivo |
|---|---|
| Bucket público para leitura | Fechar quebra o Telegram; exige `multipart` e URL assinada |
| `handleParada` sem exigir foto e com GPS 0,0 | Não corrigido |
| `fotos_select` sem cobrir checklist, presença e ocorrência | Não corrigido |
| Histórico gravado em dobro | Não corrigido |
| Rotas de API e `middleware.ts` | Não corrigidos |
| `utils/constants.ts` com definição antiga de status | Não removida |

### Verificação

`tsc` exit 0, `next build` compilado, rotas em 200. Dados iguais ao início: 3 usuários, 11 vigilantes, 16 escoltas, 120 fotos, 63 pontos, 44 efetivo.

---

## 2026-08-19 - Fechamento dos pendentes

### Rotas de API: de abertas para autenticadas

`lib/api-auth.ts` novo, com guarda de sessão, limite por usuário e escape de HTML.

| Chamada | Antes | Depois |
|---|---|---|
| `POST /api/ai/melhorar-texto` | **200** | **401** |
| `POST /api/telegram` | **200** | **401** |
| `GET /api/telegram?action=me` | **200** | **401** |
| `GET /api/telegram?action=updates` | **200** | **401** |

Além da sessão:

- **`chat_id` deixa de vir do cliente.** Era possível usar o bot para mandar mensagem a qualquer destino. Agora é resolvido no servidor a partir da escolta; um `chat_id` explícito só é aceito de administrador ou gestor.
- `GET` restrito a administrador e gestor. O `?action=updates` despejava as conversas recentes do bot.
- **HTML escapado** em 7 pontos de interpolação. Dado do usuário ia direto para `parse_mode: HTML`: um `<` quebrava a mensagem e uma tag `<a href>` virava link de phishing no canal de operações.
- Limite de 20 requisições por minuto na IA e 30 no Telegram, por usuário.
- O corpo de erro da OpenAI deixa de ser repassado ao cliente: vazava organização, projeto e detalhe de cota.

### `middleware.ts`: de inerte para ativo

Tinha `matcher: []` e nunca rodava. O comentário justificava com `@supabase/ssr@0.0.10`, mas o projeto está em `^0.12.0`, que persiste sessão em cookie. A justificativa estava obsoleta havia meses.

Agora renova a sessão a cada navegação e barra quem não está autenticado antes de a página existir:

```
/dashboard            307 -> /auth/login?de=%2Fdashboard
/dashboard/campo      307
/dashboard/usuarios   307
/auth/login           200
```

Usa `getUser()`, que revalida o token no servidor, e não `getSession()`, que apenas lê o cookie e aceitaria um token forjado.

### `handleParada`

Passa a exigir foto, como todo ponto do fluxo, e a **bloquear quando não há GPS**. Antes gravava `latitude 0, longitude 0` quando o sinal falhava, o que põe o ponto no golfo da Guiné. Ponto de controle sem coordenada real não serve como prova.

### `fotos_select` completa

A política só reconhecia a foto por `criado_por` ou por `pontos_controle.foto_id`. Ficavam de fora checklist, presença e ocorrência: um operador não via a foto de checklist registrada pelo colega da mesma escolta. Agora cobre os quatro caminhos.

### Histórico em dobro, resolvido

| Métrica | Antes | Depois |
|---|---|---|
| Total de linhas | 111 | **71** |
| `agendada -> em_pre_inicio` | 19 linhas / 13 escoltas | **13 / 13** |
| `em_andamento -> na_origem` | 17 / 11 | **11 / 11** |
| `retornando -> na_base` | 11 / 6 | **6 / 6** |

Uma linha por escolta por transição, como deve ser. A consolidação preservou a linha com `status_anterior` correto e trouxe autor, observação e GPS da outra.

A trigger `tr_registrar_historico_status` foi removida: o app continua gravando, e só ele tem observação, autor e GPS. **Contrapartida:** escrita feita fora do app não deixa rastro. O controle é a view `vw_historico_divergente`, que aponta escolta cujo status não bate com a última linha do histórico. Hoje retorna vazia.

Um detalhe do processo: a primeira tentativa de deduplicação não funcionou. Meu `UPDATE` preencheu `alterado_por` e, com isso, o `DELETE` seguinte não encontrou mais os pares, porque o critério era justamente `alterado_por IS NULL`. Refeito na ordem certa.

### `utils/constants.ts`

Removidas `STATUS_ESCOLTA`, `TIPOS_PONTO`, `LABELS_STATUS`, `LABELS_PONTO` e `TRANSICOES_VALIDAS_STATUS`. Eram a quinta definição divergente de status, sem a etapa nova. Nenhum arquivo importava desse módulo.

### Verificação final

| Item | Resultado |
|---|---|
| Tabelas sem RLS | nenhuma |
| `SECURITY DEFINER` executável por `anon` | nenhuma |
| Quem apaga foto no storage | só gestão |
| Contas sem `auth.identities` | nenhuma |
| Escoltas com histórico divergente | nenhuma |
| Fluxo das 9 etapas | passa |
| Conclusão sem ponto de trânsito | bloqueada |
| `tsc`, `build` | limpos |
| APIs sem sessão | 401 |
| Dashboard sem sessão | 307 |

### O que continua pendente

| Item | Motivo |
|---|---|
| Bucket `fotos` público para leitura | Fechar exige trocar `getPublicUrl` por URL assinada em 9 pontos e enviar bytes ao Telegram em `multipart` |
| Gráficos nos indicadores | Só as correções de honestidade foram feitas |
| Varredura página a página | Duas paletas, ~1840 hexes inline, acessibilidade |
| `viaturas[0]` em 19 pontos | 2 escoltas têm 2 viaturas; a segunda não recebe ponto |
| Fila offline | Não existe |
| 4 rotas órfãs | 1364 linhas não removidas |

---

## 2026-08-19 - Commit e verificação final

Commit `5a6c198` na branch `fase0-seguranca`: 49 arquivos, 4058 inserções.

O arquivo `types/supabase.ts.antigo`, backup meu da geração de tipos, foi retirado do commit e apagado. Nenhum arquivo `.env` entrou.

### Correção da view de reconciliação

`vw_historico_divergente` acusava 3 escoltas como divergentes. Era falso positivo meu: são escoltas em `agendada` que nunca mudaram de status, e por isso nunca geraram histórico. A view passou a exigir que a escolta tenha saído do estado inicial. Agora retorna vazia.

### Verificação final

| Verificação | Resultado |
|---|---|
| Tabelas sem RLS | nenhuma |
| `SECURITY DEFINER` executável por `anon` | nenhuma |
| Política com `true` em tabela sensível | nenhuma |
| Conta sem `auth.identities` | nenhuma |
| Histórico divergente | nenhum |
| Histórico total | 71 linhas (eram 111, com 40 duplicatas) |
| Dados | 16 escoltas, 120 fotos, 63 pontos, 3 usuários |
| `tsc --noEmit` | exit 0 |
| `next build` | compilado |
| Rotas do dashboard sem sessão | 307 |
| Rotas públicas | 200 |
| APIs sem sessão | 401 |
| Árvore de trabalho | limpa |

### Push

**Não realizado.** O comando foi bloqueado pelo classificador de permissões do ambiente. O commit está local, íntegro e verificado. O push precisa ser executado por Pecanha:

```bash
cd "C:/Users/Laudenir/Documents/00 - Projetos Vibe/escolta-armada/escolta-armada"
git push -u origin fase0-seguranca
```
