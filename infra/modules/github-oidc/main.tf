# GitHub Actions gets short-lived AWS credentials through OIDC: no access keys stored in GitHub.
# NOTE: the OIDC provider exists once per AWS account. With several environments in one account,
# move it to an account-level stack and pass its ARN in instead.

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["ab9d0263244dd0326eb67015705a667e79cfe998"]
}

resource "aws_iam_role" "gha" {
  name = "${var.name}-gha"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike   = { "token.actions.githubusercontent.com:sub" = var.github_subjects }
      }
    }]
  })
}

# What the deploy and lab-control workflows may do
resource "aws_iam_role_policy" "gha_deploy" {
  name = var.policy_name
  role = aws_iam_role.gha.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = var.frontend_bucket_arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:DeleteObject"]
        Resource = "${var.frontend_bucket_arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetDistribution", "cloudfront:GetDistributionConfig", "cloudfront:UpdateDistribution"]
        Resource = var.distribution_arn
      },
      {
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage"]
        Resource = var.ecr_repository_arn
      },
      # DescribeAvailabilityZones: the Ansible aws_ec2 inventory plugin calls it besides DescribeInstances
      {
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeInstanceStatus", "ec2:DescribeAvailabilityZones"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ec2:StartInstances", "ec2:StopInstances"]
        Resource = var.lab_instance_arns
      },
      {
        Effect   = "Allow"
        Action   = ["rds:DescribeDBInstances", "rds:StartDBInstance", "rds:StopDBInstance"]
        Resource = var.db_arn
      },
      {
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = [var.app_instance_arn, "arn:aws:ssm:${var.region}::document/AWS-RunShellScript"]
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:GetCommandInvocation", "ssm:DescribeInstanceInformation"]
        Resource = "*"
      },
      # Ansible over Session Manager (deploy playbook): open/close sessions on the lab instances
      {
        Sid      = "AnsibleSsmSessions"
        Effect   = "Allow"
        Action   = "ssm:StartSession"
        Resource = concat(var.lab_instance_arns, ["arn:aws:ssm:${var.region}:*:document/SSM-SessionManagerRunShell"])
      },
      {
        Sid      = "AnsibleSsmSessionControl"
        Effect   = "Allow"
        Action   = ["ssm:TerminateSession", "ssm:ResumeSession"]
        Resource = "arn:aws:ssm:${var.region}:*:session/*"
      },
      # ... and move each task's files through the scratch bucket
      {
        Sid      = "AnsibleTransferBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = var.ansible_bucket_arn
      },
      {
        Sid      = "AnsibleTransferObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${var.ansible_bucket_arn}/*"
      },
      {
        Sid      = "ReadAlb"
        Effect   = "Allow"
        Action   = "elasticloadbalancing:DescribeLoadBalancers"
        Resource = "*"
      },
    ]
  })
}
