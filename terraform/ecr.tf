resource "aws_ecr_repository" "service" {
  for_each = toset(var.service_images)

  name                 = "fiapx/${each.value}"
  image_tag_mutability = "MUTABLE"

  # Repositorio com imagem dentro faz `destroy` falhar pela metade. Num lab onde esquecer
  # o cluster de pe custa a conta, destroy que para no meio e o modo de falha caro.
  force_delete = true

  image_scanning_configuration {
    scan_on_push = true
  }
}
