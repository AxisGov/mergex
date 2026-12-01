#!/usr/bin/env bash
# commit-por-task — PreToolUse em execução de comando.
#
# Verifica que o que está sendo commitado corresponde aos arquivos de UMA
# task, e que essa task está `concluida` com registro de suíte válido.
#
# `suite` da task: `parcial` (o subconjunto afetado pela task passou) e `verde`
# (a suíte inteira passou) são os dois registros válidos do expx-schema; a
# sprintx cobra a suíte INTEIRA no fechamento da sprint, não em cada task.
# `vermelha` e `nao_executada` continuam barrando: commit sobre teste que não
# passa põe no histórico um ponto em que quem bisecar depois cai.
#
# Exceção única (DM-357): `vermelha` cujo `suite_falhas` só tem testes da lista
# versionada `.expx/falhas-de-ambiente.tsv` para esta plataforma, nenhum deles
# tocado pelo índice, pela árvore (rastreados não preparados, DM-361) nem por
# `<branch_base>...HEAD`, passa com aviso. Quem
# decide é o `portao-v2.sh` da skill (a V2 do portão), chamado com `--staged`;
# este hook não lê `suite_falhas` nem a lista. Sem `branch_base` que resolva,
# ou sem o script, barra como sempre.
#
# É a regra que sustenta a qualidade do histórico — que, como a mergex não
# previne colisão, é o principal ativo de quem for resolver um conflito depois.
#
# Modo padrão: AVISO (hook de método).
# FALHA ABERTA: qualquer erro interno deixa passar. Hook de método que quebra e
# trava o terminal faz o time desligar tudo — inclusive os de segurança.

HOOK="commit-por-task"
PADRAO="aviso"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../comum/base.sh
. "$DIR/../comum/base.sh"
# shellcheck source=../comum/integracao-da-mensagem.sh
. "$DIR/../comum/integracao-da-mensagem.sh"

# Falha aberta: sem `set -e`, um comando que retorna não-zero não derruba o
# script — ele segue e, no limite, chega ao fim e sai 0. É esse o comportamento
# desejado para hook de método. Um `trap ... ERR` aqui seria pior: em bash 3.2
# ele não dispara de forma confiável fora de `set -e`, e mascararia o exit 2 de
# um bloqueio legítimo.

ENTRADA="$(cat)"
[ "$(printf '%s' "$ENTRADA" | jq -r '.tool_name // empty' 2>/dev/null)" = "Bash" ] || exit 0

CMD="$(printf '%s' "$ENTRADA" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0
# Sem `-q`, de propósito: base.sh liga `pipefail`, e um grep que casa na primeira
# linha e sai dá SIGPIPE ao printf quando o comando passa do buffer do pipe — o
# pipeline devolvia 141 e este `|| exit 0` pulava o hook (rodada extra da
# revisão). Sem `-q` o grep lê até o fim, e o status é só dele.
# Opções globais antes do subcomando, inclusive as que levam argumento separado
# (`git -C <dir> commit`, `git -c k=v commit`), com o argumento entre aspas ou
# não: o mesmo padrão do `sem-segredo.sh` (DM-362).
GIT_ANTES='(^|[;&|[:space:]])git([[:space:]]+(-C|-c|--git-dir|--work-tree|--namespace|--config-env|--exec-path|--super-prefix)[[:space:]]+("[^"]*"|'"'"'[^'"'"']*'"'"'|([^[:space:]\]|\\.)+)|[[:space:]]+-[^[:space:]]+)*[[:space:]]+'
printf '%s' "$CMD" | grep -E "${GIT_ANTES}commit([[:space:]]|\$)" >/dev/null || exit 0

