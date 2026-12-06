# Runbook — subir o cluster local e medir

Sobe minikube, plataforma e os três serviços, e colhe as medições do bloco B1: memória por pod,
tempo de drenagem do acervo e comportamento do rollback do Helm. Tudo num comando, sem ninguém
olhando, com log em arquivo.

## Pré-requisito que não é opcional: feche o editor

**O host pagina com o VS Code aberto, e nenhuma métrica do Kubernetes vê isso.** Medido em
2026-12-04, com o editor aberto (1 091 MB em 14 processos) e o cluster de pé:

| Sintoma | Medição |
|---|---|
| Memória física livre | **328 MB** de 7 975 MB |
| `kubectl` | caiu **duas vezes** em `net/http: TLS handshake timeout` |
| S3Mock | `initialization completed in 320706 ms` |
| O nó | `MemoryPressure False`, alocado 3 122 Mi/4 608 Mi — **mentindo junto** |

O mesmo S3Mock, standalone e com o host folgado, sobe em **2 927 ms**. Fator ~110×.

E o modo de falha é traiçoeiro: **o pod fica `Ready 1/1` e não responde HTTP.** O readiness é
`tcpSocket`, e o socket abre com a aplicação travada. Por isso a fase 3 do script faz uma requisição
HTTP de verdade por dentro do pod em vez de confiar no `Ready`.

## Rodar

Num terminal **fora do VS Code** (Windows Terminal, PowerShell):

```
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\cleyt\.fiapx-b1.ps1"
```

O launcher vive **fora do projeto e num caminho sem acento**, de propósito: o console desta máquina
roda em codepage 850, e um caminho com `Entregáveis` colado num terminal pode não resolver — o
PowerShell então sai **sem gravar nada**, o que se lê como "rodei e não aconteceu". Ele também grava
o próprio log em `C:\Users\cleyt\.fiapx-b1.log` **antes** de procurar o projeto, para que esse
modo de falha deixe rastro. E o comando acima é literal nos dois shells: `%USERPROFILE%` só expande
no `cmd.exe` e `$env:USERPROFILE` só no PowerShell, então nenhum dos dois serve para os dois.

A fonte da verdade é **`scripts/fiapx-b1-launcher.ps1`**, neste repositório. Para instalar ou
atualizar a cópia que roda:

```
copy fiapx-infra\scripts\fiapx-b1-launcher.ps1 %USERPROFILE%\.fiapx-b1.ps1
```

Três armadilhas medidas estão embutidas nele, e é por isso que ele não é trivial:

| Armadilha | Sintoma | O que ele faz |
|---|---|---|
| Console fecha e mata o processo (`CTRL_CLOSE_EVENT`) | parou em "aguardando" e nunca mais seguiu | **se relança destacado** e devolve o prompt na hora |
| Sem saída nenhuma, parece travado | o operador fecha a janela e mata a rodada | **batimento no log a cada 60 s** |
| Sobra 1 `Code.exe` sem janela que nunca morre | esperar `processos == 0` espera para sempre | condição é **`MainWindowHandle` == 0**, isto é, zero janelas |

Ele também guarda o próprio pid em `%USERPROFILE%\.fiapx-b1.pid` e se recusa a subir um segundo
launcher enquanto o primeiro estiver vivo.

Ele espera o VS Code fechar (limite 40 min; se não fechar, **aborta sem subir o cluster**), dá 30 s
para a memória assentar e chama o script. Se preferir sem espera, feche o editor e chame direto:

```bash
cd fiapx-infra/scripts && ./b1-cluster-run.sh
```

Variáveis que valem ajustar: `DRAIN_CLIPS` (padrão 10), `SPA_PORT` (8081), `S3_PORT` (9090),
`DOCKER_WAIT` (360 s de espera pelo engine),
`DRAIN_CLIPS=0` para pular a drenagem, e `LOAD_IMAGES` — a lista de imagens a recarregar no nó
(padrão `fiapx/web:dev`; `LOAD_IMAGES=""` pula).

**Por que `LOAD_IMAGES` existe, e por que o padrão são as QUATRO imagens:** o `pullPolicy` dos charts é
`IfNotPresent`. Uma imagem reconstruída no host **não** chega ao nó sozinha, e o kubelet usa a velha
**sem avisar nada** — a aplicação sobe saudável servindo o artefato errado. Foi o que quase aconteceu
com a SPA em 2026-12-04: o bundle novo chama `/api`, o antigo chamava `http://localhost:8080`, e a
medição de drenagem teria falhado apontando para a fila.

**E em 2026-12-06 aconteceu de verdade, porque esta lista cobria só a SPA.** O nó servia um
`fiapx/video-api:dev` de **28 de novembro** contra o de **4 de dezembro** no host:

```
host: sha256:9cf324…   criada 2026-12-04T22:46:09
nó  : sha256:ee4547…   criada 2026-11-28T14:59:50
```

O `GET /videos` entrou no código em 3 de dezembro, então a API deployada devolvia
**`405 Method Not Allowed`** — e tudo o mais parecia bem: pods `Ready`, `/q/health` em `200`, nenhum
erro em log nenhum. **Isso custou três rodadas** perseguindo túnel e versão de `kubectl`.

