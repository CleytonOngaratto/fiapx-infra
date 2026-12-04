#!/usr/bin/env bash
set -euo pipefail

# O Secret não está em manifesto versionado de propósito: senha em git é senha vazada, e
# `kind: Secret` só esconde atrás de base64, que não é cifra. Este script é o passo de
# criação do recurso, e os valores vêm do ambiente.

NAMESPACE="${NAMESPACE:-default}"
SECRET_NAME="${SECRET_NAME:-fiapx-platform}"

POSTGRES_DB="${POSTGRES_DB:-fiapx}"
POSTGRES_USER="${POSTGRES_USER:-fiapx}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-fiapx}"
RABBITMQ_USER="${RABBITMQ_USER:-fiapx}"
RABBITMQ_PASSWORD="${RABBITMQ_PASSWORD:-fiapx}"

if [ "${POSTGRES_PASSWORD}" = "fiapx" ] || [ "${RABBITMQ_PASSWORD}" = "fiapx" ]; then
  echo "AVISO: senha padrão em uso. Vale para o cluster local; para qualquer outro," >&2
  echo "       exporte POSTGRES_PASSWORD e RABBITMQ_PASSWORD antes de rodar." >&2
fi

# Valores em arquivo, nunca em `--from-literal`: argumento de comando aparece na lista de
# processos da máquina e qualquer usuário local lê. O diretório nasce com 0700 e é removido
# mesmo se o script falhar no meio.
workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT
chmod 700 "${workdir}"

printf '%s' "${POSTGRES_DB}"       > "${workdir}/postgres-db"
printf '%s' "${POSTGRES_USER}"     > "${workdir}/postgres-user"
printf '%s' "${POSTGRES_PASSWORD}" > "${workdir}/postgres-password"
printf '%s' "${RABBITMQ_USER}"     > "${workdir}/rabbitmq-user"
printf '%s' "${RABBITMQ_PASSWORD}" > "${workdir}/rabbitmq-password"

# Sob Git Bash no Windows o `kubectl` é binário nativo e NÃO resolve o `/tmp/...` que o
# `mktemp` devolve: falha com "The system cannot find the path specified". `cygpath -w`
# traduz; em Linux a função é identidade e nada muda.
host_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# `create --dry-run=client -o yaml | apply -f -` em vez de `create` direto: `create` falha
# com AlreadyExists na segunda execução, e o script precisa ser reexecutável.
kubectl create secret generic "${SECRET_NAME}" \
  --namespace "${NAMESPACE}" \
  --from-file="postgres-db=$(host_path "${workdir}/postgres-db")" \
  --from-file="postgres-user=$(host_path "${workdir}/postgres-user")" \
  --from-file="postgres-password=$(host_path "${workdir}/postgres-password")" \
  --from-file="rabbitmq-user=$(host_path "${workdir}/rabbitmq-user")" \
  --from-file="rabbitmq-password=$(host_path "${workdir}/rabbitmq-password")" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secret ${SECRET_NAME} pronto no namespace ${NAMESPACE}."