CWD="$(printf '%s' "$ENTRADA" | jq -r '.cwd // empty' 2>/dev/null)"
# O repositório do commit é o que o próprio Git resolve com as opções do comando:
# `-C <dir>` (vários se compõem; relativo ao cwd do evento), `--git-dir` e
# `--work-tree`, com valor separado ou depois de `=`, na ordem em que aparecem.
# A raiz e o índice são lidos com essas mesmas opções (`GIT_R`). Valor que não se
# resolve (variável, `~` fora de aspas, escape) ou que o Git recusa: vale o cwd,
# como antes. Um repositório só; o `sem-segredo.sh` é quem varre todos os alvos.
ARG_SH="(\"[^\"]*\"|'[^']*'|[^[:space:];&|)]+)"
PREFIXO_COMMIT="$(printf '%s' "$CMD" | grep -aEo -e "${GIT_ANTES}commit([[:space:]]|\$)" | awk 'NR == 1')"
GIT_OPTS=()
OPTS_OK=1
while IFS= read -r par_c; do
  [ -n "$par_c" ] || continue
  op_c="$(printf '%s' "$par_c" | sed -E 's/^(-C|--git-dir|--work-tree).*/\1/')"
  alvo_c="$(printf '%s' "$par_c" | sed -E 's/^(-C|--git-dir|--work-tree)([[:space:]]+|=)//')"
  # `~` só expande fora de aspas; entre aspas é nome literal de diretório.
  case "$alvo_c" in '~'*) OPTS_OK=0; break ;; esac
  case "$alvo_c" in \"*\") alvo_c="${alvo_c#\"}"; alvo_c="${alvo_c%\"}" ;; \'*\') alvo_c="${alvo_c#\'}"; alvo_c="${alvo_c%\'}" ;; esac
  case "$alvo_c" in ''|*'$'*|*'`'*|*\*) OPTS_OK=0; break ;; esac
  GIT_OPTS+=("$op_c" "$(expx_caminho_local "$alvo_c")")
done <<EXPX_C
$(printf '%s' "$PREFIXO_COMMIT" | grep -aEo -e "(-C[[:space:]]+|--(git-dir|work-tree)([[:space:]]+|=))$ARG_SH")
EXPX_C
GIT_R=(git -C "${CWD:-$PWD}")
if [ "$OPTS_OK" = 1 ] && [ "${#GIT_OPTS[@]}" -gt 0 ] \
  && RAIZ="$("${GIT_R[@]}" "${GIT_OPTS[@]}" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$RAIZ" ]; then
  GIT_R+=("${GIT_OPTS[@]}")
  # Com `--git-dir`/`--work-tree`, o diretório Git pode não estar sob a raiz: as
  # funções comuns (branch corrente, mensagem de integração) fazem `git -C <raiz>`
  # e só o achariam pelo ambiente. Vale para todo git deste processo.
  case " ${GIT_OPTS[*]} " in
    *" --git-dir "*|*" --work-tree "*)
      GD_C="$("${GIT_R[@]}" rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$GD_C" ] \
        && export GIT_DIR="$GD_C" GIT_WORK_TREE="$RAIZ" ;;
  esac
else
  RAIZ="$(expx_raiz "${CWD:-$PWD}")"
  GIT_R=(git -C "$RAIZ")
fi

MODO="$(expx_modo "$HOOK" "$PADRAO" "$RAIZ")"
[ "$MODO" = "desligado" ] && exit 0

# leva_arvore <comando> — 0 quando um `git commit` do comando tem `--all`, `-a`
# ou `a` em flag curta combinada (`-am`, `-aF`). As aspas saem e o conteúdo fica,
# com espaço e separador de dentro trocados por `Q`: `"--all"` é a flag, e uma
# mensagem de várias palavras não casa. O valor de `-m`, `-F` e das outras opções
# com argumento é pulado: `-m "-a"` não é flag. `-i`, `-o` e pathspec não são
# interpretados (limite registrado na DM-361).
leva_arvore() {
  printf '%s\n' "$1" | awk '
    {
      n = length($0); junta = 0
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (q != "") {
          if (q == "\"" && c == "\\") { i++; c = substr($0, i, 1) }
          else if (c == q) { q = ""; continue }
          printf "%s", (c ~ /[[:space:];&|()]/ ? "Q" : c)
          continue
        }
        if (c == "\\") {
          if (i == n) junta = 1
          else { i++; c = substr($0, i, 1); printf "%s", (c ~ /[[:space:];&|()]/ ? "Q" : c) }
          continue
        }
        if (c == "\"" || c == "\047") { q = c; continue }
        printf "%s", c
      }
      if (q == "") { if (junta) printf " "; else printf "\n" }
    }
  ' | awk '
    {
      m = split($0, seg, /[;&|()]+/)
      for (k = 1; k <= m; k++) {
        if (!match(seg[k], /git([[:space:]]+(-C|-c|--git-dir|--work-tree|--namespace|--config-env|--exec-path|--super-prefix)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+commit([[:space:]]|$)/)) continue
        na = split(substr(seg[k], RSTART + RLENGTH), a, /[[:space:]]+/)
        for (j = 1; j <= na; j++) {
          if (a[j] == "--") break
          if (a[j] == "--all" || a[j] ~ /^-[einopqsvz]*a[A-Za-z]*$/) achou = 1
          # opção que recebe o valor na palavra seguinte: o valor não é flag
          if (a[j] ~ /^-[A-Za-z]*[mFCct]$/ || a[j] ~ /^--(message|file|reuse-message|reedit-message|fixup|squash|author|date|template|cleanup|trailer)$/) j++
        }
      }
    }
    END { exit (achou ? 0 : 1) }
  '
}

