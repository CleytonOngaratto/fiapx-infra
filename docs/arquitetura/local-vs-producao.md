# Local vs. produção — o que muda, por que muda, e onde está provado

O ambiente oficial desta entrega é um **Kubernetes local** (minikube, 4608 Mi, 4 CPUs) rodando num
notebook. Este documento existe porque essa é a escolha mais fácil de atacar, e a defesa honesta não é
fingir que local e produção são a mesma coisa — é **dizer exatamente onde diferem, por que a diferença
é aceitável aqui, e o que mudaria numa conta AWS real**.

Cada linha aponta para o arquivo que a prova. Onde a diferença foi **medida**, a medição está citada;
onde é projeto e ainda não existe, está escrito **(previsto)** — não há linha que finja estar pronta.

Convenção das colunas: `Tema | No ambiente local | Por que aqui | Numa conta AWS real | Onde está`.

---

## 1. Armazenamento de objetos — a diferença que mais importa

| Tema | No ambiente local | Por que aqui | Numa conta AWS real | Onde está |
|---|---|---|---|---|
| Servidor S3 | **Adobe S3Mock** na porta 9090 | MinIO e LocalStack saíram do alcance anônimo em 2026 (MinIO fechou Docker Hub e quay.io; LocalStack `:latest` virou edição licenciada e sai com código 55 sem token). S3Mock é o que resta que sobe sem credencial | S3 | `dev/docker-compose.yaml`, `k8s/s3mock.yaml` |
| Persistência do mock | volume em **`/s3mockroot`**, variáveis `COM_ADOBE_TESTING_S3MOCK_STORE_*` | o S3Mock **ignora em silêncio** qualquer outro nome de variável e cai num diretório temporário; o caminho tem de ser esse porque é pré-criado e pertence ao usuário não-root `cnb` | não se aplica | `k8s/s3mock.yaml` (comentário no manifesto) |
| **Validação de assinatura** | **NÃO existe** | o S3Mock aceita qualquer assinatura | **valida**: `Content-Type` diferente do assinado → `403 SignatureDoesNotMatch` — **medido 2026-12-03** | `PROGRESS-FASE5.md`, spike 6 |
| **Expiração da URL** | **NÃO existe** | idem | **valida**: URL de 60 s usada 125 s depois → `403 AccessDenied` *"Request has expired"*, com `<Expires>` e `<ServerTime>` no corpo — **medido 2026-12-03** | idem |
| **CORS do bucket** | **o preflight responde refletindo QUALQUER origem**; `put-bucket-cors` não existe, então não há o que configurar | o mock é curinga: aceita tudo, logo **origem errada passa verde aqui** — **medido 2026-12-04**, detalhe no §5 | **aplicado e discriminante**: preflight de `localhost:8090` → `200`; de `evil.example` → **`403`** — **medido 2026-12-03** | idem, e §5 |
| **Retenção / ciclo de vida** | `put-bucket-lifecycle-configuration` **é aceito e relido** com a regra intacta; mas o objeto **não** ganha `x-amz-expiration` e nada expira de fato — **medido 2026-12-04** | o mock guarda a configuração e não a aplica: dá para provar que a política *está lá*, não que ela *funciona* | **aplica, e anota em DOIS lugares — medido 2026-12-05 no lab**: com regra `Days: 7` em `videos/`, tanto a resposta do `PUT` quanto o `HEAD` trazem `Expiration: expiry-date="Mon, 14 Dec 2026 00:00:00 GMT", rule-id="expire-videos"`, imediatamente e nomeando a regra. ⚠️ **`Days: 7` não é 168 h**: a AWS arredonda para a **meia-noite UTC** seguinte, então `criado + 7 dias` calculado por nós erra em até 24 h | §8.3 do PLAN |
| Endpoint e estilo de caminho | `path-style`, endpoint explícito | o mock não resolve DNS virtual-host | virtual-host, endpoint padrão da região | `video-api/src/main/resources/application.properties`, perfil `%s3real` |

**É aqui que mora o ponto mais importante deste documento.** As três linhas marcadas acima são
exatamente aquilo que o ambiente local **não consegue pegar** — um bug nelas passaria verde em toda a
suíte e só apareceria em produção. Por isso elas não ficaram como hipótese: o **spike 6** levou o
**mesmo adapter**, trocando só o perfil Quarkus, contra o S3 de verdade, e **fechou com o clique de um
navegador real** (Chrome 158) em 2026-12-04:

