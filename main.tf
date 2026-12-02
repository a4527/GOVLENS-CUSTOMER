# =============================================================================
# DEMO FIXTURE — intentionally non-compliant across S3/EC2/RDS/ALB.
# 격리된 sandbox 계정 전용. 거버넌스 폐루프(위반→Finding→조치→재평가) 시연용.
# 기본값은 S3만 만든다. EC2/RDS/ALB(+VPC)는 `enable_multiresource = true`일 때만 만든다 —
# 시간당 비용이 들고 평가 범위에 넣으려면 매일 바뀌는 리소스 ID가 필요하기 때문이다.
# 시연 후 반드시 `terraform destroy`로 정리한다. 프로덕션에 두지 않는다.
# =============================================================================

resource "aws_s3_bucket" "sandbox" {
  bucket        = var.sandbox_bucket_name
  force_destroy = true
}

# 공개 차단 위반(ISMSP-S3_BLOCK_PUBLIC_ACCESS, 자동 조치 대상): 네 플래그 모두 false. 조치는 이
# 값을 true로 되돌리는 in-place 변경이라 파괴적이지 않다 — 조치 PR → plan → 승인 → apply 폐루프
# 시연용. 조치 PR을 병합한 뒤에는 다음 시연을 위해 이 기준선(false)으로 되돌린다.
resource "aws_s3_bucket_public_access_block" "sandbox" {
  bucket = aws_s3_bucket.sandbox.id

  block_public_acls       = false
  block_public_policy     = false
  ignore_public_acls      = false
  restrict_public_buckets = false
}

# 준수: ACL 비활성(BucketOwnerEnforced).
resource "aws_s3_bucket_ownership_controls" "sandbox" {
  bucket = aws_s3_bucket.sandbox.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# 준수: 기본 암호화(AES256).
resource "aws_s3_bucket_server_side_encryption_configuration" "sandbox" {
  bucket = aws_s3_bucket.sandbox.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 준수: TLS 전용 bucket policy.
data "aws_iam_policy_document" "sandbox_bucket_tls_only" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.sandbox.arn,
      "${aws_s3_bucket.sandbox.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "sandbox" {
  bucket = aws_s3_bucket.sandbox.id
  policy = data.aws_iam_policy_document.sandbox_bucket_tls_only.json
}


# 서버 액세스 로깅 위반(ISMSP-S3_SERVER_ACCESS_LOGGING, 사람 검토 대상): 로깅 구성을 두지 않는다.

# ---------------------------------------------------------------------------
# EC2 / RDS / ALB — 의도적 위반. plan-first fixture: 생성에는 보호된 apply
# workflow와 사람 검토가 필요하다.
# ---------------------------------------------------------------------------

locals {
  multiresource      = var.enable_multiresource
  multiresource_name = "kosa-mr-test"
  vpc_cidr           = "10.73.0.0/16"
  availability_zones = length(var.assessment_availability_zones)
}

resource "aws_vpc" "multiresource" {
  count = local.multiresource ? 1 : 0

  cidr_block           = local.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.multiresource_name}-vpc" }
}

resource "aws_internet_gateway" "multiresource" {
  count = local.multiresource ? 1 : 0

  vpc_id = aws_vpc.multiresource[0].id
  tags   = { Name = "${local.multiresource_name}-igw" }
}

resource "aws_subnet" "public" {
  count = local.multiresource ? local.availability_zones : 0

  vpc_id                  = aws_vpc.multiresource[0].id
  cidr_block              = cidrsubnet(local.vpc_cidr, 8, count.index)
  availability_zone       = var.assessment_availability_zones[count.index]
  map_public_ip_on_launch = false

  tags = { Name = "${local.multiresource_name}-public-${count.index + 1}" }
}

resource "aws_subnet" "private" {
  count = local.multiresource ? local.availability_zones : 0

  vpc_id            = aws_vpc.multiresource[0].id
  cidr_block        = cidrsubnet(local.vpc_cidr, 8, count.index + 10)
  availability_zone = var.assessment_availability_zones[count.index]

  tags = { Name = "${local.multiresource_name}-private-${count.index + 1}" }
}

resource "aws_route_table" "public" {
  count = local.multiresource ? 1 : 0

  vpc_id = aws_vpc.multiresource[0].id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.multiresource[0].id
  }

  tags = { Name = "${local.multiresource_name}-public" }
}

