# Contas do NChat no NDesk — Plano de Implementação (NDESK-82)

> **Para quem executa:** SUB-SKILL OBRIGATÓRIA: `superpowers:subagent-driven-development` (recomendada) ou
> `superpowers:executing-plans`, tarefa por tarefa. Os passos usam checkbox (`- [ ]`).

**Objetivo:** o NDesk recebe os eventos de conta e de pessoa do NChat e cria, vincula ou desativa organizações e
usuários sozinho, sem poder alcançar quem não tem relação com o evento.

**Arquitetura:** um endpoint autenticado valida e grava o evento; um job aplica a regra sob uma trava única, numa
transação. As regras são serviços pequenos, um por tipo de evento, que devolvem um resultado. Uma página no admin
clássico mostra os eventos e resolve os pendentes.

**Stack:** Rails 8.1, PostgreSQL, delayed_job, CoffeeScript/Spine (admin clássico), RSpec.

**Spec:** [2026-12-28-contas-nchat-design.md](2026-12-28-contas-nchat-design.md) (v2.2). Leia junto: o plano não
repete as tabelas de regra dela.

**Aprovação:** plano aprovado pelo usuário em 2026-12-28.

## Restrições globais

- Branch `feat/ndesk-82-contas-nchat`. Push livre nela; PR só quando o usuário pedir.
- Cabeçalho `# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/` em todo `.rb` novo.
- Comentário só para o que o código não diz, em inglês, uma ou duas linhas. Nada de "correção de segurança".
- Textos de tela e motivos em inglês, dentro de `__()`; a tradução fica em `i18n/zammad.pt-br.po` (Tarefa 9).
- Serviços herdam de `Service::Base` e são chamados por `Service::X.execute(...)`.
- **Não usar `http_log_config`** no controller do NChat: ele grava todos os cabeçalhos e o corpo, e o token iria
  para a tabela `http_logs`.
- Achar organização só por `idcaixa` e usuário só por e-mail exato. Nunca `User.search`, nome ou texto.
- Nunca chamar `destroy` ou `delete` em `User` ou `Organization`.
- Domínio protegido: `newbyte.net.br`. Limite do corpo: 64 KB. Retenção: 90 dias. Tentativas: 5.
- UI só no admin clássico. Dado vindo do NChat sempre com `<%= %>`, nunca `<%- %>`.
- O repositório é público: nada de token, e-mail real, nome de cliente ou endereço interno em código, teste ou
  commit.

Todo comando de teste usa um banco e um Redis só desta task:

```bash
teste() {
  env RAILS_ENV=test VITE_TEST_MODE=1 DATABASE_URL="postgresql:///${BANCO:-ndesk82_test}" \
    REDIS_URL="redis://localhost:6379/${REDIS_N:-5}" CI_SKIP_ASSETS_PRECOMPILE=1 "$@"
}
```

Dois grupos só rodam ao mesmo tempo com `BANCO` e `REDIS_N` diferentes, cada banco criado como no Passo 1 da
Tarefa 1.

## Foco da revisão

Entradas que a spec não detalha e que mais podem morder alguém. Cada uma tem teste na tarefa indicada:

1. **Evento repetido** com um Conferir aberto: o segundo é Ignorado e o Conferir continua aberto (Tarefa 6).
2. **Resposta num chamado antigo depois que a pessoa troca de organização:** o chamado fica onde estava (Tarefa 3).
3. **n8n reenvia ou a fila falha depois de gravar:** a resposta é `200`, o evento não se perde e nada duplica
   (Tarefa 7).
4. **E-mail com maiúsculas, espaços ou domínio acentuado:** acha o usuário que já existe (Tarefa 7).
5. **Nome vazio, muito longo ou com caractere nulo:** a pessoa e a organização nascem mesmo assim (Tarefas 4, 5 e
   7).

## Arquivos

| Arquivo | Responsabilidade |
|---|---|
| `db/migrate/20261228120000_create_nchat_tables.rb` | três tabelas e a coluna `idcaixa` |
| `db/migrate/20261228120001_add_nchat_integration.rb` | settings e agendamento |
| `app/models/nchat.rb` | módulo e prefixo `nchat_` |
| `app/models/nchat/{event,membership,profile}.rb` | tabelas |
| `app/models/nchat/{outcome,lock,lookup,protection,affiliation,overview}.rb` | objetos de apoio, um papel cada |
| `app/models/nchat/unresolvable_error.rb` | erro que não adianta tentar de novo |
| `app/models/user/nchat_account.rb` | ligação do usuário com a integração |
| `app/services/service/nchat/*.rb` | receber, aplicar, as quatro regras, reprocessar e decidir |
| `app/jobs/nchat_event_job.rb`, `app/jobs/nchat_events_maintenance_job.rb` | aplicar com novas tentativas; reenfileirar e limpar |
| `app/controllers/integration/nchat_controller.rb` | entrada com token |
| `app/controllers/integration/nchat_events_controller.rb` e policy | página do admin |
| `config/routes/integration_nchat.rb` | rotas |
| `app/assets/javascripts/app/controllers/_integration/nchat.coffee` e `views/integration/nchat.jst.eco` | tela |

A terceira tabela, `nchat_profiles`, guarda as duas marcas da spec por usuário: criado pela integração e
desativado pela integração.

Specs que já existem e comparam listas exatas, a atualizar na tarefa que os quebra: `spec/models/user_spec.rb`
(`refs_known`, Tarefa 1) e `spec/models/system_report_spec.rb` (`nchat_integration`, Tarefa 2).

---

### Tarefa 1: Tabelas e modelos

**Arquivos:**

- Criar: `db/migrate/20261228120000_create_nchat_tables.rb`, `app/models/nchat.rb`,
  `app/models/nchat/{event,membership,profile,outcome,lock,unresolvable_error}.rb`,
  `app/models/user/nchat_account.rb`, `spec/factories/nchat.rb`