```
POST /videos         OK   host da URL assinada: fiapx-spike6-590184000494.s3.us-east-1.amazonaws.com
PUT na URL assinada  OK   HTTP 200 · ETag "793c5a9c2df78b1a880a8b3c84a7795b" · bytes 1934296
POST /complete       OK   "status": "RECEIVED"
Console do DevTools: No issues
```

Nenhuma linha de código mudou entre os dois ambientes — só `-Dquarkus.profile=s3real`. **Essa é a
tese deste documento se provando**, e é o argumento mais forte que temos de que o local não está
escondendo nada no caminho principal.

---

## 2. Credenciais e identidade

| Tema | No ambiente local | Por que aqui | Numa conta AWS real | Onde está |
|---|---|---|---|---|
| Credencial do S3 | chave estática `test/test` em Secret | o mock não confere nada | **IRSA** — o pod assume uma role, sem chave guardada | `charts/video-api/templates/secret.yaml` |
| **O que o lab permitiu** | — | — | **IRSA é impossível no Learner Lab**: `list-open-id-connect-providers` → `[]`, e o edital diz *"You cannot create roles, except service-linked"*. O caminho do EKS cai **na mesma forma de credencial do local** | `PLAN-FASE5.md` §5.9 |
| Validade da credencial | não expira | — | no lab é **temporária**: morre com a sessão. Medido 2026-12-04: na sessão nova o `PUT` cai em **`403 InvalidAccessKeyId` com o perfil aparentemente certo**, e só volta depois de **reiniciar** a aplicação — o `DefaultCredentialsProvider` lê o `~/.aws/credentials` na partida e guarda | `PLAN-FASE5.md` §5.9 |
| Segredos no repositório | **nenhum** — Secret criado por script, a partir do ambiente | senha em git é senha vazada; `kind: Secret` é base64, não cifra | Secrets Manager ou Parameter Store, com rotação | `scripts/create-platform-secret.sh` |
| Identidade do dono do vídeo | **`sub` de um JWT RS256** emitido pelo próprio `video-api` | o RF3 pede login e o `X-Owner-Id` do B1 era forjável por qualquer cliente — a BOLA que a banca da Fase 4 citou | um **IdP gerenciado** emite; a API só verifica por JWKS e não guarda chave privada | `ADR-001`, `ADR-002` no `fiapx-services` |
| Chave de assinatura | par RSA 2048 **durável em `.secrets/`**, fora de todo repositório, montado como volume em `/deployments/secrets` com `defaultMode: 0440` | PEM em env aparece em `kubectl describe`; `Secret` templatado pelo chart poria a chave privada no Git | Secrets Manager ou Vault, montado por CSI driver, **com rotação automática** | `scripts/create-jwt-keys-secret.sh` |
| Rotação de chave | **não existe** — não-objetivo declarado | uma chave, nenhum período de aceitação dupla; trocar exige reiniciar o deployment | `kid` no cabeçalho e duas chaves válidas durante a troca; JWKS entrega isso de graça | `ADR-002` |
| TTL do token | **3600 s, explícito** | o default do SmallRye é **300 s**, medido no bytecode de `smallrye-jwt-build:4.6.4`, e atravessa no meio de uma tomada da demo: o 401 leria como "o app quebrou" | TTL curto (5–15 min) com *refresh token* | `video-api/src/main/resources/application.properties` |
| Expiração e relógio | o `exp` é conferido **com tolerância de `mp.jwt.verify.clock.skew`, 60 s por default** | medir 401 por expiração com margem menor que esse skew dá verde mentindo — o teste usa 3600 s de folga | igual; e o skew passa a importar de verdade quando emissor e verificador são máquinas diferentes | `TestTokens.expiredBearerFor` |
| Senha do usuário | **bcrypt** (`BcryptUtil` do Elytron), hash na tabela `app_user`, nunca a senha | o 401 de senha errada e o de usuário inexistente têm a **mesma** mensagem, de propósito: distinguir entrega enumeração de usuários | igual, com custo de bcrypt ajustado ao hardware e política de senha no IdP | `identity/adapter/gateway/BcryptPasswordHasher.java` |
| E-mail do destinatário | **vem no próprio evento**, o JWT carrega o claim `email`, a API o copia para o campo `recipientEmail` do evento, e ele atravessa os três serviços | era dívida nomeada aqui até 2026-12-16: o `notifier` sintetizava `ownerId@dominio` e o `app_user` guardava um e-mail real que ninguém lia. **Fechou no PR #9** (`36af00b`). O endereço derivado **sobrevive como fallback declarado**, porque a fila é persistida e uma mensagem publicada antes do claim ainda chega sem o campo — perder a notificação do RF5 por isso seria pior | igual, ou um serviço de perfil — nunca o banco de outro serviço | `SmallRyeTokenIssuer.java:22` · `NotifyFailureInteractor.recipientOf` |

