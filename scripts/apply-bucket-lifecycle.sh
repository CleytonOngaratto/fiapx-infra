#!/usr/bin/env bash
set -euo pipefail

# Retencao dos objetos: fonte em 7 dias, zip em 30. Vale ler o que isto PROVA e o que nao
# prova. Medido em 2026-12-04: o S3Mock aceita a regra e a devolve intacta no `get`, e NAO a
# aplica — o objeto nao ganha x-amz-expiration. Aqui, portanto, retencao e configuracao
# demonstravel, nunca efeito; o 410 Gone do download se prova por estado forcado.
# No S3 real (medido 2026-12-05) o PUT e o HEAD trazem o header Expiration nomeando a regra, e
# `Days: 7` nao e 168 h: a AWS arredonda para a meia-noite UTC seguinte. Quem manda e o header.

export MSYS_NO_PATHCONV=1

ENDPOINT_URL="${ENDPOINT_URL:-http://127.0.0.1:9090}"
VIDEOS_BUCKET="${VIDEOS_BUCKET:-fiapx-videos}"
ZIPS_BUCKET="${ZIPS_BUCKET:-fiapx-zips}"
VIDEOS_DAYS="${VIDEOS_DAYS:-7}"
ZIPS_DAYS="${ZIPS_DAYS:-30}"

aws_bin="${AWS_BIN:-}"
if [[ -z "${aws_bin}" ]]; then
  if command -v aws >/dev/null 2>&1; then
    aws_bin="aws"
  else
    aws_bin="/c/Program Files/Amazon/AWSCLIV2/aws"
  fi
fi
if [[ "${aws_bin}" != "aws" ]] && [[ ! -x "${aws_bin}" ]]; then
  echo "ERRO: aws CLI nao encontrado. Exporte AWS_BIN com o caminho do binario." >&2
  exit 1
fi

# Credencial de brincadeira SO quando o alvo e o mock local: o S3Mock nao valida assinatura,
# mas o proprio CLI se recusa a assinar sem credencial alguma. Contra S3 real quem manda e o
# ~/.aws/credentials, e sobrescrever aqui quebraria a sessao do lab.
if [[ "${ENDPOINT_URL}" == *127.0.0.1* ]] || [[ "${ENDPOINT_URL}" == *localhost* ]]; then
  export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}"
  export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}"
fi
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT
chmod 700 "${workdir}"

host_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

write_rule() {
  local file="$1" rule_id="$2" prefix="$3" days="$4"
  cat > "${file}" <<JSON
{
  "Rules": [
    {
      "ID": "${rule_id}",
      "Status": "Enabled",
      "Filter": { "Prefix": "${prefix}" },
      "Expiration": { "Days": ${days} }
    }
  ]
}
JSON
}

apply_rule() {
  local bucket="$1" file="$2"
  "${aws_bin}" --endpoint-url "${ENDPOINT_URL}" s3api put-bucket-lifecycle-configuration \
    --bucket "${bucket}" \
    --lifecycle-configuration "file://$(host_path "${file}")"

  echo "--- ${bucket}: regra relida do servidor ---"
  "${aws_bin}" --endpoint-url "${ENDPOINT_URL}" s3api get-bucket-lifecycle-configuration \
    --bucket "${bucket}"
}

write_rule "${workdir}/videos.json" "expire-videos" "videos/" "${VIDEOS_DAYS}"
write_rule "${workdir}/zips.json" "expire-zips" "zips/" "${ZIPS_DAYS}"

apply_rule "${VIDEOS_BUCKET}" "${workdir}/videos.json"
apply_rule "${ZIPS_BUCKET}" "${workdir}/zips.json"

echo "Ciclo de vida aplicado: ${VIDEOS_BUCKET} em ${VIDEOS_DAYS} dias, ${ZIPS_BUCKET} em ${ZIPS_DAYS}."
