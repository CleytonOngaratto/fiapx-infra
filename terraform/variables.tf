variable "region" {
  description = "Regiao da AWS. O Learner Lab so libera us-east-1."
  type        = string
  default     = "us-east-1"
}

variable "cluster_name" {
  description = "Nome do cluster EKS."
  type        = string
  default     = "fiapx"
}

variable "kubernetes_version" {
  description = "Versao do Kubernetes do control plane."
  type        = string
  default     = "1.34"
}

variable "cluster_role_name" {
  description = "Role pre-existente do control plane. No Learner Lab e LabEksClusterRole."
  type        = string
  default     = "LabEksClusterRole"
}

variable "node_role_name" {
  description = "Role pre-existente dos nos. No Learner Lab e LabEksNodeRole."
  type        = string
  default     = "LabEksNodeRole"
}

variable "node_instance_type" {
  description = "Tipo de instancia do node group."
  type        = string
  default     = "t3.medium"

  validation {
    condition     = can(regex("\\.(nano|micro|small|medium|large)$", var.node_instance_type))
    error_message = "O Learner Lab so permite tamanhos de nano ate large; qualquer outro falha no apply depois de o control plane ja estar cobrando."
  }
}

variable "node_desired_size" {
  description = "Nos desejados."
  type        = number
  default     = 2
}

variable "node_min_size" {
  description = "Nos minimos."
  type        = number
  default     = 1
}

variable "node_max_size" {
  description = "Nos maximos."
  type        = number
  default     = 4

  validation {
    condition     = var.node_max_size <= 4
    error_message = "Teto baixo de proposito: no Learner Lab 20 instancias simultaneas DESATIVAM a conta, e um autoscaler sem teto explicito e o caminho conhecido para chegar la."
  }
}

variable "service_images" {
  description = "Repositorios ECR, um por imagem publicada."
  type        = list(string)
  default     = ["video-api", "video-processor", "notifier", "web"]
}

variable "tags" {
  description = "Tags aplicadas a todo recurso."
  type        = map(string)
  default = {
    Project = "fiapx"
    Phase   = "fase5"
  }
}