**Trade-off declarado, não escondido:** usar chave estática para o S3 é o que o lab permite, **não é o
certo**. Em conta real isso vira IRSA. Curiosamente o `local-vs-producao` fica *mais* parecido por um
motivo ruim — a limitação do lab, não uma decisão de arquitetura. Dizer isso é mais honesto do que
exibir a semelhança como virtude.

Vale o contraste com a CI, onde o caminho certo **está escolhido e ligado na organização**: o
`secretless analysis` (OIDC), com token efêmero de 30 min por run e **nada guardado em repo algum**.
Mesma ideia — credencial curta e federada em vez de chave estática — disponível ali e negada aqui.
⚠️ **Mas ainda NÃO é exercido: não existe passo de análise estática em workflow nenhum dos três
repos** (medido 2026-12-27 — só dois comentários dizendo *"quando ele entrar"*). Até o B5 isto é
configuração provada da organização, **não** credencial em uso na CI. A frase anterior dizia
*"onde o caminho certo **foi** tomado"*, no passado, e isso afirmava mais do que há.

---

## 3. Plataforma de dados e mensageria

| Tema | No ambiente local | Por que aqui | Numa conta AWS real | Onde está |
|---|---|---|---|---|
| Banco | PostgreSQL 17 em container, 1 réplica, PVC `ReadWriteOnce` | cabe no orçamento de memória; o dado é recriável | **RDS Multi-AZ**, backup automático, read replica | `k8s/postgres.yaml` |
| Porta do banco no host | **5433**, não 5432 | esta máquina tem um PostgreSQL 16 local como serviço automático na 5432. O modo de falha ruim não é o container não subir — é a aplicação **conectar no banco errado em silêncio** | irrelevante | `dev/docker-compose.yaml` (comentário) |
| Estratégia de rollout do banco | `Recreate` | o PVC é `ReadWriteOnce`: com `RollingUpdate` o pod novo fica `Pending` esperando o volume que o antigo ainda segura | gerenciado pelo RDS | `k8s/postgres.yaml` |
| Fila | RabbitMQ 4 em container | — | **Amazon MQ** ou RabbitMQ gerenciado; o protocolo não muda | `k8s/rabbitmq.yaml` |
| Limite de memória da fila | watermark **absoluto** (`400MiB`) em `rabbitmq.conf` | o padrão é `0,4 × limite do container` — num limite de 512 Mi a marca cairia em ~205 Mi e ligaria **flow control nos publishers no meio da demo**. E a imagem 4.x **recusa subir** com `RABBITMQ_VM_MEMORY_HIGH_WATERMARK` no ambiente (`deprecated environment variables detected`, exit 1) | dimensionado pela instância | `k8s/rabbitmq.yaml` (ConfigMap) |
| Cache | Redis em container, **sem persistência** (`--save ""`) | o único dado é progresso de processamento, efêmero e com TTL; o status no Postgres é o autoritativo | **ElastiCache** | `k8s/redis.yaml` |
| E-mail | **Mailpit** (captura, não entrega) | ninguém quer e-mail real saindo de uma demo | **SES**, com domínio verificado e tratamento de bounce | `k8s/mailpit.yaml`, `notifier/src/main/resources/application.properties` |

**Um banco, um dono.** Só a `video-api` tem datasource; `video-processor` e `notifier` **não têm
banco nenhum** e só conversam por mensagem. A regra *"nenhum serviço acessa o banco de outro"* não
depende de disciplina aqui — ela é estrutural.

---