- Modificar: `app/models/user.rb:34` (incluir o concern), `app/models/organization.rb` (associação),
  `spec/models/user_spec.rb` (`refs_known`)
- Teste: `spec/models/nchat/event_spec.rb`, `spec/models/user/nchat_account_spec.rb`

**Interfaces — produz:**

```ruby
Nchat::Event       # kind, account_id, account_name, email, person_name, status, reason, attempts,
                   # user_id (a pessoa examinada), decided_by_id, decided_at, created_at, updated_at
  KINDS            = %w[account_created account_deleted account_user_created account_user_deleted]
  PERSON_KINDS     = %w[account_user_created account_user_deleted]
  STATUSES         = %w[pending applied ignored rejected review failed]
  .stalled         # scope: pending com updated_at há mais de 10 minutos
  .unresolved      # scope: failed, review e stalled
  #person?         # => bool
  #superseded?     # => bool, regra "evento velho não desfaz o novo"
Nchat::Membership  # user_id, organization_id, state, started_at, ended_at
  STATES           = %w[active ended left]
                   # ended: saiu da conta, a organização continua no cadastro
                   # left:  saiu da conta e a organização saiu do cadastro
Nchat::Profile     # user_id, created_by_integration (bool), deactivated_at
Nchat::Outcome     # Data.define(:status, :reason); .applied, .ignored(reason), .review(reason)
Nchat::Lock.synchronize { ... }        # transação + pg_advisory_xact_lock, chave própria
Nchat::UnresolvableError < StandardError
User#nchat_profile, User#nchat_memberships, User#nchat_events, Organization#nchat_memberships
User#nchat_sync    # attr_accessor: a gravação em curso é da integração
```

- [ ] **Passo 1: criar o banco de teste**

`createdb ndesk82_test && teste bundle exec rake db:migrate db:seed`. Esperado: termina sem erro.

- [ ] **Passo 2: escrever os testes que falham**

`spec/models/nchat/event_spec.rb`, com `create(:nchat_event, ...)`:

`superseded?` olha eventos mais novos (`id` maior) da mesma conta, do mesmo e-mail e da mesma família (pessoa ou
conta):

| Este evento | É superado por um mais novo que esteja |
|---|---|
| `account_user_created`, `account_created` | `applied`, `review` ou `ignored` |
| `account_user_deleted` | `applied` ou `review`; **não** por `ignored` |
| `account_deleted` | nunca: o ID da conta não é reaproveitado, então a exclusão é definitiva |

- Um exemplo por caso da tabela, mais: mais novo `pending`, `rejected` ou `failed`; outra conta; outro e-mail; outra família.
  Todos `false`.
- `unresolved` devolve `failed`, `review` e o `pending` de 11 minutos; não o de 9.

`spec/models/user/nchat_account_spec.rb`:

- Usuário com `nchat_profile.deactivated_at` preenchido e `update!(active: true)` comum: `deactivated_at` vira
  `nil`.
- O mesmo com `user.nchat_sync = true`: `deactivated_at` continua.
- `user.destroy!` apaga perfil, vínculos e os eventos com o `user_id` dele, e não levanta erro quando ele é o
  `decided_by` de um evento (o evento fica, com `decided_by_id` nulo).
- `organization.destroy` apaga os vínculos dela.
- `attributes_with_association_ids` de usuário **e de organização** não traz chave começada por `nchat`.

- [ ] **Passo 3: rodar e ver falhar**

`teste bundle exec rspec spec/models/nchat spec/models/user/nchat_account_spec.rb`. Esperado:
`uninitialized constant Nchat`.

- [ ] **Passo 4: implementar**

Migration `CreateNchatTables < ActiveRecord::Migration[8.1]`, sem a guarda `system_init_done`, no formato de
`20261028000001_create_ticket_distribution_members.rb` (`id: :integer`, `limit: 3` nas datas):

- `nchat_events`: `kind` (30, not null), `account_id` integer, `account_name` 255, `email` 255, `person_name` 255,
  `status` (20, not null, padrão `pending`), `reason` 500, `attempts` integer padrão 0, `user` e `decided_by`
  FKs para `users`, `decided_at`. Índices em `[account_id, email]` e `[status, updated_at]`.
- `nchat_memberships`: FKs `user` e `organization` not null, `state` (10, not null, padrão `active`), `started_at`
  not null, `ended_at`. Único em `[user_id, organization_id]`.
- `nchat_profiles`: FK `user` única, `created_by_integration` boolean padrão false, `deactivated_at`.
- `organizations.idcaixa` string 30, só se a coluna não existir. Produção já tem coluna e campo na tela; a migration
  não mexe em nenhum dos dois.

`User::NchatAccount` declara as associações com `dependent: :destroy`,
`has_many :nchat_decisions, class_name: 'Nchat::Event', foreign_key: :decided_by_id, dependent: :nullify`,
`association_attributes_ignored` para todas, e o `after_update` da marca. O `include` fica junto dos outros, na linha
34, porque `destroy_move_dependency_ownership` recusa a exclusão se sobrar referência. `Organization` também leva a
associação para `association_attributes_ignored`; sem isso, toda organização passaria a sair na API com os vínculos.

- [ ] **Passo 5: rodar e ver passar**

O mesmo comando do Passo 3, mais `spec/models/user_spec.rb spec/models/organization_spec.rb spec/lib/models_spec.rb`,
que travam referências entre modelos. Esperado: 0 falhas.

- [ ] **Passo 6: commit** — `feat(nchat): tabelas e modelos dos eventos do NChat (NDESK-82)`

---

### Tarefa 2: Configuração

**Arquivos:**

- Criar: `db/migrate/20261228120001_add_nchat_integration.rb`
- Modificar: `db/seeds/settings.rb` (depois de `check_mk_token`), `spec/models/system_report_spec.rb`
- Teste: `spec/db/migrate/add_nchat_integration_spec.rb`, `spec/db/seeds/nchat_spec.rb`