# O que vai entrar no commit: o índice ou, com `-a`/`--all`, tudo o que mudou nos
# rastreados desde o HEAD. Nada: não é assunto deste hook.
if leva_arvore "$CMD"; then
  PREP="$("${GIT_R[@]}" diff HEAD --name-only 2>/dev/null)" \
    || PREP="$("${GIT_R[@]}" diff --cached --name-only 2>/dev/null)"
else
  PREP="$("${GIT_R[@]}" diff --cached --name-only 2>/dev/null)"
fi
[ -n "$PREP" ] || exit 0

# Contexto defensivo do commit manual: a branch ativa casa com exatamente uma
# ENTREGA. A task continua vindo somente do rodapé Task: da mensagem.
TRABALHO="$(expx_trabalho_atual_por_branch "$RAIZ")" || TRABALHO=""
ORIGEM=""
PASTA_TRABALHO=""
if [ -n "$TRABALHO" ]; then
  ENTREGA_ATUAL="$RAIZ/docs/entregas/$TRABALHO/ENTREGA.md"
  ORIGEM="$(expx_frontmatter_valor "$ENTREGA_ATUAL" expx_tool)"
  case "$ORIGEM" in
    sprintx)
      if [ -d "$RAIZ/docs/sprintx/features/$TRABALHO" ]; then
        PASTA_TRABALHO="$RAIZ/docs/sprintx/features/$TRABALHO"
      elif [ -d "$RAIZ/docs/$TRABALHO" ]; then
        PASTA_TRABALHO="$RAIZ/docs/$TRABALHO"
      fi ;;
    runx) PASTA_TRABALHO="$RAIZ/docs/manutencao/$TRABALHO" ;;
  esac
fi

# --------------------------------------------------------------------------
# Arquivo de task irmã — a quarta situação do E1
# --------------------------------------------------------------------------
# Antes de tudo: um arquivo que mudou, que NÃO é da task sendo fechada e que
# outra task da feature declara. Não é mistura de tasks (o conselho "commite
# uma de cada vez" fecharia de novo uma task congelada) e não é desvio (o
# arquivo foi planejado). É evidência mecânica de incompatibilidade entre
# execução e plano, e o fechamento para aqui.
#
# Esta condição FALHA FECHADO mesmo com o hook em `aviso`, e é a única deste
# hook que faz isso. O motivo é o da própria condição: deixá-la passar produz
# um commit parcial enganoso da task — o dano que o hook existe para impedir,
# e que não tem volta depois de entrar no histórico. As demais verificações
# deste hook continuam exatamente no modo configurado.
#
# Quem classifica é o script da skill, não o hook: uma implementação só,
# provada pela bancada. Ausente — instalação parcial —, o hook segue com o que
# sempre fez (falha aberta no método).
#
# P0.2-C7-A: `scripts/fechamento-do-e1.sh` — a seção crítica do E1 — chama o
# MESMO script, ANTES do primeiro `git add`. Pelo caminho normal, o arquivo de
# task irmã nunca chega a este hook, porque nunca chega a ser staged. Este
# bloco continua existindo como DEFESA EM PROFUNDIDADE, para quem roda
# `git add`/`git commit` por fora da seção crítica; ele não implementa uma
# segunda regra, só chama de novo a mesma classificação.
OWNERSHIP="$DIR/../../skills/mergex/scripts/ownership-da-task.sh"
CONTRATO_COMMIT="$DIR/../../skills/mergex/scripts/contrato-de-commit.sh"
PORTAO_V2="$DIR/../../skills/mergex/scripts/portao-v2.sh"

# A task que está sendo fechada é a que a mensagem DECLARA no rodapé `Task:`,
# que o contrato do E1 já exige em todo commit de task. Nunca é adivinhada:
# escolher a primeira task do plano, ou a do arquivo mais recente, inventaria
# o dono. Duas declarações diferentes, ou nenhuma, é "não determinada".
MSG="$CMD"
# A mensagem só como o hook a leu (arquivo de -F/--file, com ou sem aspas, ou
# -m), sem o comando: a leitura é a da biblioteca (integracao-da-mensagem.sh),
# a mesma do arquivo-fora-do-plano — uma implementação só, provada pelo
# teste.sh, em vez de um sed repetido aqui.
MSG_LIDA="$(integracao_mensagem_do_comando "$CMD")"
ARQ_MSG="$(integracao_arquivo_do_comando "$CMD")"
if [ -n "$ARQ_MSG" ]; then
  if [ -r "$ARQ_MSG" ]; then
    MSG="$MSG
