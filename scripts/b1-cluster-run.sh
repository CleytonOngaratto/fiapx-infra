#!/usr/bin/env bash
set -uo pipefail

# Sobe o cluster, implanta plataforma e servicos, e MEDE: tabela de memoria por pod,
# tempo de drenagem do acervo e sobrevivencia do rollback do Helm. Roda sem ninguem
# olhando e grava tudo num log: e desenhado para ser lancado destacado, depois que o
# editor fechar, porque o host pagina com ele aberto.

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
NS="${NS:-default}"
SPA_PORT="${SPA_PORT:-8081}"
S3_PORT="${S3_PORT:-9090}"
OWNER="${OWNER:-rm368677}"
OWNER_PASSWORD="${OWNER_PASSWORD:-segredo123}"
INTRUDER="${INTRUDER:-rm999999}"
DRAIN_CLIPS="${DRAIN_CLIPS:-10}"
GATE_CLIPS="${GATE_CLIPS:-20}"
GATE_KILL_AFTER="${GATE_KILL_AFTER:-3}"
CLIPS_DIR="${CLIPS_DIR:-$ROOT/demo-clips}"
LOAD_IMAGES="${LOAD_IMAGES:-fiapx/video-api:dev fiapx/video-processor:dev fiapx/notifier:dev fiapx/web:dev}"
RUN_START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
DOCKER_DESKTOP="${DOCKER_DESKTOP:-C:/Program Files/Docker/Docker/Docker Desktop.exe}"
DOCKER_WAIT="${DOCKER_WAIT:-360}"
LOG="${LOG:-$ROOT/.b1-cluster-run-$(date +%Y%m%d-%H%M%S).log}"

# O kubectl que vence no PATH e o do Docker Desktop, v1.32.2, contra um cluster v1.35.1 -
# tres minors alem da janela suportada de +-1. O proprio minikube avisa disso no start, e
# port-forward foi justamente o subsistema que trocou de transporte (SPDY -> WebSocket)
# nessa faixa. O minikube guarda o binario casado no cache dele; prefira sempre esse.
KUBECTL_BIN="${KUBECTL_BIN:-}"
if [[ -z "$KUBECTL_BIN" ]]; then
  KUBECTL_BIN="$(ls -1d "$HOME"/.minikube/cache/windows/amd64/v*/kubectl.exe 2>/dev/null | sort -V | tail -1)"
fi
if [[ -z "$KUBECTL_BIN" || ! -f "$KUBECTL_BIN" ]]; then
  KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
fi
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "nao achei kubectl algum; abortando" >&2
  exit 1
fi
kubectl() { "$KUBECTL_BIN" "$@"; }

HELM="${HELM:-}"
if [[ -z "$HELM" ]]; then
  if command -v helm >/dev/null 2>&1; then HELM="helm"
  else HELM="$HOME/AppData/Local/Programs/helm/helm.exe"; fi
fi

TO=""
command -v timeout >/dev/null 2>&1 && TO="timeout 900"

exec > >(tee -a "$LOG") 2>&1

FAILURES=0

ts()      { date +%H:%M:%S; }
log()     { echo "[$(ts)] $*"; }
section() { echo; echo "=================================================================="; echo "== $*"; echo "=================================================================="; }
fail()    { FAILURES=$((FAILURES + 1)); log "FALHOU: $*"; }

# curl, kubectl e helm sao binarios nativos do Windows e NAO entendem o /c/Users/... que
# o bash devolve: sem esta traducao o upload morre em "cannot find the path specified".
host_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# O driver docker no Windows NAO entrega NodePort ao host: medido 2026-12-04, a tabela de
# rotas do Windows nao tem 192.168.49.0/24, entao o pacote sai pelo gateway padrao e morre
# em timeout - que parece servico fora do ar e e falta de rota. O tunel do port-forward e o
# caminho que funciona aqui, e de quebra deixa o publicEndpoint independente de maquina.
# Ele NAO balanceia (fixa num pod), o que o desqualifica para teste de indisponibilidade.
PF_PIDS=()
start_port_forward() {
  local svc="$1" lport="$2" rport="$3"
  # A saida do port-forward ia para /dev/null e a rodada de 2026-12-05 falhou SEM deixar o
  # motivo - 33 s de recusa limpa e nenhuma mensagem. Guardar o stderr e o que torna o
  # proximo fracasso diagnosticavel em vez de um novo ciclo as cegas.
  local errlog="${TMPDIR:-/tmp}/pf-$svc.err"
  : > "$errlog"
  kubectl port-forward -n "$NS" "svc/$svc" "$lport:$rport" >>"$errlog" 2>&1 &
  local pf=$!
  PF_PIDS+=("$pf")
  # Prontidao e o que o PROPRIO kubectl declara. Medido 2026-12-06: ele imprimia
  # "Forwarding from 127.0.0.1:8081" e atendia 8 conexoes enquanto esta funcao reportava
  # falha - a sonda era um curl com --max-time 2, curto demais para um tunel num host que
  # pagina, e o "connection forcibly closed" no log era o curl desligando, nao o cluster.
  local i
  for i in $(seq 1 30); do
    if grep -q "Forwarding from 127.0.0.1:$lport" "$errlog" 2>/dev/null; then
      log "  tunel aberto: 127.0.0.1:$lport -> $svc:$rport"
      log "    sonda HTTP em /: $(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://127.0.0.1:$lport/" 2>/dev/null || echo 'sem resposta')"
      return 0
    fi
    if ! kill -0 "$pf" 2>/dev/null; then
      fail "o port-forward de $svc morreu depois de ${i}s; saida:"
      head -10 "$errlog" | sed 's/^/      /'
      return 1
    fi
    sleep 1
  done
  fail "o tunel nao abriu para $svc em 127.0.0.1:$lport; saida do port-forward:"
  head -10 "$errlog" | sed 's/^/      /'
  echo "      --- o Service tem endpoint pronto? ---"
  kubectl get endpoints -n "$NS" "$svc" 2>&1 | sed 's/^/      /'
  kubectl get svc -n "$NS" "$svc" 2>&1 | sed 's/^/      /'
  return 1
}
stop_port_forwards() {
  local pid
  for pid in "${PF_PIDS[@]:-}"; do kill "$pid" 2>/dev/null || true; done
}
trap stop_port_forwards EXIT

