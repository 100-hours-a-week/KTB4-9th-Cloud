variable "cluster_name" {
  type    = string
  default = "cosmos-v3-wade"
}

variable "kubernetes_version" {
  type    = string
  default = "1.37"
}

variable "vpc_id" {
  type = string
}

variable "private_route_table_ids" {
  description = "AZ별 프라이빗 라우트 테이블. 키는 AZ 접미사(a, c)"
  type        = map(string)
}

variable "subnets" {
  description = "AZ별 EKS 전용 프라이빗 서브넷"
  type = map(object({
    availability_zone = string
    cidr_block        = string
  }))
  default = {
    a = { availability_zone = "ap-northeast-2a", cidr_block = "10.20.32.0/20" }
    c = { availability_zone = "ap-northeast-2c", cidr_block = "10.20.48.0/20" }
  }
}

variable "service_cidr" {
  type    = string
  default = "172.20.0.0/16"
}

variable "public_access_cidrs" {
  type = list(string)
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "node_groups" {
  type = map(object({
    instance_types = list(string)
    subnet_key     = optional(string, "a")
    min_size       = number
    desired_size   = number
    max_size       = number
    labels         = map(string)
    taints = list(object({
      key    = string
      value  = string
      effect = string
    }))
  }))
  default = {
    system-ng = {
      instance_types = ["t3.large", "t3a.large"]
      min_size       = 1
      desired_size   = 1
      max_size       = 2
      labels         = { "workload-class" = "system" }
      taints         = [{ key = "CriticalAddonsOnly", value = "true", effect = "NO_SCHEDULE" }]
    }
    stateful-ng = {
      instance_types = ["m7i.large", "m6i.large", "m5.large"]
      min_size       = 1
      desired_size   = 1
      max_size       = 1
      labels         = { "workload-class" = "stateful" }
      taints         = [{ key = "workload", value = "stateful", effect = "NO_SCHEDULE" }]
    }
    judge-base-ng = {
      instance_types = ["c7i.xlarge", "c6i.xlarge", "c5.xlarge"]
      min_size       = 1
      desired_size   = 1
      max_size       = 1
      labels         = { "workload-class" = "judge" }
      taints         = [{ key = "workload", value = "judge", effect = "NO_SCHEDULE" }]
    }
    application-ng = {
      instance_types = ["t3.xlarge", "t3a.xlarge", "m5.xlarge"]
      min_size       = 1
      desired_size   = 1
      max_size       = 2
      labels         = { "workload-class" = "application" }
      taints         = []
    }
    system-ng-c = {
      instance_types = ["t3.large", "t3a.large"]
      subnet_key     = "c"
      min_size       = 1
      desired_size   = 1
      max_size       = 1
      labels         = { "workload-class" = "system" }
      taints         = [{ key = "CriticalAddonsOnly", value = "true", effect = "NO_SCHEDULE" }]
    }
    application-ng-c = {
      instance_types = ["t3.xlarge", "t3a.xlarge", "m5.xlarge"]
      subnet_key     = "c"
      min_size       = 1
      desired_size   = 1
      max_size       = 1
      labels         = { "workload-class" = "application" }
      taints         = []
    }
    judge-base-ng-c = {
      instance_types = ["c7i.xlarge", "c6i.xlarge", "c5.xlarge"]
      subnet_key     = "c"
      min_size       = 1
      desired_size   = 1
      max_size       = 1
      labels         = { "workload-class" = "judge" }
      taints         = [{ key = "workload", value = "judge", effect = "NO_SCHEDULE" }]
    }
  }
}

variable "ecr_repositories" {
  type = list(string)
  default = [
    "cosmos-auth",
    "cosmos-core",
    "cosmos-battle",
    "cosmos-ai-llm",
    "cosmos-ai-make-problem",
    "cosmos-ai-problem-batch",
    "cosmos-judge-api",
    "cosmos-judge-worker",
    "cosmos-mlflow",
  ]
}

variable "rds_security_group_id" {
  type = string
}

variable "valkey_security_group_id" {
  type = string
}

variable "workload_secrets" {
  description = "prod ServiceAccount별 읽기 허용 Secret"
  type        = map(list(string))
}

variable "mlflow_bucket_arn" {
  type = string
}

variable "tempo_bucket_arn" {
  type = string
}

variable "github_oidc_provider_arn" {
  type = string
}

variable "ci_promote_sub" {
  description = "이미지 승격 워크플로의 OIDC sub"
  type        = string
}

variable "ci_promote_images" {
  description = "원본 ECR별 복사 대상 ECR"
  type        = map(list(string))
}