$MSG_LIDA"
  fi
else
  # O evento do harness traz a linha de comando, não argv. Para `-m "..."`,
  # retire somente o invólucro externo usado pelo chamador; o corpo, inclusive
  # quebras de linha e trailers, permanece byte a byte para o parser do Git.
  MARCADOR_M=' -m "'
  case "$CMD" in
    *"$MARCADOR_M"*)
      MSG="${CMD#*"$MARCADOR_M"}"
      MSG="${MSG%\"*}"
      ;;
  esac
fi

# --------------------------------------------------------------------------
# Merge de integração da base — a terceira classe de commit
# --------------------------------------------------------------------------
# A classe é ativada pela MENSAGEM, não pelo estado do Git: com MERGE_HEAD, só
# a mensagem lida que declara `Integra-base:` passa por
# contrato-de-commit.sh --validar-integracao (Trabalho + Integra-base igual a
# MERGE_HEAD, sem Task nem Metodo). Inválida: exit 2. Válida: as regras de
# mistura de tasks, status e suíte não se aplicam. Qualquer outra mensagem —
# sem Integra-base, ilegível, com trailers que a leitura não isola — segue as
# regras de sempre: bloquear só com prova.
if "${GIT_R[@]}" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && [ -n "$MSG_LIDA" ]; then
  integracao_da_mensagem "$MSG_LIDA" "$TRABALHO" "$CONTRATO_COMMIT"
  case "$INT_CLASSE" in
    invalida)
      printf '%s
' "mergex/commit-por-task — merge de integração com mensagem inválida

$INT_SAIDA

O merge em andamento declara Integra-base, então é a integração da base: exige
exatamente Trabalho + Integra-base (SHA completo de MERGE_HEAD) e nunca aceita
Task nem Metodo." >&2
      exit 2 ;;
    valida) expx_permite "$RAIZ" "$HOOK" "merge de integracao da base" ;;
    nenhuma)
      # Integra-base escrito, mas fora do bloco final: o merge não é integração, e
      # a reconciliação o recusará depois. Só aviso (stderr), nos dois modos; as
      # regras de sempre seguem abaixo (DM-328).
      if integracao_fora_do_bloco "$MSG_LIDA"; then
        AVISOU_INTEGRA=1
        printf '%s\n' "mergex/commit-por-task — aviso: Integra-base fora do bloco final de trailers

O Git só lê como trailer o último parágrafo da mensagem. Com Trabalho/Integra-base
num parágrafo e o Co-Authored-By noutro, este merge NÃO é integração da base, e o
reconciliacao-base.sh --registrar vai recusá-lo. Ponha Trabalho, Integra-base e
Co-Authored-By no mesmo último parágrafo, sem linha em branco entre eles." >&2
      fi ;;
  esac
fi

# As três chaves de controle formam duas classes mutuamente exclusivas. Esta
# gramática falha fechada mesmo no modo aviso: aceitar Task+Metodo ou trailers
# duplicados tornaria o histórico ambíguo depois do commit.
TRAILERS_CONTROLE="$(printf '%s\n' "$MSG" | git interpret-trailers --parse 2>/dev/null)"
Q_TASK="$(printf '%s\n' "$TRAILERS_CONTROLE" | grep -Ec '^Task:[[:space:]]*')"
Q_TRABALHO="$(printf '%s\n' "$TRAILERS_CONTROLE" | grep -Ec '^Trabalho:[[:space:]]*')"
Q_METODO="$(printf '%s\n' "$TRAILERS_CONTROLE" | grep -Ec '^Metodo:[[:space:]]*')"
TASK_ATUAL="$(printf '%s\n' "$TRAILERS_CONTROLE" | sed -n 's/^Task:[[:space:]]*//p' | awk 'NR == 1')"
TRABALHO_MENSAGEM="$(printf '%s\n' "$TRAILERS_CONTROLE" | sed -n 's/^Trabalho:[[:space:]]*//p' | awk 'NR == 1')"
METODO_ATUAL="$(printf '%s\n' "$TRAILERS_CONTROLE" | sed -n 's/^Metodo:[[:space:]]*//p' | awk 'NR == 1')"

