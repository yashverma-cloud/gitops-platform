# tflint for terraform/: the Terraform language rules (recommended preset) and the AWS ruleset, whose version is
# pinned here and in versions.env (TFLINT_RULESET_AWS_VERSION). `tflint --init` downloads it and checks its signature.
config {
  call_module_type = "local" # lint the module through the example's call too
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
