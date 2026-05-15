# ------------------------------------------------------
# IAM — Lambda execution roles
# ------------------------------------------------------

# Assume-role policy for Lambda.
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# Execution role shared by all sync/migration Lambdas.
resource "aws_iam_role" "lambda" {
  name               = "${var.project}-lambda-${var.environment}"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# CloudWatch Logs.
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# VPC access (ENI management for RDS connectivity).
resource "aws_iam_role_policy_attachment" "lambda_vpc" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

# Secrets Manager read (DB credentials).
data "aws_iam_policy_document" "lambda_secrets" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db_password.arn]
  }
}

resource "aws_iam_role_policy" "lambda_secrets" {
  name   = "secrets-access"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_secrets.json
}

# S3 access (migration bucket).
data "aws_iam_policy_document" "lambda_s3" {
  statement {
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:DeleteObject",
    ]
    resources = ["${aws_s3_bucket.migrations.arn}/migrations/*"]
  }
}

resource "aws_iam_role_policy" "lambda_s3" {
  name   = "s3-migration-access"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_s3.json
}

# Cognito admin-delete-user — used by the account_delete Lambda
# (#98 slice). Scoped to the single user pool this stack manages;
# no wildcard. The Lambda still authenticates the caller via the
# JWT authorizer before invoking AdminDeleteUser, so this grant
# is a least-privilege backstop, not the primary check.
data "aws_iam_policy_document" "lambda_cognito_delete" {
  statement {
    actions   = ["cognito-idp:AdminDeleteUser"]
    resources = [aws_cognito_user_pool.main.arn]
  }
}

resource "aws_iam_role_policy" "lambda_cognito_delete" {
  name   = "cognito-admin-delete-user"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_cognito_delete.json
}