## 4. Cluster, entrega e escala

| Tema | No ambiente local | Por que aqui | Numa conta AWS real | Onde está |
|---|---|---|---|---|
| Cluster | minikube, 1 nó, 4608 Mi / 4 CPUs | é o ambiente oficial da entrega (G2); EKS é bônus descartável | **EKS** com node group gerenciado e múltiplas AZs | `PLAN-FASE5.md` §7.4 |
| Volumes | storage class padrão do minikube (disco do nó) | — | **EBS gp3** via CSI, com snapshot | `k8s/*.yaml` |
| Registro de imagens | GHCR | grátis e **não depende de sessão do lab** | **ECR** | `PLAN-FASE5.md` §9.1 |
| Escala do worker | **KEDA** pela profundidade da fila **(previsto — B4)** | a métrica certa para trabalho assíncrono é o backlog, não a CPU do worker. **O portão do B3 passou sem KEDA**, com `replicaCount: 1`: a escala é do B4, não deste bloco | KEDA também, ou HPA com métrica externa | `charts/video-processor/` |
| HPA de memória | **não existe, em nenhum serviço** | a catraca do scale-down trava o worker escalado: memória não cai quando o trabalho acaba, e o pod nunca volta | mesma regra | `charts/video-api/templates/hpa.yaml` |
| KEDA + HPA manual | **não convivem** no mesmo Deployment | por isso o chart do `video-processor` **deliberadamente não tem `hpa.yaml`** | mesma regra | `charts/video-processor/` |
| Validação de manifesto na CI | **kubeconform** v0.8.0 | `kubectl apply --dry-run=client` **não valida sem cluster** — ele ainda contacta o API server para resolver os kinds | igual | `.github/workflows/ci.yml` |
| TLS / entrada | `NodePort` + `/etc/hosts` **(previsto)** | certificado de verdade exige DNS que o notebook não tem | **ALB Ingress + ACM**, DNS no Route 53 | `charts/fiapx-web/` |
| **O `apply` do EKS** | **não acontece** — decisão do dono em 2026-12-10 (G23) | todas as medições do lab cortam para o mesmo lado: control plane que **não é EC2 e por isso nunca para** · credencial que morre com a sessão · **IRSA impossível**, então o EKS usaria a mesma chave estática do local · orçamento só legível na UI. O `apply` compraria um *screenshot* ao preço de **perder o lab** | lá o `apply` é ordinário: control plane é custo operacional, não risco de desativação | **`ADR-004`** no `fiapx-services` · `terraform/` |

---

## 5. CORS — quantas superfícies, e onde

Esta seção tem nome próprio porque é onde se erra, e o erro **não aparece no log do servidor**.

**Quantas superfícies existem depende de onde a SPA é servida**, e isso mudou em 2026-12-04, quando o
nginx da SPA passou a repassar `/api` para o Service da API:

| Ambiente | Origem da SPA | Origem da API | Superfícies de CORS |
|---|---|---|---|
| **Cluster (o ambiente oficial)** | `http://<ip-do-nó>:30080` | **a mesma** — proxy do nginx | **só a do bucket** |
| Dev local (`npm run dev`) | `http://localhost:5173` | `http://localhost:8080` | **as duas** |

| Superfície | Quem libera | O que quebra se faltar | Onde está |
|---|---|---|---|
| **(1) Da API** — *só no dev local* | `quarkus.http.cors.*` na `video-api` | no dev a SPA roda noutra origem, e sem isso o `POST /videos` morre em `Failed to fetch` | `video-api/.../application.properties`; origens em `charts/video-api/values.yaml` |
| **(2) Do bucket** — *sempre* | `put-bucket-cors` no S3 | o `PUT` assinado do navegador morre, e **o erro só aparece no console do navegador** | aplicado pelo `aws` CLI no spike 6 e **conferido** pelo `get-bucket-cors` do `.handoff/SPIKE6-RUNBOOK.md`; ⚠️ **script nenhum do repo aplica CORS** — medido 2026-12-27, `put-bucket-cors` só aparece em prosa |

A superfície (2) **não tem como desaparecer**: o `PUT` assinado vai do navegador **direto ao storage**,
que é precisamente o ponto do claim check (G5). Passar o upload por proxy mataria a arquitetura.

### O que o S3Mock faz com CORS — medido em 2026-12-04