# Task, Trabalho ou Metodo escrito como linha, mas fora do último parágrafo: para o
# Git não é trailer, e o commit segue abaixo como se não tivesse a chave. O
# contrato-de-commit.sh (fora_do_bloco) recusa depois, no registro; aqui só o aviso
# antecipado (stderr), nos dois modos, como o do Integra-base (CodeAnt no login#93).
# Com o Integra-base já avisado, o Trabalho não se repete: aquele aviso já o nomeia.
FORA_DO_BLOCO=""
for chave in Task Trabalho Metodo; do
  [ "$chave" = Trabalho ] && [ "${AVISOU_INTEGRA:-0}" = 1 ] && continue
  printf '%s\n' "$TRAILERS_CONTROLE" | grep -E "^$chave:" >/dev/null && continue
  printf '%s\n' "$MSG" | grep -E "^$chave:[[:space:]]*[^[:space:]]" >/dev/null || continue
  FORA_DO_BLOCO="$FORA_DO_BLOCO $chave"
done
if [ -n "$FORA_DO_BLOCO" ]; then
  printf '%s\n' "mergex/commit-por-task — aviso:$FORA_DO_BLOCO fora do bloco final de trailers

O Git só lê como trailer o último parágrafo da mensagem. Com estas chaves num
parágrafo e o Co-Authored-By noutro, o commit fica sem elas, e o registro do E1
(contrato-de-commit.sh) vai recusá-lo. Ponha Task, Trabalho ou Metodo no mesmo
último parágrafo do Co-Authored-By, sem linha em branco entre eles." >&2
fi

if [ "$Q_TASK" -gt 0 ] || [ "$Q_METODO" -gt 0 ]; then
  [ -r "$CONTRATO_COMMIT" ] || {
    printf '%s\n' "mergex/commit-por-task — instalação MergeX incompleta

Componente ausente: $CONTRATO_COMMIT
Um commit declarou Task ou Metodo, mas sua classe não pode ser provada." >&2
    exit 2
  }
  TMP_MENSAGEM="$(mktemp)" || exit 2
  printf '%s\n' "$MSG" > "$TMP_MENSAGEM" || { rm -f "$TMP_MENSAGEM"; exit 2; }
  if [ "$Q_METODO" -gt 0 ]; then
    SAIDA_CONTRATO="$(bash "$CONTRATO_COMMIT" --validar-metodo \
      --trabalho "$TRABALHO_MENSAGEM" --checkpoint "$METODO_ATUAL" \
      --arquivo "$TMP_MENSAGEM" 2>&1)"
    RC_CONTRATO=$?
    rm -f "$TMP_MENSAGEM"
    if [ "$RC_CONTRATO" != 0 ]; then
      printf '%s\n' "mergex/commit-por-task — classe de commit inválida

$SAIDA_CONTRATO

Commit de método exige exatamente Trabalho + Metodo (pre-e2, reconciliacao-base, predecessores, retomar-v9-predecessores, e9-merge, e0-abertura, pre-e6 ou e8)
e nunca aceita Task." >&2
      exit 2
    fi
    # Método válido não representa task. O hook de escopo continua responsável
    # por conferir os arquivos; este hook termina sem exigir status/suíte.
    exit 0
  fi

  SAIDA_CONTRATO="$(bash "$CONTRATO_COMMIT" --validar-e1 \
    --trabalho "$TRABALHO_MENSAGEM" --task "$TASK_ATUAL" \
    --arquivo "$TMP_MENSAGEM" 2>&1)"
  RC_CONTRATO=$?
  rm -f "$TMP_MENSAGEM"
  if [ "$RC_CONTRATO" != 0 ]; then
    printf '%s\n' "mergex/commit-por-task — classe de commit inválida

$SAIDA_CONTRATO

Commit E1 exige exatamente Task + Trabalho e nunca aceita Metodo." >&2
    exit 2
  fi
fi

if [ -n "$TASK_ATUAL" ] && [ -n "$TRABALHO" ] \
  && [ "$TRABALHO_MENSAGEM" != "$TRABALHO" ]; then
  printf '%s\n' "mergex/commit-por-task — Trabalho diverge do contexto corrente

Trabalho da mensagem: $TRABALHO_MENSAGEM
Trabalho corrente:     $TRABALHO" >&2
  exit 2
fi

if [ -n "$TASK_ATUAL" ] && [ -n "$TRABALHO" ]; then
  if [ "$ORIGEM" = sprintx ] || [ "$ORIGEM" = runx ]; then
    if [ ! -r "$OWNERSHIP" ]; then
      printf '%s\n' "mergex/commit-por-task — instalação MergeX incompleta

Trabalho: $TRABALHO
Origem:   $ORIGEM
Componente ausente: $OWNERSHIP

