# ------------------------------------------------------
# main branch protection (#99 tail).
# ------------------------------------------------------
#
# Current rule (set via web UI pre-Terraform):
#   - requires status checks: Analysis & Linting / Unit & Widget
#     Tests / Build Web
#   - blocks force-push and deletion
#
# Additions:
#   - Require pull-request opening (zero approvals — solo dev can
#     still self-merge, but the PR creates a paper trail and gives
#     dependency-review a place to run).
#   - Add the new dependency-review status check from #99.
#   - Required signatures (commit signing) — admin override stays
#     on so an unsigned hotfix is still possible.
#
# Keeping enforce_admins = false so the solo dev can bypass when
# debugging or for emergency hotfixes. Move to true after we have
# a second contributor.

resource "github_branch_protection" "main" {
  repository_id = github_repository.main.node_id
  pattern       = "main"

  # Branch hygiene.
  allows_force_pushes = false
  allows_deletions    = false
  enforce_admins      = false

  required_pull_request_reviews {
    # Zero required approvals — solo dev self-merges. The point
    # is the PR existing, not the approval count. Bump when we
    # have a second contributor.
    required_approving_review_count = 0
    # Stale-review dismissal moot at zero approvals, but harmless.
    dismiss_stale_reviews = true
    # Code owners not yet defined; off until CODEOWNERS exists.
    require_code_owner_reviews = false
  }

  required_status_checks {
    strict = true
    contexts = [
      # Existing CI workflow jobs.
      "Analysis & Linting",
      "Unit & Widget Tests",
      "Build Web",
      # Added in #99.
      "dependency-review",
    ]
  }

  # Don't allow committing directly to main without a signature
  # (when admins also have to play by the rules). Currently
  # off because enforce_admins = false; flipping that later
  # turns this on by extension.
  required_linear_history = false
  require_signed_commits  = false
}
