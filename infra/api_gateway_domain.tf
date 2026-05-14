# ------------------------------------------------------
# API Gateway custom domain — api.planyr.day (#92 Phase 1)
# ------------------------------------------------------
#
# Puts a stable public URL in front of the API Gateway. Without
# this, every reference to the random execute-api hostname (e.g.
# `fwd1m22p21.execute-api.us-west-2.amazonaws.com`) is baked into
# whatever app binary built against it — recreating API Gateway
# rotates the URL and strands every device that hasn't pulled the
# new build.
#
# The custom domain is a DNS-only CNAME today (no Cloudflare
# proxy). Origin lockdown via Cloudflare proxy + AWS WAF allowlist
# is tracked separately in #96.

# ACM cert in us-west-2 (the same region as the API Gateway —
# REGIONAL endpoints require an in-region cert, unlike edge-
# optimized which mandates us-east-1).
resource "aws_acm_certificate" "api" {
  domain_name       = var.api_domain
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.project}-api-${var.environment}" }
}

# Cloudflare TXT records that ACM uses to validate domain control.
# AWS returns one validation record per cert SAN; today only one
# (the apex of the cert: api.planyr.day) — the for_each over
# domain_validation_options stays correct if we ever add SANs.
resource "cloudflare_record" "api_cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.api.domain_validation_options :
    dvo.domain_name => {
      name  = dvo.resource_record_name
      type  = dvo.resource_record_type
      value = dvo.resource_record_value
    }
  }

  zone_id = data.cloudflare_zone.planyr.id
  name    = each.value.name
  type    = each.value.type
  # AWS gives a fully-qualified target with trailing dot; Cloudflare
  # rejects the trailing dot for TXT/CNAME values.
  value = trimsuffix(each.value.value, ".")
  ttl     = 60
  proxied = false
  comment = "ACM cert validation for ${each.key}"
}

# Block creation of the custom domain until ACM has verified
# control via the TXT records above. ACM usually validates within
# ~30s of the records propagating; sometimes a few minutes.
resource "aws_acm_certificate_validation" "api" {
  certificate_arn = aws_acm_certificate.api.arn
  validation_record_fqdns = [
    for r in cloudflare_record.api_cert_validation : r.hostname
  ]
}

# Now the custom domain. Regional endpoint pairs with the regional
# cert above. TLS 1.2 minimum — the API doesn't need to support
# 1.0/1.1 clients.
resource "aws_apigatewayv2_domain_name" "api" {
  domain_name = var.api_domain

  domain_name_configuration {
    certificate_arn = aws_acm_certificate_validation.api.certificate_arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

# Map the custom domain at the API Gateway's $default stage.
resource "aws_apigatewayv2_api_mapping" "api" {
  api_id      = aws_apigatewayv2_api.main.id
  domain_name = aws_apigatewayv2_domain_name.api.id
  stage       = aws_apigatewayv2_stage.default.id
}

# Public CNAME — api.planyr.day → the regional target API Gateway
# spawned for our custom domain. NOT orange-clouded for now (DNS-
# only). Cloudflare proxy + WAF is #96.
resource "cloudflare_record" "api_cname" {
  zone_id = data.cloudflare_zone.planyr.id
  name    = "api"
  type    = "CNAME"
  value = aws_apigatewayv2_domain_name.api.domain_name_configuration[0].target_domain_name
  ttl     = 60
  proxied = false
  comment = "API Gateway custom domain"
}