**Interfaces — produz:** settings `nchat_integration` (boolean, `Integration::Switch`, padrão `false`) e
`nchat_token` (área `Core`, `SecureRandom.hex(32)`), ambos com `permission: ['admin.integration']` e
`frontend: false`.

- [ ] **Passo 1: escrever os testes que falham**

- Migration, sem os settings: cria os dois. Com eles já gravados: não troca os valores.
- Seeds: `Setting.get('nchat_integration')` é `false`; `Setting.get('nchat_token')` tem 64 caracteres.
- `Organization.column_names` tem `idcaixa` depois de `db:create db:migrate db:seed` em banco vazio.

- [ ] **Passo 2: rodar e ver falhar** — `teste bundle exec rspec spec/db/migrate/add_nchat_integration_spec.rb
  spec/db/seeds/nchat_spec.rb`

- [ ] **Passo 3: implementar**, com a guarda `return if !Setting.exists?(name: 'system_init_done')` na migration.

- [ ] **Passo 4: rodar e ver passar**, mais `spec/requests/settings_spec.rb spec/models/system_report_spec.rb`.

- [ ] **Passo 5: commit** — `feat(nchat): configuração da integração (NDESK-82)`

---

### Tarefa 3: Organizações da pessoa, sem mover chamados

**Arquivos:**

- Criar: `app/models/nchat/affiliation.rb`
- Modificar: `app/models/user/updates_ticket_organization.rb`, `app/models/ticket.rb:722`
  (`check_default_organization`)
- Teste: `spec/models/nchat/affiliation_spec.rb`, `spec/models/ticket_spec.rb`

Dois pontos do Zammad movem chamados, e os dois precisam ceder:

1. `User::UpdatesTicketOrganization`, quando a organização principal muda.
2. `Ticket#check_default_organization`, em **todo** save do chamado: se a organização dele não está mais no cadastro
   do cliente, vira a principal atual. Uma resposta do agente num chamado antigo já basta.

**Interfaces — produz:**

```ruby
User#skip_ticket_organization_update   # attr_accessor; true suspende o ajuste só naquela instância
Nchat::Affiliation.new(user)
  #current_organization_ids  # => [Integer], cadastro (principal + secundárias) menos vínculos `ended`
  #join!(organization)       # vínculo `active`; as `ended` saem do cadastro e viram `left`
  #leave!(organization)      # vínculo `left`; tira a organização do cadastro
  #finish!(organization)     # vínculo `ended`; o cadastro não muda
Nchat::Membership.left?(user_id:, organization_id:)  # => bool
```

`left` não conta em `current_organization_ids`: se o suporte puser a organização de volta à mão, ela volta a valer.
`leave!` e `finish!` criam a linha quando ela não existe, que é o caso de toda pessoa de antes. `join!` depois de
`left` ou `ended` volta para `active`, com `started_at` novo e `ended_at` nulo.

- [ ] **Passo 1: escrever os testes que falham**

- `join!` em quem não tem organização: vira a principal.
- `join!` em quem tem a principal A: A continua principal e B entra em `organization_ids`.
- `join!` repetido: nada duplica, `started_at` não muda.
- `join!(B)` em quem tem A encerrada: `organization_id == B.id` e `organization_ids == []`.
- `leave!` da principal com duas secundárias: assume a de `started_at` mais antigo; sem vínculos, a de menor ID.
- `leave!` de secundária: a principal não muda.
- `leave!` e `finish!` sem linha anterior: ela nasce no estado certo. `join!` em seguida: `active`.
- `finish!`: `organization_id` igual e `current_organization_ids` sem ela.
- Organização `left` posta de volta à mão: volta a aparecer em `current_organization_ids`.
- **Chamados, logo depois:** cliente em A e B, com chamados nas duas e `ticket_organization_reassignment` ligado;
  depois de `leave!(A)`, os de A continuam em A.
- **Chamados, no save seguinte:** no mesmo cenário, `ticket.reload.update!(title: 'x')` e um artigo novo do agente
  deixam o chamado em A. O mesmo depois de `finish!(A)` seguido de `join!(B)`.
- **O resto do Zammad não muda:** sem vínculo `left`, tirar a organização do cliente à mão e salvar o chamado ainda o
  leva para a principal atual. Trocar o cliente do chamado também recalcula, mesmo com `left`.
- Uma troca comum (`user.update!(organization: C)`) move os chamados da principal anterior como sempre.
- `Setting.get('ticket_organization_reassignment')` é igual antes e depois.
- **Tudo ou nada sem ajuda de quem chama:** com `user.save!` falhando, `organization_ids`, o vínculo e o valor
  anterior de `skip_ticket_organization_update` voltam ao que eram.

- [ ] **Passo 2: rodar e ver falhar** — `teste bundle exec rspec spec/models/nchat/affiliation_spec.rb`

- [ ] **Passo 3: implementar**

A ordem de gravação importa: `organization_ids=` grava na hora, e a validação recusa a principal repetida nas
secundárias. Cada método público abre `User.transaction`, para valer também fora do job.

Em `check_default_organization`, sair antes da última linha quando o save não muda `customer_id` nem
`organization_id` e `Nchat::Membership.left?` for verdadeiro. A consulta só acontece quando o Zammad já ia trocar a
organização, então o custo nos saves comuns é zero.

O arranjo é este:

```ruby
def arrange!(ids)
  primary = [user.organization_id, *active_ids_oldest_first, *ids.sort].find { ids.include?(it) }

  previous = user.skip_ticket_organization_update
  user.skip_ticket_organization_update = true
  user.organization_ids = ids - [primary]
  user.organization_id  = primary
  user.save!
ensure
  user.skip_ticket_organization_update = previous
end
```

- [ ] **Passo 4: rodar e ver passar**, mais `spec/models/user_spec.rb spec/models/ticket_spec.rb`.