host_mem() {
  powershell.exe -NoProfile -Command '$o=Get-CimInstance Win32_OperatingSystem; "{0} MB livres de {1} MB; commit {2} MB" -f [math]::Round($o.FreePhysicalMemory/1024),[math]::Round($o.TotalVisibleMemorySize/1024),[math]::Round(($o.TotalVirtualMemorySize-$o.FreeVirtualMemory)/1024)' 2>/dev/null | tr -d '\r'
}

code_procs() {
  powershell.exe -NoProfile -Command '(Get-Process Code -ErrorAction SilentlyContinue | Measure-Object).Count' 2>/dev/null | tr -d '\r'
}

# O minikube com driver docker morre em PROVIDER_DOCKER_VERSION_EXIT_1 falando de
# "open //./pipe/dockerDesktopLinuxEngine" - mensagem que parece defeito dele e e so o
# Docker Desktop fechado. Ele nao volta sozinho depois de uma atualizacao do Windows, e
# numa rodada destacada ninguem esta olhando para notar. Lancar direto do bash (sem
# PowerShell no meio) evita o inferno de aspas do caminho com espaco.
ensure_docker() {
  if docker info >/dev/null 2>&1; then
    log "engine do docker ja responde"
    return 0
  fi
  if [[ ! -f "$DOCKER_DESKTOP" ]]; then
    fail "engine fora do ar e nao achei o Docker Desktop em $DOCKER_DESKTOP"
    return 1
  fi
  log "engine fora do ar; lancando o Docker Desktop (ate ${DOCKER_WAIT}s)..."
  "$DOCKER_DESKTOP" >/dev/null 2>&1 &
  local esperou=0
  while (( esperou < DOCKER_WAIT )); do
    sleep 5
    esperou=$((esperou + 5))
    if docker info >/dev/null 2>&1; then
      log "  engine respondeu apos ${esperou}s"
      return 0
    fi
  done
  fail "o engine do docker nao respondeu em ${DOCKER_WAIT}s"
  return 1
}

json_field() {
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const o=JSON.parse(s);console.log(o[process.argv[1]]??"")}catch(e){console.log("")}})' "$1"
}

# `rabbitmqctl -q` reduz mensagem informativa mas NAO suprime o cabecalho da tabela - quem faz
# isso e `-s` ou `--no-table-headers` (man rabbitmqctl, docs 4.4) -, entao o filtro e pelo NOME
# da fila e nao pela posicao da linha. Sem `-p`, lista o vhost `/`, que e o que os 3 servicos
# usam. Devolve VAZIO quando a fila nao existe ou quando o exec falhou, e quem chama tem de
# tratar vazio como falha: instrumento quebrado que responde "0" le exatamente como "DLQ vazia".
queue_stat() {
  local queue="$1" coluna="$2" saida valor
  saida="$(kubectl exec -n "$NS" deploy/rabbitmq -- rabbitmqctl -q list_queues name "$coluna" 2>&1 \
    | tr -d '\r')"
  valor="$(printf '%s\n' "$saida" | awk -v q="$queue" '$1 == q { print $2 }')"
  # O diagnostico vai para o stderr, que o exec do topo funde no log: em $(...) o fd 1 e o cano
  # da captura, entao escrever em 1 contaminaria o valor lido. Sem este bloco nao da para
  # distinguir "fila ausente" de "kubectl exec falhou", que e a distincao que o runbook manda
  # fazer - e foi o que aconteceu em 2026-12-20, com o stderr indo para /dev/null.
  if [[ -z "$valor" ]]; then
    log "  queue_stat($queue, $coluna) veio vazio; saida bruta do broker:" >&2
    printf '%s\n' "$saida" | head -15 | sed 's/^/      /' >&2
  fi
  printf '%s' "$valor"
}

section "CONTEXTO"
log "root ......: $ROOT"
log "log .......: $LOG"
log "helm ......: $HELM"
log "kubectl ...: $KUBECTL_BIN"
log "clipes ....: $CLIPS_DIR"
log "memoria host antes: $(host_mem)"
log "processos Code ...: $(code_procs)"

section "0. ENGINE DO DOCKER"
if ! ensure_docker; then
  log "sem engine nao ha cluster; abortando"
  exit 1
fi
log "memoria host com o engine de pe: $(host_mem)"

section "1. SUBIR O CLUSTER"
log "minikube start..."
if $TO minikube start; then log "cluster de pe"; else fail "minikube start"; log "sem cluster nao ha o que medir; abortando"; exit 1; fi
kubectl wait --for=condition=Ready node --all --timeout=180s || fail "no nao ficou Ready"
CLI_V="$(kubectl version --client -o json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{console.log(JSON.parse(s).clientVersion.gitVersion)}catch(e){console.log("?")}})')"
SRV_V="$(kubectl version -o json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{console.log(JSON.parse(s).serverVersion.gitVersion)}catch(e){console.log("?")}})')"
log "kubectl $CLI_V contra servidor $SRV_V"
if [[ "${CLI_V%.*}" != "${SRV_V%.*}" ]]; then
  fail "versao do kubectl ($CLI_V) nao casa com a do cluster ($SRV_V) - port-forward e o primeiro a quebrar"
fi
log "memoria host com o cluster de pe: $(host_mem)"
kubectl get node -o custom-columns='NO:.metadata.name,ALOCAVEL_MEM:.status.allocatable.memory,ALOCAVEL_CPU:.status.allocatable.cpu'

section "2. PLATAFORMA"
log "criando o Secret..."
bash "$ROOT/fiapx-infra/scripts/create-platform-secret.sh" || fail "create-platform-secret.sh"
log "criando o Secret das chaves do JWT..."
KUBECTL_BIN="$KUBECTL_BIN" bash "$ROOT/fiapx-infra/scripts/create-jwt-keys-secret.sh" \
  || fail "create-jwt-keys-secret.sh"
