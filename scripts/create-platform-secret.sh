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

# `create --dry-run=client -o yaml | apply -f -` em vez de `create` direto: `create` falha
# com AlreadyExists na segunda execução, e o script precisa ser reexecutável.
kubectl create secret generic "${SECRET_NAME}" \
  --namespace "${NAMESPACE}" \
  --from-file="${workdir}/postgres-db" \
  --from-file="${workdir}/postgres-user" \
  --from-file="${workdir}/postgres-password" \
  --from-file="${workdir}/rabbitmq-user" \
  --from-file="${workdir}/rabbitmq-password" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secret ${SECRET_NAME} pronto no namespace ${NAMESPACE}."
