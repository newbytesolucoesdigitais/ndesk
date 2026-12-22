# Plano: atualizar o NDesk do Zammad 7.0.0 para o 7.3.1 (NDESK-75)

> **Para quem executa:** siga tarefa por tarefa, com a skill `newbyte:dev-execution`. Os passos usam checkbox
> (`- [ ]`). Leia também o spec e a ADR 0002 antes de começar.

**Objetivo:** levar o NDesk ao Zammad 7.3.1 sem perder nenhuma customização, com CI verde e a branch pronta para o QA.

**Abordagem:** um commit de merge automático com dois pais, depois commits pequenos: um para resolver conflitos e um por
adaptação. Cada adaptação começa pelo teste que prova o comportamento do NDesk e termina com ele verde.

**Spec:** `docs/plans/2026-12-18-atualizar-zammad-7.3.1-design.md` · **ADR:**
`docs/adr/0002-sincronizar-com-zammad-pela-ultima-tag-incorporada.md`

**Stack do alvo:** Ruby 3.4.13, Rails 8.1.4.1, Rack 3.2.8, Node 24 ou maior, pnpm 12.17.0, Vite 8, Vitest 5,
PostgreSQL 17.

> **Atualização na execução (2026-12-18).** A trava da Tarefa 1 parou o merge: a distribuição de atendimentos (NDESK-70,
> PR #29) tinha entrado na `newbyte-stable` às 10h58 do mesmo dia, e o planejamento usou uma cópia local desatualizada.
> Ela faz parte de "manter tudo", então entrou no escopo. Os conflitos passam de 24 para **36**, e surge a Tarefa 6-B. As
> revisões do Astra são anteriores a isso.

## Restrições globais

- Versão travada no **7.3.1**. Até o release, só hotfix entra na `newbyte-stable`.
- **Fora do nosso escopo:** ambiente de ensaio, backup e teste de volta. São do QA.
- UI: o trabalho é na UI clássica. Nos apps Vue, só a regra de resposta por telefone e os logos.
- Nunca reescrever histórico (`rebase`, `amend`, `reset --hard`, `push --force`). Correção vira commit novo.
- PR só quando o Cauã pedir. Merge por **merge commit, nunca squash**.
- **A suíte RSpec começa com `DROP SCHEMA PUBLIC CASCADE` no banco configurado.** Nunca exportar `RAILS_ENV` nem
  `DATABASE_URL` na sessão. Todo comando local de Rails, rake ou RSpec passa por `teste` ou `upgrade`, definidos na 0.1.
  `psql`, `createdb`, `dropdb` e `pg_dump` levam o nome do banco escrito.
- `db/schema.rb` é ignorado pelo git: apagar (`rm -f db/schema.rb`) antes de recriar qualquer banco.
- RSpec sempre com `--tag '~searchindex' --tag '~integration' --tag '~required_envs'`, como no CI.
- Duas suítes RSpec não rodam ao mesmo tempo no mesmo banco. Lint, Vitest e Brakeman podem rodar em paralelo entre si,
  mas não junto de medições de tempo.
- Mensagens de commit no padrão do repo, com `(NDESK-75)` e o trailer `Co-Authored-By`.

## Mapa de arquivos

| Tarefa | Arquivos principais |
|---|---|
| 2 | Os 36 da lista de conflitos |
| 6-B | `bulk.rb` (mutation), `dispatch_update.rb`, specs da distribuição |
| 3 | `app/controllers/application_controller/has_download.rb`, `spec/requests/ticket/article_attachments_spec.rb` |
| 4 | `config/initializers/content_security_policy.rb`, `config/application.rb`, `spec/requests/frame_ancestors_spec.rb` |
| 5 | `lib/rack_attack_setup.rb`, `lib/rack_attack_setup/public_endpoint.rb` e specs |
| 6 | `useArticleReply.ts`, `ArticleReply.vue`, `FloatingToolbar.vue` e specs de ticket do desktop |
| 8 | `.github/workflows/ci-test.yml`, `.github/workflows/docker-build.yml`, `docker-compose.yaml`, `Dockerfile` |
| 9 | `CONTRIBUTING.md`, `.claude/NEWBYTE_WORKFLOW.md` |

---

### Tarefa 0: ambiente e linha de base

- [ ] **0.1 Ferramentas, pasta de trabalho e bancos separados.** O Ruby padrão da máquina é 4.0.6; usar o 3.4.13.

```bash
rbenv shell 3.4.13 && ruby -v          # 3.4.13
gem install bundler:2.6.9
node -v                                # 24 ou maior
psql -d postgres -c 'select version()' # 17.x
redis-cli ping                         # PONG
cp -n config/database/database.yml config/database.yml   # ignorado pelo git; sem ele o app não sobe

export UPG="$HOME/ndesk-75"; mkdir -p "$UPG"             # artefatos da task; manter até o release
cat > "$UPG/env.sh" <<'ENV'
export UPG="$HOME/ndesk-75"
# Cada comando recebe o próprio banco. Nada fica exportado na sessão.
teste() {
  env RAILS_ENV=test DATABASE_URL="postgresql:///${NDESK_TEST_DB:-ndesk75_test}" \
    REDIS_URL="redis://localhost:6379/${NDESK_TEST_REDIS:-1}" "$@"
}
# Redis próprio também aqui: duas versões do app no mesmo Redis derrubam uma à outra (chave de versão).
upgrade() {
  env RAILS_ENV=development DATABASE_URL=postgresql:///ndesk75_upgrade REDIS_URL=redis://localhost:6379/3 "$@"
}
ENV
. "$UPG/env.sh"                        # repetir em todo terminal novo
```

O pnpm segue a versão do `package.json`: `pnpm -v` dentro do repo tem de mostrar **10.29.1** antes do merge e
**12.17.0** depois. Se mostrar outra, usar `npx pnpm@<versão>`.

- [ ] **0.2 Linha de base no código atual** (`newbyte-stable`), para saber o que já falhava antes:

```bash
bundle install && pnpm install --frozen-lockfile
rm -f db/schema.rb && createdb ndesk75_test
teste bundle exec rails r 'puts ActiveRecord::Base.connection.current_database'   # ndesk75_test
teste bundle exec rake zammad:db:init
teste bundle exec rspec --tag '~searchindex' --tag '~integration' --tag '~required_envs' \
  spec/requests/csat_*_spec.rb spec/requests/ticket_satisfaction_*_spec.rb spec/services/service/csat \
  spec/models/ticket/satisfaction_rating_spec.rb spec/policies/ticket/satisfaction_rating_policy_spec.rb \
  spec/requests/frame_ancestors_spec.rb spec/requests/ticket/article_attachments_spec.rb \
  spec/requests/user spec/requests/external_credentials_spec.rb spec/config
```

- [ ] **0.3 Banco de upgrade.** Ainda no código atual, criar o banco, subir os processos do `Procfile.dev` com
      `upgrade` na frente e criar pela interface: dois tickets, um anexo, um áudio, uma Avaliação CSAT, uma citação e
      uma Coleção. Ele serve para a 10.3.

```bash
rm -f db/schema.rb && createdb ndesk75_upgrade
upgrade bundle exec rails r 'puts ActiveRecord::Base.connection.current_database'   # ndesk75_upgrade
upgrade bundle exec rake zammad:db:init
```

- [ ] **0.4 Registrar o antes.** Com os dados criados, **encerrar todos os processos do `Procfile.dev`**: o worker ligado
      pode alterar o banco entre a 0.4 e a 10.3. Depois, salvar a consulta em `$UPG/retrato.sql` e rodar:

```sql
select 'tickets', count(*) from tickets;
select 'artigos', count(*) from ticket_articles;
select 'usuarios', count(*) from users;
select 'csat', count(*) from ticket_satisfaction_ratings;
select 'artigo', id, ticket_id, md5(body) from ticket_articles order by id;
select 'avaliacao', id, ticket_id, score_resolution, score_service, md5(coalesce(comment, '')) from ticket_satisfaction_ratings order by id;
select 'escala', id, user_id, level, active from ticket_distribution_members order by id;
select 'acao de distribuicao', 'trigger', id, active, md5(perform) from triggers where perform like '%ticket_distribution%' union all select 'acao de distribuicao', 'macro', id, active, md5(perform) from macros where perform like '%ticket_distribution%' order by 2, 3;
select 'setting', name, md5(state_current) from settings where name like 'csat%' or name = 'ticket_distribution' order by name;
select 'anexo', s.id, s.filename, f.sha from stores s join store_files f on f.id = s.store_file_id order by s.id;
select 'colecoes', id, md5(substring(preferences from 'taskbar_collections:.*')) from users where preferences like '%taskbar_collections%' order by id;
select 'aba', id, user_id, key, app, prio from taskbars order by id;
```

```bash
psql -X -At -v ON_ERROR_STOP=1 ndesk75_upgrade -f "$UPG/retrato.sql" > "$UPG/antes.txt"
psql -X -At ndesk75_upgrade -c 'select version from schema_migrations order by 1' > "$UPG/migrations-antes.txt"
pg_dump -Fc ndesk75_upgrade > "$UPG/upgrade-antes.dump"   # se o banco se perder: pg_restore -d ndesk75_upgrade
```

**Pronto quando:** a linha de base está registrada no PR/handoff, com as falhas preexistentes nomeadas.

---

### Tarefa 1: commit de merge automático

- [ ] **1.1 Buscar a tag** com nome próprio, sem misturar com as tags `nb.*`:

```bash
git fetch https://github.com/zammad/zammad.git refs/tags/7.3.1:refs/tags/zammad-7.3.1
git rev-parse 'zammad-7.3.1^{commit}'    # 4da8472dda2e…
```

- [ ] **1.2 Criar o merge** pela ADR 0002. O primeiro pai é a ponta da branch de planejamento, que é a `newbyte-stable`
      mais os documentos desta task:

```bash
bash -euo pipefail <<'PASSO'     # para no primeiro erro
git fetch origin
git merge-base --is-ancestor origin/newbyte-stable origin/puppimcaua-debug/chore-create-plane-task || {
  echo "PARE: a newbyte-stable andou; leve o hotfix para a branch de planejamento antes"; exit 1; }
BASE=$(git rev-parse 'ab53d4894e^{commit}')
P1=$(git rev-parse 'origin/puppimcaua-debug/chore-create-plane-task^{commit}')
P2=$(git rev-parse 'zammad-7.3.1^{commit}')
rc=0; git merge-tree --write-tree --messages --merge-base="$BASE" "$P1" "$P2" > "$UPG/merge.txt" || rc=$?
[ "$rc" -eq 1 ] || { echo "PARE: esperado 1 (há conflitos), veio $rc"; exit 1; }
grep '^CONFLICT' "$UPG/merge.txt"
[ "$(grep -c '^CONFLICT' "$UPG/merge.txt")" -eq 36 ] || { echo "PARE: não são 36 conflitos"; exit 1; }
TREE=$(head -1 "$UPG/merge.txt")
COMMIT=$(git commit-tree "$TREE" -p "$P1" -p "$P2" -m 'chore(upgrade): incorpora o Zammad 7.3.1 (NDESK-75)')
git switch -c chore/zammad-7.3.1 "$COMMIT"
[ "$(git log -1 --format=%P)" = "$P1 $P2" ] && echo "pais ok"
PASSO
```

**Pronto quando:** há 36 conflitos, nem mais nem menos, e os dois pais conferem. Número diferente: parar e investigar.

---

### Tarefa 2: resolver os 36 conflitos

Guiar-se pela lista `CONFLICT`, não só pelos marcadores: um dos conflitos não tem marcador.

| Arquivo | Resolução |
|---|---|
| `.devcontainer/{default,with-mailserver,with-ollama}/devcontainer.json` | Versão do 7.3.1 (já traz o nosso `safe.directory`) |
| `.devcontainer/with-selenium/devcontainer.json` | Apagar, como no 7.3.1 (conflito sem marcador) |
| `CONTRIBUTING.md` | Nossa versão; conteúdo novo na Tarefa 9 |
| `Dockerfile` | `NODE_VERSION=24` |
| `Gemfile.lock` | Ver 2.1 |
| `zammad.scss` | Manter os dois blocos. O nosso termina no `margin-top: 8px;` de `&__error` e precisa de `}` (recuado) e `}` logo depois, antes de `.package {` |
| `ticket_articles_controller.rb` | `send_download_file(params[:view])`; o `Range` volta na Tarefa 3 |
| `app/views/init/index.html.erb` | Nosso `<img>` do logo e o título traduzido do 7.3.1 |
| `config/application.rb` | Nosso bloco inteiro: `load_defaults 8.1` e a remoção do `X-Frame-Options` depois dele |
| `config/initializers/content_security_policy.rb` | Código na Tarefa 4 |
| `config/initializers/rack_attack.rb` | Versão do 7.3.1 (`RackAttackSetup.setup`); nossa regra volta na Tarefa 5 |
| `db/seeds/settings.rb` | Manter os settings de CSAT e os do 7.3.1, com `Setting.create_if_not_exists(` entre os blocos |
| `config/brakeman.ignore` | Manter as duas entradas, com JSON válido |
| `spec/models/system_report_spec.rb` | Lista do 7.3.1 com os três settings `csat_*` |
| `spec/requests/external_credentials_spec.rb` | Manter os dois blocos, fechando o nosso com três `end` (`it`, `describe '#callback'` e o `describe` externo) antes do contexto PKCE. Só juntar os lados não compila |
| `development-workflow.md` | Texto do 7.3.1 mais a nossa nota sobre `rm -f db/schema.rb` |
| `ArticleReply.vue` e `ArticleReply.spec.ts` | Versão do 7.3.1; regra na Tarefa 6 |
| `ticket-create-user.spec.ts` | Versão do 7.3.1 |
| `ticket-detail-view-edit.spec.ts`, `ticket-detail-view-time-accounting.spec.ts`, `ArticleBubbleActionList.spec.ts` | Versão do 7.3.1 agora; ajuste na 6.3 |
| `notify.coffee` | Os dois: `sticky` (ou `timeout: false`) deixa o aviso aberto e com botão de fechar; senão `data.timeout ? 3800` |
| `_application_action.coffee` | Os dois grupos, distribuição e checklist. No laço, `paramValue` do 7.3.1 com a nossa proteção para dado fora do formato |
| `macro.coffee`, `trigger.coffee` | Linha do 7.3.1 com `ticket_distribution: true` |
| `ticket.coffee` (modelo) | Lista do 7.3.1 com `'distribution'` |
| `perform_changes.rb` | As duas ações na lista; a distribuição é tratada antes do filtro novo |
| `verify_perform_rules_validator.rb` | Todas as chaves, todas as verificações e todos os métodos dos dois lados |
| `bulk.rb` (mutation) | Versão do 7.3.1 agora; a recusa do lote volta na Tarefa 6-B |
| `i18n/zammad.pot` | Versão do 7.3.1 e regenerar com `rails generate zammad:translation_catalog` |
| `form_ticket_perform_action.js`, `ticket_macro.js`, `user_spec.rb` | Os dois blocos, cada um fechado |

- [ ] **2.1 Gems.** Tirando a linha duplicada de `benchmark`, o nosso `Gemfile` fica igual ao do 7.3.1:

```bash
git checkout zammad-7.3.1 -- Gemfile Gemfile.lock
git diff --quiet zammad-7.3.1 -- Gemfile Gemfile.lock && echo "gems iguais ao 7.3.1"
```

- [ ] **2.2 Conferir que nada sobrou.** O bloco termina com erro se qualquer item falhar:

```bash
bash -uo pipefail <<'PASSO'
falhou=0; erro() { echo "FALHOU: $1"; falhou=1; }
git grep -nE '^(<<<<<<< |>>>>>>> |=======$)'; rc=$?
[ "$rc" -eq 1 ] || erro "marcador de conflito ou erro do git grep (saída $rc; o esperado é 1, nenhum)"
[ ! -e .devcontainer/with-selenium/devcontainer.json ] || erro "with-selenium ainda existe"
python3 -m json.tool config/brakeman.ignore > /dev/null || erro "brakeman.ignore"
# um arquivo por vez: "ruby -c a b" só confere o primeiro
for f in db/seeds/settings.rb config/application.rb config/initializers/*.rb app/controllers/ticket_articles_controller.rb \
  spec/requests/external_credentials_spec.rb spec/models/system_report_spec.rb; do
  ruby -c "$f" > /dev/null || erro "$f"
done
[ "$falhou" -eq 0 ] && echo "tudo certo"; exit "$falhou"
PASSO
```

- [ ] **2.3 Instalar e subir:**

```bash
bundle install && pnpm install --frozen-lockfile
teste bundle exec rails zeitwerk:check
teste bundle exec rails assets:precompile     # pega erro de CoffeeScript e SCSS
```

- [ ] **2.4 Commit:** `chore(upgrade): resolve os conflitos com o Zammad 7.3.1 (NDESK-75)`

**Pronto quando:** não há marcador, o app carrega e os assets compilam.

---

### Tarefa 3: áudio com `Range` sobre o download novo

O 7.3.1 envia anexos em streaming e ignora `Range`. Sem ele o player não avança e o Safari não toca.

- [ ] **3.1 Ver os testes falharem.** O bloco `with range requests` já existe em `article_attachments_spec.rb`. Acrescentar:
  - `Accept-Ranges: bytes` na resposta completa;
  - CSP `default-src 'none'; frame-ancestors 'self'` e `X-Content-Type-Options: nosniff` na resposta 206 (hoje a 206 sai
    sem eles);
  - `Range: bytes=-5` devolve os **últimos** cinco bytes (hoje devolve os seis primeiros: defeito nosso).

- [ ] **3.2 Implementar** em `has_download.rb`:

```ruby
  def send_download_file(view_type)
    store_file = download_file.store_file
    bytesize   = store_file_bytesize!(store_file)
    options    = { filename: download_file.filename, type: download_file.content_type, disposition: download_file.disposition }

    resized_content = download_file.resized_content(view_type)
    return send_data(resized_content, **options) if resized_content

    # NDesk: the audio player seeks by byte range and Safari does not play without it.
    response.headers['Accept-Ranges'] = 'bytes'
    range = requested_byte_range(bytesize)
    return send_byte_range(store_file, range, bytesize:, **options) if range

    send_store_file(store_file, bytesize:, **options)
  end

  # Returns nil for a missing or malformed header, which is answered with the whole file.
  def requested_byte_range(bytesize)
    match = request.headers['Range'].to_s.match(%r{\Abytes=(\d*)-(\d*)\z})
    return if !match || (match[1].empty? && match[2].empty?)
    return ([bytesize - match[2].to_i, 0].max..(bytesize - 1)) if match[1].empty?

    last = match[2].empty? ? bytesize - 1 : [match[2].to_i, bytesize - 1].min
    (match[1].to_i..last)
  end

  def send_byte_range(store_file, range, bytesize:, **)
    if range.none?
      response.headers['Content-Range'] = "bytes */#{bytesize}"
      return head :range_not_satisfiable
    end

    response.headers['Content-Range'] = "bytes #{range.first}-#{range.last}/#{bytesize}"
    send_data(store_file.content.byteslice(range), status: :partial_content, **)
  end
```

O trecho é lido em memória, como já acontece hoje. Streaming parcial fica para quando houver necessidade medida.

- [ ] **3.3 Verificar:** `teste bundle exec rspec spec/requests/ticket/article_attachments_spec.rb spec/requests/attachments_controller_spec.rb`
- [ ] **3.4 Commit:** `fix(upgrade): mantém Range nos anexos para o player de áudio (NDESK-75)`

---

### Tarefa 4: CSP, iframe do NChat e prévia do áudio

- [ ] **4.1 Atualizar `frame_ancestors_spec.rb`** para o baseline novo e ver falhar: `default-src 'self'`,
      `connect-src 'self' ws: wss: https://images.zammad.com`, `frame-src https://www.youtube.com https://player.vimeo.com`,
      e os **nossos** `media-src 'self' blob:` e `frame-ancestors` com as duas origens do NChat. Trocar o exemplo de
      `/api/v1/getting_started` por `/api/v1/signshow`.

- [ ] **4.2 Implementar** (mantendo o `frame_src = proc do … end` do 7.3.1 logo acima):

```ruby
  policy.default_src     :self
  policy.connect_src     :self, :ws, :wss, 'https://images.zammad.com'
  policy.font_src        :self, :data
  # NDESK-60: os Aplicativos do NChat emolduram o NDesk em iframe. Origem exata: https, sem wildcard.
  # Allowlist e trade-offs em docs/adr/0001-nchat-embed-frame-ancestors.md.
  policy.frame_ancestors :self, 'https://chat.newbyte.net.br', 'https://nchat.newbyte.net.br'
  policy.frame_src       frame_src
  policy.img_src         '*', :data, :blob
  # NDesk: prévia do áudio gravado, antes do envio.
  policy.media_src       :self, :blob
  policy.object_src      :none
  policy.script_src      :self, :unsafe_eval
  policy.style_src       :self, :unsafe_inline
```

- [ ] **4.3 Verificar:** `teste bundle exec rspec spec/requests/frame_ancestors_spec.rb spec/config/framework_defaults_spec.rb`
- [ ] **4.4 Commit:** `fix(upgrade): mantém iframe do NChat e prévia de áudio na CSP do 7.3.1 (NDESK-75)`

---

### Tarefa 5: limite de tentativas lendo JSON

O 7.3.1 reescreveu o throttle em `RackAttackSetup` e corrigiu o desvio por extensão (`.json`). Ainda lê `req.params`,
que não enxerga corpo JSON.

- [ ] **5.1 Ver os nossos testes falharem:** `spec/requests/user/{admin_password_auth,email_verify_send,password_reset}_spec.rb`.
- [ ] **5.2 Implementar.** Em `lib/rack_attack_setup.rb`:

```ruby
  # NDesk (NDESK-45): Rack never parses JSON bodies, so Rack::Request#params and the controller's params can
  #   disagree about the same request. Read the field the way the controller will see it.
  def self.field_value(request, field)
    ActionDispatch::Request.new(request.env).params[field]
  rescue ActionController::BadRequest, ActionDispatch::Http::Parameters::ParseError
    # Malformed request: Rails answers with 400 before any controller runs, keep the Rack value as the key.
    request.params[field]
  end
```

Em `public_endpoint.rb`, trocar `req.params[field]` por `RackAttackSetup.field_value(req, field)`.

- [ ] **5.3 Ajustar os specs do 7.3.1** de `setup_field_throttling`: eles usam `instance_double(Rack::Request)` sem `env`.
      Trocar por `Rack::Request.new(Rack::MockRequest.env_for(...))`. Cobrir também o endpoint novo
      `two_factor_initiate_authentication` com corpo JSON.
- [ ] **5.4 Verificar:** `teste bundle exec rspec spec/lib/rack_attack_setup_spec.rb spec/lib/rack_attack_setup spec/requests/user`
- [ ] **5.5 Commit:** `fix(upgrade): throttle continua lendo corpo JSON no RackAttackSetup (NDESK-75)`

---

### Tarefa 6: resposta só por telefone nos apps Vue

No 7.3.1 o botão de resposta do atendente em `/desktop` usa o tipo **nota**, que escondemos (`apps: []` em `note.ts`).
Sem adaptação, o atendente fica sem botão.

**Cuidado:** a `FloatingToolbar.vue` tem o texto "Add internal note" e o ícone de nota fixos. Trocar só o tipo faria um
botão de **nota interna abrir uma resposta pública** (`internal: false` em `phone.ts`). Texto, ícone e tipo mudam juntos.

- [ ] **6.1 Testes primeiro** em `ArticleReply.spec.ts` e `FloatingToolbar.spec.ts`:
  - atendente vê `Add phone call`, com ícone de telefone, e não vê nota nem e-mail, inclusive em ticket criado por
    telefone ou web;
  - na barra flutuante, o botão do atendente se chama `Add phone call`, tem ícone de telefone e emite `phone`; nenhum
    botão se chama `Add internal note`;
  - cliente continua com a resposta `web`, com `Add reply`.

- [ ] **6.2 Implementar** em `useArticleReply.ts`:

```ts
  // NDesk: agents answer by phone call only. Email and note are hidden in their plugins as well.
  const allowedArticleTypes = computed(() => (isTicketCustomer.value ? ['web'] : ['phone']))
```

Trocar `noteArticleType` por `agentReplyArticleType` (busca `'phone'`), usá-lo em `defaultArticleType`, remover
`currentTicketArticleType` e `createArticleType`, que ficam sem uso, e atualizar as referências em `ArticleReply.vue`.
Em `FloatingToolbar.vue`, texto e ícone passam a vir do tipo escolhido:

```vue
        v-tooltip="$t(defaultArticleType.label)"
        :variant="isAgentUser ? 'tertiary' : 'primary'"
        :icon="defaultArticleType.icon"
```

**Mudança de comportamento a confirmar no QA:** hoje o nosso `/desktop` deixa o cliente sem botão de resposta, porque a
lista só tem telefone. Com a regra por papel, ele volta a responder.

- [ ] **6.3 Specs, por tipo:**
  - `action-email`, `type-email` e `type-note`: **não mexer**. São os nossos, mergeiam sem conflito e garantem que e-mail
    e nota ficam ocultos. Só rodar.
  - `ArticleBubbleActionList`: partir do 7.3.1 e inverter apenas responder, responder a todos e encaminhar. Os testes de
    baixar o e-mail original continuam como no 7.3.1, porque essa ação segue disponível.
  - `ticket-detail-view-edit` e `-time-accounting`: partir do 7.3.1. Cenário genérico de escrever artigo passa a usar
    `Add phone call`, e o artigo enviado é conferido como `phone` e público. Cenário que só existe para e-mail ou nota sai,
    listado um a um na mensagem do commit.
- [ ] **6.4 Verificar:** `pnpm vitest run --project unit app/frontend/apps/desktop/pages/ticket app/frontend/shared/entities/ticket-article`
- [ ] **6.5 Commit:** `fix(upgrade): resposta só por telefone nos apps Vue do 7.3.1 (NDESK-75)`

---

### Tarefa 6-B: distribuição de atendimentos (NDESK-70)

Na UI clássica a recusa da macro em lote (`tickets_mass_controller.rb`) mergeia limpa. No GraphQL, usado pelo app Vue, o
7.3.1 trocou a transação única por uma por ticket e, a partir de 20 tickets, por um job em segundo plano. Sem adaptação,
um lote com tickets sem Complexidade seria aplicado em parte, contra a ADR 0003 da distribuição.

- [ ] **6-B.1 Testes primeiro**, em `spec/graphql/gql/mutations/ticket/update/bulk_spec.rb`, no contrato novo
      (`selector` e `perform`): um ticket sem Complexidade recusa o lote inteiro, sem gravar nenhum e **sem
      enfileirar** o job; modo inválido também; Complexidade vinda da macro ou do `input` é aceita; macro sem
      distribuição não muda.
- [ ] **6-B.2 Implementar** a conferência com `MacroGuard` em `DispatchUpdate`, antes de escolher entre agora e segundo
      plano. A trava do lote não é necessária: cada ticket tem a própria transação, na ordem linha e depois trava
      consultiva. Se a Complexidade for apagada no meio do caminho, a própria ação recusa aquele ticket.
- [ ] **6-B.3 Trocar** `:unprocessable_entity` por `:unprocessable_content` no que for nosso.
- [ ] **6-B.4 Verificar:** todos os specs de `docs/plans/2026-10-20-distribuicao-atendimentos.md`, inclusive concorrência.
- [ ] **6-B.5 Commit:** `fix(upgrade): recusa da distribuição no lote do 7.3.1 (NDESK-75)`

---

### Tarefa 7: customizações que mergeiam sem conflito

Aqui o git não ajuda. Para cada linha: ler o diff do 7.3.1 no arquivo, rodar o teste e conferir na tela.

| Customização | O que mudou por baixo | Conferir |
|---|---|---|
| Resposta por telefone na UI clássica | `email_reply.coffee` ganhou `updateSignatureByGroup` e cabeçalho de citação | Só telefone para atendente; trocar o grupo não traz assinatura de e-mail nem erro no console |
| Quote-reply | `article_new.coffee` ganhou inserção de resposta da base de conhecimento | Citar, remover, enviar, citar mensagem que já tem citação |
| Gravador de áudio | `ui::ticket::addArticleAttachment` ignora anexo repetido pelo id | Gravar, ouvir a prévia, descartar, enviar dois áudios no mesmo artigo |
| Player | `article_view/item.coffee` re-renderiza quando muda o tempo contabilizado | Player não reinicia nem duplica; velocidade e volume continuam |
| Compositor fixo | `closeTextarea` recebe o evento e anuncia abertura | Minimizar, reabrir ao chegar no fim, não cobrir o botão de enviar |
| Coleções da Taskbar | `singleton.coffee` pula Abas sem controller e não inicia sem sessão | Criar, renomear, F5, logout e login; Aba aberta no `/desktop` não quebra a lista |
| Distribuição de atendimentos | `can_assets.rb` filtra por autorização; `user.rb` e `ticket_zoom.coffee` mudaram | Tela do admin, macro de análise prévia com e sem Complexidade, macro em lote, reabertura, exclusão de usuário da Escala |
| CSAT | `tickets_controller`, `ticket.rb`, `assets.rb` | Popup, duas notas, API e payload do ticket |
| Busca com campo vazio | `Service::Search` virou `.execute(...)` no mesmo trecho | Busca vazia devolve lista vazia, sem erro, na tela e em `GET /api/v1/search` |
| Temas e logos | `zammad.scss` e `icons.svg` | Claro e escuro, Chrome, Firefox e Safari |
| Tradução pt-BR | 9.875 linhas novas no `.po` | Nossas entradas continuam traduzidas (7.4); `rails generate zammad:translation_catalog --check` só confere o `.pot` |

- [ ] **7.1 Patches da NDESK-45:** manter `dump_schema_after_migration = false` em `test` e `development`, o guard de
      `lock!` e o `allow_other_host` do callback, porque o 7.3.1 não traz nenhum dos três. Só a gem `benchmark` sai.
- [ ] **7.2 Specs próprios:** rodar o mesmo conjunto da linha de base (0.2) mais `spec/db`, `spec/lib/active_record`,
      `spec/lib/sessions` e `spec/controllers`.
- [ ] **7.3 QUnit da tela clássica:** abrir `http://localhost:3100/tests_<arquivo>` para `taskbar_collections`,
      `article_audio_player`, `ticket_macro` e `form_ticket_perform_action`, esperando zero falhas. Três cuidados:
  - **Banco de teste, em inglês.** No de desenvolvimento, o português dá falha falsa e os testes gravam Abas de mentira.
  - **Atendente logado** para `taskbar` e `form`, como faz `spec/system/js/q_unit_spec.rb`, e **sem Abas salvas**: as que
    uma rodada deixa no banco fazem a seguinte falhar.
  - **`RAILS_ENV=development`** apontado para o banco de teste. O ambiente de teste serve o JavaScript pré-compilado,
    que pode ser anterior à correção.

- [ ] **7.4 Traduções próprias:** nenhuma linha na saída.

```bash
git show origin/newbyte-stable:i18n/zammad.pt-br.po > "$UPG/po-antes"; git show ab53d4894e:i18n/zammad.pt-br.po > "$UPG/po-base"
python3 - "$UPG/po-base" "$UPG/po-antes" i18n/zammad.pt-br.po <<'PY'
import re, sys
def ler(p):
    return dict(re.findall(r'^msgid ((?:".*"\n)+)msgstr ((?:".*"(?:\n|$))+)', open(p, encoding='utf-8').read(), re.M))
base, nosso, novo = map(ler, sys.argv[1:])
for k, v in nosso.items():
    if base.get(k) != v and novo.get(k) != v:
        print('PERDIDA OU ALTERADA:', k.strip(), '->', novo.get(k, '(ausente)').strip())
PY
```

- [ ] **7.5 Commits:** um por correção, `fix(upgrade): …`. Sem correção, registrar "conferido" no handoff.

---

### Tarefa 8: build, CI, CD e preview

- [ ] **8.1 `ci-test.yml`:**
  - `node-version: 24` em todos os jobs;
  - Vitest com `pnpm vitest run --project unit --shard=…`. Sem isso ele tenta o projeto `browser`, que exige Playwright;
  - **remover o job Minitest:** o 7.3.1 apagou `test/unit`, e `rake test:units` passaria verde sem testar nada;
  - remover também `Minitest` das verificações obrigatórias da branch, se estiver lá (ação no GitHub, com o Cauã).
- [ ] **8.2 `docker-build.yml`:** smoke test em `/api/v1/signshow`, com comentário do motivo. Nada mais muda no deploy.
- [ ] **8.3 `docker-compose.yaml` (Coolify):** `COMMIT_SHA: "${SOURCE_COMMIT:-00000000}"`. Conferir no preview que
      `SOURCE_COMMIT` chega ao build; se chegar com valor não hexadecimal, fixar `00000000`.
- [ ] **8.4 Workflows do Zammad:** depois do push, `gh workflow list --all -R newbytesolucoesdigitais/ndesk` deve mostrar
      `CI`, `docker-ci`, `docker-release` e `packager.io` ainda desativados. O `docker-release` dispara em qualquer tag.
- [ ] **8.5 Imagem local:** `docker build --build-arg COMMIT_SHA=$(git rev-parse HEAD) -t ndesk:7.3.1-ensaio .`
- [ ] **8.6 Commit:** `chore(ci): Node 24, Vitest unit e smoke test do 7.3.1 (NDESK-75)`

**Fora deste repo:** os runbooks de infra também usam `/api/v1/getting_started`. Avisar o responsável antes do release.

---

### Tarefa 9: documentação

- [ ] **9.1 `CONTRIBUTING.md`:** trocar a seção "Syncing with Upstream" pelo processo da ADR 0002 e corrigir os exemplos
      de tag (`nb.X` → `nb.v…`).
- [ ] **9.2 `.claude/NEWBYTE_WORKFLOW.md`:** registrar que os apps Vue têm duas customizações mantidas de propósito
      (resposta por telefone e logos), porque o celular é redirecionado para `/mobile`. Adicionar a entrada de changelog.
- [ ] **9.3 Roteiro de QA:** publicar no sub-item QA (NDESK-78) a tabela da Tarefa 7 em linguagem de uso, com os casos de
      placeholders, e-mail não processável e integrações do spec.
- [ ] **9.4 Commit:** `docs(upgrade): processo de sincronização e workflow (NDESK-75)`

---

### Tarefa 10: verificação completa

- [ ] **10.1 Lint, segurança e Vitest.** Os quatro primeiros rodam em paralelo, porque não dependem um do outro nem do
      banco. O Vitest já usa todos os núcleos, então vem depois. O bloco termina com erro se qualquer um falhar:

```bash
bash -uo pipefail <<'PASSO'
falhou=0; nomes=(); pids=()
roda() { local n="$1"; shift; "$@" > "$UPG/$n.log" 2>&1 & nomes+=("$n"); pids+=("$!"); }
confere() { if [ "$1" -eq 0 ]; then echo "ok $2"; else echo "FALHOU $2: ver $UPG/$2.log"; falhou=1; fi; }
roda ts pnpm lint:ts; roda js pnpm lint:js; roda css pnpm lint:css; roda brakeman bundle exec brakeman -q
for i in "${!pids[@]}"; do wait "${pids[$i]}"; confere $? "${nomes[$i]}"; done
pnpm vitest run --project unit > "$UPG/vitest.log" 2>&1; confere $? vitest
git diff -z --name-only --diff-filter=d zammad-7.3.1 -- '*.rb' | xargs -0 bundle exec rubocop > "$UPG/rubocop.log" 2>&1
confere $? rubocop
exit "$falhou"
PASSO
```

- [ ] **10.2 Banco novo.** Só depois de encerrar as suítes das worktrees e qualquer servidor de teste. O `unset`
      garante que o banco recriado é o mesmo em que a suíte roda:

```bash
unset NDESK_TEST_DB NDESK_TEST_REDIS
rm -f db/schema.rb && dropdb --if-exists ndesk75_test && createdb ndesk75_test
teste bundle exec rails r 'puts ActiveRecord::Base.connection.current_database'   # ndesk75_test
teste bundle exec rake zammad:db:init
```

Em seguida, a suíte RSpec dividida como no CI, sempre com `teste`.

- [ ] **10.3 Caminho de upgrade.** Com o código novo, sobre o `ndesk75_upgrade`. Só migrations: o `db:seed` é ignorado em
      banco com usuários, então tudo o que uma instalação existente precisa tem de vir delas.

```bash
bash -euo pipefail <<'PASSO'
. "$UPG/env.sh"
psql -X -At -v ON_ERROR_STOP=1 ndesk75_upgrade -f "$UPG/retrato.sql" | diff "$UPG/antes.txt" - \
  || { echo "PARE: o banco mudou desde a 0.4; restaurar o upgrade-antes.dump"; exit 1; }
rm -f db/schema.rb
upgrade bundle exec rake db:migrate
upgrade bundle exec rails r 'ActiveRecord::Migration.check_all_pending!; %w[csat_integration packages_token http_type].each { |n| Setting.find_by!(name: n) }'
psql -X -At -v ON_ERROR_STOP=1 ndesk75_upgrade -f "$UPG/retrato.sql" > "$UPG/depois-dados.txt"
diff "$UPG/antes.txt" "$UPG/depois-dados.txt" && echo "dados iguais"
PASSO
```

Diferença no `diff` só passa se uma migration do 7.3.1 a explicar, com o nome dela registrado. Só então subir os
processos do `Procfile.dev` com `upgrade`, já no código novo, e conferir na tela: áudio toca, anexo baixa, Avaliação
CSAT, citação e Coleção aparecem. Não substitui o ensaio do QA.

- [ ] **10.4 Inventário:**

```bash
git diff --name-only --no-renames zammad-7.3.1 HEAD | sort > "$UPG/depois"
git diff --name-only --no-renames ab53d4894e origin/newbyte-stable | sort > "$UPG/antes"
diff "$UPG/antes" "$UPG/depois"     # cada diferença justificada na PR
```

- [ ] **10.5 Tela:** percorrer a tabela da Tarefa 7 na UI clássica, em `/desktop` e em `/mobile`, sem erro no console.
- [ ] **10.6 Push** da branch e, com pedido do Cauã, abrir a PR contra `newbyte-stable`. CI verde.

**Pronto quando:** CI verde, upgrade local sem perda e inventário justificado. Falha que já existia na linha de base é
registrada, não escondida.

---

### Tarefa 11: entrega ao QA e release

- [ ] **11.1 Entregar ao QA:** branch, comando de build (8.5), roteiro e avisos do spec (Etapa 4).
- [ ] **11.2 Corrigir** o que o QA achar em commits novos, repetindo os testes afetados.
- [ ] **11.3 Pré-requisitos da tag:**
  - [ ] ok do QA, com o backup de produção feito e conferido
  - [ ] levantamento em produção com `RESULTADO: COMPLETO`: versão **em execução** do Elasticsearch de 8.15 até antes
        do 10, `NGINX_SERVER_SCHEME=https` e placeholders afetados corrigidos
  - [ ] duração das migrations no ensaio com folga em relação aos 30 min do job
  - [ ] janela anunciada e responsável pelos tickets "Unprocessable email" definido
- [ ] **11.4 Release:** PR por merge commit, conferir os dois pais no histórico, tag `nb.v…` (número com o Cauã), deploy.
- [ ] **11.5 Depois do deploy:** painel do admin mostra `7.3.1-nb.v…` (o build acrescenta `-<sha>.docker` no fim),
      reindexar no container de produção (comando abaixo), login em aba anônima, áudio, NDesk dentro do NChat,
      e-mail de entrada e saída, fila `delayed_jobs` baixando.

```bash
# no servidor, em /opt/zammad; aqui não se usa "teste" nem "upgrade"
docker compose --env-file .env --env-file .env.release -f docker-compose.yml \
  -f scenarios/add-cloudflare-tunnel.yml -f scenarios/apply-resource-limits.yml \
  exec zammad-railsserver bundle exec rake zammad:searchindex:rebuild
```

- [ ] **11.6 Se der errado:** corrigir para frente. Restaurar o backup só pela regra da seção 7 do spec.

## Dependências

```text
0 → 1 → 2 → 3, 4, 5, 6 → 7 → 10 → 11
            8, 9 ────────────┘
```

As tarefas 3 a 6 mexem em arquivos diferentes e podem ser feitas em paralelo, em worktrees separadas, desde que cada uma
use o próprio banco e o próprio Redis: `export NDESK_TEST_DB=ndesk75_test_audio NDESK_TEST_REDIS=2`, com `createdb` antes.
As tarefas 8 e 9 podem começar junto com elas.

## Revisões do plano (GPT-6 Astra, 2026-12-18)

**Primeira versão:** não pronto, com 7 achados. Todos conferidos no código, todos procedem e foram corrigidos.

| Achado | Correção |
|---|---|
| 1. Botão de nota interna abriria resposta pública | 6.1 e 6.2: texto, ícone e tipo mudam juntos |
| 2. Script dizia OK com leitura falha do nginx | Script corrigido e testado em sete cenários |
| 3. Resolução do `external_credentials_spec` não compilava | Tabela da Tarefa 2; resolução testada com `ruby -c` |
| 4. Trocar nota e e-mail por telefone nos specs | 6.3: specs dos plugins ficam como estão |
| 5. Upgrade local sem linha de base | 0.4 e 10.3: retrato antes e depois |
| 6. Busca vazia e versão no painel sem verificação | Tarefa 7 e 11.5 |
| 7. Comandos que pareciam passar sem conferir | 1.2, 2.2 e 10.1 param ou acusam a falha |

Também entrou a versão em execução do Elasticsearch no levantamento, que ele apontou como pendência.

**Segunda versão:** não pronto, com 5 dos 7 fechados, 2 parciais e 3 achados novos. Estratégia de merge e as quatro
adaptações foram mantidas.

| Achado | Correção |
|---|---|
| 1. O banco de upgrade vazava para os testes, que o apagariam | 0.1: `teste` e `upgrade` isolam o banco por comando. 0.4 guarda um dump e a 10.3 confere o banco antes de migrar |
| 2. Checkout novo não rodava | 0.1: `config/database.yml`, pasta de trabalho fixa e versão do pnpm |
| 3. Blocos terminavam com sucesso apesar de falha | 2.2 e 10.1 devolvem erro no bloco inteiro |
| Pendência: SSO por proxy fora da matriz | Incluído na matriz de integrações do spec |

**Terceira versão:** pronto com ajustes, **nenhum bloqueio para começar**. Todos os achados anteriores fechados. Ajustes
feitos: encerrar e religar os processos locais entre as fases (0.4, 7.3 e 10.3), recriar sempre o mesmo banco em que a
suíte roda (10.2) e deixar claro que a reindexação é no container de produção (11.5).

## Revisões do código (GPT-6 Astra, 2026-12-18)

| Achado | Resultado |
|---|---|
| Mudar o tempo contabilizado reiniciava o player de áudio | Procede. Com áudio no artigo, só as células do tempo são trocadas |
| Teste de anexo esquecido removido por engano | Procede. Voltou, adaptado para telefone |
| A troca parcial cortava os detalhes abertos do artigo | Procede. A altura acompanha o conteúdo |

A suíte completa do frontend ainda apontou cinco testes do mobile que abriam nota ou e-mail. Eles cobrem funções que
valem para o telefone, então foram adaptados, não removidos.
