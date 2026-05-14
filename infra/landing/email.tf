# ------------------------------------------------------
# Cloudflare Email Routing — forwarding-only setup.
# ------------------------------------------------------
#
# Receives mail addressed to @planyr.day at Cloudflare's edge and
# forwards it to a verified destination address (currently
# adrong@gmail.com). No outbound sending capability — for transactional
# email (sign-up verification, password reset, beta onboarding) we
# need a separate provider (SES / Mailgun / Resend). See issue #N.
#
# One-time manual step on first apply:
#   Cloudflare emails adrong@gmail.com a verification link. Click it
#   before any rule will route mail. Until then, the rule exists but
#   is a no-op.

# Email Routing is enabled at the zone level via the Cloudflare
# dashboard rather than Terraform. The dashboard flag requires an
# API token scope we don't have; managing it via dashboard is a
# one-time operation per zone and avoids gating Terraform on a
# permission we don't otherwise need.

# MX records — point mail addressed to @planyr.day at Cloudflare's
# mail-receiving infrastructure. Priorities (71 / 41 / 90) match
# Cloudflare's assignment shown in the dashboard's 'Required
# records' panel for THIS zone. The numeric priorities are per-zone
# advisory; what matters is they're distinct so resolvers know
# the preferred order.
resource "cloudflare_record" "mx_route1" {
  zone_id  = data.cloudflare_zone.planyr.id
  name     = "@"
  type     = "MX"
  value    = "route1.mx.cloudflare.net"
  priority = 71
  proxied  = false
  comment  = "Email Routing — receive at @planyr.day"
}

resource "cloudflare_record" "mx_route2" {
  zone_id  = data.cloudflare_zone.planyr.id
  name     = "@"
  type     = "MX"
  value    = "route2.mx.cloudflare.net"
  priority = 41
  proxied  = false
  comment  = "Email Routing — receive at @planyr.day"
}

resource "cloudflare_record" "mx_route3" {
  zone_id  = data.cloudflare_zone.planyr.id
  name     = "@"
  type     = "MX"
  value    = "route3.mx.cloudflare.net"
  priority = 90
  proxied  = false
  comment  = "Email Routing — receive at @planyr.day"
}

# DKIM — Cloudflare DKIM-signs forwarded mail using the
# corresponding private key. The exact selector and public key
# value come from Cloudflare's dashboard 'Required records' panel
# (zone-specific). Without this record, Gmail and other receivers
# may classify forwarded mail as spoofed.
resource "cloudflare_record" "dkim_cf2024_1" {
  zone_id = data.cloudflare_zone.planyr.id
  name    = "cf2024-1._domainkey"
  type    = "TXT"
  value   = var.cloudflare_email_dkim_value
  proxied = false
  comment = "Cloudflare Email Routing DKIM key"
}

# SPF — declares Cloudflare's forwarders as authorized senders. When
# Cloudflare forwards bugs@planyr.day → adrong@gmail.com, the
# resulting message has a Sender header signed by Cloudflare;
# Gmail checks this against SPF to decide if the forward is
# legitimate vs. spoofed.
resource "cloudflare_record" "spf" {
  zone_id = data.cloudflare_zone.planyr.id
  name    = "@"
  type    = "TXT"
  value   = "v=spf1 include:_spf.mx.cloudflare.net ~all"
  proxied = false
  comment = "SPF — authorize Cloudflare forwarders for outbound forwarding"
}

# Destination address. Creating this triggers a verification email
# from Cloudflare to adrong@gmail.com. The address is unusable as a
# forwarding target until the link in that email is clicked.
resource "cloudflare_email_routing_address" "adrong_gmail" {
  account_id = var.cloudflare_account_id
  email      = "adrong@gmail.com"
}

# Forwarding rule: bugs@planyr.day → adrong@gmail.com.
resource "cloudflare_email_routing_rule" "bugs" {
  zone_id  = data.cloudflare_zone.planyr.id
  name     = "Forward bugs@planyr.day to adrong@gmail.com"
  enabled  = true
  priority = 0

  matcher {
    type  = "literal"
    field = "to"
    value = "bugs@planyr.day"
  }

  action {
    type  = "forward"
    value = [cloudflare_email_routing_address.adrong_gmail.email]
  }
}

# Catch-all — drop any mail addressed to @planyr.day that doesn't
# match an explicit rule above. Without this, the catch-all default
# is "accept and bounce" which is noisy. Dropping silently is the
# right behavior at this stage; we're not soliciting general email
# at the domain yet.
resource "cloudflare_email_routing_catch_all" "drop" {
  zone_id = data.cloudflare_zone.planyr.id
  name    = "Drop unrouted mail"
  enabled = true

  matcher {
    type = "all"
  }

  # `drop` semantically has no destination, but the schema requires
  # the `value` argument; an empty list is the documented form.
  action {
    type  = "drop"
    value = []
  }
}