- [ ] **Passo 5: commit** — `feat(nchat): vínculo com organizações sem mover chamados (NDESK-82)`

---

### Tarefa 4: Regras de conta

**Arquivos:**

- Criar: `app/models/nchat/lookup.rb`, `app/services/service/nchat/{account_created,account_deleted}.rb`
- Teste: `spec/models/nchat/lookup_spec.rb`, `spec/services/service/nchat/{account_created,account_deleted}_spec.rb`

**Interfaces — produz:**

```ruby
Nchat::Lookup.organization(account_id)  # => Organization | nil; mais de uma levanta Nchat::UnresolvableError
Nchat::Lookup.user(email)               # => User | nil; idem. O e-mail já chega normalizado
Service::Nchat::AccountCreated.execute(event:)  # => Nchat::Outcome
Service::Nchat::AccountDeleted.execute(event:)  # => Nchat::Outcome
```

Motivos, com estas palavras: `The account was deleted before.`, `The organization is inactive.`,
`No organization with this account ID exists.`, `More than one organization has this account ID.`,
`More than one user has this email address.`

- [ ] **Passo 1: escrever os testes que falham**

Um exemplo por linha das tabelas 6.1 e 6.6 da spec, e:

- `Lookup.organization` com dois registros de mesmo `idcaixa`, e `Lookup.user` com dois de mesmo e-mail
  (`user_email_multiple_use` ligado): levanta o erro.
- `Lookup.user('')` e `Lookup.user(nil)` devolvem `nil` com usuários sem e-mail no banco.
- `idcaixa == '122'` no que nasce, e `Lookup.organization(122)` acha.
- Nome já usado com outra caixa de letras (`pousada sol`): nasce `Pousada Sol (122)`. Com este também usado: nasce
  `Conta NChat 122`.
- Nome de 200 caracteres: nasce com 150; se colidir, termina em `(122)` e continua com 150.
- Nome vazio: nasce `Conta NChat 122`.
- Conta renomeada: segundo `account_created` com outro nome não altera `name`.
- `account_deleted` guardado antes, sem organização: `account_created` depois é Ignorado e não cria nada. O mesmo para
  a pessoa adicionada que criaria a organização.

- [ ] **Passo 2: rodar e ver falhar**, **Passo 3: implementar**, **Passo 4: rodar e ver passar** —
  `teste bundle exec rspec spec/models/nchat/lookup_spec.rb spec/services/service/nchat`

- [ ] **Passo 5: commit** — `feat(nchat): regras de conta criada e excluída (NDESK-82)`

---

### Tarefa 5: Regras de pessoa

**Arquivos:**

- Criar: `app/models/nchat/protection.rb`, `app/services/service/nchat/{person_added,person_removed}.rb`
- Teste: `spec/models/nchat/protection_spec.rb`, `spec/services/service/nchat/{person_added,person_removed}_spec.rb`

**Interfaces:**

- Consome: `Nchat::Lookup`, `Nchat::Affiliation`, `Service::Nchat::AccountCreated`, `User#nchat_sync`.
- Produz: `Nchat::Protection.protected?(email:, user:)` (`user` pode ser `nil`),
  `Service::Nchat::PersonAdded.execute(event:)`, `Service::Nchat::PersonRemoved.execute(event:)`.

Motivos: `Protected person (internal email, agent or admin).`, `No user with this email address exists.`,
`The person does not belong to this organization.`,
`The user was deactivated outside of this integration.`,
`The person existed before this integration and may belong to another account.`

- [ ] **Passo 1: escrever os testes que falham**

Proteção: `ana@newbyte.net.br` sim; `ana@fakenewbyte.net.br` e `ana@newbyte.net.br.exemplo.com` não; agente sim;
quem só tem `admin.user` sim; cliente não.

`PersonAdded`, um exemplo por passo da regra 6.2, e:

- **Organização por domínio:** com a organização D marcada com `domain_assignment` para o domínio da pessoa, quem nasce
  pelo evento da conta A tem só A, e ao sair de A é desativada.
- Pessoa nova: papéis iguais a `Role.signup_role_ids`, `password` em branco, `nchat_profile.created_by_integration`
  verdadeiro, organização principal certa, e nenhum e-mail enviado (`NotificationFactory::Mailer` não recebe
  `deliver`).
- Nome `Maria da Silva`: `firstname` `Maria`, `lastname` `da Silva`. Nome vazio: nasce com o e-mail como
  identificação. Nome de 300 caracteres: `firstname` e `lastname` com até 100.
- Protegido por e-mail ou por permissão: Ignorado, e a organização inexistente **não** é criada.
- Desativado pelo suporte: Ignorado, continua inativo e nenhuma organização é criada.
- Desativado pela integração: `active: true`, `deactivated_at` nulo, mesmo `id`, organização do evento como
  principal, chamados antigos na organização antiga.
- Papel padrão com `ticket.agent`, e outro só com `admin.user` (forçados com
  `allow(Role).to receive(:signup_role_ids)`): levanta `Nchat::UnresolvableError` com
  `The default signup role gives agent or admin permissions.`, e nenhum usuário é gravado.

`PersonRemoved`, um exemplo por linha da tabela 6.3, e:

- Conhecida na última conta: só `active` e `updated_at` mudam no usuário; e-mail, nome, `organization_id` e a
  organização dos chamados iguais.
- Conhecida, com sessão gravada na tabela `sessions`: a sessão some depois do commit.
- De antes na última conta: `active` continua `true`, vínculo encerrado, resultado `review`.
- Com outra organização posta à mão, sem vínculo: continua ativa.
- **Evento sem relação:** com 60 usuários no banco e e-mail desconhecido, a foto completa
  (`User.reorder(:id).pluck(:id, :active, :email, :organization_id, :updated_at)`, mais a de organizações e a de
  vínculos) é igual antes e depois. O mesmo com dois usuários de e-mail igual.

