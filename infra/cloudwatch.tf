# ------------------------------------------------------
# CloudWatch alarms for sync pathology (#65)
# ------------------------------------------------------
#
# Active monitoring for the small set of log/metric signatures
# that mean "sync is silently failing." Pre-#65 the #59 marker-
# collision bug was destroying data for hours before anyone
# noticed — the catastrophic rollback log line was firing in
# CloudWatch the whole time, no alarm watching it. The point of
# this file is to make those signals page us instead of just
# accumulating in log retention.
#
# All alarms route to a single SNS topic. First `terraform apply`
# triggers a confirmation email to ops_alert_email — must be
# clicked before alarms can deliver.

# ─── SNS topic + subscription ───────────────────────────────────────

resource "aws_sns_topic" "ops_alerts" {
  name = "${var.project}-ops-alerts-${var.environment}"
}

resource "aws_sns_topic_subscription" "ops_alerts_email" {
  topic_arn = aws_sns_topic.ops_alerts.arn
  protocol  = "email"
  endpoint  = var.ops_alert_email
}

# ─── Lambda log groups with retention ───────────────────────────────
#
# Lambda auto-creates log groups on first invocation with NO
# retention by default (logs accumulate forever, costing real
# money over time). Declaring them explicitly here:
#   (1) caps storage at 30 days
#   (2) gives us a stable target for log_metric_filter resources
#   (3) lets Terraform know they exist so an `apply` doesn't try
#       to create duplicates.
#
# Existing log groups (auto-created on first Lambda invocation)
# must be imported before the first apply:
#   terraform import aws_cloudwatch_log_group.lambda[\"sync_push\"] \
#     /aws/lambda/alpha-sync-push-dev
# Same for sync_pull, sync_status. The migrate handlers haven't
# been invoked yet so their log groups don't exist; Terraform
# creates them.

resource "aws_cloudwatch_log_group" "lambda" {
  for_each = local.functions

  name              = "/aws/lambda/${var.project}-${replace(each.key, "_", "-")}-${var.environment}"
  retention_in_days = var.lambda_log_retention_days
}

# ─── Log-metric filters for sync_push pathology ─────────────────────
#
# Both signals come from the same log group (sync_push). Each
# filter emits a count to a CloudWatch metric in the Planyr/Sync
# namespace that the alarm watches.

# (1) Silent transaction rollback — `lambda/shared/db.py` logs
# this exactly when a connection lands in the INERROR state at
# the start of a request. Always means data was lost between the
# previous request and the rollback.
resource "aws_cloudwatch_log_metric_filter" "silent_rollback" {
  name           = "${var.project}-silent-rollback-${var.environment}"
  log_group_name = aws_cloudwatch_log_group.lambda["sync_push"].name
  pattern        = "\"DB connection in error state, rolling back\""

  metric_transformation {
    name      = "SilentRollback"
    namespace = "Planyr/Sync"
    value     = "1"
    unit      = "Count"
  }
}

# (2) Row-level skip — sync_push.py's per-row savepoint wraps
# each upsert in a try/except. A single skip is fine (the
# savepoint design specifically tolerates it); bursts mean a
# real bug. Five in a 5-minute window is the threshold.
resource "aws_cloudwatch_log_metric_filter" "row_skipped" {
  name           = "${var.project}-row-skipped-${var.environment}"
  log_group_name = aws_cloudwatch_log_group.lambda["sync_push"].name
  pattern        = "\"→ skipped:\""

  metric_transformation {
    name      = "RowSkipped"
    namespace = "Planyr/Sync"
    value     = "1"
    unit      = "Count"
  }
}

# ─── Alarms ────────────────────────────────────────────────────────

# (1) Silent rollback — high severity. Any occurrence pages.
resource "aws_cloudwatch_metric_alarm" "silent_rollback" {
  alarm_name          = "${var.project}-silent-rollback-${var.environment}"
  alarm_description   = "DB transaction silently rolled back in sync_push (#59 reproducer). Always means data was lost. Investigate the per-request CloudWatch log immediately."
  metric_name         = aws_cloudwatch_log_metric_filter.silent_rollback.metric_transformation[0].name
  namespace           = aws_cloudwatch_log_metric_filter.silent_rollback.metric_transformation[0].namespace
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# (2) Skipped-row burst — medium severity. Single skip is fine;
# five in five minutes means a bug pattern.
resource "aws_cloudwatch_metric_alarm" "row_skipped_burst" {
  alarm_name          = "${var.project}-row-skipped-burst-${var.environment}"
  alarm_description   = "More than 5 row-level skips in sync_push within 5 minutes. Single skips are the savepoint design working as intended; bursts mean a real bug is hitting every row in a batch."
  metric_name         = aws_cloudwatch_log_metric_filter.row_skipped.metric_transformation[0].name
  namespace           = aws_cloudwatch_log_metric_filter.row_skipped.metric_transformation[0].namespace
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# (3) Lambda errors — per-function. 5+ errors in any minute
# = something is broken.
resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  for_each = local.functions

  alarm_name          = "${var.project}-lambda-errors-${each.key}-${var.environment}"
  alarm_description   = "Lambda function ${each.key} threw errors in the last minute. Five-error threshold avoids paging on transient cold-start / network blips."
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    FunctionName = aws_lambda_function.functions[each.key].function_name
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# (4) RDS storage running low. db.t4g.micro at gp3 20GB
# auto-scales up to var.db_max_allocated_storage (100GB). Alarm
# at 80% of *current* allocation so the auto-scale event itself
# is the actionable signal — Postgres on RDS will pause writes
# briefly during a storage grow.
resource "aws_cloudwatch_metric_alarm" "rds_storage_low" {
  alarm_name          = "${var.project}-rds-storage-low-${var.environment}"
  alarm_description   = "RDS Postgres free storage below 20% of allocation. Auto-scale will trigger soon; preemptively check for any orphaned-data issues that might be filling disk."
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.db_allocated_storage * 1024 * 1024 * 1024 * 0.2 # 20% of allocation in bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.main.id
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# (5) RDS connection count high. db.t4g.micro has ~87
# max_connections. Alarm at 70 (~80%) so we know before we hit
# the cap.
resource "aws_cloudwatch_metric_alarm" "rds_connections_high" {
  alarm_name          = "${var.project}-rds-connections-high-${var.environment}"
  alarm_description   = "RDS Postgres connections > 70 sustained. db.t4g.micro caps at 87; a Lambda concurrency spike could exhaust the pool. Consider RDS Proxy (#103) once this fires regularly."
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 70
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.main.id
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# (6) Cognito sign-in failures — sustained spike. Cognito doesn't
# publish a per-user failure metric; the closest free signal is
# SignInThrottles (CompromisedCredentialsThrottled requires the
# Plus plan). Alarm covers the same surface for the threat model
# we have at beta scale: brute-force / credential-stuffing
# attempts will tip throttling well before they succeed.
resource "aws_cloudwatch_metric_alarm" "cognito_throttles" {
  alarm_name          = "${var.project}-cognito-throttles-${var.environment}"
  alarm_description   = "Cognito sign-in throttling triggered repeatedly. Either a brute-force attempt against the user pool, or our own app stuck in a refresh-loop that's hammering the pool."
  metric_name         = "SignInThrottles"
  namespace           = "AWS/Cognito"
  statistic           = "Sum"
  period              = 3600 # 1 hour
  evaluation_periods  = 1
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    UserPool   = aws_cognito_user_pool.main.id
    UserPoolClient = aws_cognito_user_pool_client.app.id
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}
