provider "aws" {
  region = var.region

  # TODO: add default_tags { tags = { Project = "pharmacore", Environment = "dev", ManagedBy = "terraform" } }
  # It shows a tags-only "~ update" on most resources once; apply it as its own reviewed change.
}
