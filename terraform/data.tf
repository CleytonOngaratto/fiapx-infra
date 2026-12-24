# As roles sao LIDAS, nunca criadas: o Learner Lab recusa `iam:CreateRole`
# ("You cannot create roles, except service-linked"). Trocar estes `data` por `resource`
# e o conserto obvio e errado - o apply morre em AccessDenied DEPOIS de o control plane
# ja existir e ja estar cobrando por hora.
data "aws_iam_role" "cluster" {
  name = var.cluster_role_name
}

data "aws_iam_role" "node" {
  name = var.node_role_name
}

# VPC default em vez de uma nova: VPC privada exige NAT Gateway, que cobra por hora e por
# GB alem do control plane. Num orcamento de lab o custo decide a topologia.
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}