Este trabalho usa modelo de tasks. A ausência do classificador de ownership
não pode ser tratada como n/a nem liberar o commit." >&2
      exit 2
    fi
  fi
fi

if [ -n "$TASK_ATUAL" ] && [ -r "$OWNERSHIP" ] && [ -n "$TRABALHO" ]; then
  SAIDA_OWNERSHIP="$(printf '%s\n' "$PREP" \
    | bash "$OWNERSHIP" --classificar "$RAIZ" "$ORIGEM" "$TRABALHO" "$TASK_ATUAL" 2>&1)"
  RC_OWNERSHIP=$?
  case "$RC_OWNERSHIP" in
    0|2) ;;
    *)
      printf '%s\n' "mergex/commit-por-task — ownership não determinável

Trabalho: $TRABALHO
Origem:   $ORIGEM
Task:     $TASK_ATUAL

$SAIDA_OWNERSHIP

O plano corrente task-based está ausente, ilegível ou inconsistente. O commit
manual para sem procurar outro trabalho nem degradar para n/a." >&2
      exit 2 ;;
  esac

  IRMA="$(printf '%s\n' "$SAIDA_OWNERSHIP" \
    | awk -F'\t' '$1 == "arquivo_de_task_irma" { print "  - " $2 "   (declarado em " $3 ")" }')"
  if [ -n "$IRMA" ]; then
    QTD_IRMA="$(printf '%s\n' "$IRMA" | grep -c .)"
    ARQ_IRMA="$(printf '%s\n' "$IRMA" | sed 's/^  - //; s/   (declarado em .*//' \
      | jq -R . | jq -sc . 2>/dev/null || echo '[]')"
    expx_rastro "$RAIZ" "acao_bloqueada" "bloqueado" \
      "arquivo de task irma no fechamento de $TASK_ATUAL ($QTD_IRMA)" "$HOOK" "$ARQ_IRMA"
    printf '%s\n' "mergex/commit-por-task — arquivo de OUTRA task no fechamento desta

Task sendo fechada: $TASK_ATUAL
Arquivo(s) que mudaram e que só outra task da feature declara:

$IRMA
No E1 o dono do arquivo é a task que está sendo fechada. Estes arquivos foram
planejados — só que em outra task —, então NÃO são desvio de escopo; e não
podem entrar neste commit, porque isso os atribuiria em silêncio a $TASK_ATUAL.

Isto é evidência mecânica de que a execução e o plano não batem.

O que fazer:
  - Tire o arquivo do índice, sem tocar na sua alteração:
      git restore --staged <arquivo>
  - Não apague, não restaure o conteúdo, não faça stash e não o mova para
    outra task: a alteração é real e precisa continuar na árvore.
  - Leve a condição ao planejamento. Depois que o plano passar a declarar o
    arquivo na task atual, este commit passa normalmente.

A mergex só detecta e nomeia a condição (arquivo_de_task_irma). Registrar
bloqueio, abrir B-NN e replanejar é da sprintx." >&2
    exit 2
  fi
fi

# --------------------------------------------------------------------------
# As tasks do trabalho
# --------------------------------------------------------------------------
# Sem estado próprio: tudo sai de tasks.md, que já existe.
# Sem tasks.md, não há o que verificar — passa (falha aberta).
# bash 3.2 (o do macOS) não tem mapfile: usa lista separada por linha.
if [ -n "$PASTA_TRABALHO" ] && [ -d "$PASTA_TRABALHO" ]; then
  TASKS_ARQS="$(find "$PASTA_TRABALHO" -name tasks.md -not -path '*/node_modules/*' 2>/dev/null)"
else
  TASKS_ARQS=""
fi
[ -n "$TASKS_ARQS" ] || exit 0

# Para cada task do plano, extrai: id, status, suite e arquivos declarados.
# O formato é o do expx-schema v1: blocos por task dentro do tasks.md.
TMP="$(mktemp)" || exit 0
# O trap de limpeza NÃO pode ter `exit`: um `exit 0` aqui sobrescreveria o
# `exit 2` de um bloqueio, e o hook nunca barraria nada. Só remove o temporário
# e preserva o código de saída de quem chamou.
trap 'rm -f "$TMP"' EXIT