- [ ] **Passo 2: rodar e ver falhar**

- [ ] **Passo 3: implementar**

Ordem das conferências em `PersonRemoved`: protegido; usuário não existe; organização não existe; organização
fora das atuais; já inativo; tem outra atual; conhecida; de antes. Em `PersonAdded`: protegido; inativo por outra
mão; organização; usuário. O nome é dividido antes de gravar, com
`User.name_guess(name.to_s, email) || [name.to_s, '']` (ele devolve `nil` para uma palavra só), e cada parte é
cortada em 100. O usuário novo já nasce com `organization` preenchida: vazia, `User#domain_based_assignment` escolheria
outra. `nchat_sync = true` só em volta da gravação de `active`.

As regras de pessoa atribuem `event.user` assim que acham ou criam o usuário; quem grava o evento é a Tarefa 6.

- [ ] **Passo 4: rodar e ver passar** — `teste bundle exec rspec spec/models/nchat spec/services/service/nchat`

- [ ] **Passo 5: commit** — `feat(nchat): regras de pessoa adicionada e removida (NDESK-82)`

---

### Tarefa 6: Aplicação, novas tentativas e manutenção

**Arquivos:**

- Criar: `app/services/service/nchat/apply_event.rb`, `app/jobs/nchat_event_job.rb`,
  `app/jobs/nchat_events_maintenance_job.rb`
- Modificar: `db/migrate/20261228120001_add_nchat_integration.rb` e `db/seeds/schedulers.rb` (agendamento
  `Process and clean up NChat events.`, `NchatEventsMaintenanceJob.perform_now`, 10 minutos, `prio: 2`)
- Teste: `spec/services/service/nchat/apply_event_spec.rb`, `spec/jobs/nchat_event_job_spec.rb`,
  `spec/jobs/nchat_events_maintenance_job_spec.rb`, `spec/models/nchat/concurrency_spec.rb`

**Interfaces — produz:** `Service::Nchat::ApplyEvent.execute(event:)`, que grava status e motivo e só age em
evento `pending`; `NchatEventJob.perform_later(event_id)`.

- [ ] **Passo 1: escrever os testes que falham**

`ApplyEvent`:

- Grava o resultado da regra; chamado de novo no mesmo evento, não altera nada.
- Evento superado: Ignorado com `A newer event for the same person or account was already processed.`
- Erro no meio da regra (`allow_any_instance_of(Nchat::Membership)` falhando ao salvar): nem usuário nem
  organização ficam gravados, e o evento continua `pending`.
- Conferir aberto + pessoa adicionada em outra conta: o Conferir vira Ignorado com
  `A newer event for this person was applied.`
- **Conferir aberto + o mesmo evento repetido:** o repetido é Ignorado e o Conferir **continua aberto**.
- Saída, volta e nova saída de pessoa de antes: o primeiro Conferir fecha e a nova saída abre outro.
- `event.user_id` fica gravado em `applied` e `review`.
- **Ordem trocada:** para cada par (adicionada, removida) da mesma pessoa, na mesma conta e em contas diferentes,
  aplicar na ordem de chegada e na inversa. Para quem já existe, `active` e as organizações atuais no fim são iguais,
  **inclusive com a organização já inativa**. Pessoa nova que entra e sai da mesma conta termina sem acesso nos dois
  casos: inativa, ou nem criada. Conta excluída e depois criada: sem organização ativa nos dois casos.
- `created_by_id` do que nasce é 1.

Job (`performs_jobs: true` onde precisar):

- Erro comum: 5 tentativas, esperas de 30, 60, 90 e 120 segundos, depois `failed` com `reason` e `attempts == 5`.
- **Dois jobs do mesmo evento** (o normal e o da manutenção): o total continua em 5 tentativas, e um erro que chega
  depois de o outro aplicar não troca `applied` por `failed`.
- `Nchat::UnresolvableError`: `failed` na primeira.
- Evento apagado antes do job: não levanta erro.
- Integração desligada depois de receber: o job não faz nada e o evento fica `pending`; ao religar, a manutenção o
  aplica.

Manutenção:

- Reenfileira o que está em `Nchat::Event.stalled`; com a integração desligada, nada.
- **O agendamento existe:** nos specs de migration e de seeds, `Scheduler` ativo com
  `method: 'NchatEventsMaintenanceJob.perform_now'` e `period` de 600.
- Apaga `applied`, `ignored` e `rejected` com `updated_at` há mais de 90 dias; mantém `pending`, `review` e
  `failed` de 200 dias.

Concorrência, em commits reais, no formato de `spec/models/ticket/distribution/concurrency_spec.rb`:

- Pessoa conhecida em A e B, duas threads com a saída de A e a de B: no fim, inativa, e os dois eventos `applied`.
- Duas threads com o mesmo `account_created`: uma organização.

- [ ] **Passo 2: rodar e ver falhar**

- [ ] **Passo 3: implementar**

`ApplyEvent` faz tudo dentro de `Nchat::Lock.synchronize`, relendo o evento depois de pegar a trava. Só resultado
`applied` ou `review` fecha Conferir antigos do mesmo `user_id`.

O job **não usa `retry_on`**: o contador do Rails é por job, e a manutenção criaria uma segunda sequência. A conta é
do evento. No erro, sob a mesma trava e só se ainda estiver `pending`: soma `attempts`, grava `failed` na quinta ou
em `Nchat::UnresolvableError`, ou agenda `NchatEventJob.set(wait: attempts * 30.seconds)`. O erro vai para
`Rails.logger.error`. O job roda como usuário 1, e `reason` é cortado em 500.

- [ ] **Passo 4: rodar e ver passar** — os quatro specs; o de concorrência grava de verdade, então nunca ao mesmo
  tempo que outro no mesmo banco.

