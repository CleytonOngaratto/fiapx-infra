# fiapx-infra

Plataforma do **FIAP X — Sistema de Processamento de Vídeos**: as dependências de runtime, o cluster
local e os scripts de criação de recursos. **Observabilidade (Prometheus, Grafana,
kube-state-metrics) ainda NÃO existe aqui** — é B4, e esta linha afirmava o contrário até
2026-12-27.

Este repositório não contém código de aplicação. Os serviços vivem em
[`fiapx-services`](https://github.com/CleytonOngaratto/fiapx-services) e o front em
[`fiapx-web`](https://github.com/CleytonOngaratto/fiapx-web) — a divisão é por *toolchain e ciclo de
vida*: aqui tudo é **aplicado**, não construído.

## Stack de desenvolvimento

`dev/docker-compose.yaml` sobe as dependências que os serviços esperam:

| Serviço | Porta | Para que serve | Limite | Medido ocioso |
|---|---|---|---|---|
| **PostgreSQL** 17 | **`5433`** | estado autoritativo: usuários, vídeos, outbox, inbox | 256 MB | 29 MB |
| **RabbitMQ** 4 + management | `5672` · UI `15672` | fila de processamento, retry e DLQ | 512 MB | 98 MB |
| **Redis** 7 | `6379` | progresso do processamento (efêmero, *best-effort*) — ⚠️ **manifesto escrito, SEM produtor nem consumidor**: `framesDone`/`framesTotal` chegam nulos de propósito (medido 2026-12-27; é onda 3) | 96 MB | 3 MB |
| **S3Mock** | `9090` | object storage compatível com S3: vídeos e zips | 384 MB | 186 MB |
| **Mailpit** | SMTP `1025` · UI `8025` | caixa de entrada local para a notificação de falha | 64 MB | 7 MB |

### Subir

```bash
cd dev
cp .env.example .env     # os padrões servem para desenvolvimento
docker compose up -d
docker compose ps
```

Os buckets `fiapx-videos` e `fiapx-zips` nascem no startup do próprio S3Mock, por
`COM_ADOBE_TESTING_S3MOCK_STORE_INITIAL_BUCKETS`. Não há passo de inicialização.

### Derrubar

```bash
docker compose down            # mantém os volumes
docker compose down -v         # apaga também os dados
```

## Por que S3Mock, e não MinIO

O object storage local mudou duas vezes em 2026-11-26, as duas por evento externo e as duas medidas:

1. **MinIO saiu.** As imagens da comunidade deixaram de ser baixáveis anonimamente — `minio/minio` e
   `minio/mc` devolvem `denied: requested access to the resource is denied` no Docker Hub, o quay.io
   exige autenticação na API de tags, e `bitnami/minio` não existe mais.
2. **LocalStack saiu.** A tag `:latest` (2026.11.0) virou a edição licenciada: sai com **código 55** e
   `License activation failed! No credentials were found` sem um `LOCALSTACK_AUTH_TOKEN`.

Avaliados como disponíveis: S3Mock, SeaweedFS, Garage, Zenko CloudServer. **Garage** era o preferido —
implementação S3 real, leve, com `PutBucketCors` documentado — mas a imagem oficial é *from scratch*,
**sem shell**, o que transforma a inicialização (layout, chave, bucket) numa sequência de `exec` com
sintaxe a descobrir. Ficou **avaliado e diferido**: é a troca natural se o orçamento de memória do
cluster apertar, e trocar custa um endpoint, porque o adapter fala S3 puro.

## Duas configurações que não são detalhe

### CORS: o dev é permissivo, o S3 real não é

O upload do vídeo é um `PUT` assinado feito **pelo navegador, direto no object storage** — os bytes
nunca passam pela JVM. Medido no S3Mock em 2026-11-26:

| Requisição | Resultado |
|---|---|
| `OPTIONS` com `Origin: http://localhost:5173` | **200** · `Access-Control-Allow-Origin: http://localhost:5173` · `Allow-Methods: PUT` |
| `PUT` com `Origin` | **200** · **ETag devolvido** · `Allow-Origin: *` · `Expose-Headers: *` |

⚠️ **E aqui está a lacuna de fidelidade, que é um risco real:** o S3Mock **não implementa
`put-bucket-cors`** (devolve `BucketAlreadyOwnedByYou`, e `get-bucket-cors` volta vazio) e libera
qualquer origem por padrão. **O S3 de verdade nega** sem uma regra de CORS no bucket. Ou seja: o
ambiente local **não é capaz de pegar** um CORS mal configurado. Numa conta real a regra é
explícita, via `aws_s3_bucket_cors_configuration`, com `ExposeHeaders: ["ETag"]` — sem o ETag
exposto o navegador não consegue confirmar o upload. ⚠️ **Corrige o que esta linha dizia desde
2026-11-28** (*"via `aws_s3_bucket_cors_configuration` **no Terraform**"*): o `terraform/` deste
repositório **não gerencia bucket nenhum** — só EKS, node group e ECR —, e o `terraform/README.md`
declara essa escolha de propósito. O CORS do bucket do lab foi aplicado por `aws` na mão.

### S3Mock: os nomes das variáveis são `COM_ADOBE_TESTING_S3MOCK_STORE_*`

E o container **aceita qualquer outro nome em silêncio**. Medido em 2026-11-28: com `root=/data` e,
depois, `ROOT=/data`, as variáveis chegaram ao container (confirmado por `docker inspect`) e foram
ignoradas — o log caía em `configured as "<default temp-dir>"`, os objetos morriam a cada restart e
`initialBuckets` não criava nada. Nenhum erro, em nenhum dos dois casos.

Duas regras que vêm da documentação, não de tentativa:

- **O volume vai em `/s3mockroot`**, não num caminho qualquer: esse diretório é pré-criado na imagem e
  pertence ao usuário não-root `cnb` que o processo usa. Um volume montado noutro lugar nasce do
  `root` e o S3Mock não consegue escrever nele.
- **O root resolvido é sempre logado no startup** — é a forma de conferir que pegou:

```bash
docker compose logs s3 | grep "root folder"
# Using "/s3mockroot" (configured as "/s3mockroot") as root folder. Will retain files on exit: true
```

Se aparecer `<default temp-dir>`, a configuração não pegou e os dados somem no próximo restart.

### PostgreSQL publica em 5433, não em 5432

Esta máquina tem um **PostgreSQL 16 instalado como serviço automático** ocupando a 5432. Se o
container disputasse a mesma porta, o resultado dependeria de quem subisse primeiro — e o pior caso
**não** é o container falhar: é a aplicação conectar no banco errado, com o schema errado, em
silêncio. Publicar em 5433 elimina a disputa sem mexer no serviço da máquina.

```bash
# conferir quem está em cada porta
Get-NetTCPConnection -LocalPort 5432,5433 -State Listen
```

### RabbitMQ: watermark absoluto, e em arquivo

A imagem 4.x **recusa subir** com `RABBITMQ_VM_MEMORY_HIGH_WATERMARK` no ambiente: sai com
`error: deprecated environment variables detected`. O valor vai em `dev/rabbitmq/rabbitmq.conf`.

É absoluto de propósito: o padrão é *0,4 × o limite do container*, o que com 512 MB poria a marca em
~205 MB e ligaria *flow control* nos publishers no meio da demo. Conferir que pegou:

```bash
docker compose exec rabbitmq rabbitmq-diagnostics status | grep -i watermark
# "setting" tem de ser IGUAL a "computed to" — se o computed for ~0,4 do limite, ficou relativo
```

## Memória

A stack inteira, ociosa, mede **~323 MB** — contra ~1,3 GB de teto somado. Teto é para carga, não para
repouso. Em máquinas apertadas o gargalo medido **não** é o Docker: é o que roda no Windows ao lado
dele. Antes de subir o cluster local junto, feche o IDE e o navegador.

## Documentação da arquitetura

A documentação de arquitetura, os ADRs e o mapa de requisitos vivem em
[`fiapx-services`](https://github.com/CleytonOngaratto/fiapx-services), junto do código que eles descrevem.

## EKS — o bônus, escrito e não aplicado

[`terraform/`](terraform/) descreve o cluster EKS, o node group e os repositórios ECR. **Nada ali foi
aplicado**, e essa é a decisão: o control plane do EKS não é EC2, então **não para no fim da sessão**
do lab e cobra ~US$ 2,40/dia contra um orçamento de ~US$ 50.

A CI lê esse diretório em todo PR — `fmt -check`, `init -backend=false` e `validate`. O
`-backend=false` é o que mantém o passo honesto: sem backend não há state nem credencial, então a
validação não tem como criar recurso. O porquê completo está em [`terraform/README.md`](terraform/README.md).

## Scripts de criação do banco e dos outros recursos

O edital pede, nos entregáveis, *"script de criação do banco de dados **ou de outros recursos
utilizados**"*. São **cinco** conjuntos. **Cada um é script, não passo de tela** — não há `psql`,
não há `kubectl` digitado à mão, não há chave gerada a dedo. ⚠️ **Mas o caminho completo até a
demo não é todo automático**, e vale dizer o que falta: **nenhum script de repositório nenhum
constrói as quatro imagens** (o runner só carrega as que já existem no host, e falha se não
existirem), os clipes da demo precisam estar em `clips/` antes, e o runbook abre com um
pré-requisito humano — *fechar o editor* — que nenhuma automação resolve.

| O quê | Onde | Executado por |
|---|---|---|
| **Banco** — 5 migrações versionadas (`V1`–`V5`) | `fiapx-services/video-api/src/main/resources/db/migration/` | **Flyway, na subida do `video-api`** — não há `psql` na mão |
| **Dependências de runtime** — Postgres, RabbitMQ, S3Mock, Mailpit, Redis | [`k8s/`](k8s/) | `kubectl apply`, pelo [`scripts/b1-cluster-run.sh`](scripts/b1-cluster-run.sh) |
| **Cluster local** — minikube, os segredos da plataforma e o par RSA do JWT | [`scripts/`](scripts/) | o mesmo runner, da fase 0 à 3.5. ⚠️ Não cria *namespace*: tudo vai para `default` (`NS="${NS:-default}"`), e nenhum addon do minikube é habilitado |
| **Serviços** — os 4 charts Helm | `fiapx-services/charts/` e `fiapx-web/charts/` | `helm upgrade --install --wait --timeout 10m`, pelo mesmo runner — **sem `--atomic` de propósito na instalação**, porque ele faria rollback e apagaria a evidência de por que falhou; o rollback tem teste próprio na fase 7 |
| **Retenção do storage** — ciclo de vida de `fiapx-videos` e `fiapx-zips` | [`scripts/apply-bucket-lifecycle.sh`](scripts/apply-bucket-lifecycle.sh) | o mesmo runner, dentro da seção *"6. Drenagem do acervo"*, depois do Helm. ⚠️ O S3Mock **aceita e relê** a regra e **não a aplica** — aqui ela é configuração, nunca efeito; só o S3 real anota a expiração |

As migrações **nunca** são editadas depois de aplicadas: correção entra como `V+1`.

## Entrega — roteiros do vídeo

⚠️ **Comece por [`entrega/requisito-para-evidencia.md`](entrega/requisito-para-evidencia.md)**: a tabela
de **requisito do edital → onde mora no código → como se prova**, com o estado de cada um
(**PROVADO** / **PARCIAL** / **IMPLEMENTADO** / **ENTREGUE** / **PREVISTO**) e as cinco ausências declaradas em vez de
escondidas.

[`entrega/`](entrega/) tem os dois roteiros do vídeo de apresentação:
[`roteiro-fala.md`](entrega/roteiro-fala.md), com a narração e a **contagem de palavras medida**
(**867 palavras pelo instrumento declarado, 859 faladas**, contra um portão de ≤ 950), e
[`roteiro-tela.md`](entrega/roteiro-tela.md), com o que **aparece**
em cada tomada, o custo de memória por cena e a escada de recuo se o gravador começar a perder quadro.
