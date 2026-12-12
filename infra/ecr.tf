resource "aws_ecr_repository" "api" {
  name = "delivery-lab-api"

  # Tags are git SHAs and can never be overwritten: what was tested is what runs.
  image_tag_mutability = "IMMUTABLE"

  # Lets `terraform destroy` delete the repo even if it still holds images.
  force_delete = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "api" {
  repository = aws_ecr_repository.api.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the 10 most recent images"
      selection    = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}
