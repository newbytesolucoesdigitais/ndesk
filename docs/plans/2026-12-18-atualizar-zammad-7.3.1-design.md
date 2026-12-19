# Planejamento: atualizar o NDesk do Zammad 7.0.0 para o 7.3.1

- **Task:** [NDESK-75](https://plane.byte.newbyte.net.br/engenharia/browse/NDESK-75/)
- **Data:** 2026-12-18 · **Fase:** Planning
- **Status:** spec aprovado pelo Cauã em 2026-12-18, depois do grill (seção 11) e da revisão do GPT-6 Astra (seção 12)
- **Base:** `newbyte-stable` @ `cdeafd6d32` (Zammad 7.0.0 + customizações New Byte)
- **Alvo:** Zammad `7.3.1` (`4da8472dda`, 2026-12-02), a release mais recente em 2026-12-18

> **Atualização na execução (2026-12-18).** Os números da seção 2 foram medidos sem a distribuição de atendimentos
> (NDESK-70), que entrou na `newbyte-stable` no mesmo dia, antes do planejamento. Com ela são 36 conflitos. A
> estratégia e as decisões não mudam; o inventário da seção 3 ganhou uma linha.

## 1. Objetivo

Levar o NDesk ao Zammad 7.3.1 sem perder nada do que foi construído no fork, e deixar um processo de
sincronização que possa ser repetido nas próximas versões.

### Por que agora

- São 2.429 commits de atraso em relação ao upstream.
- O `BREAKING_CHANGES.md` do 7.1 ao 7.3 cita 11 advisories de segurança (GHSA) corrigidos depois da nossa base.
- A última release da linha 7.0 é a 7.0.3, de 2026-06-25.

## 2. O que medimos

Simulação feita em clone descartável; nenhuma branch do repo foi alterada.

| Medida | Resultado |
|---|---|
| Nosso delta sobre o Zammad | 146 arquivos (63 novos, 83 modificados) |
| Delta do upstream até o 7.3.1 | 7.796 arquivos, 72 migrations novas |
| Arquivos alterados pelos dois lados | 52 |
| Conflitos com `git merge` direto | **299** |
| Conflitos com a base correta | **24** |

### Por que o merge direto infla os conflitos

A `stable-7.0` saiu do `develop` antes do release. O ancestral comum que o git encontra é `e1f693f1f2`
(2026-02-09), e não o ponto real do nosso fork, `ab53d4894e` (2026-03-06). O git trata como "nosso" o que é
código do próprio Zammad 7.0.

Informando `ab53d4894e` como base, sobram os conflitos reais. O resultado difere do 7.3.1 em 145 arquivos,
todos do nosso inventário. O único que sai da lista é o `.ruby-version`, que ficou igual ao do upstream.

### Salto direto ou por etapas

| Alvo | Conflitos |
|---|---|
| 7.0.3 | 1 |
| 7.1.3 | 10 |
| 7.2.4 | 22 |
| **7.3.1** | **24** |

**Decisão proposta: salto direto para o 7.3.1.** Passar pelo 7.2.4 resolveria quase os mesmos conflitos e
exigiria QA e deploy extras.

## 3. O que precisa continuar funcionando

| Customização | Risco | Motivo |
|---|---|---|
| Player e gravador de áudio | **Alto** | Download passou a streaming sem `Range`; a CSP nova não tem `media_src blob:` |
| NDesk em iframe no NChat (NDESK-60) | **Alto** | O upstream agora fixa `frame-ancestors 'self'` |
| Resposta só por telefone (UI clássica) | Médio | As travas em `email_reply.coffee` e `note.coffee` sobrevivem ao merge, mas o upstream mudou bastante o arquivo |
| Resposta só por telefone (apps Vue) | **Alto** | O celular é redirecionado para `/mobile`; em `/desktop` a regra mudou para `useArticleReply.ts` e some sem reaplicação |
| Throttle de login e senha (NDESK-45) | **Alto** | Reescrito em `RackAttackSetup`; o upstream não lê corpo JSON |
| Distribuição de atendimentos N1/N2 (NDESK-70) | **Alto** | 12 conflitos em macro, trigger e validação; no app Vue, o lote passou a gravar ticket por ticket |
| Quote-reply estilo WhatsApp | Médio | `email_reply.coffee`, `article_new.coffee` e o sanitizador mudaram bastante |
| CSAT (Nota de Resolução e Nota de Atendimento, API, popup) | Médio | Conflito em `settings.rb`; `tickets_controller` e `ticket.rb` mudaram |
| Compositor fixo ao rolar, com minimizar e reabertura automática | Médio | Vive em `article_new.coffee` e `zammad.scss`, que mudaram dos dois lados |
| Tema claro da sidebar e logo por tema | Baixo | Só estilos e ícones, mas em `zammad.scss` |
| Coleções da Taskbar | Médio | `taskbar_widget.coffee` é só nosso, mas `singleton.coffee` mudou |
| Busca com query em branco | Baixo | Mergeia limpo; `Service::Search::Result` continua existindo |
| Marca, ícones e tradução pt-BR | Baixo | Conflito pequeno no splash; o `.po` mergeia limpo |
| CI, CD por tag e carimbo de `VERSION` | Médio | Node 22 → 24, pnpm 10 → 12, Dockerfile novo |

## 4. Quebras que o git não acusa

1. **Áudio:** aceitar o `send_download_file` do upstream remove o `Range` (seek e Safari). Reimplementar
   `Range` sobre o streaming novo e manter `media_src :self, :blob`.
2. **Login atrás do Cloudflare Tunnel (risco baixo, falta confirmar):** o Rack 3 decide HTTPS pelo
   `X-Forwarded-Proto`, que o nginx do container sobrescreve. Sem `NGINX_SERVER_SCHEME=https`, logins novos falham
   com "CSRF token verification failed!". Em 2026-12-18 a produção enviou o cookie de sessão pelo tunnel. Com
   `http_type` em `https`, o Rack só envia esse cookie se a requisição for vista como HTTPS, então isso já funciona
   hoje. Falta saber por qual caminho: se for `X-Forwarded-Scheme` ou `X-Forwarded-Ssl`, quebra no 7.3.1. Conferir
   no container do nginx em execução e testar sessão nova no ensaio.
3. **WebSocket (verificado em 2026-12-18):** o login exige origem igual a `<http_type>://<fqdn>`. A produção
   responde `https` e `ndesk.newbyte.net.br`, iguais à URL pública.
4. **Preview do Coolify:** o Dockerfile novo só aceita `COMMIT_SHA` hexadecimal de 8 a 40 caracteres. Nosso
   `docker-compose.yaml` envia o nome da branch, então o build falha.
5. **Triggers, macros, assinaturas e text modules:** placeholders que saem de ticket, artigo, usuário,
   organização e grupo deixam de renderizar, e o update não lista os afetados. Uma segunda regra vale para
   `#{config.…}`: só resolvem settings enviados ao frontend. Esses o update registra no log do Rails, em
   "Templates referring to settings". Também afeta webhooks, link templates, fontes de dados externas e settings.
6. **Busca:** exige Elasticsearch de 8.15 até antes do 10 e **reindex manual**, porque o `zammad-init` só
   reindexa quando o índice não existe. O `rebuild` apaga o índice antes de recriar: a busca fica vazia ou
   incompleta até ele terminar.
7. **Integrações via API:** `DELETE /organizations` exige `admin.organization`; `PUT /settings/:id` só altera o
   valor; busca feita como cliente só encontra conteúdo visível ao cliente. Conferir N8N, NChat e
   accounts-manager.
8. **Smoke test do CD:** o `docker-build.yml` espera HTTP 200 anônimo em `/api/v1/getting_started`. No 7.3.1 esse
   endpoint exige `admin.wizard` quando o sistema já está configurado. O deploy daria certo e o job ficaria vermelho.
   Trocar por `/api/v1/signshow` (200 anônimo no código do 7.3.1; confirmar no ensaio) no CD, nos runbooks de infra e
   em `spec/requests/frame_ancestors_spec.rb`.
9. **Backup ao iniciar:** hoje, recriar o `zammad-backup` gera um backup na hora. Na imagem nova isso vem
   desligado (`BACKUP_ON_START=false`). O backup pré-deploy precisa ser um passo explícito.
10. **Gem duplicada:** nós e o upstream declaramos `benchmark` no `Gemfile`, e o merge mantém as duas linhas
    sem conflito. Remover a nossa.
11. **E-mails não processáveis:** deixam de gerar `FailedEmail` e de aparecer no health check. Viram tickets com o
    título "Unprocessable email" (traduzido), no grupo do canal. Quem acompanha o health check para de ver falhas novas.

## 5. Estratégia de merge

1. Branch `chore/zammad-7.3.1` a partir de `newbyte-stable`.
2. Gerar a árvore com a base correta:
   `git merge-tree --write-tree --merge-base=ab53d4894e newbyte-stable '7.3.1^{commit}'`
3. Registrar o resultado como commit de merge com **dois pais** (`newbyte-stable` e `7.3.1`) e resolver os 24
   conflitos nos commits seguintes da branch, pela lista do `merge-tree`. Procurar só marcadores não basta: um dos
   conflitos é de arquivo apagado no upstream (`.devcontainer/with-selenium/devcontainer.json`). Passo a passo na
   ADR 0002.
4. Na PR, usar sempre **merge commit, nunca squash**: o squash apaga o segundo pai. A revisão é feita sobre o diff
   contra o `7.3.1` (cerca de 145 arquivos), porque o diff da PR terá milhares.
5. Corrigir o `CONTRIBUTING.md`: o guia atual manda rodar `git merge upstream/stable`, o caminho dos 299
   conflitos.

**Alternativas descartadas:** `git merge` direto (299 conflitos, com risco de manter código antigo do Zammad
por engano) e reaplicar commit a commit sobre o 7.3.1 (reescreve a história da `newbyte-stable`).

### Próximas sincronizações

O problema dos conflitos inflados se repete a cada versão, mesmo com os dois pais registrados: cada branch
`stable` do Zammad sai do `develop` e acumula commits próprios (90 na 7.0, 213 na 7.1, 254 na 7.2). A base do
próximo merge deve ser sempre **a última tag do Zammad incorporada** (neste caso, `7.3.1`). Na simulação de uma
atualização seguinte, isso reduziu os conflitos de 269 para 9. Regra e motivos em
`docs/adr/0002-sincronizar-com-zammad-pela-ultima-tag-incorporada.md`.

## 6. Etapas

### Etapa 0: Levantamento em produção (somente leitura)

Script pronto: `docs/plans/2026-12-18-atualizar-zammad-7.3.1-levantamento.sh`. Testado em PostgreSQL 17 temporário
com dados falsos (sem vazar segredo, sem escrever, acusando falha); ainda **não executado em produção**. Precisa de
alguém com acesso SSH ao servidor. Só vale se terminar em `RESULTADO: COMPLETO`.

- [ ] Versões de Elasticsearch, PostgreSQL e Docker Compose
- [x] `http_type` e `fqdn` (conferidos pelo endpoint público em 2026-12-18)
- [ ] `NGINX_SERVER_SCHEME` e `import_mode`
- [ ] Placeholders fora da lista permitida em triggers, jobs, macros, text modules e assinaturas
- [ ] `storage_provider`, para saber se os anexos ficam no banco ou em disco
- [ ] `FailedEmail` pendentes: tratar antes da atualização
- [ ] Todos os canais `::Account`, integrações ativas e filas, para isolar o ensaio
- [ ] Matriz de integrações (usado, não usado ou pendente, com responsável) para os contratos que mudam:
      `DELETE /organizations`, `PUT /settings`, settings lidos por admin delegado, busca como cliente,
      `PUT /online_notifications`, `POST /links/add`, verificação de cadastro sem login automático, feed iCal local,
      datas fora de 1 a 9999, `import_mode` (passa a bloquear quem não tem `admin.maintenance`) e SSO por proxy
      (`auth_sso`: o 7.3 recusa login quando os headers trazem usuários diferentes)
- [ ] Tamanho do banco e espaço em disco

### Etapa 1: Merge

- [ ] Resolver os 24 conflitos (10 de código, schema ou build; 14 de specs, docs, devcontainer e similares)
- [ ] Regenerar o `Gemfile.lock` a partir do lock do 7.3.1 e aceitar Rails 8.1.4.1
- [ ] Conferir o diff contra o 7.3.1: arquivos do inventário, mais os das adaptações, justificados
- [ ] Revisar os patches da NDESK-45 (Rails 8.1) um a um: manter só o que o 7.3.1 ainda não traz

### Etapa 2: Adaptar as customizações

- [ ] Áudio: `Range` sobre streaming e `media_src blob:`
- [ ] CSP: allowlist do NChat junto com o `frame_src` dinâmico do upstream
- [ ] Throttle: leitura de JSON dentro de `RackAttackSetup::PublicEndpoint`, mantendo a correção do `.json`
- [ ] Resposta só por telefone nos apps Vue: reaplicar em `useArticleReply.ts`, conferir `email.ts` e `note.ts` e
  ajustar os specs
- [ ] Corrigir o `NEWBYTE_WORKFLOW.md`, que diz que o NDesk não customiza os apps Vue
- [ ] CSAT, quote-reply e Coleções revisados contra o código novo
- [ ] `UnprocessableEntity` → `UnprocessableContent` no que for nosso

### Etapa 3: Build e CI

- [ ] Node 24 e pnpm 12 no `ci-test.yml`
- [ ] `COMMIT_SHA` válido no `docker-compose.yaml` do Coolify
- [ ] Novo endpoint no smoke test do CD
- [ ] Lint, Vitest, RSpec, Minitest e Brakeman verdes

### Etapa 4: Entrega para o QA

Ambiente de ensaio, restore, isolamento, backup e teste de volta são do **QA**. O que entregamos:

- [ ] Branch com CI verde. O CI só gera imagem na `newbyte-stable` e em tags, então o QA builda a partir da branch:
      `docker build --build-arg COMMIT_SHA=$(git rev-parse HEAD) -t ndesk:7.3.1-ensaio .`
- [ ] Roteiro de QA por customização (tabela da seção 3)
- [ ] Avisos abaixo, já publicados no sub-item QA (NDESK-78)

**Avisos para o QA:**

- **Nunca subir o `zammad-scheduler` com os canais reais do backup.** Ele consome os e-mails dos clientes antes da
  produção. Bloquear a saída de rede da VM e desativar canais, webhooks e integrações antes de subir o app, e de novo
  a cada restore. O runbook de 2026-07-24 (PR #24) sobe o scheduler: não seguir o passo 3 dele como está.
- O ambiente precisa de HTTPS em um endereço de `newbyte.net.br`, com `fqdn` e `http_type` ajustados. Áudio, iframe do
  NChat e WebSocket dependem disso.
- Medir a duração das migrations: o job de deploy tem limite de 30 min. Medir também o reindex do Elasticsearch.
- Na volta com a imagem atual, o `zammad-backup` entra em crash-loop se o volume ficar sem nenhum `.gz`.
- O backup de produção é feito antes da tag, nunca depois: o deploy para o `zammad-backup` e trunca o dump.

### Etapa 5: QA (bloqueante, antes da tag)

O deploy reabre o sistema na hora, então o ok do QA é a última barreira: sem ele, não há tag. Dev apoia no que for
técnico; um ou dois atendentes fazem o trabalho do dia a dia.

- [ ] Roteiro por customização em Chrome, Firefox e Safari
- [ ] Login novo e após logout, dentro e fora do iframe do NChat
- [ ] Fluxo básico: e-mail de entrada e saída, triggers, SLA, busca e anexos
- [ ] E-mail não processável vira ticket de erro no grupo certo
- [ ] Templates com placeholders afetados renderizam o texto esperado
- [ ] Contratos marcados como usados na matriz de integrações
- [ ] Migrations, reindex, backup e volta testados

### Etapa 6: Release

- [ ] Noite de dia útil, depois do expediente, com folga até o backup diário das 3h
- [ ] Janela de manutenção anunciada: o CD para o app durante as migrations e a busca volta aos poucos
- [ ] Time técnico disponível na manhã seguinte
- [ ] Ok do QA, incluindo o backup pré-deploy. Sem ele, não há tag
- [ ] Definido quem acompanha os tickets "Unprocessable email" depois do release
- [ ] Tag `nb.v…`, deploy pelo CD, reindex e smoke test
- [ ] Acompanhar logs, filas e e-mail após o deploy

## 7. Falha depois do deploy

**Padrão: corrigir para frente**, com hotfix e nova tag.

Restaurar o backup é exceção, com decisão do Cauã, em dois casos: dado corrompido, ou sistema fora do ar sem
correção à vista. As migrations alteram o schema, então voltar só a imagem não é seguro: a volta é restaurar o
backup pré-deploy e subir a imagem anterior. O CD recusa release mais antiga, por isso ela segue o caminho do
Ansible. Tudo o que foi criado depois do backup se perde.

O QA testa essa volta no ensaio, porque ela é a saída de emergência.

**Limite do backup:** ele é feito com o sistema aberto, antes da tag, e o build da imagem ainda roda antes do deploy.
Numa volta, perde-se também o que entrou entre o backup e o deploy. Se os anexos ficarem em disco, um arquivo enviado
durante o backup pode faltar, porque o `backup.sh` copia os anexos antes do banco. Para encurtar o intervalo, fazer o
backup logo antes da tag, à noite.

## 8. Fora do escopo

- Ativar recursos novos do Zammad 7.1 a 7.3 (IA, MCP, web push, audit log)
- Migrar a operação para o app Vue
- PRs #22 (SSO nkey) e #24 (deploy quase sem downtime). As duas tocam arquivos alterados pelo upstream e devem
  ser rebaseadas **depois** desta atualização
- Trocar a versão do `zammad-docker-compose` em produção (hoje documentada como v15.0.2), salvo se a Etapa 0
  mostrar necessidade

## 9. Critérios de aceite

1. O painel do admin mostra a versão `7.3.1-nb.v…`.
2. Todas as customizações da seção 3 passam no roteiro de QA.
3. O diff contra o 7.3.1 só contém arquivos do inventário New Byte ou arquivos novos exigidos por uma adaptação,
   cada um ligado na PR à customização que preserva (ex.: `useArticleReply.ts`, `public_endpoint.rb`).
4. O CI completo está verde.
5. O ensaio com cópia do banco de produção terminou sem erro, com migrations, reindex e rollback testados.
6. Login funciona após logout, dentro e fora do iframe do NChat.
7. A contagem de tickets, artigos, usuários e avaliações CSAT é igual antes e depois das migrations.
8. O `CONTRIBUTING.md` descreve o novo processo de sincronização.

## 10. Ainda não verificado

- O estado interno da produção: versões, `.env`, placeholders e integrações. É a Etapa 0.
- Gravação pelo microfone, Firefox, Safari e o NDesk dentro do NChat no 7.3.1. Ficam no roteiro do QA.
- O CI desta branch no GitHub, que só roda com a PR aberta.

O resto foi conferido na execução, em ambiente local: merge, migrations sobre um banco do 7.0.0, testes do backend e do
frontend, tela clássica, `/desktop`, `/mobile` e build da imagem.

## 11. Decisões do grill (2026-12-18)

1. **Apps Vue:** a regra de resposta só por telefone é mantida em `/mobile` e `/desktop`. Descartá-la devolveria
   e-mail e nota a quem atende pelo celular.
2. **Deploy:** Janela de manutenção agendada, pelo CD, reabrindo assim que o app responder. Sem etapa de validação
   com o sistema fechado. Consequência aceita: qualquer restauração perde o que foi criado depois do backup.
3. **Problema grave com o sistema já aberto:** corrigir para frente. Restaurar só com dado corrompido ou sistema
   fora do ar sem correção à vista, por decisão do Cauã.
4. **Horário:** noite de dia útil, com reindex em seguida. A manhã seguinte tem gente para corrigir para frente.
5. **Ensaio:** preparado pelo QA, em VM descartável na Hetzner com backup real do S3, destruída ao final. O preview
   do Coolify não serve porque roda sem Elasticsearch.
6. **Congelamento da `newbyte-stable`:** até o release, só entra hotfix de produção, que também é levado para a
   branch da atualização. Hotfix que entrar depois do ensaio obriga a repetir a parte afetada.
7. **Versão alvo:** travada no 7.3.1. Qualquer versão nova do Zammad, inclusive correção de segurança, vira outra
   task. O Zammad tem lançado uma versão menor a cada dois ou três meses (7.0 em março, 7.1 em junho, 7.2 em
   setembro e 7.3 em novembro de 2026).
8. **QA:** dev mais um ou dois atendentes, na VM do ensaio, antes de liberar a tag.
9. **Levantamento em produção:** autorizado, mas pendente. A máquina da sessão não tem acesso SSH ao servidor; o
   script de leitura está pronto para quem tiver.
10. **Regra de sincronização:** registrada na ADR 0002.
11. **Ensaio e backup:** inteiramente com o QA, que prepara o ambiente e gera e confere o backup antes da tag.
    Alternativa descartada: passo automático no job de deploy, com o app parado. Consequência aceita: o que entrar
    entre o backup e o deploy se perde numa volta.

## 12. Revisão independente (GPT-6 Astra, 2026-12-18)

Veredito: não pronto, com 10 achados. Todos conferidos no código antes de entrar no plano.

| Achado | Resultado |
|---|---|
| 1. Script podia falhar em silêncio | Procede. Script refeito |
| 2. Backup sem ponto consistente | Procede, e o build entre a tag e o deploy agrava. Tratado como limite conhecido (decisão 11) |
| 3. Levantamento de placeholders incompleto | Procede. Mais fontes, identificação do registro e a regra de `config` |
| 4. Script podia imprimir segredo | Procede. Formato inesperado agora só mostra o id |
| 5. Evidência de HTTPS insuficiente | Procede em parte. O cookie só sai se a requisição for vista como HTTPS; falta saber por qual header |
| 6. Inventário e critério de aceite | Procede. Compositor e temas incluídos; critério aceita arquivos de adaptação |
| 7. Procedimento da ADR incompleto | Procede. ADR corrigida e testada em clone descartável |
| 8. E-mails não processáveis | Procede. Incluído na Etapa 0, no QA e no release |
| 9. Isolamento do ensaio | Procede. Repassado ao QA como aviso na Etapa 4 |
| 10. Outras breaking changes | Procede. Matriz de integrações na Etapa 0 |
