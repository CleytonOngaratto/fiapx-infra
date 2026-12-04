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

# `create ... --dry-run=client -o yaml | apply -f -` em vez de `create` direto: `create`
# falha com AlreadyExists na segunda execução, e o script precisa ser reexecutável.
kubectl create secret generic "${SECRET_NAME}" \
  --namespace "${NAMESPACE}" \
  --from-literal=postgres-db="${POSTGRES_DB}" \
  --from-literal=postgres-user="${POSTGRES_USER}" \
  --from-literal=postgres-password="${POSTGRES_PASSWORD}" \
  --from-literal=rabbitmq-user="${RABBITMQ_USER}" \
  --from-literal=rabbitmq-password="${RABBITMQ_PASSWORD}" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secret ${SECRET_NAME} pronto no namespace ${NAMESPACE}."
