variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "instance_type" {
  description = "Short-lived k6 runner instance type"
  type        = string
  default     = "t3.micro"
}
