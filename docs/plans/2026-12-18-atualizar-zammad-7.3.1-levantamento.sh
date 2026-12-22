#!/usr/bin/env bash
# NDESK-75, Etapa 0: levantamento SOMENTE LEITURA da produção do NDesk.
#
# Uso, por quem tem acesso ao servidor, fora do horário de pico:
#   ssh <servidor> 'bash -s' < docs/plans/2026-12-18-atualizar-zammad-7.3.1-levantamento.sh
#
# - O banco é lido em sessão read-only, com limite de 30 s por consulta.
# - Valor fora do formato esperado nunca é impresso: aparece só o id ou "valor oculto".
# - Cada passo termina em [OK] ou [FALHOU]. A última linha diz se o levantamento está COMPLETO.
set -uo pipefail

FALHAS=""
PG=""

passo() {
  local nome="$1"
  shift
  echo
  echo "== $nome"
  if "$@"; then
    echo "[OK] $nome"
  else
    echo "[FALHOU] $nome"
    FALHAS="${FALHAS}  - ${nome}"$'\n'
  fi
}

container() {
  docker ps --filter "label=com.docker.compose.service=$1" --format '{{.Names}}' | head -1
}

# Mostra uma variável do container em execução, só se o valor tiver o formato esperado.
variavel() {
  local alvo="$1" chave="$2" formato="$3" ambiente valor
  ambiente="$(docker inspect "$alvo" --format '{{range .Config.Env}}{{println .}}{{end}}')" || return 1
  valor="$(printf '%s\n' "$ambiente" | sed -n "s/^${chave}=//p" | head -1)"
  if [ -z "$valor" ]; then
    echo "$chave: ausente"
  elif printf '%s' "$valor" | grep -qE "^(${formato})$"; then
    echo "$chave: $valor"
  else
    echo "$chave: formato inesperado (valor oculto)"
  fi
}

host() {
  nproc && free -h | sed -n 1,2p && df -h /
}

versoes() {
  docker --version && docker compose version &&
    docker ps -a --format '{{.Names}} | {{.Image}} | {{.Status}}' | sed -E 's/(sha256:[0-9a-f]{12})[0-9a-f]*/\1/'
}

configuracao_nginx() {
  local alvo linhas
  alvo="$(container zammad-nginx)"
  [ -n "$alvo" ] || { echo "container zammad-nginx não encontrado"; return 1; }
  # Ausente significa $scheme, que atrás do tunnel é http.
  variavel "$alvo" NGINX_SERVER_SCHEME 'https?|\$scheme' || return 1
  # Sem pipe dentro do container: lá o erro do grep se perderia. Nenhuma ocorrência também é falha.
  linhas="$(docker exec "$alvo" grep -rhoE 'X-Forwarded-(Proto|Scheme|Ssl) +[^;]+' /etc/nginx/)" || {
    echo "não foi possível ler os cabeçalhos X-Forwarded-* do nginx"
    return 1
  }
  [ -n "$linhas" ] || { echo "nenhum cabeçalho X-Forwarded-* no nginx"; return 1; }
  printf '%s\n' "$linhas" | sort | uniq -c | while read -r vezes cabecalho valor; do
    case "$valor" in
      http | https | '$scheme' | '""') echo "nginx: $cabecalho $valor (${vezes}x)" ;;
      *) echo "nginx: $cabecalho com formato inesperado (valor oculto)" ;;
    esac
  done
}

configuracao_app() {
  local alvo
  alvo="$(container zammad-railsserver)"
  [ -n "$alvo" ] || { echo "container zammad-railsserver não encontrado"; return 1; }
  variavel "$alvo" ELASTICSEARCH_ENABLED 'true|false' &&
    variavel "$alvo" ELASTICSEARCH_REINDEX 'true|false' &&
    variavel "$alvo" RAILS_TRUSTED_PROXIES '[][0-9a-fA-F.:/", a-z-]+'
}

# A versão em execução, não a da tag da imagem. O 7.3.1 exige de 8.15 até antes do 10.
elasticsearch() {
  local alvo resposta versao
  alvo="$(container zammad-elasticsearch)"
  [ -n "$alvo" ] || { echo "container zammad-elasticsearch não encontrado"; return 1; }
  resposta="$(docker exec "$alvo" curl -fsS --max-time 10 http://localhost:9200/)" || return 1
  versao="$(printf '%s' "$resposta" | sed -nE 's/.*"number" *: *"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' | head -1)"
  [ -n "$versao" ] || { echo "versão não reconhecida na resposta"; return 1; }
  echo "versão: $versao"
}

sql() {
  local saida
  saida="$(docker exec -i \
    -e PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=30000' "$PG" \
    sh -c 'exec psql -X -q -At -v ON_ERROR_STOP=1 -F " | " -U "$POSTGRES_USER" -d "$POSTGRES_DB"')" || return 1
  printf '%s\n' "${saida:-(nenhum registro)}"
}

passo "host" host
passo "versões e containers" versoes
passo "configuração do nginx em execução" configuracao_nginx
passo "configuração do app em execução" configuracao_app
passo "elasticsearch em execução" elasticsearch

PG="$(container zammad-postgresql)"
if [ -z "$PG" ]; then
  echo
  echo "RESULTADO: INCOMPLETO. Container zammad-postgresql não encontrado; nenhuma consulta foi feita."
  exit 1
fi