while IFS= read -r f; do
  [ -n "$f" ] || continue
  # Formato real do expx-schema v1:
  #   - id: T-01.02
  #     status: concluida
  #     suite: verde
  #     arquivos:
  #       cria: [a/b.ts, c/d.ts]
  #       altera: []
  # Os caminhos vêm em lista de fluxo na mesma linha; há também a forma em
  # bloco (`- caminho`). As duas são aceitas.
  awk '
    function despeja(  linha) {
      if (id != "") print id "\t" status "\t" suite "\t" arquivos
    }
    function coleta(s,   n, i, partes) {
      sub(/^[^:]*:[[:space:]]*/, "", s)
      gsub(/^\[|\]$/, "", s)
      n = split(s, partes, /,[[:space:]]*/)
      for (i = 1; i <= n; i++) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", partes[i])
        gsub(/^["'"'"']|["'"'"']$/, "", partes[i])
        if (partes[i] != "") arquivos = arquivos " " partes[i]
      }
    }
    /^[[:space:]]*-[[:space:]]+id:[[:space:]]*["\047]?T-/ {
      despeja()
      id = $0; sub(/^.*id:[[:space:]]*/, "", id); sub(/[[:space:]]+$/, "", id)
      if (id ~ /^".*"$/ || id ~ /^\047.*\047$/) id = substr(id, 2, length(id) - 2)
      status = ""; suite = ""; arquivos = ""; dentro_arq = 0; next
    }
    /^[[:space:]]*status:/ { s = $0; sub(/^[^:]*:[[:space:]]*/, "", s); gsub(/[[:space:]"]+$/, "", s); status = s; next }
    /^[[:space:]]*suite:/  { s = $0; sub(/^[^:]*:[[:space:]]*/, "", s); gsub(/[[:space:]"]+$/, "", s); suite  = s; next }
    /^[[:space:]]*arquivos:/ { dentro_arq = 1; next }
    /^[[:space:]]*(cria|altera):/ { coleta($0); dentro_arq = 1; next }
    # forma em bloco: "- caminho/arquivo.ext"
    dentro_arq && /^[[:space:]]*-[[:space:]]+[^[:space:]]+/ {
      c = $0; sub(/^[[:space:]]*-[[:space:]]+/, "", c); gsub(/[[:space:]"]+$/, "", c)
      if (c ~ /^[A-Za-z0-9_.\/-]+$/) { arquivos = arquivos " " c; next }
    }
    /^[[:space:]]*[a-z_]+:/ { if ($0 !~ /^[[:space:]]*(cria|altera|arquivos):/) dentro_arq = 0 }
    END { despeja() }
  ' "$f" >> "$TMP" 2>/dev/null || true
done <<< "$TASKS_ARQS"

[ -s "$TMP" ] || exit 0

# --------------------------------------------------------------------------
# A qual task pertence cada arquivo em preparação
# --------------------------------------------------------------------------
TASKS_TOCADAS=""
SEM_TASK=""

while IFS= read -r arquivo; do
  [ -n "$arquivo" ] || continue
  achou=""
  while IFS=$'\t' read -r id status suite arquivos; do
    case " $arquivos " in
      *" $arquivo "*) achou="$id"; break ;;
    esac
  done < "$TMP"
  if [ -n "$achou" ]; then
    case " $TASKS_TOCADAS " in
      *" $achou "*) : ;;
      *) TASKS_TOCADAS="$TASKS_TOCADAS $achou" ;;
    esac
  else
    SEM_TASK="$SEM_TASK  - $arquivo
"
  fi
done <<< "$PREP"

QTD_TASKS="$(printf '%s\n' $TASKS_TOCADAS | grep -c . || true)"

# --------------------------------------------------------------------------
# 1. Commit misturando tasks
# --------------------------------------------------------------------------
if [ "${QTD_TASKS:-0}" -gt 1 ]; then
  expx_barra "$MODO" "$RAIZ" "$HOOK" "commit mistura tasks:$TASKS_TOCADAS" \
"mergex/commit-por-task — o commit mistura mais de uma task

Tasks no que está preparado:$TASKS_TOCADAS

Um commit por task, no momento em que ela fecha (regra 3 da mergex). A mensagem
de commit é o que permite entender a intenção de cada mudança num merge difícil,
meses depois, por quem não participou do trabalho. Misturar tasks apaga isso.

O que fazer:
  - Prepare e commite uma task de cada vez:
      git reset
      git add <arquivos da task>   # por caminho explícito, nunca 'git add .'
      git commit -m '<tipo>(<escopo>): <título da task>'"
fi

# --------------------------------------------------------------------------
# A V2 com a lista de falhas de ambiente (DM-357)
# --------------------------------------------------------------------------
# v2_so_ambiente <task> — 0 quando o portao-v2.sh daria AVISO à task: suíte
# vermelha só por testes da `.expx/falhas-de-ambiente.tsv` desta plataforma,
# nenhum deles no índice, na árvore nem em `<branch_base>...HEAD`. A regra e o leitor de
# `suite_falhas` são só do script; aqui só se monta a chamada. Qualquer outra
# resposta (FALHA, SEM_PROVA, script ausente, base que não resolve) é 1, e o
# hook barra como antes. V2_SAIDA guarda a resposta para a mensagem.
V2_SAIDA=""
v2_so_ambiente() {
  local task="$1" base arq
  V2_SAIDA=""
  [ -r "$PORTAO_V2" ] || return 1
  base="$(expx_frontmatter_valor "${ENTREGA_ATUAL:-}" branch_base)"
  [ -n "$base" ] || return 1
  if ! "${GIT_R[@]}" rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1; then
    "${GIT_R[@]}" rev-parse -q --verify "origin/$base^{commit}" >/dev/null 2>&1 || return 1
    base="origin/$base"
  fi
  set --
  while IFS= read -r arq; do
    [ -n "$arq" ] && set -- "$@" "$arq"
  done <<< "$TASKS_ARQS"
  [ "$#" -gt 0 ] || return 1
  V2_SAIDA="$(bash "$PORTAO_V2" --verificar --raiz "$RAIZ" --base "$base" --staged \
    --task "$task" -- "$@" 2>/dev/null)" || return 1
  case "$V2_SAIDA" in
    V2=AVISO*) return 0 ;;
  esac
  return 1
}

# --------------------------------------------------------------------------
# 2. Task não concluída, ou com registro de suíte que não sustenta um commit
# --------------------------------------------------------------------------
for id in $TASKS_TOCADAS; do
  # o `head -1` sai cedo: o status do pipeline sob `pipefail` pode ser 141; a
  # decisão é pelo conteúdo (rodada extra da revisão)
  linha="$(grep -F "$id	" "$TMP" | awk 'NR == 1')"
  [ -n "$linha" ] || continue
  status="$(printf '%s' "$linha" | cut -f2)"
  suite="$(printf '%s' "$linha" | cut -f3)"

  if [ -n "$status" ] && [ "$status" != "concluida" ]; then
    expx_barra "$MODO" "$RAIZ" "$HOOK" "task $id em status $status" \
"mergex/commit-por-task — task ainda não concluída

Task:   $id
Status: $status

O commit acontece quando a task fecha: os dois testes escritos, os testes
afetados pela task passando, e a task marcada 'concluida' em tasks.md. Antes
disso, não commita.

O que fazer:
  - Termine a task, rode os testes afetados, marque 'status: concluida' e
    'suite: parcial' (ou 'verde') no tasks.md — no frontmatter e na prosa — e
    commite então."
  fi

  case "${suite:-}" in
    ''|parcial|verde) ;;
    *)
    if [ "$suite" = vermelha ] && v2_so_ambiente "$id"; then
      printf '%s\n' "mergex/commit-por-task — aviso: task $id com suíte vermelha só por falha de ambiente

$(awk 'NR == 2' <<<"$V2_SAIDA")

Todos os testes de suite_falhas estão em .expx/falhas-de-ambiente.tsv para
esta plataforma e nenhum deles foi tocado por este trabalho (índice, árvore e
branch_base...HEAD). O commit segue; a suíte inteira continua cobrada no
fechamento da sprint (DM-357)." >&2
      continue
    fi
    expx_barra "$MODO" "$RAIZ" "$HOOK" "task $id com suite $suite" \
"mergex/commit-por-task — a task fechou sem teste passando

Task:  $id
Suíte: $suite

Commit com suíte vermelha, ou sem teste executado, põe no histórico um ponto
que não passa. Quem bisecar esse histórico depois cai justamente aí.

Registros válidos numa task concluída:
  parcial — os testes afetados pela task passaram (a suíte inteira é cobrada
            no fechamento da sprint)
  verde   — a suíte inteira passou
  vermelha só de ambiente — todo teste de suite_falhas está em
            .expx/falhas-de-ambiente.tsv para esta plataforma e nenhum foi
            tocado pelo trabalho (DM-357)

O que fazer:
  - Faça os testes da task passarem e atualize 'suite' no tasks.md."
    ;;
  esac
done

# --------------------------------------------------------------------------
# 3. Nenhuma task reconhecida
# --------------------------------------------------------------------------
# Não é violação por si: pode ser commit de artefato da própria mergex
# (ENTREGA.md, PR.md). O arquivo-fora-do-plano é quem trata escopo.
if [ "${QTD_TASKS:-0}" = "0" ] && [ -n "$SEM_TASK" ]; then
  exit 0
fi

expx_permite "$RAIZ" "$HOOK" "commit de uma task concluida com suite valida"
