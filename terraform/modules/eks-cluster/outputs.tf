output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "URL of the Kubernetes API."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_certificate_authority_data" {
  description = "Base64 CA certificate of the Kubernetes API, for a kubeconfig."
  value       = aws_eks_cluster.this.certificate_authority[0].data
}

output "kms_key_arn" {
  description = "KMS key that encrypts the Kubernetes Secrets and the control plane logs."
  value       = aws_kms_key.eks.arn
}

output "node_role_arn" {
  description = "IAM role of the managed nodes."
  value       = aws_iam_role.node.arn
}