for m in postgres rabbitmq redis s3mock mailpit; do
  kubectl apply -n "$NS" -f "$(host_path "$ROOT/fiapx-infra/k8s/$m.yaml")" || fail "apply $m"
done
for d in postgres rabbitmq redis s3 mailpit; do
  log "esperando deploy/$d..."
  kubectl rollout status -n "$NS" "deploy/$d" --timeout=300s || fail "rollout $d"
done

section "3. CONFERIR A PLATAFORMA (nao confiar em Ready)"
# O readiness do s3 e tcpSocket: o socket abre com a aplicacao travada, entao o pod fica
# Ready 1/1 sem responder HTTP. O unico instrumento honesto e uma requisicao de verdade.
log "s3 responde HTTP de dentro do proprio pod?"
# Retenta de proposito, medido em 2026-12-08: no PRIMEIRO request contra um store QUENTE o
# S3Mock enumera o acervo persistido antes de responder ("Loading existing bucket ... key ..."
# para cada objeto do PVC). Uma tentativa de 20s deu falso negativo com o servidor vivo - o
# request chegou (thread nio-9090-exec-3) e a carga terminou 12s DEPOIS de o probe desistir.
S3_HTTP_OK=0
for tentativa in 1 2 3; do
  if kubectl exec -n "$NS" deploy/s3 -- wget -qO- --timeout=30 http://127.0.0.1:9090/ >/dev/null 2>&1; then
    log "  OK: s3 respondeu na tentativa $tentativa"
    S3_HTTP_OK=1
    break
  fi
  log "  tentativa $tentativa sem resposta em 30s; o store pode estar sendo enumerado"
done
if [[ "$S3_HTTP_OK" != "1" ]]; then
  # Duas causas distintas, e a mensagem nao deve escolher uma: host paginando (o S3Mock leva
  # 110x mais para inicializar e a sonda tcpSocket abre o socket com a aplicacao travada) OU
  # enumeracao lenta de um acervo grande no PVC. O log abaixo desempata: se houver linhas
  # "Loading existing bucket", ele estava trabalhando, nao travado.
  fail "s3 esta Ready e nao respondeu HTTP em 3 tentativas de 30s"
  kubectl logs -n "$NS" deploy/s3 --tail=15
fi
log "root folder do s3 (tem de ser /s3mockroot, nao temp-dir):"
kubectl logs -n "$NS" deploy/s3 2>/dev/null | grep -i "root folder" | tail -2

log "watermark do rabbitmq (setting tem de ser IGUAL a computed to):"
kubectl exec -n "$NS" deploy/rabbitmq -- rabbitmq-diagnostics status 2>/dev/null \
  | grep -iE "memory high watermark|watermark|computed" | head -4

log "postgres aceita conexao no banco certo?"
kubectl exec -n "$NS" deploy/postgres -- sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select current_database()"' 2>&1 | head -2

section "3.5 RECARREGAR IMAGENS QUE MUDARAM NO HOST"
# O pullPolicy e IfNotPresent: se a imagem reconstruida no host nao for recarregada, o
# kubelet usa a VELHA que ja esta no no e nada avisa. O sintoma e cruel - a aplicacao
# sobe saudavel servindo o artefato errado.
#
# Medido 2026-12-06, e custou tres rodadas: o no servia um fiapx/video-api de 2026-11-28
# enquanto o host tinha o de 2026-12-04, porque esta lista cobria so a SPA. O GET /videos
# entrou em 2026-12-03, entao a API respondia 405 e a drenagem nunca teria como medir -
# com os pods todos Ready e nenhuma mensagem de erro em lugar nenhum.
#
# Comparar antes de carregar e barato e diz qual divergiu; carregar as quatro as cegas
# esconderia isso. LOAD_IMAGES="" pula esta fase.
#
# Duas armadilhas medidas em 2026-12-06, e as duas fazem o instrumento obvio mentir.
#
# 1. `minikube image load` e `minikube image rm` sao NO-OP nesta maquina: saem 0 e o no nao muda.
#    Medido nas quatro imagens, em duas rodadas, com 925 GB livres no no. O pipe por
#    `docker exec -i` no container do no funciona - 16s a 86s por imagem.
# 2. O host roda Docker Desktop com containerd snapshotter, entao `docker save` produz arquivo
#    OCI e carregar isso no dockerd classico do no RECRIA a imagem com outro config digest.
#    Comparar `.Id` acusaria divergencia para sempre: host 9cf32442c18d contra no 2d2fe26bfa81,
#    ambos com `Created` 2026-12-04T22:46:09.816371534Z. Por isso o instrumento e `.Created`.
RECARREGADAS=()
for img in $LOAD_IMAGES; do
  nasc_host=$(docker image inspect "$img" --format '{{.Created}}' 2>/dev/null)
  if [[ -z "$nasc_host" ]]; then
    fail "$img nao existe no host; o no fica com o que ja tem"
    continue
  fi
  nasc_no=$(minikube ssh -- "docker image inspect $img --format '{{.Created}}'" 2>/dev/null | tr -d '\r')
  if [[ "$nasc_host" == "$nasc_no" ]]; then
    log "  $img: o no ja tem esta ($nasc_host)"
    continue
  fi
  log "  $img: DIVERGE - host $nasc_host contra no ${nasc_no:-ausente}; carregando..."
  t0=$(date +%s)
  if docker save "$img" 2>/dev/null | docker exec -i minikube docker load >/dev/null 2>&1; then
    nasc_pos=$(minikube ssh -- "docker image inspect $img --format '{{.Created}}'" 2>/dev/null | tr -d '\r')
    if [[ "$nasc_pos" == "$nasc_host" ]]; then
      log "    OK em $(( $(date +%s)-t0 ))s; no confirmado em $nasc_pos"
      RECARREGADAS+=("$img")
    else
      fail "$img: a carga saiu 0 mas o no segue em ${nasc_pos:-ausente} em vez de $nasc_host"
    fi
  else
    fail "nao consegui carregar $img no no"
  fi
done

