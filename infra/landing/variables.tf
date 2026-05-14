variable "cloudflare_api_token" {
  description = "Cloudflare API token with Zone:Edit + Workers:Edit scopes"
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID (found in dashboard sidebar)"
  type        = string
}

variable "domain" {
  description = "Root domain"
  type        = string
  default     = "planyr.day"
}

variable "cloudflare_email_dkim_value" {
  description = <<-EOT
    DKIM TXT record value provided by Cloudflare Email Routing
    for the zone. Visible in the Cloudflare dashboard under
    Email → Email Routing → Settings → Required records, on the
    row hostname `cf2024-1._domainkey`. Format begins with
    `v=DKIM1; h=sha256; ...`. Per-zone value; rotate if/when
    Cloudflare rotates the selector.
  EOT
  type        = string
  sensitive   = false
}
