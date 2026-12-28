# Roteiro de fala — vídeo da entrega

> **Como contar as palavras:** só o que está em citação (`>`) é falado. Títulos, tempos e notas não
> entram. O portão é **≤ 950 palavras**; o alvo é 850–950. A contagem medida está no fim do arquivo.

**Teto do edital: 10:00.** Passar perde ponto, então o roteiro mira **~9:15** e deixa 45 s de margem
para respiro e corte de edição. O que o vídeo tem de cobrir, nas palavras do edital: *documentação ·
arquitetura escolhida · o projeto funcionando*, mais as orientações do vídeo introdutório (pitch,
**pods escalando**, **recuperando de falha**, front, e as escolhas com os motivos).

| Bloco | Tempo | Cena do §7.4.2 |
|---|---|---|
| 0. Abertura | 0:00–0:30 | slide |
| 1. O problema | 0:30–1:15 | slide + código base |
| 2. Arquitetura | 1:15–3:00 | diagrama |
| 3. Fluxo feliz | 3:00–4:30 | **cena 1** |
| 4. Escala sob pico | 4:30–6:00 | **cena 2** (depende do B4) |
| 5. Falha e recuperação | 6:00–7:30 | **cenas 3 e 6** |
| 6. Qualidade, CI/CD e nuvem | 7:30–8:45 | **cena 5** + telas estáticas |
| 7. Fechamento | 8:45–9:15 | slide |

---

### Bloco 0 — Abertura · 0:00–0:30

> O FIAP X recebeu um protótipo que funcionava — e que quebrava sob uso. Um processo só, que recebia
> o vídeo, extraía os quadros e devolvia o zip dentro da mesma requisição. Se dois usuários subissem
> ao mesmo tempo, um esperava. Se o processo caísse no meio, o trabalho sumia sem deixar rastro. Nos
> próximos dez minutos mostro o que substituiu isso, e a prova de que nada se perde.

### Bloco 1 — O problema · 0:30–1:15

> O código base é honesto sobre si mesmo: o Dockerfile diz, em comentário, que não segue boas
> práticas, de propósito. Mas os defeitos que importam não são de estilo. O ffmpeg roda dentro da
> requisição, então o tempo do usuário é o tempo do processamento. A listagem de status mostra os
> arquivos de todo mundo, porque não existe usuário. E o estado mora no disco do container:
> reiniciou, perdeu. São esses três que os requisitos atacam.

### Bloco 2 — Arquitetura · 1:15–3:00

> A separação seguiu o que muda junto. O video-api fala com o usuário: autentica, assina a URL de
> upload e lista o status. O video-processor faz o trabalho pesado. O notifier avisa quando dá
> errado. Só a API tem banco; o worker e o notifier não guardam estado próprio — e nenhum
> serviço lê o banco de outro, só mensagem.
>
> O upload não passa pela API. Ela assina uma URL temporária e o navegador envia o arquivo direto ao
> storage, devolvendo só a chave. A API nunca segura megabytes de vídeo, e escalar a API deixa de
> significar escalar banda.
>
> O que liga os serviços é o RabbitMQ, e é aí que mora a garantia de não perder requisição. Quem
> publica grava a mensagem na mesma transação do dado, então não existe o caso de o banco mudar e o
> aviso sumir. Quem consome confirma só depois de terminar: a API reconhece mensagem repetida
> pelo identificador, e o worker é idempotente pela chave do zip, que é determinística.
> Mensagem que falha não é descartada: volta por um anel de reentrega com espera e,
> depois de algumas tentativas, vai para uma fila morta onde pode ser inspecionada — nunca apagada
> em silêncio.
>
> Por dentro, os três seguem arquitetura hexagonal: o domínio não conhece framework, banco nem
> broker. E isso não é intenção escrita no README — são regras de ArchUnit que reprovam o build.

### Bloco 3 — Fluxo feliz · 3:00–4:30

> Começando pelo login. O token é RS256, assinado com uma chave privada que só o video-api tem, e o
> identificador do dono sai de dentro dele — não de um cabeçalho que qualquer cliente poderia
> forjar, que era o caso antes.
>
> Agora o upload. Repare que a barra sobe falando com o storage, não com a API. Terminado o envio, o
> vídeo aparece na lista como enfileirado, passa para processando e chega a concluído, com a
> contagem de quadros extraídos.
> E aqui está o zip, com os quadros dentro.

### Bloco 4 — Escala sob pico · 4:30–6:00

> Um vídeo não prova nada. O requisito pede mais de um ao mesmo tempo, e pede que um pico não perca
> requisição. Então vão doze de uma vez.
>
> A fila enche. O autoscaler lê a profundidade da fila, não a CPU do worker, que é a métrica errada
> para trabalho assíncrono. Os pods sobem, dividem a fila entre si e drenam. Repare no que não
> aconteceu: nenhuma requisição foi recusada. O pico virou fila, e a fila virou trabalho — que é a
> razão de existir uma fila, em vez de mais instâncias da API.

### Bloco 5 — Falha e recuperação · 6:00–7:30

> Agora o caso difícil. Vou matar um worker no meio do trabalho, com um vídeo em voo.
>
> O pod morre, o Kubernetes põe outro no lugar, e a mensagem que ficou sem confirmação volta para a
> fila e é entregue de novo. O vídeo chega a concluído do mesmo jeito. No teste que mede isso foram
> vinte vídeos, um worker morto no meio, vinte concluídos em sessenta e dois segundos, e as nove
> filas em zero no fim. Zero inclusive nas filas mortas — o que só vale dizer porque existe teste
> provando que elas recebem quando algo de fato falha.
>
> E quando a falha é do vídeo, e não da infraestrutura, o usuário é avisado: chega o e-mail, com o
> motivo e o número da tentativa.