# Carregar mexe no ARMAZENAMENTO do no e nao troca o container que ja roda: com o pod template
# inalterado o Helm nao reinicia nada e o kubelet mantem o antigo. Medido 2026-12-06: as quatro
# imagens entraram no no, o ReplicaSet seguiu 5fdcc499b e a API continuou respondendo 405.
#
# E este bloco vem ANTES do helm de proposito, medido em 2026-12-08: o `video-processor` tinha um
# pod em CrashLoopBackOff de 47h (restante do experimento de build no no), e como o template nao
# muda - mesma tag :dev, pullPolicy IfNotPresent - o Helm nao cria ReplicaSet novo e o
# `--wait` fica esperando um pod que nunca ficara pronto: gastou 11 min e saiu em
# `UPGRADE FAILED: context deadline exceeded`. O restart aqui resolve em ~90s e o helm seguinte
# encontra pod pronto. Em cluster novo o `get deploy` vem vazio e o laco nao faz nada.
for img in "${RECARREGADAS[@]:-}"; do
  [[ -z "$img" ]] && continue
  alvos=$(kubectl get deploy -n "$NS" -o json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const img=process.argv[1];const r=[];for(const d of JSON.parse(s).items){const t=d.spec.template.spec;const cs=[...(t.containers||[]),...(t.initContainers||[])];if(cs.some(c=>c.image===img))r.push(d.metadata.name)}console.log(r.join(" "))}catch(e){console.log("")}})' "$img")
  for d in $alvos; do
    log "reiniciando deploy/$d (usa $img, recem-carregada)"
    kubectl rollout restart -n "$NS" "deploy/$d" >/dev/null 2>&1 || fail "rollout restart de $d"
    kubectl rollout status -n "$NS" "deploy/$d" --timeout=240s || fail "rollout de $d apos recarregar $img"
  done
done

section "4. SERVICOS"
# Sem --atomic de proposito nesta primeira instalacao: --atomic faz rollback e APAGA a
# evidencia de por que falhou. O rollback tem teste proprio na fase 7.
helm_install() {
  local name="$1" chart="$2"; shift 2
  log "helm upgrade --install $name..."
  if "$HELM" upgrade --install "$name" "$(host_path "$chart")" -n "$NS" --wait --timeout 10m "$@"; then
    log "  OK: $name"
  else
    fail "helm $name"
    kubectl get pods -n "$NS" -l "app=$name" -o wide
    kubectl describe pods -n "$NS" -l "app=$name" 2>/dev/null | grep -iE "insufficient|failedschedul|imagepull|crashloop|reason" | head -15
  fi
}

helm_install video-api "$ROOT/fiapx-services/charts/video-api" \
  --set "storage.publicEndpoint=http://127.0.0.1:$S3_PORT"
helm_install video-processor "$ROOT/fiapx-services/charts/video-processor"
helm_install notifier "$ROOT/fiapx-services/charts/notifier"
helm_install fiapx-web "$ROOT/fiapx-web/charts/fiapx-web"

# O instrumento que faltava: o que o container esta REALMENTE executando. Em 2026-12-06 o
# load e o rollout sairam ambos com sucesso e o pod seguiu no codigo velho - 405 em GET
# /videos, com tudo Ready e nenhum erro em lugar nenhum. imageID do containerStatus e a
# unica leitura que pega isso.
# O `imageID` do pod vem do armazenamento do NO, nao do host - e os dois IDs nunca coincidem
# aqui (ver a nota do containerd snapshotter na fase 3.5). Logo a comparacao e contra o no.
for img in "${RECARREGADAS[@]:-}"; do
  [[ -z "$img" ]] && continue
  id_no=$(minikube ssh -- "docker image inspect $img --format '{{.Id}}'" 2>/dev/null | tr -d '\r')
  hex="${id_no#sha256:}"
  app="${img#fiapx/}"; app="${app%:dev}"
  [[ "$app" == "web" ]] && app="fiapx-web"
  em_uso=$(kubectl get pods -n "$NS" -l "app=$app" -o jsonpath='{.items[*].status.containerStatuses[*].imageID}' 2>/dev/null)
  if [[ -n "$hex" && "$em_uso" == *"$hex"* ]]; then
    log "  $app: os pods executam ${hex:0:12}, igual ao no"
  else
    fail "$app: nenhum pod executa ${hex:0:12}; imageID em uso: ${em_uso:-vazio}"
  fi
done

log "nada ficou Pending?"
kubectl get pods -n "$NS" --field-selector=status.phase=Pending -o wide 2>/dev/null | head
# Eventos SO DESTA rodada: `kubectl get events` devolve o historico, e um FailedScheduling
# de dias atras faz parecer que a instalacao de agora falhou quando ela passou.
kubectl get events -n "$NS" -o json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const t=process.argv[1];const h=(JSON.parse(s).items||[]).filter(e=>(e.lastTimestamp||"")>=t&&/insufficient|FailedScheduling/i.test((e.reason||"")+" "+(e.message||"")));if(!h.length){console.log("  nenhum evento de escalonamento nesta rodada")}else{for(const e of h)console.log("  "+e.lastTimestamp+"  "+e.reason+"  "+e.message)}}catch(err){console.log("  (nao deu para ler os eventos)")}})' "$RUN_START"