- [ ] **Passo 5: commit** — `feat(nchat): aplica os eventos sob trava, com novas tentativas (NDESK-82)`

---

### Tarefa 7: Entrada dos eventos

**Arquivos:**

- Criar: `app/services/service/nchat/receive_event.rb`, `app/controllers/integration/nchat_controller.rb`,
  `config/routes/integration_nchat.rb`
- Teste: `spec/services/service/nchat/receive_event_spec.rb`, `spec/requests/integration/nchat_spec.rb`

**Interfaces — produz:** `Service::Nchat::ReceiveEvent.execute(payload:)` → `Nchat::Event` gravado (`pending` ou
`rejected`); evento desconhecido levanta `Exceptions::UnprocessableContent`. Rota
`POST /api/v1/integration/nchat` → `integration/nchat#create`.

- [ ] **Passo 1: escrever os testes que falham**

Pedidos, com `headers: { 'X-NChat-Token' => Setting.get('nchat_token') }`:

| Caso | Resposta | `Nchat::Event.count` |
|---|---|---|
| os quatro eventos, no formato que o NChat envia (com `users`, `role`, `custom_attributes`) | `200`, `{"result":"accepted"}` | +1, `pending`, job na fila |
| sem cabeçalho; token errado; `nchat_token` vazio e cabeçalho vazio | `401` | 0 |
| token errado e integração desligada | `401` | 0 |
| token certo e integração desligada | `422` | 0 |
| corpo de 64 KB + 1 | `422` | 0 |
| JSON malformado | `400` | 0 |
| corpo certo, mas enviado como formulário; evento só na query string | `422` | 0 |
| corpo é uma lista; evento `conversation_created`; corpo inteiro dentro de `body` | `422`, `Unknown event.` | 0 |
| e-mail ausente, `null`, `""`, `"   "`, `"x"`, objeto | `422` | +1, `rejected`, sem job |
| ID da conta ausente, `0`, `-1`, `"abc"`, `2147483648` | `422` | +1, `rejected`, sem job |

E mais:

- `" Maria@Exemplo.COM "` é gravado como `maria@exemplo.com`; domínio em punycode vira o mesmo texto que
  `User#check_email` gravaria.
- `account.id` como texto `"122"` é aceito como 122.
- Nome com `"\u0000"`: gravado sem o caractere.
- Nada do token nem de `users` aparece em `HttpLog` nem nas colunas do evento.
- **Com a proteção CSRF ligada** (`ActionController::Base.allow_forgery_protection = true` no exemplo): responde `200`
  sem sessão, e a resposta não traz `CSRF-TOKEN` nem `Set-Cookie`. `Session.count` não muda, nem com token errado.
- Token trocado por fora do modelo (`update_all`, que não limpa o cache) depois de um `Setting.get('nchat_token')`: o
  antigo recebe `401` e o novo `200`.
- `NchatEventJob.perform_later` levantando erro: responde `200`, o evento fica `pending`, e a manutenção o aplica.

- [ ] **Passo 2: rodar e ver falhar**

- [ ] **Passo 3: implementar**

`skip_before_action :session_update, :user_device_log, :verify_csrf_token` e
`skip_after_action :set_csrf_token_headers`, como em `app/controllers/mcp_controller.rb:28`; sem pular
`session_update`, cada POST criaria uma linha em `sessions`. Depois, `before_action` na ordem: token
(`ActiveSupport::SecurityUtils.secure_compare`, recusando token vazio), ligada, tipo JSON, tamanho por
`request.raw_post.bytesize`.

O token é lido com `Setting.find_by(name: 'nchat_token')`, porque `Setting.get` guarda o valor por até 15 segundos em
cada processo, e um token trocado continuaria valendo. O corpo vem de `request.request_parameters`, não de `params`.

E-mail: `EmailHelper::Idn.to_unicode(value).downcase.strip` e depois `EmailAddressValidation#valid?`, até 255
caracteres. Textos: sem caractere nulo, `squish`, até 255. O job entra na fila depois do `create!`, fora de
transação, e um erro ao enfileirar só vai para o log.

- [ ] **Passo 4: rodar e ver passar**

- [ ] **Passo 5: commit** — `feat(nchat): endpoint autenticado para os eventos do NChat (NDESK-82)`

---

### Tarefa 8: Ações da página

**Arquivos:**

- Criar: `app/models/nchat/overview.rb`, `app/services/service/nchat/{retry_event,resolve_review}.rb`,
  `app/controllers/integration/nchat_events_controller.rb`,
  `app/policies/controllers/integration/nchat_events_controller_policy.rb`
- Modificar: `config/routes/integration_nchat.rb`
- Teste: `spec/services/service/nchat/{retry_event,resolve_review}_spec.rb`,
  `spec/requests/integration/nchat_events_spec.rb`

**Interfaces — produz**, todas exigindo `admin.integration.nchat` e respondendo com o panorama:

| Rota em `/api/v1/integration/nchat` | Ação |
|---|---|
| `GET /events` | panorama |
| `POST /token` | gera outro token |
| `POST /events/:id/retry` | reprocessa; só `failed` |
| `POST /events/:id/resolve`, `{ decision: 'deactivate' \| 'keep' }` | decide; só `review` |

```ruby
Nchat::Overview.new(token:).as_json
# { url:, token:, counts: { failed:, review:, stalled: },
#   events: [{ id:, kind:, account_id:, email:, status:, reason:, decided_by:, created_at: }] }
```

`events` traz primeiro os 200 não resolvidos mais antigos e depois os 50 mais recentes dos outros. Ao resolver uns,
aparecem os seguintes; `counts` mostra o total.

- [ ] **Passo 1: escrever os testes que falham**

- Em **cada** rota: agente e cliente recebem `403`; sem login, `403`; quem tem `admin.integration` recebe `200`.
- `retry` de `failed`: volta a `pending`, `attempts` 0, job na fila. De `applied`: `422` com
  `Only failed events can be processed again.`