A fase 3.5 agora **compara o digest host × nó antes de carregar** e diz qual divergiu, em vez de
carregar as quatro às cegas — carregar sem comparar esconderia de novo qual estava velha.

> Regra prática: antes de culpar rede, proxy ou versão de cliente, **compare host × nó**.

## O que ele faz, em ordem

| Fase | O que mede ou prova |
|---|---|
| 0 | Garante o engine do Docker: se não responder, **lança o Docker Desktop** e espera até `DOCKER_WAIT` |
| 1 | Sobe o cluster; registra memória do host antes e depois, e o alocável do nó |
| 2 | Secret por arquivo + os 5 manifestos da plataforma, com `rollout status` em cada |
| 3 | **Não confia em `Ready`**: HTTP real no S3Mock, `root folder` do log, watermark do RabbitMQ, banco do Postgres |
| 3.5 | Recarrega no nó as imagens que mudaram no host (`LOAD_IMAGES`, padrão `fiapx/web:dev`) |
| 4 | Os 4 charts com `--wait` e **sem `--atomic`** — rollback apagaria a evidência da falha |
| 5 | **O portão do B1**: espera amostra de **todos** os pods e do nó, depois `top pods`, `top node`, requests/limits e o HPA |
| 6 | Abre os túneis, enfileira o acervo **pelo proxy da SPA** e cronometra a drenagem (2ª metade do spike 4) |
| 7 | Força um upgrade com tag inexistente e verifica se `--atomic` reverteu deixando o serviço de pé |
| 8 | Para o minikube para devolver memória ao host |

A fase 6 passa por `http://<ip>:30080/api`, que é **o mesmo caminho do navegador** — então ela testa
o proxy, o Service e a assinatura de URL de uma vez, não só a fila.

## Ler o resultado

Log em `.b1-cluster-run-<data>-<hora>.log` na raiz do projeto. O resumo final diz quantos passos
falharam; procure a string `FALHOU:`. O número da drenagem sai marcado com `##########`.

| Sintoma no log | Causa provável |
|---|---|
| `PROVIDER_DOCKER_VERSION_EXIT_1` / `open //./pipe/dockerDesktopLinuxEngine` | **Docker Desktop fechado** — não é defeito do minikube; ver a fase 0 |
| `o engine do docker nao respondeu em Ns` | o Docker Desktop foi lançado e não ficou pronto: host muito pressionado, ou subiu pedindo login |
| `s3 esta Ready e NAO responde HTTP` | host paginando — algo pesado ficou aberto |
| `root folder` com `<default temp-dir>` | variável do S3Mock com nome errado; os dados somem no restart |
| watermark `computed to` ≈ 0,4 × o limite | o `rabbitmq.conf` não foi lido; publishers vão entrar em flow control na demo |
| pods `Pending` com `Insufficient memory` | a soma dos requests passou do alocável do nó |
| HPA com alvo `<unknown>` | `metrics-server` desligado |
| `a API nao responde pelo proxy da SPA` | o pod da SPA subiu antes do Service `video-api` existir (ver abaixo) |
| `o tunel nao abriu para X` | o log traz agora o `stderr` do `port-forward` e o `endpoints`/`svc` logo abaixo — leia-os antes de supor |
| `versao do kubectl (X) nao casa com a do cluster (Y)` | o `kubectl` do `PATH` é o do Docker Desktop; ver a seção do kubectl |
| `metrics-server so tem N de M pods` | leitura cedo demais; a fase 5 espera até 180 s, e se não completar a tabela sai furada |
| timeout de exatos 20 s num endereço `192.168.49.x` | **falta de rota**, não serviço fora do ar — ver a seção dos NodePorts |


## O `kubectl` certo não é o do `PATH`

Medido em 2026-12-05: o `kubectl` que vence no `PATH` desta máquina é o do **Docker Desktop**,
`v1.32.2`, contra um cluster `v1.35.1`. São **três minors** além da janela suportada de ±1, e o
próprio `minikube start` avisa:

```
! C:\Program Files\Docker\Docker\resources\bin\kubectl.exe is version 1.32.2,
  which may have incompatibilities with Kubernetes 1.35.1.
```

O script não usa mais esse. Ele prefere o binário casado que o minikube guarda em
`~/.minikube/cache/windows/amd64/v<versão>/kubectl.exe` (criado por um `minikube kubectl -- version`),
e **compara cliente com servidor na fase 1**, falhando o passo se o minor divergir. A seleção é uma
função de shell chamada `kubectl`, então nenhum ponto de chamada precisou mudar.

Isso é **hipótese para o fracasso dos túneis**, não medição: `port-forward` trocou de transporte
(SPDY → WebSocket) justamente nessa faixa de versões, e os dois túneis da rodada de 2026-12-05
falharam com recusa limpa em 33 s. As portas dos Services foram conferidas e estão certas
(`fiapx-web` 80, `s3` 9090), então não era alvo errado. A próxima rodada decide — e agora ela
**guarda o `stderr` do `port-forward`** e imprime `endpoints`+`svc` na falha, em vez de mandar tudo
para `/dev/null` como fazia.