passo "banco" sql <<'SQL'
select 'versao', current_setting('server_version');
select 'tamanho', pg_size_pretty(pg_database_size(current_database()));
select 'ultima migration', max(version) from schema_migrations;
SQL

passo "contagens" sql <<'SQL'
select 'tickets', count(*) from tickets
union all select 'artigos', count(*) from ticket_articles
union all select 'usuarios', count(*) from users
union all select 'organizacoes', count(*) from organizations
union all select 'avaliacoes csat', count(*) from ticket_satisfaction_ratings;
SQL

passo "maiores tabelas" sql <<'SQL'
select relname, pg_size_pretty(pg_total_relation_size(relid))
from pg_statio_user_tables order by pg_total_relation_size(relid) desc limit 8;
SQL

passo "settings" sql <<'SQL'
select name, coalesce(substring(state_current from 'value: *([A-Za-z0-9._-]+) *(?:\n|$)'), 'vazio ou formato inesperado')
from settings
where name in ('http_type', 'fqdn', 'import_mode', 'maintenance_mode', 'auth_sso', 'storage_provider', 'ui_desktop_beta_switch')
order by 1;
SQL

passo "integrações ativas" sql <<'SQL'
select name from settings where name like '%\_integration' and state_current ~ 'value: *true' order by 1;
SQL

passo "canais (todas as áreas)" sql <<'SQL'
select area, case when active then 'ativo' else 'inativo' end, count(*) from channels group by 1, 2 order by 1, 2;
SQL

passo "filas" sql <<'SQL'
select coalesce(queue, '(padrão)'), count(*), count(*) filter (where attempts > 0) as com_tentativas
from delayed_jobs group by 1 order by 1;
SQL

passo "e-mails não processáveis pendentes" sql <<'SQL'
select 'failed_emails', count(*) from failed_emails;
SQL

passo "calendários com iCal local (quebram no 7.2)" sql <<'SQL'
select 'calendario id', id from calendars where coalesce(ical_url, '') <> '' and ical_url !~* '^https?://' order by id;
SQL

passo "webhooks (só o host)" sql <<'SQL'
select 'id ' || id, case when active then 'ativo' else 'inativo' end,
  case
    when endpoint like '%@%' then 'contém @, conferir pelo id (valor oculto)'
    when endpoint ~ '^https?://[A-Za-z0-9.-]+(:[0-9]+)?([/?#]|$)' then substring(endpoint from '^https?://([A-Za-z0-9.-]+)')
    else 'formato inesperado (valor oculto)'
  end
from webhooks order by id;
SQL

passo "tokens de API (id, último uso e permissões)" sql <<'SQL'
select 'id ' || t.id, coalesce(t.last_used_at::date::text, 'nunca usado'),
  coalesce(string_agg(p.name, ', ' order by p.name), 'sem permissão reconhecida')
from tokens t
left join permissions p on position('- ' || p.name || E'\n' in t.preferences || E'\n') > 0
where t.action = 'api'
group by t.id, t.last_used_at order by t.id;
SQL

passo "papéis com admin parcial" sql <<'SQL'
select 'papel id ' || pr.role_id, string_agg(p.name, ', ' order by p.name)
from permissions_roles pr join permissions p on p.id = pr.permission_id
group by pr.role_id
having bool_or(p.name like 'admin.%') and not bool_or(p.name = 'admin')
order by pr.role_id;
SQL

# Duas regras novas: #{config.x} só resolve settings do frontend; as demais expressões só alcançam
# ticket, artigo, usuário, organização e grupo. A segunda precisa de análise humana.
passo "placeholders em uso (classe, expressão, origem, ids)" sql <<'SQL'
with fontes as (
  select 'trigger' as origem, id, perform::text as texto from triggers
  union all select 'job', id, perform::text from jobs
  union all select 'macro', id, perform::text from macros
  union all select 'text_module', id, content::text from text_modules
  union all select 'signature', id, body::text from signatures
  union all select 'template', id, options::text from templates
  union all select 'webhook payload', id, custom_payload::text from webhooks
  union all select 'webhook endpoint', id, endpoint::text from webhooks
  union all select 'atributo de objeto', id, data_option::text from object_manager_attributes
  union all select 'setting', id, state_current::text from settings
  union all select 'ai_text_tool', a.id, to_jsonb(a)::text from ai_text_tools a
  union all select 'ai_agent', a.id, to_jsonb(a)::text from ai_agents a
), achados as (
  select distinct origem, id, btrim(m[1]) as expr
  from fontes, lateral regexp_matches(texto, '#\{([^}]*)\}', 'g') as m
), classificados as (
  select origem, id, expr,
    case
      when expr !~ '^[a-z_]+(\.[A-Za-z0-9_]+(\([0-9]*\))?)+$' then '4 formato inesperado'
      when expr !~ '^config\.' then '3 analisar'
      when split_part(expr, '.', 2) in ('ticket_hook_divider', 'notification_sender')
        or exists (select 1 from settings s where s.name = split_part(expr, '.', 2) and s.frontend) then '2 config ok'
      else '1 config QUEBRA'
    end as classe
  from achados
)
select classe, case when classe like '4%' then '(valor oculto)' else expr end, origem, string_agg(distinct id::text, ',')
from classificados group by 1, 2, 3 order by 1, 2, 3;
SQL

echo
if [ -z "$FALHAS" ]; then
  echo "RESULTADO: COMPLETO"
else
  echo "RESULTADO: INCOMPLETO. Passos que falharam:"
  printf '%s' "$FALHAS"
  exit 1
fi