- `resolve` com `deactivate`: usuário inativo, `deactivated_at` preenchido, evento `applied`, `decided_by_id` e
  `decided_at` gravados. Se a pessoa voltar ao NChat, é reativada.
- `resolve` com `keep`: usuário igual, evento `ignored` com `Kept active by decision.`
- `deactivate` quando a pessoa já tem outra organização atual, virou agente ou já está inativa: usuário não muda,
  evento `ignored` com o motivo.
- **E-mail que mudou de dono:** U1 cai em Conferir, troca de e-mail, e U2 passa a usar o antigo. `deactivate` não altera
  nenhum dos dois; evento `ignored` com `The email address of this user has changed.`
- `resolve` em evento já decidido, ou decisão desconhecida: `422`, nada muda.
- Com um atributo personalizado obrigatório em `User` e vazio nesta pessoa, `deactivate` e a saída automática
  funcionam (o Zammad não valida isso sem `screen`; o teste protege contra mudança do upstream).
- Um `review` de 200 dias e um `pending` de 11 minutos, com 60 eventos mais novos aplicados, aparecem em `events` e em
  `counts`.
- `POST /token`: o token anterior passa a receber `401`.

- [ ] **Passo 2: rodar e ver falhar**

- [ ] **Passo 3: implementar**

Os dois serviços usam `Nchat::Lock.synchronize` e releem o evento. `ResolveReview` age só em `event.user`, nunca numa
busca pelo e-mail, e declara `requires_current_user!`, para o histórico mostrar quem decidiu.

- [ ] **Passo 4: rodar e ver passar**

- [ ] **Passo 5: commit** — `feat(nchat): API da página com reprocesso e decisão (NDESK-82)`

---

### Tarefa 9: Página no admin

**Arquivos:**

- Criar: `app/assets/javascripts/app/controllers/_integration/nchat.coffee`,
  `app/assets/javascripts/app/views/integration/nchat.jst.eco`
- Modificar: `i18n/zammad.pot` (gerado), `i18n/zammad.pt-br.po` (só as nossas entradas)
- Teste: `spec/system/system/integration/nchat_spec.rb`

**Interfaces — consome:** as rotas da Tarefa 8 e o setting `nchat_integration`.

- [ ] **Passo 1: escrever o teste que falha** (`type: :system`, admin, no formato de `sipgate_spec.rb`)

- A página aparece em Sistema › Integrações, com a URL e o token.
- Ligar o switch grava `nchat_integration` como `true`.
- Evento `failed`: clicar em Reprocessar muda a situação.
- Evento `review`: Desativar abre confirmação; confirmando, o usuário fica inativo. Manter resolve sem confirmação.
- Gerar outro token abre confirmação e troca o valor.
- Um `reason` com `<img src=x onerror=alert(1)>` aparece como texto.

- [ ] **Passo 2: implementar**

`class Nchat extends App.ControllerIntegrationBase`, registrada como `IntegrationNchat` em `NavBarIntegrations`
com `permission: ['admin.integration.nchat']`. Layout da seção 8 da spec, usando as classes que já existem.
Confirmações com `App.ControllerConfirm`. Pelas regras de UI do projeto, os botões que só abrem confirmação não
são vermelhos; o que confirma é `btn--danger`. A lista se atualiza a cada 20 segundos, como `App.HttpLog`, e
avisa quando `counts` passa do que está na tela. `Pending` parado há mais de 10 minutos conta no aviso do topo: é o
sinal de que a fila do NDesk parou.

Rótulos: `Account created`, `Account deleted`, `Person added`, `Person removed`; `Pending`, `Applied`, `Ignored`,
`Rejected`, `Needs review`, `Failed`; `Process again`, `Deactivate`, `Keep`, `Generate another`.

- [ ] **Passo 3: traduções**

`teste bundle exec rails generate zammad:translation_catalog`, depois as entradas em pt-BR. O `CLAUDE.md` pede para
não editar `.po` à mão, porque o Zammad traduz fora do repositório; os textos do fork não existem lá, e a NDESK-70
já criou a exceção para `zammad.pt-br.po`. O usuário autorizou o mesmo aqui em 2026-12-28. Conferir com `--check` e
com `msgfmt -c -o /dev/null i18n/zammad.pt-br.po`.

- [ ] **Passo 4: compilar e rodar**

```bash
teste bundle exec rake assets:precompile
TEST_BROWSER_HEADLESS=1 teste bundle exec rspec spec/system/system/integration/nchat_spec.rb
```

- [ ] **Passo 5: conferir na tela** com `bin/dev` num banco próprio, em português, tema claro e escuro, com um
  evento de cada situação. Guardar as capturas em `.newbyte/qa/`.

- [ ] **Passo 6: commit** — `feat(nchat): página da integração no admin clássico (NDESK-82)`

---

### Tarefa 10: Prova de ponta a ponta e virada

**Arquivos:**

- Criar: `spec/requests/integration/nchat_flow_spec.rb`, `docs/plans/2026-12-28-contas-nchat-conferencia.rb`
- Modificar: `.claude/NEWBYTE_WORKFLOW.md` (entrada no changelog)

- [ ] **Passo 1: teste de ponta a ponta** (`performs_jobs: true`, só por HTTP, sem chamar serviço)

Um exemplo por critério da seção 11 da spec, com o número no nome (`critério 7: ...`). O critério 1 roda com 60
usuários no banco e compara `User.pluck(:id, :active, :email, :organization_id)` antes e depois.

- [ ] **Passo 2: script de conferência em produção, só leitura**

