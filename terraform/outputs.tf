output "cluster_name" {
  description = "Nome do cluster."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "Endpoint do API server."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_version" {
  description = "Versao do Kubernetes em execucao."
  value       = aws_eks_cluster.this.version
}

output "node_group_name" {
  description = "Nome do node group gerenciado."
  value       = aws_eks_node_group.this.node_group_name
}

output "ecr_repository_urls" {
  description = "URLs dos repositorios ECR, por imagem."
  value       = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "update_kubeconfig_command" {
  description = "Comando que aponta o kubectl para este cluster."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${aws_eks_cluster.this.name}"
}
