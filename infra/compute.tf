# Latest Amazon Linux 2023 (x86_64). It ships the SSM agent and AWS CLI preinstalled.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---------- Instance role: SSM access + pull-only access to this lab's ECR repo ----------

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${var.project}-node"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "node_ecr_pull" {
  statement {
    sid       = "EcrAuthToken"
    actions   = ["ecr:GetAuthorizationToken"] # this action does not support resource-level scoping
    resources = ["*"]
  }

  statement {
    sid     = "PullFromLabRepoOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [aws_ecr_repository.api.arn]
  }
}

resource "aws_iam_role_policy" "node_ecr_pull" {
  name   = "ecr-pull-lab-repo"
  role   = aws_iam_role.node.id
  policy = data.aws_iam_policy_document.node_ecr_pull.json
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.project}-node"
  role = aws_iam_role.node.name
}

# ---------- Optional SSH key (only for Ansible) ----------

resource "aws_key_pair" "lab" {
  count = var.ssh_public_key == "" ? 0 : 1

  key_name   = "${var.project}-ansible"
  public_key = var.ssh_public_key
}

# ---------- The single k3s node ----------

resource "aws_instance" "node" {
  ami                    = nonsensitive(data.aws_ssm_parameter.al2023.value)
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.node.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name
  key_name               = try(aws_key_pair.lab[0].key_name, null)

  user_data = templatefile("${path.module}/templates/k3s-userdata.sh", {
    k3s_version = var.k3s_version
  })
  user_data_replace_on_change = true

  # "standard" credits: when CPU credits run out the instance slows down instead
  # of silently billing for surplus credits ("unlimited" is the t3 default).
  credit_specification {
    cpu_credits = "standard"
  }

  # IMDSv2 only. Hop limit 1 means pods cannot reach the metadata service and
  # borrow the node's IAM role; the host's own AWS CLI still works.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  tags = { Name = "${var.project}-k3s" }

  lifecycle {
    # A new AL2023 AMI is published every few weeks. Without this, every nightly
    # drift check would report "replace instance". Patch with Ansible/dnf instead.
    ignore_changes = [ami]
  }
}
