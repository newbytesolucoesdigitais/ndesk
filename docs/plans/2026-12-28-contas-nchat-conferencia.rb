# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Read-only check to run before the NChat integration is turned on (NDESK-82):
#
#   bundle exec rails runner - < docs/plans/2026-12-28-contas-nchat-conferencia.rb
#
# It runs before the deployment too, so it uses only what an instance without the integration has. It prints
# IDs and counts, never names or addresses.
#
# One linear script, named like the other documents of the task.
# rubocop:disable Metrics/BlockLength

connection = ActiveRecord::Base.connection
findings   = []
ids_of     = ->(sql) { connection.select_values(sql) }
report     = lambda do |level, title, ids = nil|
  findings << level

  line = "[#{level}] #{title}"
  line += ": #{ids.size}#{" (IDs: #{ids.join(', ')})" if ids.any?}" if ids
  puts line
end

# Without spaces, invisible characters and leading zeros, which the integration does not ignore when it looks for an
#   account ID.
normalized_organizations = <<~SQL.squish
  SELECT id, raw, CASE WHEN stripped ~ '^0+$' THEN '0' ELSE ltrim(stripped, '0') END AS value
  FROM (
    SELECT id, idcaixa::text AS raw, regexp_replace(idcaixa::text, E'[[:space:]\\u00a0\\u200b\\u200c\\u200d\\u2060\\ufeff]', '', 'g') AS stripped
    FROM organizations
    WHERE idcaixa IS NOT NULL
  ) AS organizations_with_value
SQL

ActiveRecord::Base.transaction do
  connection.execute('SET TRANSACTION READ ONLY')

  puts 'Conferência da integração com o NChat (somente leitura)'
  puts
  puts 'Organizações e o campo idcaixa'

  column = connection.columns('organizations').find { |candidate| candidate.name == 'idcaixa' }

  if column
    description = "Tipo da coluna idcaixa: #{column.sql_type}"

    case column.type
    when :string, :text
      if column.limit && column.limit < 10
        report.call('IMPEDE', "#{description} (cabem só #{column.limit} caracteres, e o ID de uma conta pode ter 10)")
      else
        report.call('OK', description)
      end
    when :integer then report.call('VERIFICAR', "#{description} (o esperado é texto)")
    else report.call('IMPEDE', "#{description} (o esperado é texto)")
    end

    duplicated = ids_of.call(<<~SQL.squish)
      WITH organizations_normalized AS (#{normalized_organizations})
      SELECT id FROM organizations_normalized
      WHERE value IN (SELECT value FROM organizations_normalized WHERE value <> '' GROUP BY value HAVING COUNT(*) > 1)
      ORDER BY value, id
    SQL
    report.call(duplicated.any? ? 'IMPEDE' : 'OK', 'Organizações com o mesmo ID de conta', duplicated)

    disguised = ids_of.call("SELECT id FROM (#{normalized_organizations}) AS n WHERE value ~ '^[1-9][0-9]*$' AND raw <> value ORDER BY id")
    report.call(disguised.any? ? 'IMPEDE' : 'OK', 'Organizações com zeros à esquerda, espaços ou caracteres invisíveis no ID (a integração criaria outra)', disguised)

    invalid = ids_of.call("SELECT id FROM (#{normalized_organizations}) AS n WHERE value <> '' AND value !~ '^[1-9][0-9]*$' ORDER BY id")
    report.call(invalid.any? ? 'VERIFICAR' : 'OK', 'Organizações com ID que não é um número de conta (a integração não reconhece esses valores)', invalid)

    empty = ids_of.call("SELECT id FROM (#{normalized_organizations}) AS n WHERE value = '' ORDER BY id")
    report.call(empty.any? ? 'VERIFICAR' : 'OK', 'Organizações com o ID vazio', empty)

    missing = ids_of.call('SELECT id FROM organizations WHERE idcaixa IS NULL ORDER BY id')
    report.call(missing.any? ? 'VERIFICAR' : 'OK', 'Organizações sem ID (nenhuma delas pode ser uma conta do NChat)', missing)

    filled = connection.select_value("SELECT COUNT(*) FROM (#{normalized_organizations}) AS n WHERE value ~ '^[1-9][0-9]*$'")
    if filled.zero?
      report.call('IMPEDE', 'Nenhuma organização com número de conta; cada conta atual ganharia uma organização repetida')
    else
      report.call('OK', "Organizações com um número de conta: #{filled}")
    end
  else
    report.call('IMPEDE', 'A coluna idcaixa não existe; a migration a criaria vazia, e cada conta atual ganharia uma organização repetida')
  end

  puts
  puts 'Papéis de cadastro'

  signup_roles = ids_of.call('SELECT id FROM roles WHERE active AND default_at_signup ORDER BY id')
  privileged   = ids_of.call(<<~SQL.squish)
    SELECT DISTINCT roles.id FROM roles
    INNER JOIN permissions_roles ON permissions_roles.role_id = roles.id
    INNER JOIN permissions ON permissions.id = permissions_roles.permission_id
    WHERE roles.active AND roles.default_at_signup
      AND (permissions.name IN ('ticket', 'ticket.agent', 'chat', 'chat.agent', 'cti', 'cti.agent', 'admin')
        OR permissions.name LIKE 'admin.%')
    ORDER BY roles.id
  SQL

  if privileged.any?
    report.call('IMPEDE', 'Papéis de cadastro com permissão de agente ou admin (nenhuma pessoa seria criada)', privileged)
  elsif signup_roles.empty?
    report.call('VERIFICAR', 'Nenhum papel de cadastro; as pessoas seriam criadas sem papel')
  else
    report.call('OK', "Papéis de cadastro sem permissão de agente nem de admin (IDs: #{signup_roles.join(', ')})")
  end

  puts
  puts 'Usuários'

  repeated_emails, repeated_users = connection.select_rows(<<~SQL.squish).first
    SELECT COUNT(*), COALESCE(SUM(total), 0)::integer
    FROM (
      SELECT COUNT(*) AS total FROM users
      WHERE btrim(email) <> ''
      GROUP BY lower(btrim(email))
      HAVING COUNT(*) > 1
    ) AS repeated
  SQL

  if repeated_emails.zero?
    report.call('OK', 'Nenhum e-mail repetido em mais de um usuário')
  else
    report.call('VERIFICAR', "E-mails em mais de um usuário: #{repeated_emails} (#{repeated_users} usuários); os eventos dessas pessoas falham")
  end

  # The integration looks for the exact text, trimmed and in lower case.
  irregular = ids_of.call(<<~SQL.squish)
    SELECT id FROM users WHERE email <> lower(btrim(email, E' \\t\\r\\n\\u00a0')) ORDER BY id
  SQL
  report.call(irregular.any? ? 'VERIFICAR' : 'OK', 'Usuários com maiúscula ou espaço no e-mail gravado (não são reconhecidos: a remoção fica Ignorada e a entrada pode criar outro usuário)', irregular)

  raise ActiveRecord::Rollback
end

puts
if findings.include?('IMPEDE')
  puts "RESULTADO: NÃO LIGAR. Itens que impedem: #{findings.count('IMPEDE')}; a verificar: #{findings.count('VERIFICAR')}."
elsif findings.include?('VERIFICAR')
  puts "RESULTADO: nada impede ligar, mas olhe antes os itens a verificar: #{findings.count('VERIFICAR')}."
else
  puts 'RESULTADO: pode ligar.'
end

# rubocop:enable Metrics/BlockLength
