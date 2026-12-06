# The React UI as a static site: a private S3 bucket read only by CloudFront (OAC), and one CloudFront
# distribution that also proxies /meal-api/v2/* to the ALB. The browser sees a single origin
# (https://<id>.cloudfront.net), so the API needs no CORS. TLS ends at CloudFront with the default
# *.cloudfront.net certificate; CloudFront -> ALB is HTTP (the ALB has an HTTP listener only).

locals {
  s3_origin_id  = "ui-s3"
  alb_origin_id = "api-alb"
}

# ── Bucket for the built app (dist/ plus config.json). Private: no public access, no ACLs, no website hosting. ──
resource "aws_s3_bucket" "ui" {
  bucket        = "meal-app-ui-${var.aws_account_id}"
  force_destroy = true # the stack is destroyed after testing; the build output is reproducible
}

resource "aws_s3_bucket_public_access_block" "ui" {
  bucket                  = aws_s3_bucket.ui.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "ui" {
  bucket = aws_s3_bucket.ui.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "ui" {
  bucket = aws_s3_bucket.ui.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3: OAC can read it without KMS permissions
    }
  }
}

# ── Origin Access Control: CloudFront signs its S3 requests (SigV4); the bucket policy trusts only this distribution. ──
resource "aws_cloudfront_origin_access_control" "ui" {
  name                              = "meal-app-ui-oac"
  description                       = "CloudFront access to the Meal App UI bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_s3_bucket_policy" "ui" {
  bucket = aws_s3_bucket.ui.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontOACRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.ui.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.site.arn } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.ui]
}

# ── SPA fallback, on the S3 behavior only. ──
# Any path whose last segment has no file extension (/, /orders, /delivery/123) is served /index.html, so a
# refresh on a client-side route works. This is deliberately NOT done with CloudFront custom error responses:
# those apply to the whole distribution and would turn the API's own 403/404 replies into a 200 HTML page.
resource "aws_cloudfront_function" "spa_rewrite" {
  name    = "meal-app-ui-spa-rewrite"
  runtime = "cloudfront-js-2.0"
  comment = "Serve /index.html for extension-less paths (client-side routes)"
  publish = true
  code    = <<-JS
    function handler(event) {
      var request = event.request;
      var last = request.uri.split('/').pop();
      if (last === '' || last.indexOf('.') === -1) {
        request.uri = '/index.html';
      }
      return request;
    }
  JS
}

# ── Policies for the API behavior ──
# AWS managed "CachingDisabled": every API request goes to the ALB.
data "aws_cloudfront_cache_policy" "caching_disabled" {
  name = "Managed-CachingDisabled"
}

# AWS managed "CachingOptimized" for the static files. The upload sets Cache-Control per file
# (hashed assets: 1 year; index.html and config.json: no-cache), which this policy honours.
data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

# Every viewer header except Host (the ALB gets its own name as Host), all query strings, no cookies:
# the UI authenticates with "Authorization: Bearer <Cognito ID token>" and uses no cookies on AWS
# (the legacy cookie-setting routes are disabled outside AUTH_MODE=legacy).
resource "aws_cloudfront_origin_request_policy" "api" {
  name    = "meal-app-api-all-headers-except-host"
  comment = "Meal App API: all viewer headers except Host, all query strings, no cookies"

  headers_config {
    header_behavior = "allExcept"
    headers {
      items = ["Host"]
    }
  }
  query_strings_config {
    query_string_behavior = "all"
  }
  cookies_config {
    cookie_behavior = "none"
  }
}

# ── The distribution ──
resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Meal App v2: UI from S3, /meal-api/v2/* to the ALB"
  default_root_object = "index.html"
  price_class         = var.price_class
  http_version        = "http2and3"

  # a) the built React app
  origin {
    origin_id                = local.s3_origin_id
    domain_name              = aws_s3_bucket.ui.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.ui.id
  }

  # b) the API, through the existing ALB path rules (HTTP only: the ALB has no HTTPS listener)
  origin {
    origin_id   = local.alb_origin_id
    domain_name = var.alb_dns_name

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      # buy-food waits up to 25 s for the order reply over SQS; 30 s (the default) leaves a margin
      origin_read_timeout      = 30
      origin_keepalive_timeout = 5
    }
  }

  # API: /meal-api/v2/* -> ALB, never cached, all methods
  ordered_cache_behavior {
    path_pattern             = "/meal-api/v2/*"
    target_origin_id         = local.alb_origin_id
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.caching_disabled.id
    origin_request_policy_id = aws_cloudfront_origin_request_policy.api.id
    compress                 = true
  }

  # Default: the SPA from S3
  default_cache_behavior {
    target_origin_id       = local.s3_origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.caching_optimized.id
    compress               = true

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.spa_rewrite.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Default *.cloudfront.net certificate: no custom domain is defined in this repo yet.
  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