section "5. PORTAO DO B1: TABELA DE MEMORIA POR POD"
# "metrics-server respondendo" NAO e "metrics-server com amostra de todos". Em 2026-12-04 e
# de novo em 2026-12-05 a tabela saiu incompleta porque a leitura veio segundos depois do
# rollout: top pods so lista quem ja tem amostra, e os pods novos ficam de fora em silencio.
log "esperando amostra de TODOS os pods e do no..."
ESPERADOS=$(kubectl get pods -n "$NS" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
for i in $(seq 1 36); do
  AMOSTRADOS=$(kubectl top pods -n "$NS" --no-headers 2>/dev/null | wc -l | tr -d ' ')
  if [[ "${AMOSTRADOS:-0}" -ge "${ESPERADOS:-0}" ]] && kubectl top node >/dev/null 2>&1; then
    log "  completo: $AMOSTRADOS/$ESPERADOS pods e o no (${i}x5s)"
    break
  fi
  sleep 5
done
if [[ "${AMOSTRADOS:-0}" -lt "${ESPERADOS:-0}" ]]; then
  fail "metrics-server so tem $AMOSTRADOS de $ESPERADOS pods depois de 180s; a tabela sai incompleta"
fi
echo
echo "--- kubectl top pods ---"
kubectl top pods -n "$NS" --sort-by=memory || fail "kubectl top pods"
echo
echo "--- kubectl top node ---"
kubectl top node || fail "kubectl top node"
echo
echo "--- requests/limits declarados ---"
kubectl get pods -n "$NS" -o custom-columns='POD:.metadata.name,REQ_MEM:.spec.containers[*].resources.requests.memory,LIM_MEM:.spec.containers[*].resources.limits.memory,REQ_CPU:.spec.containers[*].resources.requests.cpu'
echo
echo "--- HPA (precisa de metrics-server; <unknown> aqui e defeito) ---"
kubectl get hpa -n "$NS" 2>/dev/null || log "(nenhum HPA)"
if kubectl get hpa -n "$NS" 2>/dev/null | grep -q '<unknown>'; then
  log "ALVO <unknown> no HPA - a metrica nao chegou ao controlador; condicoes:"
  kubectl describe hpa -n "$NS" 2>/dev/null | grep -iE 'ScalingActive|AbleToScale|ScalingLimited|FailedGetResourceMetric|ScalingLimited' | head -8
fi
log "memoria host com tudo de pe: $(host_mem)"

section "6. DRENAGEM DO ACERVO (2a metade do spike 4)"
log "abrindo os tuneis para o host..."
start_port_forward fiapx-web "$SPA_PORT" 80
start_port_forward s3 "$S3_PORT" 9090
log "aplicando o ciclo de vida nos buckets (configuracao demonstravel; o S3Mock NAO a aplica)..."
ENDPOINT_URL="http://127.0.0.1:$S3_PORT" bash "$ROOT/fiapx-infra/scripts/apply-bucket-lifecycle.sh" \
  || fail "apply-bucket-lifecycle.sh"
API="http://127.0.0.1:$SPA_PORT/api"
log "api pelo proxy da SPA: $API"
# register DUAS vezes: a 1a cria (ou acha, se o PVC guardou app_user de uma rodada anterior) e
# a 2a tem de devolver 409 sem abortar. Assim os dois ramos se provam numa passada so, em vez
# de depender da ordem entre rodadas. Sem este passo, a 1a rodada depois do B2 - e todo
# minikube delete, e todo clone novo - comecaria com app_user vazia e o login devolveria 401,
# cancelando a drenagem inteira.
REG1="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X POST "$API/auth/register" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"$OWNER\",\"email\":\"$OWNER@fiap.com.br\",\"password\":\"$OWNER_PASSWORD\"}")"
REG2="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X POST "$API/auth/register" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"$OWNER\",\"email\":\"$OWNER@fiap.com.br\",\"password\":\"$OWNER_PASSWORD\"}")"
log "register de $OWNER: 1a=$REG1 2a=$REG2 (esperado: 201 ou 409, depois 409)"
if [[ ! "$REG1" =~ ^(201|409)$ ]]; then fail "1o register devolveu $REG1"; fi
if [[ "$REG2" != "409" ]]; then fail "2o register devolveu $REG2, e nao o 409 do indice unico"; fi

TOKEN="$(curl -s --max-time 30 -X POST "$API/auth/login" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"$OWNER\",\"password\":\"$OWNER_PASSWORD\"}" | json_field accessToken)"
if [[ -z "$TOKEN" ]]; then
  fail "login de $OWNER nao devolveu accessToken; sem token nada da API responde"
else
  log "login ok: accessToken de ${#TOKEN} bytes"
fi

API_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos")"
API_RC=$?
log "GET $API/videos -> http=${API_CODE:-?} curl=$API_RC"
# Exigir 2xx, nao so "respondeu": um 405 aqui significa imagem velha no no, e deixar passar
# faria a drenagem polir por 30 min uma lista que nunca vem.
if [[ "$API_RC" != "0" ]] || [[ ! "${API_CODE:-000}" =~ ^2[0-9][0-9]$ ]]; then
  fail "GET $API/videos nao devolveu 2xx (http=${API_CODE:-?}, curl=$API_RC); drenagem cancelada"
  echo "      --- o que o curl ve ---"
  curl -sv --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" 2>&1 | head -25 | sed 's/^/      /'
  echo "      --- o nginx da SPA reclama de que? ---"
  kubectl logs -n "$NS" -l app=fiapx-web --tail=15 2>&1 | sed 's/^/      /'
