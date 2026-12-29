# Spec — Organizações e usuários criados pelos eventos do NChat (NDESK-82)

- **Task:** [NDESK-82](https://plane.byte.newbyte.net.br/engenharia/browse/NDESK-82/) ·
  `[NDesk] Criação automática de organização e usuários dentro do NDesk`
- **Data:** 2026-12-28 · **Fase:** Planning · **Revisão:** v2.2, aprovada pelo
  usuário em 2026-12-28 junto com o plano (ajustes desde a v2 no §13)
- **Branch:** `feat/ndesk-82-contas-nchat` (base `origin/newbyte-stable` @ `7819127fde`, Zammad 7.3.1)

## 1. Problema

Quando uma conta ou pessoa entra ou sai do NChat, um fluxo do n8n cria ou remove a organização e o usuário no
NDesk pela API. A regra mora fora do NDesk e sem teste. Esta task a leva para dentro do código, com busca exata e
registro de cada evento.

O que o fluxo faz hoje, lido no export:

| Situação | Hoje | Consequência |
|---|---|---|
| Achar o usuário | busca por texto na API | pode devolver mais de um |
| Achar a organização | busca por nome | falha se a conta mudou de nome; pode achar outra |
| Pessoa já existe em outra conta | tenta criar de novo, a API recusa | não é vinculada, e ninguém é avisado |
| Pessoa removida, sem chamados | apaga o usuário | perde o cadastro |
| Pessoa removida, com chamados | apaga e-mail, senha e organização e renomeia | ver abaixo |

A última linha é a "desativação" atual, e ela tem quatro defeitos:

1. O usuário continua `active: true`.
2. Sem o e-mail, a mesma pessoa não é reconhecida se voltar: nasce outro usuário, sem o histórico.
3. Tirar a organização da pessoa tira também a dos últimos 100 chamados dela
   (`User::UpdatesTicketOrganization`, ligado por padrão em `ticket_organization_reassignment`).
4. Vale para a pessoa inteira, mesmo que ela continue em outra conta do NChat.

## 2. Objetivo

- O NDesk recebe os eventos e aplica a regra sozinho, com testes.
- Desativar bloqueia o acesso e preserva cadastro, organização e chamados. Voltar desfaz.
- Um evento altera no máximo um usuário e uma organização.
- Todo evento autenticado e reconhecível fica registrado com o resultado, e o que não foi resolvido não expira.

**Fora do escopo:** código do NChat; outros fluxos do n8n; SSO; limpeza de usuários antigos ou duplicados;
carga inicial de vínculos; preencher o `idcaixa` das organizações existentes (todas as contas de cliente já
têm).

## 3. Alternativas consideradas

| Alternativa | Prós | Contras |
|---|---|---|
| **A. Receber os eventos redirecionados (escolhida pelo usuário)** | na hora; nada muda no NChat; o formato já existe | evento que não chega não é recuperado |
| B. NDesk consulta a lista de contas do NChat de tempos em tempos | corrige sozinho o que se perdeu | atraso; guarda uma credencial ampla do NChat; mais peças |
| C. As duas juntas | na hora e com correção | dobro de peças para manter |
| D. Só corrigir o fluxo no n8n | menor esforço | regra continua sem teste e fora do NDesk |

## 4. Termos

- **Vínculo:** o que o NDesk sabe, pelos eventos, sobre a pessoa em uma conta do NChat. Pode estar ativo ou
  encerrado. Fica na tabela `nchat_memberships`, separado do campo de organização do usuário, que também pode ser
  preenchido à mão.
- **Organização atual da pessoa:** qualquer uma do cadastro dela, principal ou secundária, que não tenha vínculo
  encerrado. Inclui a que foi posta à mão.
- **Pessoa conhecida:** o usuário foi criado pela integração.
- **Pessoa de antes:** o usuário já existia. O fluxo antigo só vinculava à primeira conta e descartava as outras
  sem avisar, então o NDesk não sabe se ela está em outra.
- **Protegido:** e-mail do domínio `newbyte.net.br`, ou usuário com permissão de agente ou de admin no NDesk.

## 5. Entrada dos eventos

`POST /api/v1/integration/nchat`, com o token no cabeçalho `X-NChat-Token` e o corpo JSON que o NChat já envia:

| `event` | Campos usados | Obrigatórios |
|---|---|---|
| `account_created` | `id`, `name` | `id` |
| `account_deleted` | `id` | `id` |
| `account_user_created` | `account.id`, `account.name`, `user.email`, `user.name` | `account.id`, `user.email` |
| `account_user_deleted` | `account.id`, `user.email` | `account.id`, `user.email` |

O token vai no cabeçalho, e não na URL, porque a URL aparece em log de proxy, do Rails e de erro de entrega. Nesta
primeira etapa quem redireciona é o n8n, que envia o cabeçalho (decisão do usuário).

Se um dia o NChat apontar direto para o NDesk, só esta entrada muda: ele não envia cabeçalho próprio, e a URL dele
é uma só, usada também por outros fluxos. As regras da seção 6 continuam iguais. Fica fora desta entrega.

As conferências seguem esta ordem, e a primeira que falha responde:

| # | Conferência | Resposta | Grava? |
|---|---|---|---|
| 1 | token (comparação em tempo constante) | `401` | não |
| 2 | integração ligada | `422` | não |
| 3 | corpo é um objeto JSON de até 64 KB, com um dos quatro eventos | `422` | não |
| 4 | campos obrigatórios preenchidos | `422` | sim, como Recusado |
| 5 | tudo certo | `200` | sim, como Pendente |

JSON malformado é recusado pelo Rails com `400` antes de tudo isso, também sem gravar.

O e-mail tem de ser um texto; perde os espaços das pontas, vai para minúsculas e precisa ter formato válido.
Vazio, nulo ou inválido conta como não preenchido. O ID da conta tem de ser um inteiro positivo.

São guardados só os campos da tabela acima, nunca o corpo inteiro: o evento de conta criada pode trazer a lista
de administradores, que não é usada.

## 6. Regras

A organização é achada só por `idcaixa` igual ao ID da conta. O usuário, só por e-mail exato. A busca por texto
não é usada. **Se a consulta achar mais de um registro, o evento falha sem alterar nenhum.**

Todo evento de pessoa confere primeiro se ela é **protegida**. Se for, fica Ignorado antes de criar ou alterar
qualquer coisa, inclusive a organização.

### 6.1 Conta criada

| Situação | Ação |
|---|---|
| Não existe organização com o `idcaixa` | cria com `name` e `idcaixa` |
| Já existe e está ativa | nada muda, nem o nome |
| Já existe e está inativa | Ignorado: a conta foi excluída antes, ou alguém a desativou |
| Não existe, mas já chegou a exclusão desta conta | Ignorado |

Nome da organização nova: o nome da conta, até 150 caracteres. Se já estiver em uso, `Nome (ID)`. Se vier vazio,
ou se este também existir, `Conta NChat ID`.

### 6.2 Pessoa adicionada

1. Acha a organização. Se não existir, cria pela regra 6.1 com os dados deste evento; assim não importa se a
   conta ou a pessoa chega primeiro. Se estiver inativa, o evento é Ignorado.
2. Acha o usuário pelo e-mail, ou cria sem senha e sem enviar e-mail. O papel é o padrão de cadastro do NDesk; se
   ele der permissão de agente ou admin, o evento falha.
3. Se o usuário estiver inativo, vale a regra 6.5.
4. Registra o vínculo como ativo e tira do cadastro as organizações de vínculo encerrado. A organização do evento
   vira a principal se a pessoa ficou sem nenhuma; senão, entra como secundária.

### 6.3 Pessoa removida

| Situação | Ação |
|---|---|
| Continua em outra organização atual | encerra o vínculo e tira só esta organização do cadastro; segue ativa |
| Era a última, pessoa conhecida | encerra o vínculo e põe `active: false`; **nada mais muda** |
| Era a última, pessoa de antes | encerra o vínculo, o cadastro não muda; evento em **Conferir** |
| Era a última do cadastro, mas há vínculo ativo em outra que alguém tirou à mão | encerra o vínculo, o cadastro não muda; evento em **Conferir** |
| Já está inativa | encerra o vínculo; nada mais muda |
| Não está nesta organização nem tem vínculo ativo com ela, ou o usuário não existe | nada muda; Ignorado |

A saída de uma organização que alguém já tinha tirado do cadastro encerra o vínculo, e as linhas acima valem para o que
sobrou.

Se a que saiu era a principal, assume a do vínculo ativo mais antigo; sem vínculo registrado, a de menor ID.

**Trocar a principal não move chamados**, nem na hora nem depois. O Zammad faria isso em dois pontos:

- `User::UpdatesTicketOrganization`, quando a principal muda. A integração o suspende só naquela gravação; a
  configuração global não é tocada.
- `Ticket#check_default_organization`, em todo save do chamado: sem a organização no cadastro do cliente, o chamado
  vai para a principal atual. Passa a respeitar a organização de quem saiu dela pela integração. Para os demais
  chamados nada muda.

### 6.4 O que a desativação faz

| | Com `active: false` no NDesk 7.3.1 |
|---|---|
| Login e "Esqueci minha senha" | recusados |
| Sessões abertas | encerradas quando a gravação é confirmada (`User::TerminatesSessions`) |
| Tokens de API e OAuth | recusados enquanto inativo; voltam a valer na reativação |
| E-mail, nome, organização e chamados | intactos |
| E-mail enviado pela pessoa | continua virando chamado, como já é hoje |

### 6.5 Pessoa que volta

- **Desativada pela integração:** é reativada com o mesmo cadastro e os chamados, e segue o passo 4 da regra 6.2.
- **Desativada por alguém do suporte:** continua desativada, e o evento é Ignorado com o motivo.

Para distinguir, a integração marca o usuário ao desativar. A marca deixa de valer quando outra pessoa ou
processo mudar `active`.

### 6.6 Conta excluída

A organização fica com `active: false`; nada é apagado. Se não existir, Ignorado. As pessoas são tratadas pelos
eventos de remoção delas, que o NChat envia um a um.

## 7. Processamento

Tabela `nchat_events`: evento, ID da conta, nome da conta, e-mail, nome da pessoa, usuário examinado, situação,
motivo, tentativas, quem decidiu e datas.

| Situação | Significado | Expira em 90 dias |
|---|---|---|
| Pendente | gravado, aguardando o job | não |
| Aplicado | alterou o NDesk, ou já estava como deveria | sim |
| Ignorado | não se aplica (protegido, desativado à mão, conta excluída) | sim |
| Recusado | faltou dado obrigatório | sim |
| Conferir | precisa da decisão de alguém | não |
| Falhou | erro depois de 5 tentativas | não |

- **Uma alteração por vez.** Uma trava única no banco vale para todos os eventos e para os botões da página. O
  volume é baixo, e isso elimina corrida entre contas e pessoas.
- **Tudo ou nada.** A alteração e a nova situação do evento são gravadas na mesma transação.
- **Nada fica preso.** O job entra na fila depois da gravação do evento. Um agendamento reenfileira o que estiver
  Pendente há mais de 10 minutos, e a página mostra esses como parados.
- **Evento velho não desfaz o novo.** Se já houver outro evento da mesma pessoa e conta recebido depois e já
  resolvido (Aplicado, Ignorado ou Conferir), o antigo fica Ignorado. Duas exceções: uma saída não é cancelada por um
  evento Ignorado, que não mudou nada; e a exclusão de uma conta nunca é cancelada, porque o ID não é reaproveitado.
- **Desligar para tudo.** Com a integração desligada, nada entra e o que está na fila espera; ao religar, continua. Os
  botões Desativar e Manter seguem funcionando, porque a decisão é de uma pessoa.

## 8. Página no admin

Admin clássico, em Sistema › Integrações › NChat, para quem tem `admin.integration`, como as outras integrações. A
mesma permissão é exigida em cada endpoint da página.

```text
NChat                                                   [ligado]
Cria e desativa organizações e usuários pelos eventos do NChat.

URL     [ https://<ndesk>/api/v1/integration/nchat     ] [Copiar]
Token   [ ••••••••••••••••                             ] [Copiar] [Gerar outro]

1 falhou · 1 para conferir
Quando        Evento             Conta   E-mail            Situação
28/12 14:02   Pessoa removida    122     maria@exemplo     Aplicado
28/12 13:40   Pessoa adicionada  134     joao@exemplo      Falhou        [Reprocessar]
28/12 13:38   Pessoa removida    97      —                 Recusado: sem e-mail
28/12 13:10   Pessoa removida    88      ana@exemplo       Conferir      [Desativar] [Manter]
```

- **Desativar** age só no usuário que foi examinado quando o evento caiu em Conferir, e confere tudo de novo na hora do
  clique: se a pessoa entrou em outra conta, virou protegida, já foi desativada ou trocou de e-mail, nada muda e a
  página diz por quê.
- **Manter** deixa a pessoa ativa, com a organização como está, e fecha o evento.
- Um evento novo da mesma pessoa que mude algo fecha o Conferir antigo como Ignorado. O mesmo evento repetido não
  fecha.
- A decisão guarda quem clicou e quando.

Sem aviso no Discord ou por e-mail nesta entrega.

## 9. Dados e virada

- O campo `idcaixa` existe em produção, criado pela tela, mas não no código. A migration cria só a coluna, e só onde
  ela não existe, mais um índice nela. Em produção o campo e os valores **não são alterados**. Numa instalação nova a
  integração funciona, mas o campo não aparece no cadastro da organização, e a tela não deixa criá-lo, porque a coluna
  já existe.
- A integração nasce **desligada**, com o token já gerado.

Ordem da virada:

1. Conferir em produção, só com leitura: tipo do `idcaixa`, valores repetidos ou fora do padrão, e o papel padrão
   de cadastro.
2. Publicar o NDesk e ligar a integração.
3. No n8n, trocar a chamada do fluxo antigo pela URL do NDesk, numa edição só, enviando o corpo original do
   evento e mantendo os outros ramos que usam o mesmo evento. Assim nenhum evento passa pelos dois.
4. Validar com uma conta e uma pessoa de teste.
5. Desligar o fluxo antigo e revogar as credenciais dele, vendo antes quem mais as usa.

**Voltar atrás:** desligar a integração e tratar os eventos à mão até corrigir. **Não** religar o fluxo antigo,
porque as regras dele são outras. O que já foi aplicado continua válido.

## 10. Riscos aceitos

- **Pessoas de antes** não são desativadas sozinhas e seguem com acesso até alguém resolver o Conferir (decisão do
  usuário).
- **Ordem de chegada.** O evento do NChat não traz data nem número de sequência, então vale a ordem de chegada.
  Uma remoção que chegue depois de uma volta pode desativar quem está ativo.
- **Evento perdido.** Se a entrada em uma segunda conta nunca chegar, a saída da primeira desativa a pessoa. O n8n
  pode ligar a nova tentativa no nó que redireciona.
- **Quem o fluxo antigo desativou** perdeu o e-mail no NDesk e não será reconhecido se voltar.
- **Exclusão pela API.** `DELETE` de usuário ou organização com registros do NChat responde `422`, como já acontece com
  quem tem outras referências. A exclusão pela tela, em Privacidade dos dados, funciona e apaga também esses registros.
- **Organização posta de volta e tirada à mão.** Um chamado aberto nesse meio-tempo, por quem já tinha saído dela pelo
  NChat, fica nela em vez de ir para a principal.
- **Impedir a volta de quem a integração já desativou.** Salvar a pessoa como inativa não registra nada, porque ela já
  estava. É preciso ativar e desativar de novo.

Nos três primeiros, o pior caso é um acesso a mais ou a menos, que se corrige no cadastro da pessoa: nada é
apagado.

## 11. Critérios de aceite

1. Evento sem e-mail (ausente, nulo ou vazio) ou sem ID da conta não altera nada e aparece como Recusado.
2. Um evento de pessoa altera no máximo um usuário; um de conta, no máximo uma organização. Com dois registros
   iguais no NDesk, nenhum é alterado.
3. Conta criada no NChat aparece como organização com o ID da conta, com a regra aplicada pelo NDesk.
4. O mesmo evento recebido duas vezes não duplica nada.
5. Pessoa que chega antes da conta termina criada e na organização certa.
6. Conta renomeada no NChat: pessoas novas continuam entrando na mesma organização.
7. Quem sai de uma conta e segue em outra mantém o acesso. Pessoa conhecida que sai da última é desativada: login
   recusado, sessão aberta encerrada, e e-mail, organização e organização dos chamados iguais aos de antes.
8. Evento que falha aparece na página e pode ser reprocessado; evento preso volta para a fila sozinho.
9. Requisição sem o token certo recebe `401` e não grava nada.
10. Protegido nunca é criado nem alterado, e nenhum usuário nasce com senha.
11. Pessoa de antes que sai da última conta conhecida não é desativada e aparece em Conferir.
12. Pessoa desativada pela integração volta com o mesmo cadastro; a desativada pelo suporte continua desativada.
13. Trocar a organização principal não muda a organização de nenhum chamado, nem quando ele é salvo depois.

## 12. Grill (Codex, 20 achados)

**Incorporados:** token no cabeçalho em vez da URL; ordem das conferências e o que cada uma grava; vínculo
separado do campo de organização; suspensão do ajuste de chamados; recuperação de evento preso; trava única
também nos botões; nova conferência no clique; validade da marca de desativação; conta excluída e nome vazio;
protegido antes de tudo; só os campos usados são guardados; pendência não expira; volta atrás sem o fluxo antigo;
critérios completos neste documento.

**Recusados, com o motivo:**

- _Mandar toda última saída para Conferir, inclusive de pessoa conhecida._ Acabaria com a desativação automática,
  que é o pedido. O caso que isso evita exige um evento perdido, e está nos riscos aceitos.
- _Marca de progresso permanente por pessoa._ Sem data no evento, não resolveria a ordem real.
- _Revogar tokens de API ao desativar._ Eles já não funcionam com a pessoa inativa, e quem a integração trata é
  cliente.
- _Impedir que e-mail de pessoa inativa vire chamado._ É o comportamento atual, e perder mensagem é pior.
- _Alertas e permissões separadas por ação._ Uma página, uma permissão. Aviso externo pode vir depois.

## 13. Ajustes feitos ao escrever o plano

Nenhum muda uma decisão sobre as regras; todos fecham um caso que o código ou a revisão mostrou:

- JSON malformado responde `400`, porque o Rails recusa antes do controller.
- O vínculo já é encerrado ao cair em Conferir. O que se decide depois é só se a pessoa perde o acesso.
- O mesmo evento repetido não pode fechar um Conferir aberto.
- Evento mais novo ainda Pendente não descarta o antigo. Se os dois rodarem fora de ordem, o antigo é Ignorado, e quem
  tem acesso no fim é o mesmo.
- Exceção ao item anterior: se o suporte reativou a pessoa à mão, e ela entra e sai de outra conta com os dois eventos
  rodando fora de ordem, ela continua ativa. É preferível a tirar um acesso que o suporte deu.
- Depois do clique, o evento decidido ou reprocessado continua na lista com o motivo, mesmo que seja antigo: os
  eventos já resolvidos aparecem pela data da última mudança (§8).
- A proteção contra conta excluída antes de criada dura os 90 dias do registro.
- Se `Nome (ID)` também já existir, a organização nasce como `Conta NChat ID`.
- Exclusão que chega antes da criação impede que a organização nasça depois.
- Chamado salvo depois da troca de organização também fica onde estava (§6.3). Pede uma mudança pequena em
  `app/models/ticket.rb`.
- Conferir guarda qual usuário foi examinado (§7 e §8).
- Uma saída não é cancelada por evento Ignorado, e a exclusão de conta nunca é cancelada (§7).
- A migration não cria mais o campo `idcaixa` na tela, só a coluna (§9).
- O NChat envia o evento com e-mail também quando a pessoa é apagada (NCHATV4-1524): o risco saiu do §10.
- A regra trava a linha da pessoa antes de decidir, como as telas de usuário já fazem. Se alguém estiver editando a
  pessoa, a regra espera e decide sobre o que ficou gravado.
- ID de conta que não cabe inteiro no `idcaixa` faz o evento falhar sem criar nada, e a conferência acusa antes a coluna
  com menos de 10 caracteres (§9).
- Desligar vale também para o evento que já esperava a trava: a integração é conferida de novo, sem cache, logo antes de
  aplicar, e o evento continua Pendente, sem contar tentativa (§7).
- `User#merge`, usado só no console, é recusado antes de mover qualquer coisa quando os dois usuários têm perfil do NChat
  ou vínculo com a mesma organização. Fora desse caso, os vínculos e os eventos vão junto com os outros registros, e o
  perfil do duplicado é descartado: quem fica continua sendo conhecido ou de antes, e desativado por quem o desativou.
- Pessoa conhecida que sai da última organização do cadastro, mas segue em outra conta cuja organização alguém tirou à
  mão, vai para Conferir em vez de perder o acesso (§6.3, achado do QA).
