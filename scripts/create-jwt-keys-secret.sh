#!/usr/bin/env bash
set -euo pipefail

# O par RSA que assina e verifica o JWT do video-api. Nao esta em manifesto versionado, e nao
# e templatado pelo chart: `kind: Secret` so esconde atras de base64, que nao e cifra, e o
# secret.yaml do chart nasce de values.yaml, isto e, de dentro do git. Este script cria o
# recurso; o deployment apenas o referencia.
#
# As chaves sao DURAVEIS em .secrets/, fora de todo repositorio, e nascem aqui se faltarem,
# para que um clone novo funcione sem passo manual. Rotacao e nao-objetivo declarado.

NAMESPACE="${NAMESPACE:-default}"
SECRET_NAME="${SECRET_NAME:-video-api-jwt}"

# O runner define `kubectl` como FUNCAO bash apontando para o binario casado com o cluster, e
# chama este script com `bash`, que nao herda funcao nenhuma. Sem honrar KUBECTL_BIN aqui, o
# que vence e o kubectl do Docker Desktop, tres minors atras do cluster.
KUBECTL="${KUBECTL_BIN:-kubectl}"

repo_parent="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SECRETS_DIR="${SECRETS_DIR:-${repo_parent}/.secrets}"

private_key="${SECRETS_DIR}/privateKey.pem"
public_key="${SECRETS_DIR}/publicKey.pem"

mkdir -p "${SECRETS_DIR}"
chmod 700 "${SECRETS_DIR}"

if [[ ! -f "${private_key}" ]]; then
  echo "gerando par RSA 2048 novo em ${SECRETS_DIR}"
  # genpkey, e nao genrsa: o SmallRye JWT quer PKCS#8 ("BEGIN PRIVATE KEY"), que e o que o
  # genpkey emite em qualquer versao do openssl.
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "${private_key}" 2>/dev/null
  chmod 600 "${private_key}"
fi

if [[ ! -f "${public_key}" ]]; then
  openssl pkey -in "${private_key}" -pubout -out "${public_key}" 2>/dev/null
fi

if ! head -1 "${private_key}" | grep -q 'BEGIN PRIVATE KEY'; then
  echo "ERRO: ${private_key} nao esta em PKCS#8; o SmallRye JWT nao o le." >&2
  echo "      Converta com: openssl pkcs8 -topk8 -nocrypt -in ${private_key}" >&2
  exit 1
fi

# Sob Git Bash no Windows o `kubectl` e binario nativo e NAO resolve o caminho estilo
# /c/Users/... que o bash devolve. `cygpath -w` traduz; em Linux a funcao e identidade.
host_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# `create --dry-run=client -o yaml | apply -f -` porque `create` direto falha com AlreadyExists
# na segunda execucao, e o script precisa ser reexecutavel.
"${KUBECTL}" create secret generic "${SECRET_NAME}" \
  --namespace "${NAMESPACE}" \
  --from-file="privateKey.pem=$(host_path "${private_key}")" \
  --from-file="publicKey.pem=$(host_path "${public_key}")" \
  --dry-run=client -o yaml | "${KUBECTL}" apply -f -

echo "Secret ${SECRET_NAME} pronto no namespace ${NAMESPACE}."
echo "  chave publica: $(openssl pkey -in "${public_key}" -pubin -noout -text 2>/dev/null | head -1)"
