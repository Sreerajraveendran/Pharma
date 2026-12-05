# TFLint configuration for every stack under infra/ (run: tflint --recursive)
config {
  call_module_type = "local"
}

# Built-in Terraform rules: naming, unused declarations, missing types and versions
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
