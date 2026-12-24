# Terraform do EKS — escrito para ser lido, não aplicado

Este diretório descreve o caminho do bônus de nuvem: um cluster EKS, um node group gerenciado e os
repositórios ECR que serviriam as imagens.

> **Nada aqui foi aplicado, e isso é a decisão, não um atraso.** O porquê está no
> [`ADR-004`](https://github.com/CleytonOngaratto/fiapx-services/blob/main/docs/arquitetura/adr/ADR-004-por-que-nao-eks.md),
> no `fiapx-services`. Em uma frase: o control plane do EKS **não é EC2 e por isso nunca para**,
> cobrando ~US$ 2,40/dia com a sessão do lab fechada, contra um orçamento de ~US$ 50 cuja penalidade
> de estouro é **a conta desativada e tudo apagado**.

## O que foi medido neste diretório — 2026-12-24

| Comando | Resultado |
|---|---|
| `terraform fmt -check -diff` | **limpo**, sem diferença |
| `terraform init -backend=false` | **sucesso**, provider `hashicorp/aws` **v6.75.0** |
| `terraform validate` | **`Success! The configuration is valid.`** |
| `terraform plan` com os valores padrão | nenhuma `validation` dispara; para em `ExpiredToken` do STS |
| `terraform plan -var="node_instance_type=t3.xlarge"` | **reprovado** pela guarda do allowlist |
| `terraform plan -var="node_max_size=9"` | **reprovado** pela guarda do teto de nós |

A última linha da tabela do meio é a que importa mais do que parece: o `plan` com valores legítimos
**para na credencial expirada**, antes de qualquer leitura de conta. É a prova de que ler este
diretório não cria recurso nenhum — e, de quebra, a terceira confirmação independente de que a
credencial do lab morre com a sessão.

## Os três pontos em que isto difere de qualquer exemplo de EKS da internet

**1. As roles são lidas, nunca criadas.** `data.tf` usa `data "aws_iam_role"` para
`LabEksClusterRole` e `LabEksNodeRole`, porque o Learner Lab recusa `iam:CreateRole`. Trocar por
`resource "aws_iam_role"` é o conserto óbvio e errado: o `apply` morre em `AccessDenied` **depois**
de o control plane já existir e já estar cobrando por hora.

**2. Não existe IRSA, e não por esquecimento.** Não há `aws_iam_openid_connect_provider` nem
`ServiceAccount` anotada, porque criar role é justamente o que o lab proíbe
(`list-open-id-connect-providers` devolve `[]`). A consequência é a tese do ADR-004: **o EKS usaria
a mesma chave estática em `Secret` que o ambiente local.**

**3. O teto de nós é baixo de propósito, e a guarda é executável.** `node_max_size` tem
`validation` que recusa mais de 4. No lab, **20 instâncias simultâneas desativam a conta**, e um
autoscaler sem teto explícito é o caminho conhecido para chegar lá. O mesmo vale para
`node_instance_type`, limitado a `nano`–`large`. As duas guardas foram testadas **falhando**.

## Os arquivos

| Arquivo | O que define |
|---|---|
| `versions.tf` | Terraform `>= 1.9`, provider AWS `~> 6.0` |
| `providers.tf` | região e `default_tags` |
| `variables.tf` | entradas e as **duas guardas** do lab |
| `data.tf` | as roles pré-existentes e a VPC default |
| `eks.tf` | control plane e node group |
| `ecr.tf` | um repositório por imagem publicada |
| `outputs.tf` | endpoint, URLs do ECR e o comando de `update-kubeconfig` |
| `terraform.tfvars.example` | ponto de partida; `*.tfvars` de verdade é ignorado pelo git |

## Se algum dia alguém aplicar isto

Nesta ordem, e **na mesma sessão do lab**:

```bash
terraform init
terraform plan  -out=tfplan
terraform apply tfplan
# ... o que tiver de ser feito ...
terraform destroy
```

**O `destroy` é o último passo do roteiro, não um "depois eu limpo".** Dormir com o cluster de pé é
o modo de falha caro: 13 dias da janela das festas × US$ 2,40 ≈ **US$ 31** de um orçamento de ~US$ 50.

Três armadilhas conhecidas, para quem for o primeiro a tentar:

- **Nem toda AZ de `us-east-1` suporta EKS.** A VPC default tem sub-rede em todas elas, e o `apply`
  falha se uma sub-rede não suportada entrar no `subnet_ids`. O conserto é filtrar a AZ, e isto
  **não está escrito aqui porque não pôde ser testado** — escrever filtro não exercitado seria pior
  do que nomear a armadilha.
- **O orçamento tem de ser lido na UI antes**, porque `budgets describe-budgets` devolve `null`.
- **A credencial morre com a sessão.** Um `apply` numa sessão e um `destroy` na seguinte não são a
  mesma operação: a segunda começa com `ExpiredToken`.

## O que este Terraform deliberadamente **não** faz

- **Não gerencia o bucket S3.** Ele é criado por script, sobrevive ao fim da sessão do lab (medido em
  2026-12-04) e já tem CORS e ciclo de vida provados. Trazê-lo para um estado que nunca é aplicado
  criaria **duas fontes de verdade** para o único recurso da AWS que esta entrega de fato usa.
- **Não configura EBS CSI, e por isso não haveria volume persistente.** ⚠️ **Dedução das medições do
  §5.9, não testada:** a `LabEksNodeRole` vê apenas CNI, ECR-read e WorkerNode, e IRSA é impossível —
  então o driver não teria como assumir permissão de EBS. Postgres e RabbitMQ com persistência não
  subiriam neste cluster do jeito que sobem no minikube.
- **Não versiona o `.terraform.lock.hcl`.** O próprio Terraform pede que ele seja versionado, e o
  `.gitignore` deste repositório o exclui. A divergência está registrada aqui em vez de escondida;
  ela custa pouco enquanto nada é aplicado, e deve ser revista se algum dia for.
