# ------------------------------------------------------
# Repository — only manages the security-sensitive fields.
# ------------------------------------------------------
#
# The github_repository resource manages MANY fields (description,
# topics, visibility, merge buttons, etc.). We only care about the
# security settings; everything else stays editable via the web UI
# without drift via `lifecycle.ignore_changes`.
#
# The non-security fields below are set to match current real-world
# values so that `terraform import` produces a clean state (no
# spurious "set X to default" diffs on first plan). Update these if
# you intentionally change them in the web UI — or just add to the
# ignore list and let the UI own them.

resource "github_repository" "main" {
  name        = var.repo_name
  description = ""
  visibility  = "public"

  # Issues + projects on; wiki + discussions off. Matches current
  # state; harmless to manage explicitly.
  has_issues       = true
  has_projects     = true
  has_wiki         = false
  has_discussions  = false

  # Merge buttons: all enabled (no policy on the squash/merge/rebase
  # choice yet). delete_branch_on_merge off so feature branches
  # stick around for post-merge review.
  allow_squash_merge     = true
  allow_merge_commit     = true
  allow_rebase_merge     = true
  allow_auto_merge       = false
  delete_branch_on_merge = false

  # THE LOAD-BEARING BITS (#99). Public repos get GHAS for free, so
  # we can flip both on. Push protection on the secret-scanning side
  # stops a known credential pattern from reaching origin — the
  # diff is blocked at `git push` time with a clear error.
  security_and_analysis {
    secret_scanning {
      status = "enabled"
    }
    secret_scanning_push_protection {
      status = "enabled"
    }
  }

  # Don't try to recreate the repo if any of these drift. Some
  # are computed by GitHub (template, archived); others are
  # web-UI-only knobs we want to keep editable without Terraform
  # rounds (topics, homepage_url).
  lifecycle {
    ignore_changes = [
      topics,
      homepage_url,
      is_template,
      archived,
    ]
  }
}
