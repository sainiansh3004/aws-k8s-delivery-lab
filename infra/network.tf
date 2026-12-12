data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "lab" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project}-vpc" }
}

# Take over the VPC's default security group and leave it with no rules,
# so nothing can accidentally be launched into an open group.
resource "aws_default_security_group" "locked" {
  vpc_id = aws_vpc.lab.id

  tags = { Name = "${var.project}-default-sg-locked" }
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id

  tags = { Name = "${var.project}-igw" }
}

# One public subnet and deliberately NO NAT gateway: a NAT gateway costs more
# per hour than the t3.small itself. The node reaches the internet through its
# own public IP via the internet gateway.
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 1)
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = { Name = "${var.project}-public-a" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }

  tags = { Name = "${var.project}-public-rt" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "node" {
  name        = "${var.project}-node"
  description = "k3s lab node: HTTP for the ingress, optional SSH from my_ip only"
  vpc_id      = aws_vpc.lab.id

  tags = { Name = "${var.project}-node-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.node.id
  description       = var.allow_public_http ? "HTTP to Traefik ingress (public demo)" : "HTTP to Traefik ingress from my_ip"
  cidr_ipv4         = var.allow_public_http ? "0.0.0.0/0" : var.my_ip
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  count = var.ssh_public_key == "" ? 0 : 1

  security_group_id = aws_security_group.node.id
  description       = "SSH for Ansible from my_ip only"
  cidr_ipv4         = var.my_ip
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

# The k3s API (6443) is intentionally NOT exposed. Deploys go through SSM Run Command.

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.node.id
  description       = "Outbound for package installs, ECR pulls and the SSM agent"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
