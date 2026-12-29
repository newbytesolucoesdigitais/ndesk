# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# The script decides whether the NChat integration may be turned on in production.
RSpec.describe 'Check before the NChat integration is turned on' do # rubocop:disable RSpec/DescribeClass
  let(:script) { Rails.root.join('docs/plans/2026-12-28-contas-nchat-conferencia.rb').to_s }

  # The transaction of the script joins this savepoint, whose end lifts the read-only mode again.
  def run_check
    original = $stdout
    $stdout  = StringIO.new
    ActiveRecord::Base.transaction(requires_new: true) { load script }
    $stdout.string.lines(chomp: true)
  ensure
    $stdout = original
  end

  def organization(idcaixa, **)
    create(:organization, **).tap { it.update_columns(idcaixa:) }
  end

  def user(email)
    create(:customer).tap { it.update_columns(email:) }
  end

  def list(level, title, records)
    ids = records.map(&:id)

    "[#{level}] #{title}: #{ids.size}#{" (IDs: #{ids.join(', ')})" if ids.any?}"
  end

  # What the seeds and other factories left without an account ID.
  def number_the_other_organizations
    Organization.where(idcaixa: nil).find_each.with_index(900) { |other, number| other.update_columns(idcaixa: number.to_s) }
  end

  def titles
    {
      duplicated: 'Organizações com o mesmo ID de conta',
      disguised:  'Organizações com zeros à esquerda, espaços ou caracteres invisíveis no ID (a integração criaria outra)',
      invalid:    'Organizações com ID que não é um número de conta (a integração não reconhece esses valores)',
      empty:      'Organizações com o ID vazio',
      missing:    'Organizações sem ID (nenhuma delas pode ser uma conta do NChat)',
      irregular:  'Usuários com maiúscula ou espaço no e-mail gravado (não são reconhecidos: a remoção fica Ignorada e a entrada pode criar outro usuário)',
    }
  end

  context 'with something wrong in every list' do
    let!(:without_id) { Organization.where(idcaixa: nil).reorder(:id).to_a + [organization(nil)] }
    let!(:twins)      { [organization('122'), organization('122'), organization('0122')] }
    let!(:disguised) do
      ['0134', '135 ', "136\u00a0", "137\u200b", "138\u200c", "139\u200d", "140\u2060", "141\ufeff"].map { organization(it) }
    end
    let!(:invalid) { [organization('abc'), organization('0')] }
    let!(:empty)      { [organization(''), organization('   ')] }
    let!(:odd_emails) { ['Maria@Example.com', ' joao@example.com', "\tana@example.com", "lia@example.com\u00a0"].map { user(it) } }

    before do
      %w[twin@example.com twin@example.com].each { user(it) }
      Role.find_by(name: 'Agent').update_columns(default_at_signup: true)
    end

    it 'lists the organizations, the signup roles and the users, and forbids to turn it on', :aggregate_failures do
      output = run_check

      expect(output).to include(
        '[OK] Tipo da coluna idcaixa: character varying(30)',
        list('IMPEDE', titles[:duplicated], twins),
        list('IMPEDE', titles[:disguised], [twins.last] + disguised),
        list('VERIFICAR', titles[:invalid], invalid),
        list('VERIFICAR', titles[:empty], empty),
        list('VERIFICAR', titles[:missing], without_id),
        '[OK] Organizações com um número de conta: 11',
        "[IMPEDE] Papéis de cadastro com permissão de agente ou admin (nenhuma pessoa seria criada): 1 (IDs: #{Role.find_by(name: 'Agent').id})",
        '[VERIFICAR] E-mails em mais de um usuário: 1 (2 usuários); os eventos dessas pessoas falham',
        list('VERIFICAR', titles[:irregular], odd_emails),
      )
      expect(output.last).to eq('RESULTADO: NÃO LIGAR. Itens que impedem: 3; a verificar: 5.')
    end
  end

  it 'asks to look at the items which do not forbid it', :aggregate_failures do
    organization('122')
    without_id = Organization.where(idcaixa: nil).reorder(:id).to_a

    output = run_check

    expect(output).to include(list('VERIFICAR', titles[:missing], without_id))
    expect(output.grep(%r{IMPEDE})).to eq([])
    expect(output.last).to eq('RESULTADO: nada impede ligar, mas olhe antes os itens a verificar: 1.')
  end

  it 'allows to turn it on when nothing is wrong', :aggregate_failures do
    organization('122')
    number_the_other_organizations

    output = run_check

    expect(output.grep(%r{\A\[(IMPEDE|VERIFICAR)\]})).to eq([])
    expect(output).to include(list('OK', titles[:duplicated], []), list('OK', titles[:irregular], []))
    expect(output.last).to eq('RESULTADO: pode ligar.')
  end

  it 'forbids it when no organization has an account number', :aggregate_failures do
    output = run_check

    expect(output).to include('[IMPEDE] Nenhuma organização com número de conta; cada conta atual ganharia uma organização repetida')
    expect(output.last).to start_with('RESULTADO: NÃO LIGAR.')
  end

  context 'when the column holds fewer digits than an account ID may have' do
    include_context 'with a limited idcaixa column', 9

    it 'forbids it and tells the limit', :aggregate_failures do
      organization('122')
      output = run_check

      expect(output).to include('[IMPEDE] Tipo da coluna idcaixa: character varying(9) (cabem só 9 caracteres, e o ID de uma conta pode ter 10)')
      expect(output.last).to start_with('RESULTADO: NÃO LIGAR.')
    end
  end

  context 'when the column holds just as many digits as an account ID may have' do
    include_context 'with a limited idcaixa column', 10

    it 'does not forbid it' do
      organization('122')

      expect(run_check).to include('[OK] Tipo da coluna idcaixa: character varying(10)').and(not_include(start_with('[IMPEDE]')))
    end
  end

  context 'when the column has no limit' do
    include_context 'with a limited idcaixa column', nil

    it 'does not forbid it' do
      expect(run_check).to include('[OK] Tipo da coluna idcaixa: character varying')
    end
  end

  it 'forbids it when the column does not exist', :aggregate_failures do
    connection = ActiveRecord::Base.connection
    allow(connection).to receive(:columns).and_wrap_original do |original, table|
      original.call(table).reject { it.name == 'idcaixa' }
    end

    output = run_check

    expect(output).to include(start_with('[IMPEDE] A coluna idcaixa não existe'))
    expect(output.last).to start_with('RESULTADO: NÃO LIGAR.')
  end

  it 'prints neither names nor addresses' do
    organization('122', name: 'Secretive Company')
    organization('122', name: 'Hidden Company')
    create(:customer, firstname: 'Zuleica', lastname: 'Quaresma').update_columns(email: 'Zuleica.Quaresma@example.com')
    2.times { user('repeated.person@example.com') }

    expect(run_check.join("\n")).not_to match(%r{secretive|hidden|zuleica|quaresma|repeated\.person|@}i)
  end

  it 'runs in a transaction in which the database refuses to write', :aggregate_failures do
    connection = ActiveRecord::Base.connection
    allow(connection).to receive(:columns).and_wrap_original do |original, table|
      connection.execute('UPDATE organizations SET name = name')
      original.call(table)
    end

    expect { run_check }.to raise_error(ActiveRecord::StatementInvalid, %r{PG::ReadOnlySqlTransaction})
  end
end
