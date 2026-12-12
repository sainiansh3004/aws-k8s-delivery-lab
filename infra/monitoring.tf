# ---------- Alert delivery ----------

resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"
}

# AWS emails a confirmation link after apply. Until you click it, alarms are silent.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---------- Node health ----------

# Hardware/host failure: AWS auto-recovers the instance onto healthy hardware and emails you.
resource "aws_cloudwatch_metric_alarm" "system_status_failed" {
  alarm_name          = "${var.project}-system-status-check-failed"
  alarm_description   = "Underlying AWS host failed. Auto-recover triggered. Runbook: docs/TROUBLESHOOTING.md"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = aws_instance.node.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [
    "arn:aws:automate:${var.aws_region}:ec2:recover",
    aws_sns_topic.alerts.arn,
  ]
  ok_actions = [aws_sns_topic.alerts.arn]
}

# OS-level failure (kernel panic, out of memory, broken network config).
resource "aws_cloudwatch_metric_alarm" "instance_status_failed" {
  alarm_name          = "${var.project}-instance-status-check-failed"
  alarm_description   = "Guest OS unhealthy. Check `make shell` and /var/log/messages. Runbook: docs/TROUBLESHOOTING.md"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  dimensions          = { InstanceId = aws_instance.node.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# Basic (free) monitoring reports CPU every 5 minutes, hence period = 300.
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.project}-cpu-high"
  alarm_description   = "CPU above 80% for 15 minutes on the k3s node."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = aws_instance.node.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# With "standard" credits, an empty balance means the node gets throttled to baseline.
resource "aws_cloudwatch_metric_alarm" "cpu_credits_low" {
  alarm_name          = "${var.project}-cpu-credits-low"
  alarm_description   = "t3 CPU credit balance is nearly empty. The node is about to be throttled."
  namespace           = "AWS/EC2"
  metric_name         = "CPUCreditBalance"
  dimensions          = { InstanceId = aws_instance.node.id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 20
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# ---------- Cost guardrail ----------

# Account-wide monthly budget. AWS Budgets emails directly; no SNS confirmation needed.
resource "aws_budgets_budget" "monthly" {
  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = format("%.2f", var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