## O engine do Docker, e por que a fase 0 existe

Medido em 2026-12-05: depois de uma atualização do Windows (build 26200 → 26300) o Docker Desktop
**não voltou sozinho**, e a rodada destacada morreu na fase 1 com

```
X Exiting due to PROVIDER_DOCKER_VERSION_EXIT_1:
  open //./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified.
```

A mensagem engana: fala de *pipe* e de *provider version*, e parece defeito do minikube. É só o
engine fora do ar — `docker info` falha e não há **nenhum** processo do Docker de pé. Numa rodada sem
ninguém olhando isso custa a sessão inteira, então a fase 0 resolve: se `docker info` não responder,
ela lança `C:/Program Files/Docker/Docker/Docker Desktop.exe` e espera o engine atender.

O lançamento é **direto do bash**, sem PowerShell no meio, porque o caminho tem espaço e as aspas
somem em argumento de executável nativo nesta máquina. Medido no mesmo dia: 6 processos do Docker em
10 s, e `docker version` respondendo **server 28.4.0** em menos de 90 s.

A fase **não** se recusa a continuar se o Docker já estiver de pé — nesse caso ela registra e passa.
E se o Docker Desktop subir pedindo login ou aceite de termos, o engine nunca atende e a fase falha
por timeout: aí é intervenção manual, uma vez.
## Por que NodePort não serve nesta máquina — medido em 2026-12-04

A primeira rodada do script falhou **num único passo**, a drenagem, com
`a API nao responde pelo proxy da SPA` depois de exatos 20 s. O 20 s cravado é a pista: foi
**timeout**, não `connection refused` — ninguém recusou a conexão, ela não chegou a lugar algum.

A causa, medida na tabela de rotas do Windows:

```
Get-NetRoute -AddressFamily IPv4 | ? DestinationPrefix -like 192.168.*
  192.168.15.0/24   0.0.0.0   Wi-Fi      ← só a LAN
  (nenhuma rota para 192.168.49.0/24)
```

**O Windows não tem rota para a rede do minikube.** Com o driver `docker`, o nó vive numa bridge
dentro da VM do WSL2, e o host não a enxerga: o pacote para `192.168.49.2:30080` cai no gateway
padrão, sai pela Wi-Fi em direção à internet e se perde. O próprio minikube contorna isso para o
API server **publicando a porta em `127.0.0.1`** — é por isso que `kubectl` funciona e o NodePort
não.

Então o acesso do host (e do navegador) é por **túnel**, com portas fixas:

| Serviço | Túnel | Para quê |
|---|---|---|
| `fiapx-web` | `127.0.0.1:8081` → `:80` | a SPA, e a API por dentro dela em `/api` |
| `s3` | `127.0.0.1:9090` → `:9090` | o `PUT` assinado, que vai do navegador direto ao storage |

E isso **melhora** o `publicEndpoint`: ele passa a ser `http://127.0.0.1:9090`, que é igual em
qualquer máquina, em vez do IP do minikube, que muda.

⚠️ **O `port-forward` não balanceia** — fixa num pod só. Serve para exercitar o fluxo e para a
demo; **não serve** como instrumento de teste de indisponibilidade, que precisa de cliente dentro
do cluster passando pelo kube-proxy.

O NodePort continua declarado nos Services e continua certo — num cluster Linux ele é o caminho
natural. Aqui ele só não tem rota.

---

## Armadilha do proxy: a ordem importa

O nginx resolve o nome `video-api` **na partida** e se recusa a subir sem ele. Medido:

```
$ nginx -t                              → [emerg] host not found in upstream "video-api"
$ nginx -t --add-host video-api:127.0.0.1 → syntax is ok
```

Por isso o script instala `video-api` **antes** de `fiapx-web`. Numa subida a frio o pod da SPA pode
dar CrashLoop até o CoreDNS responder; o kubelet reinicia e resolve sozinho.

## O que este runbook não faz

- **Não publica imagem em registry.** O caminho 3 do spike 5 precisa de um token com
  `write:packages` (o do `gh` tem só `gist, read:org, repo, workflow` — medido: `docker login` passa e
  o push morre em `permission_denied: The token provided does not match expected scopes`), e de uma
  decisão sobre pacote público ou `imagePullSecret`.
- **Não prova expiração de objeto.** O S3Mock aceita e relê `put-bucket-lifecycle-configuration`, mas
  não anota `x-amz-expiration` nem expira nada. O `410 Gone` do download se testa por estado forçado.
- **Não testa indisponibilidade zero.** O `port-forward` que ele usa para alcançar o cluster fixa
  num pod só — justamente por isso não serve de instrumento aqui. Esse teste precisa de cliente
  **dentro** do cluster, passando pelo kube-proxy.
- **Não deixa o cluster de pé para inspeção.** A fase 8 para o minikube, e **o `minikube stop`
  remove o contexto do kubeconfig** (medido 2026-12-04): depois do script, `kubectl` não tem mais
  para onde apontar. Para inspecionar, rode `minikube start` antes.
