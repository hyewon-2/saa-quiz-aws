# WAF: ALB 앞에서 웹 공격 요청을 막는다.
# - AWS 관리형 규칙: 일반 웹 공격(XSS 등), SQL 인젝션
# - 속도 제한: 한 IP가 5분 동안 100번 넘게 요청하면 차단
# - 차단 기록은 CloudWatch Logs, 속도 제한 차단이 생기면 기존 알림(SNS → Slack)으로 보낸다.

resource "aws_wafv2_web_acl" "main" {
  name  = "${var.project}-waf"
  scope = "REGIONAL" # ALB에 붙이는 WAF는 REGIONAL

  default_action {
    allow {}
  }
  # 숨김 파일(.env, .git 등)을 찾는 정찰 요청을 막는다.
  # 관리형 규칙은 공격 "모양"을 보기 때문에 평범하게 생긴 /.env 요청은 통과했다 (12/30 WAF 로그).
  rule {
    name     = "block-dotfiles"
    priority = 0
    action {
      block {}
    }
    statement {
      byte_match_statement {
        search_string         = "/."
        positional_constraint = "STARTS_WITH"
        field_to_match {
          uri_path {}
        }
        text_transformation {
          priority = 0
          type     = "URL_DECODE"
        }
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "block-dotfiles"
      sampled_requests_enabled   = true
    }
  }
  rule {
    name     = "common"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "common"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "sqli"
    priority = 2
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesSQLiRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "sqli"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "ratelimit"
    priority = 3
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 100
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "ratelimit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project}-waf"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.main.arn
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}

# WAF 로그 그룹 이름은 반드시 aws-waf-logs- 로 시작해야 한다.
resource "aws_cloudwatch_log_group" "waf" {
  name              = "aws-waf-logs-${var.project}"
  retention_in_days = 3
}

resource "aws_wafv2_web_acl_logging_configuration" "main" {
  resource_arn            = aws_wafv2_web_acl.main.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
}

resource "aws_cloudwatch_metric_alarm" "waf_ratelimit" {
  alarm_name        = "${var.project}-waf-ratelimit-blocked"
  alarm_description = "속도 제한 규칙이 요청을 차단함 (한 IP가 5분에 100회 초과)"
  namespace         = "AWS/WAFV2"
  metric_name       = "BlockedRequests"
  dimensions = {
    WebACL = aws_wafv2_web_acl.main.name
    Rule   = "ratelimit"
    Region = var.region
  }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
}
