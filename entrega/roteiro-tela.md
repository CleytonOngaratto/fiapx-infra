# Roteiro de tela — o que aparece, e o que fazer

Par do [`roteiro-fala.md`](roteiro-fala.md). Aqui está o que a câmera vê e o que o operador faz; a
narração está lá. **Subir o cluster não é assunto deste arquivo** — isso é o
[runbook](../docs/runbooks/subir-e-medir-o-cluster.md), e ele tem de rodar **verde antes** da primeira
tomada.

## Antes de gravar

- **Feche o VS Code.** Medido: 1091 MB em 14 processos, e com ele aberto a física livre chegou a
  328 MB, o `kubectl` caiu duas vezes em TLS timeout e o S3Mock levou 320 s para inicializar contra
  2,9 s com o host folgado. Não é recomendação de higiene; é a diferença entre gravar e não gravar.
- **Chrome com 2 abas**: SPA e UI do RabbitMQ. ⚠️ **A terceira aba, do Grafana, só existe se o B4
  entregar observabilidade** — hoje não há Prometheus, Grafana nem kube-state-metrics no
  `fiapx-infra` (medido 2026-12-27). Sem eles, **a cena 5 não se grava**; veja o aviso do bloco 6
  no `roteiro-fala.md`.
- **Medidor de memória rodando em janela própria**, fora do quadro. O script é `medir-memoria.ps1`, do
  cockpit do projeto — ele vive **fora destes repositórios**, junto do plano.
- **Dock *Stats* do OBS visível para você**, fora do quadro da gravação.

⚠️ **O check em voo, que substituiu o ensaio prévio (G22):** *Skipped frames due to encoding lag* tem
de permanecer em **0**. Saiu de zero, **desça um degrau da escada abaixo na hora** — não na edição.

**Escada de recuo da cena 2, na ordem:** worker ×3 → ×2 · submeter por `curl` e tirar a SPA do ar ·
baixar o limite do worker para 448 Mi · gravar com a fila pré-carregada e o cluster recém-subido.

## As tomadas

Custo de memória por cena, do §7.4.2 do plano. **Só a cena 2 chega perto do teto**; as outras cabem
com folga, e a edição corta entre tomadas de qualquer forma — *tudo de pé ao mesmo tempo nunca foi
requisito*.

| # | Cena | Fala | Mi | Depende de |
|---|---|---|---|---|
| — | Slides e diagrama | blocos 0, 1, 2 | — | nada (tomada estática) |
| 1 | Fluxo feliz na SPA | bloco 3 | 2574 | pronto |
| 2 | Escala sob pico | bloco 4 | **3764** | **B4** (KEDA/HPA) |
| 3 | Worker morto no meio | bloco 5 | 2574 | pronto |
| 6 | Falha → e-mail | bloco 5 | 2822 | pronto |
| 5 | Grafana com a fila drenada | bloco 6 | 2994 | **B4** (Prometheus/Grafana) |
| 4 | `delete pod` do `video-api` | *(sem fala)* | 3034 | **opcional — primeira a cair** |

---

### Tomada estática — blocos 0, 1, 2

Sem cluster, grave quando quiser.

1. Slide de abertura.
2. O `main.go` do **projeto base recebido** (`projeto-fiapx/`, que é memorial e **não está neste
   repositório**) no editor, rolando até o `ffmpeg` dentro do handler e até o `GET /api/status`
   que lista o disco inteiro. **É o `# DOCKERFILE SIMPLES (sem boas práticas - propositalmente!)` que
   vende o bloco 1** — mostre o comentário.
3. O diagrama de `fiapx-services/docs/arquitetura/visao-geral.md`, renderizado no GitHub. Siga com o
   cursor: usuário → `video-api` → storage (seta do upload direto) → fila → `video-processor` →
   fila de resultado → `notifier`.

### Cena 1 — fluxo feliz · bloco 3

1. SPA na aba do Chrome. **Login** com o usuário da demo.
2. **Upload de um clipe 480p de 20–30 s.** Abra o DevTools na aba *Network* **antes**: a narração diz
   que o PUT vai ao storage, e a prova é a linha do `PUT` apontando para a porta do S3, não para a API.
3. Volte para a lista. `QUEUED` → `PROCESSING` → `COMPLETED`, com `frameCount`. ⚠️ **Não espere
   `zipExpiresAt` na tela:** a SPA não declara o campo, e sob S3Mock ele seria `null` de qualquer
   forma — o `ObjectExpiration.java` declara isso. A fala do bloco 3 foi corrigida em 12-27.
4. **Baixe o zip e abra**, mostrando os PNGs.

### Cena 2 — escala sob pico · bloco 4 · **depende do B4**

