variable "github_token" {
  description = <<-EOT
    Fine-grained Personal Access Token for the planyr GitHub repo.
    Scope: Administration: Write (manages branch protection +
    security settings), Contents: Read (provider's baseline),
    Metadata: Read (always required). Sourced from 1Password.
  EOT
  type        = string
  sensitive   = true
}

variable "repo_owner" {
  description = "GitHub user or org that owns the repo"
  type        = string
  default     = "dev-dull"
}

variable "repo_name" {
  description = "GitHub repository name"
  type        = string
  default     = "AL_PHA"
}