else
  # Verificacao 10 do B2: o 403 do BOLA pelo caminho do navegador. O teste BDD ja prova isto em
  # build; aqui prova-se que o proxy da SPA nao alarga o acesso e que o `sub` do token e que manda.
  # Com o X-Owner-Id do B1 este bloco passaria dando 200, que era exatamente a vulnerabilidade.
  curl -s -o /dev/null --max-time 30 -X POST "$API/auth/register" \
    -H 'Content-Type: application/json' \
    --data "{\"username\":\"$INTRUDER\",\"email\":\"$INTRUDER@fiap.com.br\",\"password\":\"$OWNER_PASSWORD\"}"
  INTRUDER_TOKEN="$(curl -s --max-time 30 -X POST "$API/auth/login" \
    -H 'Content-Type: application/json' \
    --data "{\"username\":\"$INTRUDER\",\"password\":\"$OWNER_PASSWORD\"}" | json_field accessToken)"
  if [[ -z "$INTRUDER_TOKEN" ]]; then
    fail "login do intruso $INTRUDER nao devolveu token; o 403 do BOLA nao pode ser medido"
  else
    BOLA_RESP="$(curl -s --max-time 60 -X POST "$API/videos" \
      -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
      --data '{"filename":"bola-probe.mp4","contentType":"video/mp4"}')"
    BOLA_VID="$(printf '%s' "$BOLA_RESP" | json_field videoId)"
    if [[ -z "$BOLA_VID" ]]; then
      fail "nao consegui criar o video do dono para medir o BOLA: $BOLA_RESP"
    else
      BOLA_DL="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 \
        -H "Authorization: Bearer $INTRUDER_TOKEN" "$API/videos/$BOLA_VID/download")"
      BOLA_CP="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X POST \
        -H "Authorization: Bearer $INTRUDER_TOKEN" "$API/videos/$BOLA_VID/complete")"
      log "BOLA pelo proxy da SPA: $INTRUDER pedindo video de $OWNER -> download=$BOLA_DL complete=$BOLA_CP (esperado 403 e 403)"
      [[ "$BOLA_DL" == "403" ]] || fail "download de outro dono devolveu $BOLA_DL, e nao 403"
      [[ "$BOLA_CP" == "403" ]] || fail "complete de outro dono devolveu $BOLA_CP, e nao 403"
      BOLA_ANON="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$API/videos/$BOLA_VID/download")"
      log "e sem token nenhum -> $BOLA_ANON (esperado 401)"
      [[ "$BOLA_ANON" == "401" ]] || fail "download sem token devolveu $BOLA_ANON, e nao 401"
      # O controle que da sentido aos tres acima: o DONO nao pode levar 403 no proprio video.
      # Sem esta linha, uma regra que negasse todo mundo passaria nas assercoes anteriores.
      # 400 aqui e o esperado e esta certo - o objeto nao foi enviado ao S3, so registrado.
      BOLA_OWNER="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X POST \
        -H "Authorization: Bearer $TOKEN" "$API/videos/$BOLA_VID/complete")"
      log "  controle: o DONO no mesmo complete -> $BOLA_OWNER (qualquer coisa menos 403)"
      [[ "$BOLA_OWNER" != "403" ]] || fail "o proprio dono levou 403: a regra nega todos, nao discrimina posse"
    fi
  fi
  mapfile -t FILES < <(ls "$CLIPS_DIR"/*.mp4 2>/dev/null | head -n "$DRAIN_CLIPS")
  log "${#FILES[@]} clipes para enfileirar"
  IDS=()
  T_ENQ=$(date +%s)
  for f in "${FILES[@]}"; do
    base=$(basename "$f")
    resp=$(curl -s --max-time 60 -X POST "$API/videos" \
      -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
      --data "{\"filename\":\"$base\",\"contentType\":\"video/mp4\"}")
    vid=$(printf '%s' "$resp" | json_field videoId)
    url=$(printf '%s' "$resp" | json_field uploadUrl)
    if [[ -z "$vid" ]] || [[ -z "$url" ]]; then fail "POST /videos de $base: $resp"; continue; fi
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 300 -X PUT "$url" \
      -H 'Content-Type: video/mp4' --data-binary "@$(host_path "$f")")
    if [[ "$code" != "200" ]]; then fail "PUT de $base devolveu $code"; continue; fi
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 60 -X POST "$API/videos/$vid/complete" -H "Authorization: Bearer $TOKEN")
    if [[ "$code" != "202" ]]; then fail "complete de $base devolveu $code"; continue; fi
    IDS+=("$vid")
    log "  enfileirado $base -> $vid"
  done
  log "enfileiramento: $(( $(date +%s)-T_ENQ ))s para ${#IDS[@]} clipes"

  # Conta so os ids DESTA rodada: GET /videos devolve o historico todo do dono, e uma
  # rodada anterior no banco faria a contagem bater antes de processar qualquer coisa.
  IDS_CSV=$(IFS=,; printf '%s' "${IDS[*]}")
  count_terminal() {
    node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const want=new Set(process.argv[1].split(",").filter(Boolean));const a=JSON.parse(s);console.log(a.filter(v=>want.has(v.videoId)&&(v.status==="COMPLETED"||v.status==="FAILED")).length)}catch(e){console.log(0)}})' "$IDS_CSV"
  }

  log "medindo drenagem (limite 30 min)..."
  T_DRAIN=$(date +%s)
  for i in $(seq 1 180); do
    done_n=$(curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" | count_terminal)
    if [[ "$((i % 6))" = "1" ]]; then log "  t+$(( $(date +%s)-T_DRAIN ))s: $done_n/${#IDS[@]} terminais"; fi
    if [[ "${#IDS[@]}" -gt 0 ]] && [[ "$done_n" -ge "${#IDS[@]}" ]]; then break; fi
    sleep 10
  done
  echo
  echo "########## DRENAGEM: $(( $(date +%s)-T_DRAIN ))s para ${#IDS[@]} clipes"
  echo
  echo "--- estado final desta rodada ---"
  curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" \
    | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const want=new Set(process.argv[1].split(",").filter(Boolean));for(const v of JSON.parse(s))if(want.has(v.videoId))console.log([v.status.padEnd(16),String(v.frameCount??"-").padStart(6),v.filename].join(" "))}catch(e){console.log(s)}})' "$IDS_CSV"
  echo
  echo "--- replicas ao fim ---"
  kubectl get deploy -n "$NS" video-processor video-api -o custom-columns='DEPLOY:.metadata.name,DESEJADO:.spec.replicas,PRONTO:.status.readyReplicas'
  echo "--- top pods apos a carga ---"
  kubectl top pods -n "$NS" --sort-by=memory
  echo "--- HPA apos a carga (aqui a metrica ja teve tempo de chegar) ---"
  kubectl get hpa -n "$NS" 2>/dev/null
fi

section "6.5 PORTAO DO B3: o worker morre no meio e nenhum video se perde"
# A fase inteira numa funcao para poder sair por `return` nas guardas: aninhar if/else aqui
# deixaria o corpo com quatro niveis de indentacao e esconderia o fluxo.
b3_gate() {
  local dlqs=(video.submitted.dlq video.results.dlq video.failed.notifications.dlq)
  local antes=() pool=() enviados=() ids=()
  local i q d f base resp vid url code
  local killed=0 unacked="" antigo="" novo=""

  if [[ -z "${TOKEN:-}" ]] || [[ ! "${API_CODE:-000}" =~ ^2[0-9][0-9]$ ]]; then
    fail "a fase 6 nao deixou API 2xx com token; o portao do B3 nao pode ser medido"
    return 1
  fi

  # 20 ENVIOS sobre 10 arquivos, de proposito: o portao mede 20 MENSAGENS, nao 20 arquivos. As
  # chaves do S3 sao videos/{owner}/{videoId}/source.{ext} e zips/{owner}/{videoId}/frames.zip
  # - por videoId, nunca por filename -, entao repetir o arquivo nao colide. O long01 fica de
  # fora: 12 MB e 90 s inflariam o upload sem medir nada a mais.
  mapfile -t pool < <(ls "$CLIPS_DIR"/clip*.mp4 2>/dev/null)
  if [[ "${#pool[@]}" -eq 0 ]]; then
    fail "nenhum clip*.mp4 em $CLIPS_DIR; o portao do B3 nao tem acervo"
    return 1
  fi
  log "acervo: ${#pool[@]} arquivos para $GATE_CLIPS envios"

  # Retrato ANTES: o PVC do rabbitmq sobrevive entre rodadas, entao mensagem morta numa rodada
  # passada apareceria como falha desta. A assercao continua ABSOLUTA, porque o portao diz "DLQ
  # vazia" e residuo tambem e estado errado do sistema; este retrato e o que faz a falha se
  # explicar sozinha em vez de virar misterio no meio de 500 linhas de log.
  log "DLQ antes da fase:"
  for q in "${dlqs[@]}"; do
    d="$(queue_stat "$q" messages)"
    antes+=("$d")
    log "  $q = ${d:-<fila ausente ou instrumento mudo>}"
  done

  local t_fase
  t_fase=$(date +%s)
  for ((i = 0; i < GATE_CLIPS; i++)); do
    f="${pool[$((i % ${#pool[@]}))]}"
    base="$(basename "$f")"
    resp=$(curl -s --max-time 60 -X POST "$API/videos" \
      -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
      --data "{\"filename\":\"$base\",\"contentType\":\"video/mp4\"}")
    vid=$(printf '%s' "$resp" | json_field videoId)
    url=$(printf '%s' "$resp" | json_field uploadUrl)
    if [[ -z "$vid" ]] || [[ -z "$url" ]]; then fail "POST /videos de $base: $resp"; continue; fi
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 300 -X PUT "$url" \
      -H 'Content-Type: video/mp4' --data-binary "@$(host_path "$f")")
    if [[ "$code" != "200" ]]; then fail "PUT de $base devolveu $code"; continue; fi
    enviados+=("$vid")
  done
  log "upload: $(($(date +%s) - t_fase))s para ${#enviados[@]} objetos"

  # Os `complete` vao em RAJADA, depois de todos os uploads, e e isto que faz o portao medir
  # alguma coisa. Medido 2026-12-06: o PUT custa ~4,6 s por clipe (46 s para 10) e a extracao
  # ~2 s (22 s para 10). Publicando dentro do laco de upload, a fila nunca acumula - o worker
  # drena no ritmo em que e alimentado e fica ocioso entre mensagens -, e matar o pod viraria
  # moeda ao ar: metade das vezes ele morreria sem nada em voo, e o portao daria verde sem
  # exercitar reentrega nenhuma. O `complete` e so escrita no banco mais publish, entao os 20
  # entram na fila em poucos segundos e ha backlog garantido durante a drenagem.
  local t_pub
  t_pub=$(date +%s)
  for vid in "${enviados[@]:-}"; do
    [[ -z "$vid" ]] && continue
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 60 \
      -X POST "$API/videos/$vid/complete" -H "Authorization: Bearer $TOKEN")
    if [[ "$code" != "202" ]]; then fail "complete de $vid devolveu $code"; continue; fi
    ids+=("$vid")
  done
  log "complete em rajada: ${#ids[@]} publicados em $(($(date +%s) - t_pub))s"
  if [[ "${#ids[@]}" -ne "$GATE_CLIPS" ]]; then
    fail "so ${#ids[@]} dos $GATE_CLIPS envios chegaram a fila; o portao perdeu base de comparacao"
  fi
  if [[ "${#ids[@]}" -eq 0 ]]; then
    return 1
  fi

  local ids_csv
  ids_csv=$(IFS=,; printf '%s' "${ids[*]}")
  # ESTRITO: so COMPLETED. O count_terminal da fase 6 aceita FAILED tambem, o que serve para
  # cronometrar drenagem e nao serve a um portao que exige os 20 inteiros. E devolve VAZIO, nao
  # zero, quando nao consegue ler: instrumento mudo que responde "0" le como "nada pronto".
  count_status() {
    node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const want=new Set(process.argv[1].split(",").filter(Boolean));const alvo=process.argv[2];console.log(JSON.parse(s).filter(v=>want.has(v.videoId)&&v.status===alvo).length)}catch(e){console.log("")}})' "$ids_csv" "$1"
  }

  log "drenando e matando o worker no meio (teto de 30 min)..."
  local t_gate done_n="" failed_n=""
  t_gate=$(date +%s)
  for ((i = 1; i <= 360; i++)); do
    done_n="$(curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" | count_status COMPLETED)"
    if [[ "$((i % 12))" -eq 1 ]]; then
      log "  t+$(($(date +%s) - t_gate))s: ${done_n:-?}/${#ids[@]} em COMPLETED"
    fi
    if [[ "$done_n" =~ ^[0-9]+$ ]] && [[ "$done_n" -ge "${#ids[@]}" ]]; then break; fi

    # O kill so acontece com mensagem EM VOO: messages_unacknowledged >= 1 e o que prova que o
    # pod morreu no meio de uma extracao, e portanto que a mensagem voltou sem ack para o broker
    # reentregar. Matar com o worker ocioso passaria no portao sem exercitar reentrega alguma.
    if [[ "$killed" -eq 0 ]] && [[ "$done_n" =~ ^[0-9]+$ ]] \
       && [[ "$done_n" -ge "$GATE_KILL_AFTER" ]]; then
      unacked="$(queue_stat video.submitted messages_unacknowledged)"
      if [[ "$unacked" =~ ^[0-9]+$ ]] && [[ "$unacked" -ge 1 ]]; then
        antigo="$(kubectl get pods -n "$NS" -l app=video-processor \
          -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
        [[ -n "$antigo" ]] || fail "nao consegui ler o nome do pod do worker antes do kill"
        log "  $done_n em COMPLETED e $unacked em voo; matando ${antigo:-o worker}"
        # --force --grace-period=0 de proposito: o worker trata SIGTERM fechando o canal e o
        # grace e de 120 s, entao um delete comum o deixaria TERMINAR o clipe e dar ack - isso
        # mede drenagem de rollout, nao reentrega. SIGKILL deixa a mensagem sem ack e obriga o
        # broker a reentrega-la ao pod novo, que e o caminho coberto pelo dedup por messageId.
        if kubectl delete pod -n "$NS" -l app=video-processor \
             --force --grace-period=0 >/dev/null 2>&1; then
          killed=1
        else
          fail "kubectl delete pod do video-processor falhou; o portao nao foi exercitado"
        fi
        # Esperar por NOME de pod novo, e nao `rollout status`: um force delete nao muda a
        # geracao do Deployment, entao o rollout status pode responder "successfully rolled out"
        # contra o status velho, antes de o controlador sequer notar a morte.
        local j
        for ((j = 0; j < 48; j++)); do
          novo="$(kubectl get pods -n "$NS" -l app=video-processor \
            -o jsonpath='{range .items[*]}{.metadata.name} {.status.containerStatuses[*].ready}{"\n"}{end}' 2>/dev/null \
            | awk -v velho="$antigo" '$1 != velho && $2 == "true" { print $1; exit }')"
          [[ -n "$novo" ]] && break
          sleep 5
        done
        if [[ -z "$novo" ]]; then
          fail "nenhum pod novo do video-processor ficou pronto em 240s depois do kill"
        else
          log "  worker novo pronto: $novo"
        fi
      fi
    fi
    sleep 5
  done
  local segundos=$(($(date +%s) - t_gate))
  failed_n="$(curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" | count_status FAILED)"

  echo
  echo "########## PORTAO DO B3: ${done_n:-?}/${#ids[@]} em COMPLETED em ${segundos}s, com o worker morto no meio"
  echo
  if [[ "$killed" -ne 1 ]]; then
    fail "o worker nunca foi morto com mensagem em voo: esta fase virou drenagem comum e NAO mede resiliencia"
  fi
  if [[ ! "$done_n" =~ ^[0-9]+$ ]]; then
    fail "nao consegui ler o estado dos videos ao fim do portao do B3"
  elif [[ "$done_n" -lt "${#ids[@]}" ]]; then
    fail "so $done_n dos ${#ids[@]} chegaram a COMPLETED (${failed_n:-?} em FAILED) em ${segundos}s"
  else
    log "VEREDITO: os ${#ids[@]} chegaram a COMPLETED mesmo com o worker morto no meio"
  fi

  echo "--- estado final dos ${#ids[@]} desta fase ---"
  curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API/videos" \
    | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const want=new Set(process.argv[1].split(",").filter(Boolean));for(const v of JSON.parse(s))if(want.has(v.videoId))console.log([v.status.padEnd(16),String(v.frameCount??"-").padStart(6),v.filename].join(" "))}catch(e){console.log(s)}})' "$ids_csv"

  echo "--- filas ao fim do portao ---"
  kubectl exec -n "$NS" deploy/rabbitmq -- \
    rabbitmqctl -q list_queues name messages_ready messages_unacknowledged messages 2>&1 \
    | tr -d '\r' | sed 's/^/  /'

  log "DLQ ao fim da fase:"
  for i in "${!dlqs[@]}"; do
    q="${dlqs[$i]}"
    d="$(queue_stat "$q" messages)"
    if [[ ! "$d" =~ ^[0-9]+$ ]]; then
      fail "$q: o instrumento nao devolveu numero (fila ausente, ou rabbitmqctl mudo); 'DLQ vazia' NAO foi medido"
    elif [[ "$d" -ne 0 ]]; then
      fail "$q tem $d mensagem(ns) morta(s); antes desta fase tinha ${antes[$i]:-?}"
    else
      log "  $q = 0"
    fi
  done
}
b3_gate

section "7. EXTRA: o rollback do helm sobrevive?"
# Imagem inexistente de proposito: --atomic tem de reverter para a revisao anterior e
# deixar o servico de pe. Se ele deixar o Deployment quebrado, o runbook de demo nao
# pode confiar nessa flag.
REV_ANTES=$("$HELM" list -n "$NS" -f '^notifier$' --no-headers 2>/dev/null | awk '{print $3}')
log "notifier na revisao ${REV_ANTES:-?}; forcando falha com tag inexistente..."
if "$HELM" upgrade notifier "$(host_path "$ROOT/fiapx-services/charts/notifier")" -n "$NS" \
     --set image.tag=nao-existe-de-proposito --atomic --wait --timeout 3m >/dev/null 2>&1; then
  fail "o upgrade com imagem inexistente DEVERIA ter falhado e nao falhou"
else
  log "upgrade falhou como esperado; conferindo o estado depois do rollback"
fi
"$HELM" list -n "$NS" -f '^notifier$'
kubectl get deploy -n "$NS" notifier -o custom-columns='DEPLOY:.metadata.name,IMAGEM:.spec.template.spec.containers[0].image,PRONTO:.status.readyReplicas'
if kubectl rollout status -n "$NS" deploy/notifier --timeout=120s; then
  log "VEREDITO: --atomic reverteu e o notifier ficou de pe"
else
  fail "VEREDITO: --atomic deixou o notifier quebrado"
fi

section "8. ENCERRAR"
stop_port_forwards
log "parando o minikube para devolver memoria ao host..."
minikube stop || fail "minikube stop"
log "memoria host depois: $(host_mem)"

section "RESUMO"
if [[ "$FAILURES" = "0" ]]; then log "TUDO VERDE"; else log "$FAILURES passo(s) falharam - procure 'FALHOU:' neste log"; fi
log "log completo: $LOG"