### Bloco 6 — Qualidade, CI/CD e nuvem · 7:30–8:45

> Os requisitos técnicos. Persistência: Postgres com migrações versionadas. Testes: trezentos e
> quinze, nenhum ignorado, com portão de cobertura que reprova o build abaixo do mínimo — e os testes
> de integração sobem Postgres e RabbitMQ de verdade em container, mais um servidor que fala a
> API do S3.
>
> Cada push roda build, testes, cobertura, validação dos manifestos, e um portão que reprova o
> build se o OpenAPI mudar sem ser regenerado. Os três repositórios têm proteção de branch sem
> exceção para ninguém, então check vermelho trava o merge, inclusive o meu.
>
> E a nuvem: o Terraform do EKS está escrito e validado pela ferramenta dentro da própria CI, mas não
> foi aplicado. Isso foi uma decisão, e ela está registrada com os números que a sustentam.

### Bloco 7 — Fechamento · 8:45–9:15

> Em resumo: um processo síncrono virou três serviços que falham de forma previsível. O usuário não
> espera o ffmpeg. O pico não derruba. O worker pode morrer que o trabalho volta. E tudo que eu
> afirmei aqui tem teste ou medição por trás, com a data em que foi medido. Obrigado.

---

## Contagem medida — recontada em 2026-12-27

⚠️ **Corrige a contagem de 2026-12-24, que dizia 861 palavras**, antes de cinco frases deste roteiro
serem consertadas por afirmarem o que o código não sustenta (ver *"O que foi corrigido"*, abaixo).

**859 palavras faladas**, contra um portão de **≤ 950** e um alvo de 850–950. O instrumento
declarado devolve **867**:
`awk '/^### Bloco/{on=1} on && /^> /{sub(/^> /,""); print}' roteiro-fala.md | wc -w`, que conta **apenas** as
linhas de citação a partir do primeiro bloco. ⚠️ **Os dois números são medidos e a diferença é
real:** `wc -w` conta como palavra os **8 travessões isolados** (` — `) do texto, que ninguém
fala. Para portão use 867 (o instrumento é reprodutível); para ritmo de locução use **859**, que
é o que a boca pronuncia. A tabela abaixo é do instrumento.

| Bloco | Palavras | Tempo | Ritmo exigido |
|---|---|---|---|
| 0. Abertura | 70 | 0:30 | **140 p/min** |
| 1. O problema | 76 | 0:45 | 101 p/min |
| 2. Arquitetura | 233 | 1:45 | 133 p/min |
| 3. Fluxo feliz | 89 | 1:30 | 59 p/min |
| 4. Escala sob pico | 95 | 1:30 | 63 p/min |
| 5. Falha e recuperação | 127 | 1:30 | 85 p/min |
| 6. Qualidade, CI/CD e nuvem | 126 | 1:15 | 101 p/min |
| 7. Fechamento | 51 | 0:30 | 102 p/min |

Leitura em voz alta fica entre 140 e 150 palavras por minuto. **O bloco 0 é o único sem folga** — a
140 p/min ele não tem pausa nenhuma. Se a locução ficar apertada ali, o corte é a frase *"Se dois
usuários subissem ao mesmo tempo, um esperava"*, que o bloco 1 recupera em seguida.

Os blocos 3 e 4 são de propósito os mais silenciosos: é onde a tela tem de ser vista, não narrada.

⚠️ **O texto do bloco 4 pressupõe o B4 entregue** (KEDA ou HPA do worker). Se a escala não existir na
data da gravação, use a variante registrada no `roteiro-tela.md`.

⚠️ **O bloco 6 também depende do B4, e NÃO tem variante pronta.** Ele é narrado sobre a cena 5,
que é a tomada do Grafana — e Prometheus, Grafana e kube-state-metrics **não existem** no
`fiapx-infra` hoje (medido em 2026-12-27: nenhum chart, nenhum manifesto, nenhum dashboard). Se
o B4 não entregar observabilidade, **a cena 5 não se grava** e o bloco 6 vira narração sobre a
tela da CI no GitHub, que prova a mesma frase (build, testes, cobertura, manifestos) sem
prometer painel que não há.

## O que foi corrigido em 2026-12-27, e por quê

Cinco frases afirmavam o que o código não sustenta. Registradas aqui em vez de apagadas, porque o
roteiro é entregável e a banca merece saber que ele foi conferido contra a fonte.

| Dizia | Por que era falso | Diz agora |
|---|---|---|
| *"Cada um tem o seu banco"* | só o `video-api` tem `quarkus.datasource`; worker e notifier têm **zero** `@Entity` | *"Só a API tem banco; o worker e o notifier não guardam estado próprio"* |
| *"Quem consome … reconhece mensagem repetida pelo identificador"* | só o `video-api` tem inbox; o worker é idempotente pela **chave do zip** e o notifier **não tem dedup** | a frase passou a nomear os dois mecanismos e deixou de cobrir o notifier |
| *"um servidor S3 em container, **não mock**"* | é `S3MockContainer`, da Adobe — literalmente um mock | *"Postgres e RabbitMQ de verdade em container, mais um servidor que fala a API do S3"* |
| *"A análise estática autentica por identidade federada"* | **não existe passo de análise estática** em workflow nenhum — só dois comentários dizendo *"quando ele entrar"* | trocada pelo portão de OpenAPI, que existe e reprova o build |
| *"e a data em que o zip expira"* | a SPA não declara nem renderiza `zipExpiresAt`, **e sob S3Mock o valor é `null`** por declaração do próprio `ObjectExpiration.java` | a frase saiu; sobrou a contagem de quadros, que a tela mostra |