Isto **corrige** o que esta seção afirmava antes. O S3Mock não implementa `put-bucket-cors`, logo não
há nada para *configurar* — mas ele **responde o preflight**, refletindo qualquer origem:

```
OPTIONS /fiapx-videos/probe.mp4   Origin: http://192.168.49.2:30080
  → 200 · Access-Control-Allow-Origin: http://192.168.49.2:30080
         Access-Control-Allow-Methods: PUT · Access-Control-Allow-Headers: content-type

PUT     /fiapx-videos/probe.mp4   Origin: http://192.168.49.2:30080
  → 200 · Access-Control-Allow-Origin: * · Access-Control-Expose-Headers: *
```

Então o upload do navegador **funciona** no ambiente local. Não é que a superfície (2) não exista
aqui — é que ela é um **curinga que aceita tudo**. A consequência prática é a mesma de antes por um
caminho diferente: **origem errada passa verde localmente**, e só o S3 real reprova (`403` para
origem não liberada, medido 2026-11-30).

Detalhe que custa caro quando esquecido: o `ExposeHeaders: ETag` no bucket. Sem ele o `PUT` funciona,
mas o JavaScript lê `null` no ETag — o upload "deu certo" e a aplicação não consegue confirmar.
Medido no spike 6: o ETag que o navegador leu é **idêntico** ao que o `head-object` devolve. No
S3Mock isso vem de graça pelo `Expose-Headers: *` acima; no S3 real é configuração explícita.

---

## 6. Relógio — a diferença que ninguém lembra de listar

| Tema | No ambiente local | Por que importa | Numa conta AWS real | Onde está |
|---|---|---|---|---|
| Skew do relógio | **~6 s adiantado** em relação ao S3, medido 2026-12-04 por dois caminhos concordantes | **quem assina a URL define o `X-Amz-Date`**: relógio adiantado entrega URL que vive **mais** do que o pedido; relógio atrasado além do TTL entrega URL **já nascida expirada**, que na demo lê como "upload quebrado" | nós de produção sincronizam por NTP; o skew tende a zero | `PROGRESS-FASE5.md`, spike 6 |
| Mitigação | `fiapx.s3.upload-ttl-seconds=900` | 15 min absorvem ~6 s de skew com folga grande | mesmo valor serve | `video-api/.../application.properties` |

Instrumento que vale guardar: o **corpo do `403`** do S3 traz `<Expires>` e `<ServerTime>`. É a forma
mais limpa de medir skew contra a AWS — vem do próprio serviço, sem round-trip de uma chamada extra.

E a armadilha de medição, registrada porque me custou uma conclusão errada: **não se mede expiração
com margem menor que o skew.** Um teste de TTL 5 s com 8 s de espera me fez escrever *"o S3 não valida
expiração"* — falso. Refeito com margem grande, o `403` apareceu certinho.

---

## 7. O que este documento não promete

- **Não há teste de carga real.** Os números de memória e de tempo do ffmpeg saem dos spikes 3 e 4, num
  notebook, com o gravador de tela disputando CPU. Servem para dimensionar a demo, **não** para
  prometer throughput de produção.
- **Não há alta disponibilidade do banco nem da fila.** Uma réplica de cada. Em produção isso é
  Multi-AZ; aqui é uma escolha consciente de orçamento de memória, não um descuido.
- **O EKS é bônus descartável**, **não é o ambiente avaliado**, e o **`apply` não acontece** (G23,
  2026-12-10): o bônus é Terraform lido, o `ADR-004` e esta linha. As travas da G20 — ler o orçamento
  na UI antes de aplicar, `apply` e `destroy` na mesma sessão, nada de EKS na janela das festas —
  **continuam escritas para o caso de a decisão ser revista**, não porque haja ocasião de exercê-las.
  ⚠️ **Corrige o que esta linha dizia em 2026-12-22** (*"o Terraform ainda não foi escrito"*): ele
  **foi escrito em 2026-12-24** e está em `terraform/`, com `fmt`, `init -backend=false` e `validate`
  medidos e **lidos pela CI em todo PR**. Escrito continua não sendo aplicado.
- **Linhas marcadas `(previsto)` não existem ainda.** Estão no plano com bloco e data; não são
  implementação disfarçada de documentação.
