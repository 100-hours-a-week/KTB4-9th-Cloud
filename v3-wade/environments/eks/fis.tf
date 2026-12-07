# 실험 대상으로 고른 노드가 있을 때만 역할과 템플릿을 만든다.
variable "fis_spot_instance_id" {
  description = "Wade application-ng Spot 회수 훈련 대상. null이면 실험 구성을 만들지 않는다."
  type        = string
  default     = null
  validation {
    condition     = var.fis_spot_instance_id == null || can(regex("^i-[0-9a-f]{17}$", var.fis_spot_instance_id))
    error_message = "EC2 인스턴스 ID 한 개를 지정해야 한다."
  }
}

data "aws_caller_identity" "fis" {
  count = var.fis_spot_instance_id == null ? 0 : 1
}

locals {
  fis_targets = var.fis_spot_instance_id == null ? {} : {
    application = "arn:aws:ec2:${var.aws_region}:${data.aws_caller_identity.fis[0].account_id}:instance/${var.fis_spot_instance_id}"
  }
}

resource "aws_iam_role" "fis_spot" {
  for_each = local.fis_targets
  name     = "${local.name}-fis-spot"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "fis.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.fis[0].account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "fis_spot" {
  for_each = local.fis_targets
  role     = aws_iam_role.fis_spot[each.key].id
  name     = "single-wade-application-spot"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ec2:DescribeInstances", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = "ec2:SendSpotInstanceInterruptions"
        Resource = each.value
        Condition = { StringEquals = {
          "aws:ResourceTag/eks:cluster-name"   = local.name
          "aws:ResourceTag/eks:nodegroup-name" = "application-ng"
        } }
      }
    ]
  })
}

resource "aws_fis_experiment_template" "application_spot" {
  for_each    = local.fis_targets
  description = "Interrupt one selected Wade application Spot instance"
  role_arn    = aws_iam_role.fis_spot[each.key].arn
  depends_on  = [aws_iam_role_policy.fis_spot]

  stop_condition {
    source = "none"
  }
  target {
    name           = "node"
    resource_type  = "aws:ec2:spot-instance"
    resource_arns  = [each.value]
    selection_mode = "ALL"
  }
  action {
    name      = "interrupt"
    action_id = "aws:ec2:send-spot-instance-interruptions"
    parameter {
      key   = "durationBeforeInterruption"
      value = "PT2M"
    }
    target {
      key   = "SpotInstances"
      value = "node"
    }
  }
  tags = { Name = "${local.name}-application-spot" }
}

output "fis_spot_template_id" {
  value = try(aws_fis_experiment_template.application_spot["application"].id, null)
}
