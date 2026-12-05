# How the module is meant to be called. This root module is checked with fmt, validate, tflint and Checkov only
# (make policy-check). It is never planned or applied, so the IDs below are placeholders and no AWS credentials are
# needed.

provider "aws" {
  region = "eu-west-1"

  default_tags {
    tags = {
      environment = "dev"
      owner       = "platform-team"
      managed-by  = "terraform"
    }
  }
}

module "eks" {
  source = "../../modules/eks-cluster"

  name               = "gitops-dev"
  kubernetes_version = "1.35"
  subnet_ids         = ["subnet-0a1b2c3d4e5f60001", "subnet-0a1b2c3d4e5f60002"]

  admin_principal_arns = ["arn:aws:iam::111122223333:role/platform-admin"]

  node_instance_types = ["m7i.large"]
  node_count          = { min = 2, desired = 2, max = 4 }
}

output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = module.eks.cluster_name
}