resource "aws_route_table_association" "public" {
  count = local.multiresource ? local.availability_zones : 0

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public[0].id
}

resource "aws_security_group" "ec2" {
  count = local.multiresource ? 1 : 0

  name        = "${local.multiresource_name}-ec2"
  description = "Intentionally broad ingress for governance assessment"
  vpc_id      = aws_vpc.multiresource[0].id

  # EC2-SG-INGRESS-001 위반: SSH/HTTP를 0.0.0.0/0에 개방.
  ingress {
    description = "Intentional EC2-SG-INGRESS-001 violation"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Intentional unrestricted application ingress"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.multiresource_name}-ec2" }
}

resource "aws_instance" "assessment" {
  count = local.multiresource ? 1 : 0

  ami           = var.assessment_image_id
  instance_type = "t3.micro"

  # EC2-PUBLIC-IP-001 위반: 프라이빗 서브넷 인스턴스에 퍼블릭 IP 요청.
  subnet_id                   = aws_subnet.private[0].id
  vpc_security_group_ids      = [aws_security_group.ec2[0].id]
  associate_public_ip_address = true

  # EC2-EBS-ENCRYPT-001 위반: 루트 볼륨 미암호화.
  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = false
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = { Name = "${local.multiresource_name}-ec2" }
}

resource "aws_security_group" "rds" {
  count = local.multiresource ? 1 : 0

  name        = "${local.multiresource_name}-rds"
  description = "Intentionally broad database ingress for governance assessment"
  vpc_id      = aws_vpc.multiresource[0].id

  # RDS-ACCESS-001 위반: 3306을 0.0.0.0/0에 개방.
  ingress {
    description = "Intentional RDS-ACCESS-001 violation"
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.multiresource_name}-rds" }
}

resource "aws_db_subnet_group" "assessment" {
  count = local.multiresource ? 1 : 0

  name       = "${local.multiresource_name}-db"
  subnet_ids = aws_subnet.private[*].id

  tags = { Name = "${local.multiresource_name}-db" }
}

resource "aws_db_instance" "assessment" {
  count = local.multiresource ? 1 : 0

  identifier = "${local.multiresource_name}-db"

  engine            = "mysql"
  instance_class    = "db.t3.micro"
  allocated_storage = 20
  storage_type      = "gp3"

  username                    = "governanceadmin"
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.assessment[0].name
  vpc_security_group_ids = [aws_security_group.rds[0].id]

  # RDS-PUBLIC-001 위반: 퍼블릭 액세스 노출.
  publicly_accessible = true
  # RDS-ENCRYPT-001 위반: 저장 데이터 미암호화.
  storage_encrypted                   = false
  iam_database_authentication_enabled = false
  # RDS-LOGGING-001 위반: 로그 export 없음.
  enabled_cloudwatch_logs_exports = []

  backup_retention_period = 0
  deletion_protection     = false
  skip_final_snapshot     = true
  apply_immediately       = true

  tags = { Name = "${local.multiresource_name}-rds" }
}

resource "aws_security_group" "alb" {
  count = local.multiresource ? 1 : 0

  name        = "${local.multiresource_name}-alb"
  description = "Plain HTTP ingress for governance assessment"
  vpc_id      = aws_vpc.multiresource[0].id

  ingress {
    description = "Intentional ALB-HTTPS-001 violation"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.multiresource_name}-alb" }
}

resource "aws_lb" "assessment" {
  count = local.multiresource ? 1 : 0

  name               = "${local.multiresource_name}-alb"
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb[0].id]
  subnets            = aws_subnet.public[*].id

  # ALB-LOGGING-001 위반: access_logs 블록 없음.
  tags = { Name = "${local.multiresource_name}-alb" }
}

resource "aws_lb_listener" "http" {
  count = local.multiresource ? 1 : 0

  load_balancer_arn = aws_lb.assessment[0].arn
  port              = 80
  protocol          = "HTTP"

  # ALB-HTTPS-001 위반: HTTPS가 아닌 평문 HTTP 리스너.
  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "governance test"
      status_code  = "200"
    }
  }

  tags = { Name = "${local.multiresource_name}-http" }
}