Para `rails runner`, só com consultas, sem imprimir nome nem e-mail: tipo da coluna `idcaixa`; IDs das organizações com
valor repetido depois de normalizar (sem espaços e sem zeros à esquerda), com valor que só vira número ao normalizar
(`0122`, ou `122` com espaço no fim), não numérico e vazio, em listas separadas; se os papéis de cadastro têm
`ticket.agent` ou `admin.*`; quantos e-mails aparecem em mais de um usuário. Tudo dentro de um
`ActiveRecord::Base.transaction` cujo primeiro comando é `SET TRANSACTION READ ONLY`. Provar em `ndesk82_test`,
inclusive que uma escrita ali dentro é recusada pelo banco.

- [ ] **Passo 3: suíte**

Rodar em paralelo, cada grupo com `BANCO` e `REDIS_N` próprios (`ndesk82_test`/5 e `ndesk82_b`/6: dois grupos por vez):

1. `spec/models/nchat spec/services/service/nchat spec/jobs/nchat* spec/requests/integration/nchat*`
2. `spec/models/user_spec.rb spec/models/user spec/models/organization_spec.rb spec/models/ticket_spec.rb
   spec/models/ticket/article_spec.rb spec/lib/models_spec.rb`
3. `spec/db spec/requests/settings_spec.rb spec/requests/user_spec.rb spec/requests/organization_spec.rb
   spec/models/system_report_spec.rb`

Esperado: 0 falhas. Uma falha que também acontece em `origin/newbyte-stable` é registrada com o nome do teste.

- [ ] **Passo 4: lint** — `bundle exec rubocop` nos `.rb` novos e alterados, `pnpm lint` e
  `bundle exec brakeman -q`. Esperado: nada novo.

- [ ] **Passo 5: commit** — `test(nchat): critérios de aceite de ponta a ponta (NDESK-82)`

---

## Virada (fase Release)

A ordem e a volta atrás estão na seção 9 da spec. O que muda na prática:

1. Rodar o script de conferência em produção. **Parar** se houver `idcaixa` repetido, valor que só vira número ao
   normalizar, coluna que não seja texto, ou papel de cadastro com agente ou admin. Não numérico é só listado: nunca
   casa com o ID de uma conta. O código do NChat registra que existe uma organização assim.
2. Merge por merge commit, tag e deploy. A integração sobe desligada.
3. Ligar na página e copiar URL e token.
4. No n8n, no fluxo de contas: `POST` na URL, cabeçalho `X-NChat-Token`, corpo JSON igual a `{{ $json.body }}`, com
   nova tentativa ligada no nó, até 3. Na mesma edição, desconectar o ramo antigo. O ramo do NFiles não muda.
5. Conta e pessoa de teste: criar, adicionar, remover e adicionar de novo, conferindo cada evento na página.
6. Desligar o fluxo antigo e revogar a credencial dele, vendo antes quem mais a usa.

## Onde cada critério é provado

| Critério da spec | Tarefas |
|---|---|
| 1, 9 | 7, 10 |
| 2 | 4, 5, 10 |
| 3, 5, 6 | 4, 5, 10 |
| 4 | 3, 6, 10 |
| 7, 13 | 3, 5, 10 |
| 8 | 6, 8, 10 |
| 10, 11, 12 | 5, 8, 10 |

## Revisões do plano

Todo achado foi conferido no código antes de entrar.

### Codex, 24 achados

**Incorporados:** CSRF e cookie na entrada; tentativas contadas por evento, e não por job; token lido sem cache;
coluna e atributo `idcaixa` decididos juntos; transação própria na troca de organizações; divisão do nome antes de
gravar; terceiro nome para organização; falha da fila depois de gravar; ordem trocada de jobs;
não resolvidos acima de 200; foto completa nos testes de "ninguém mais mudou"; bancos por grupo de teste; prova de
que o script de conferência não escreve.

**Recusados, com o motivo:**

- _Campo obrigatório vazio impede a desativação automática._ Não procede: o validador se exclui de modelos com
  `ChecksCoreWorkflow`, e o workflow só roda com `screen`. Ficou um teste.
- _Marca permanente de conta excluída._ O ID da conta não é reaproveitado, e uma criação com mais de 90 dias de
  atraso não é um caso real.
- _Limitar o corpo antes do parsing._ Qualquer endpoint aberto do Zammad já aceita o mesmo corpo; o limite do servidor
  web continua valendo.
- _Apagar eventos pelo e-mail antigo da pessoa._ Os que têm o usuário gravado somem com ele; os outros expiram em 90
  dias depois de resolvidos.
- _Não editar o `.po`._ O usuário autorizou editar `i18n/zammad.pt-br.po` em 2026-12-28 (Tarefa 9, Passo 3).

### Astra (4 achados) e Fable (17)

Os dois leram o plano separados, sem ver o resultado um do outro. **Os dois apontaram** a organização por domínio
(Tarefa 5) e o Conferir que podia atingir outra pessoa (Tarefa 8).

**Só o Astra:** evento Ignorado cancelando uma saída válida (Tarefa 1). Ao refazer a tabela, apareceu o mesmo furo na
conta excluída, também corrigido.

**Só o Fable:** chamado que mudava de organização no save seguinte (Tarefa 3); specs de lista exata; associação de
organização vazando na API; `session_update`; evento Pendente parado sem aparecer; prova do agendamento; regra de
parada da virada; teste do token com cache; integração desligada para também o que está na fila; risco já resolvido no
NChat; cortes do atributo no ObjectManager, do teste de coluna inteira e de commits reais onde não precisam.

**Recusados, com o motivo:**

- _Criar a permissão `admin.integration.nchat` no banco (Astra)._ Nenhuma outra integração cria a dela: quem tem
  `admin.integration` acessa todas. A spec prometia mais do que isso e foi corrigida.
- _Mudar `check_default_organization` para todos os chamados (Fable, opção a)._ A mudança ficou restrita a quem saiu de
  uma conta pela integração; o resto do Zammad continua igual.
- _Não tentar de novo no n8n quando a resposta for `422` (Fable)._ A repetição só acrescenta uma linha Recusado, sem
  efeito, e o limite de 3 tentativas basta.
