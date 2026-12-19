---
status: accepted
---

# A sincronização com o Zammad usa como base a última tag incorporada, não o ancestral do git

O NDesk incorpora versões do Zammad por um merge de três vias em que a base é informada à mão: **a última tag do
Zammad que já está no NDesk**. O resultado vira um commit de merge com dois pais (`newbyte-stable` e a tag nova) e
entra por merge commit, nunca por squash. Decidido em 2026-12-18 por Cauã Puppim Pereira Mendes (NDESK-75).

O motivo é como o Zammad publica versões. Cada branch `stable` sai do `develop` antes do release e acumula commits
próprios, depois refeitos no `develop`. O ancestral comum que o git encontra fica antes disso, e ele passa a tratar
código do próprio Zammad como se fosse customização nossa.

| Atualização (simulada em 2026-12-18) | `git merge` direto | Base = última tag |
|---|---|---|
| 7.0.0 → 7.3.1 | 299 conflitos | 24 conflitos |
| 7.2.4 → 7.3.1, já com merge de dois pais | 269 conflitos | 9 conflitos |

A segunda linha mostra que registrar os dois pais não basta: a base precisa ser informada em toda sincronização.

## Como fazer

```bash
BASE=$(git rev-parse '<última tag incorporada>^{commit}')
P1=$(git rev-parse 'newbyte-stable^{commit}')
P2=$(git rev-parse '<tag nova>^{commit}')

git merge-tree --write-tree --messages --merge-base="$BASE" "$P1" "$P2" > merge.txt
# saída 0: sem conflito; 1: com conflitos (esperado); outra: erro, pare aqui
TREE=$(head -1 merge.txt)
grep '^CONFLICT' merge.txt                # lista completa do que resolver

COMMIT=$(git commit-tree "$TREE" -p "$P1" -p "$P2" -m 'chore: sincroniza com o Zammad <tag nova>')
git switch -c chore/zammad-<versão> "$COMMIT"
git log -1 --format=%P                    # tem de mostrar P1 e P2
```

O `^{commit}` é necessário porque algumas tags do Zammad são anotadas. O `commit-tree` só cria o commit; é o
`git switch` que põe a branch nele.

O primeiro commit nasce com os conflitos, e eles são resolvidos nos commits seguintes da mesma branch, antes da PR.
Assim a parte automática pode ser reproduzida e cada resolução aparece no diff. Resolva pela lista de `CONFLICT`, não
só pelos marcadores: arquivo apagado de um lado e alterado do outro não deixa marcador.

**Exceção do 7.3.1:** a base é `ab53d4894e`, o commit da `stable-7.0` de onde o fork saiu, porque ele é posterior à
tag 7.0.0. Da próxima em diante, vale a regra da última tag.

## Alternativas rejeitadas

- **`git merge` da branch ou tag nova**, como o `CONTRIBUTING.md` recomendava: centenas de conflitos em código que
  nunca alteramos, com risco de manter versão antiga do Zammad por engano.
- **Rebase das customizações sobre a tag nova:** reescreve a história da `newbyte-stable`, que tem tags de release.
- **Squash da PR de sincronização:** apaga o segundo pai, e o histórico deixa de dizer qual versão foi incorporada.

## Consequências

- O diff da PR tem milhares de arquivos. A revisão é feita sobre o diff contra a tag nova, que deve conter só o
  inventário de customizações do NDesk.
- Quem rodar `git merge` por hábito cai no caminho ruim sem aviso. O `CONTRIBUTING.md` precisa apontar para cá.
- Menos conflitos não significa menos risco: mudanças de comportamento que mergeiam limpo continuam exigindo
  leitura do `BREAKING_CHANGES.md`, ensaio e QA.