1. Terminal com `kubectl get pods -w` do lado da UI do RabbitMQ.
2. Submeta **12 clipes de uma vez** (script de rajada; pela SPA é lento demais para caber no tempo).
3. A fila sobe para 12. O autoscaler sobe réplicas. Os pods aparecem em `Running`, a fila drena.
4. Encerre com a fila em **0** e `kubectl get pods` mostrando as réplicas ainda de pé antes do
   scale-down.

⚠️ **Variante se o B4 não entregar a escala.** Não narre pod subindo. Grave a mesma rajada com o
worker em réplica fixa e troque a fala do bloco 4 por:

> Um vídeo não prova nada. O requisito pede mais de um ao mesmo tempo, e pede que um pico não perca
> requisição. Então vão doze de uma vez. A fila enche, e nenhuma requisição é recusada: o pico vira
> fila, e a fila vira trabalho, na velocidade que o worker der. É essa a razão de existir uma fila em
> vez de mais instâncias da API — a escala horizontal do worker é configuração, não reescrita: o
> chart sobe réplica sem que uma linha de código mude.

**Aritmética, refeita em 2026-12-27.** ⚠️ **Corrige o que esta linha dizia em 12-24** (*"76
palavras … não estoura o portão — sobra folga"*): eu havia conferido só o **teto** de 950 e nunca
o **piso** de 850. **Com os números daquele dia a troca dava 861 − 95 + 76 = 842**, oito abaixo do
piso — não 848, como esta linha chegou a dizer na primeira tentativa de conserto: aquele 848
misturava o total JÁ corrigido (867) com a variante AINDA velha (76), dois estados que nunca
coexistiram. A variante foi alongada; os números medidos estão abaixo.

A variante tem **87 palavras** contra 95 da original. Trocada, o roteiro fica em
**867 − 95 + 87 = 859 palavras** pelo instrumento declarado, dentro do alvo 850–950 e do portão de
≤ 950. ⚠️ **Em palavras faladas são 851**, porque 8 dos tokens são travessões isolados que `wc -w`
conta e ninguém pronuncia (a variante tem 1 travessão, igual ao bloco 4 original, então a troca
não muda esse 8). **851 passa o piso por UMA palavra** — se a variante for usada, não corte mais
nada do roteiro sem recontar.

### Cena 3 — worker morto no meio · bloco 5

1. Submeta uma rajada e espere `messages_unacknowledged >= 1` na UI do RabbitMQ. **Não mate antes
   disso** — matar com tudo confirmado mostra drenagem graciosa, não reentrega, e a tomada perde o
   que ela existe para provar.
2. `kubectl delete pod <worker> --grace-period=0 --force`.
3. Mostre o pod novo chegando a `Running` e a mensagem voltando de `unacked` para `ready` na UI.
4. Termine na lista da SPA: o vídeo em `COMPLETED`.

### Cena 6 — falha vira e-mail · bloco 5

1. Submeta o arquivo inválido do acervo (não é vídeo).
2. O status vai a `FAILED` na SPA, com o motivo.
3. Abra o Mailpit: o e-mail está lá, com motivo e número da tentativa.

### Cena 5 — Grafana · bloco 6 · **depende do B4**

Painéis, com a fila já drenada: profundidade de fila · réplicas do worker · histograma de duração ·
taxa de erro. Passada lenta, sem clicar.

### Cena 4 — `delete pod` do `video-api` · **opcional**

Se entrar, **o laço de `curl` roda DENTRO do cluster**, em um pod, passando pelo kube-proxy.
`kubectl port-forward svc/...` **não balanceia** — ele fixa num pod só, então matar aquele pod derruba
a própria conexão e a tomada mostraria uma falha que o sistema não tem.

---

## Telas estáticas do bloco 6

Sem cluster. Grave junto com os slides.

- **Testes e cobertura:** a aba *Actions* do `fiapx-services` com o job `build` verde, e o log em
  `Tests run: 188` / `76` / `51` e `All coverage checks have been met`.
- **Proteção de branch:** a tela do ruleset `main-protection`, mostrando `enforcement: active` e
  **zero bypass actors**.
- **Terraform:** o log do job `validate` do `fiapx-infra` em
  `Success! The configuration is valid.`, e um corte de `terraform/README.md` na tabela de medições.
- **ADR:** `ADR-004-por-que-nao-eks.md` aberto no título e na seção *"As medições que decidem"*.

## O que este roteiro não resolve

- **A ordem das tomadas não é a ordem do vídeo.** Grave as estáticas primeiro, com o host inteiro
  disponível, e deixe as de cluster para uma sessão só.
- **Orçar 2 a 3 tentativas** por tomada de cluster está no plano, e é o motivo de a credencial e o
  estado precisarem sobreviver entre tentativas.
- **Nada aqui mede a locução.** O tempo de cada bloco é estimativa do `roteiro-fala.md`; só a
  primeira leitura cronometrada diz se 9:15 fecha.
