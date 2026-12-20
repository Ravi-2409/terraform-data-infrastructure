output "alerts_topic_arn" {
  description = "ARN of the SNS topic that receives every platform alert."
  value       = aws_sns_topic.alerts.arn
}

output "alarm_names" {
  description = "Names of the CloudWatch metric alarms."
  value       = [for a in aws_cloudwatch_metric_alarm.this : a.alarm_name]
}
